import Foundation
#if canImport(AppKit)
import AppKit
#endif

// MARK: - PluginError

public enum PluginError: Error, LocalizedError {
    case dawIsRunning
    case pluginNotFound(URL)
    case moveFailed(source: URL, destination: URL, error: Swift.Error)
    case invalidBundle(URL)

    public var errorDescription: String? {
        switch self {
        case .dawIsRunning:
            return "A DAW is currently running. Please close it before toggling plugin state."
        case .pluginNotFound(let url):
            return "Plugin not found at \(url.path)"
        case .moveFailed(let source, let destination, let error):
            return "Failed to move from \(source.path) to \(destination.path): \(error.localizedDescription)"
        case .invalidBundle(let url):
            return "Not a valid plugin bundle at \(url.path)"
        }
    }
}

// MARK: - PluginFormat

public enum PluginFormat: String, Codable, Sendable {
    case vst3
    case au
    case clap
    /// Proprietary Waves `.bundle` (no standard Info.plist).
    case waves
}

// MARK: - isAnyDAWRunning

private let dawProcessNames = [
    "Logic Pro",
    "Ableton Live",
    "Reason",
    "Pro Tools",
    "REAPER",
    "Cubase",
    "Studio One"
]

/// Returns `true` if any known DAW process is currently running.
// @lat: [[daw-monitor#DAW Detection]]
public func isAnyDAWRunning() -> Bool {
#if canImport(AppKit)
    let running = NSWorkspace.shared.runningApplications
    return running.contains { app in
        dawProcessNames.contains(app.localizedName ?? "")
    }
#else
    false
#endif
}

/// The root directory where disabled plugins are stored.
/// `~/Library/Application Support/Pluginizer/Disabled/`,
/// falling back to `/tmp/PluginizerDisabled/`.
public var disabledDirectory: URL {
    if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
        return support.appending(path: "Pluginizer/Disabled")
    }
    return URL(fileURLWithPath: "/tmp/PluginizerDisabled")
}

/// Mirrors an absolute plugin path under `disabledDirectory`, stripping the leading `/`.
///
/// `/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
///   → `disabledDirectory/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
// @lat: [[toggle#disabled_path / disabledPath]]
public func disabledPath(for sourceURL: URL) -> URL {
    let relative = sourceURL.path.dropFirst()  // strip leading /
    return disabledDirectory.appending(path: String(relative))
}

/// Reconstruct the original plugin path from a path inside the disabled
/// directory.
///
/// `disabledDirectory/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
///   → `/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
// @lat: [[toggle#revert_disabled_path / revertDisabledPath]]
public func revertDisabledPath(_ disabledURL: URL) -> URL {
    // The disabled path structure is: disabledDirectory / Library / Audio / ...
    // Strip the disabled directory prefix and add a leading `/`.
    let disabledRoot = disabledDirectory.path
    let relative = disabledURL.path
        .replacingOccurrences(of: disabledRoot, with: "")  // removes everything up to /Library/...
        .trimmingPrefix("/")
    return URL(fileURLWithPath: "/\(relative)")
}

// MARK: - PluginPath

public enum PluginPath {
    private static var homeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    private static let libraryAudio = homeURL.appending(path: "Library/Audio/Plug-Ins")

    public static let systemVST3  = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/VST3")
    public static let userVST3    = libraryAudio.appending(path: "VST3")

    public static let systemAU    = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components")
    public static let userAU      = libraryAudio.appending(path: "Components")

    public static let systemCLAP  = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/CLAP")
    public static let userCLAP    = libraryAudio.appending(path: "CLAP")

    /// All six standard plugin directories (system + user for each format), in scan order.
    public static func discoverDirectories() -> [URL] {
        [
            systemVST3, userVST3,
            systemAU,   userAU,
            systemCLAP, userCLAP,
        ]
    }
}

// MARK: - PluginInfo

/// Metadata extracted from a plugin bundle's Info.plist.
public struct PluginInfo: Codable, Sendable {
    public let name: String
    public let identifier: String
    public let version: String
    public let format: PluginFormat
    public let path: String
    /// Functional category determined during scanning.
    public let category: PluginCategory
    /// Bundle creation date (when the plugin was installed on this machine).
    public let creationDate: Date?
    /// Bundle content modification date.
    public let modificationDate: Date?

    public init(name: String, identifier: String, version: String, format: PluginFormat, path: String, category: PluginCategory = .unknown, creationDate: Date? = nil, modificationDate: Date? = nil) {
        self.name = name
        self.identifier = identifier
        self.version = version
        self.format = format
        self.path = path
        self.category = category
        self.creationDate = creationDate
        self.modificationDate = modificationDate
    }
}

// MARK: - ScannedPlugin

/// A plugin that was discovered during scanning.
public struct ScannedPlugin: Codable, Sendable {
    public let info: PluginInfo
    /// Path of the `(Unused)` sibling if this plugin was toggled off.
    public var unusedPath: String?
    /// Absolute path to a thumbnail image found inside the bundle's Resources directory.
    public var thumbnailPath: String?

    public init(info: PluginInfo, unusedPath: String?, thumbnailPath: String? = nil) {
        self.info = info
        self.unusedPath = unusedPath
        self.thumbnailPath = thumbnailPath
    }
}

/// Disables or re-enables a plugin bundle by moving it to/from the centralized
/// `Pluginizer/Disabled/` directory (outside any DAW scan paths).
///
/// - Parameter sourceURL: The URL of the plugin bundle (.vst3, .component, .clap).
/// - Parameter enable: `false` → move *to* the disabled directory; `true` → move *back from it*.
// @lat: [[architecture#Toggle Contract]]
public func togglePluginState(at sourceURL: URL, enable: Bool) throws {
    guard !isAnyDAWRunning() else { throw PluginError.dawIsRunning }

    let fm = FileManager.default

    if enable {
        let moveFrom = disabledPath(for: sourceURL)
        guard fm.fileExists(atPath: moveFrom.path) else {
            throw PluginError.invalidBundle(sourceURL)
        }
        // Recreate the original parent directory if it was removed
        try fm.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: moveFrom, to: sourceURL)
    } else {
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw PluginError.pluginNotFound(sourceURL)
        }
        let moveTo = disabledPath(for: sourceURL)
        try fm.createDirectory(at: moveTo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: sourceURL, to: moveTo)
    }
}

// MARK: - WavesDirectoryHandler

/// Scans Waves versioned plugin directories (e.g. `/Library/Application Support/Waves/Plug-Ins V{n}/`)
/// for `.bundle` items and wraps them as `ScannedPlugin` entries with format `.waves`.
///
/// Waves bundles do not carry standard `Info.plist` files, so versions are not available.
/// Toggle uses the centralized `Pluginizer/Disabled/` directory for disabled state.
public struct WavesDirectoryHandler {
    public init() {}
    private let fm = FileManager.default

    /// Versioned Waves base directories (V13 through V15).
    private var basePaths: [URL] {
        let appSupport = URL(fileURLWithPath: "/Library/Application Support")
        return (13...15).map { appSupport.appending(path: "Waves/Plug-Ins V\($0)") }
    }

    /// Subdirectories inside each Waves version folder that hold `.bundle` items.
    private let subDirs = ["audiounits", "vst3", "vst", "strikes"]

    /// Scan all known Waves directories and return `ScannedPlugin` entries.
    public func scan() -> [ScannedPlugin] {
        var results: [ScannedPlugin] = []

        for base in basePaths where fm.fileExists(atPath: base.path) {
            for sub in subDirs {
                let dir = base.appending(path: sub)
                guard fm.fileExists(atPath: dir.path),
                      let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                else { continue }

                for url in items where url.pathExtension == "bundle" {
                    let name = url.deletingPathExtension().lastPathComponent
                    let identifier = "com.waves.\(name)"
                    let disabledURL = disabledPath(for: url)

                    let resourceValues = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                    let info = PluginInfo(
                        name: name,
                        identifier: identifier,
                        version: "—",
                        format: .waves,
                        path: url.path,
                        creationDate: resourceValues?.creationDate,
                        modificationDate: resourceValues?.contentModificationDate
                    )
                    results.append(ScannedPlugin(
                        info: info,
                        unusedPath: fm.fileExists(atPath: disabledURL.path) ? disabledURL.path : nil,
                        thumbnailPath: findThumbnail(in: url)
                    ))
                }
            }
        }
        return results
    }
}

// MARK: - Thumbnail Discovery

/// Search a bundle's Resources/ directory for a suitable thumbnail image.
///
/// Image types: PNG and JPEG (common in VST3/AU bundles).
///
/// Priority:
/// 1. `snapshot@2x.png` or `snapshot@2x.jpg` — highest-res, common in modern VST3
/// 2. `snapshot.png` / `snapshot.jpg`
/// 3. Any file whose name contains "snapshot" (case-insensitive)
/// 4. `icon.png` / `icon.jpg` (case-insensitive)
/// 5. Largest image ≥ 16 KB (avoids tiny toolbar icons)
/// 6. Largest image overall (no minimum size)
// @lat: [[thumbnails#Thumbnail Selection]]
public func findThumbnail(in bundleURL: URL) -> String? {
    let resources = bundleURL.appendingPathComponent("Contents/Resources")
    guard FileManager.default.fileExists(atPath: resources.path),
          let items = try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: [.fileSizeKey], options: []) else {
        return nil
    }

    let images = items.filter { url in
        let ext = url.pathExtension.lowercased()
        return ext == "png" || ext == "jpg" || ext == "jpeg"
    }
    guard !images.isEmpty else { return nil }

    // Priority 1: snapshot@2x
    if let match = images.first(where: {
        $0.deletingPathExtension().lastPathComponent.lowercased() == "snapshot@2x"
    }) {
        return match.path
    }

    // Priority 2: snapshot
    if let match = images.first(where: {
        $0.deletingPathExtension().lastPathComponent.lowercased() == "snapshot"
    }) {
        return match.path
    }

    // Priority 3: *snapshot*
    if let match = images.first(where: {
        $0.deletingPathExtension().lastPathComponent.lowercased().contains("snapshot")
    }) {
        return match.path
    }

    // Priority 4: icon
    if let match = images.first(where: {
        $0.deletingPathExtension().lastPathComponent.lowercased() == "icon"
    }) {
        return match.path
    }

    // Priority 5: Largest image ≥ 16 KB
    let big = images.filter { url in
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return size >= 16_384
    }
    if let largest = try? big.max(by: { a, b in
        let aSize = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let bSize = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return aSize < bSize
    }) {
        return largest.path
    }

    // Priority 6: Largest image (any size)
    if let largest = try? images.max(by: { a, b in
        let aSize = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let bSize = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return aSize < bSize
    }) {
        return largest.path
    }

    return nil
}
