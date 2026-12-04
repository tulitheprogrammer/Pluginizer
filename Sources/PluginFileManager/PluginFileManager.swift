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

// MARK: - WavesInstallation

/// Canonical on-disk layout of a Waves installation.
///
/// Waves splits each plugin into a per-plugin `Name.bundle` (wrapped by
/// `WaveShell*.vst3` / `.component` / `.vst`) and stores those bundles in a
/// **versioned** directory under `/Applications/Waves`:
///
///   /Applications/Waves/Plug-Ins V16/Brauer Motion.bundle
///   /Applications/Waves/Plug-Ins V16/WavesLib1_16.7.33.framework
///   /Applications/Waves/WaveShells V16/WaveShell1-VST3 16.7.vst3
///
/// Older installs (and the layout assumed by earlier revisions of this project)
/// placed bundles in nested `audiounits` / `vst3` / `vst` subdirectories instead,
/// so both shapes are probed.
public enum WavesInstallation {
    /// Highest Waves major version worth probing. Waves bumps this each release.
    private static let newestVersion = 30
    /// Newest version whose bundles still shipped in per-format subdirectories.
    private static let newestNestedLayout = 10

    /// Versioned base directories, newest first.
    ///
    /// Checks `/Applications/Waves` (current layout) and the legacy
    /// `/Library/Application Support/Waves` location.
    public static var versionDirectories: [URL] {
        var roots = [URL(fileURLWithPath: "/Applications/Waves")]
        roots.append(URL(fileURLWithPath: "/Library/Application Support/Waves"))

        var dirs: [URL] = []
        for root in roots {
            for version in (1...newestVersion).reversed() {
                let dir = root.appending(path: "Plug-Ins V\(version)")
                if FileManager.default.fileExists(atPath: dir.path) {
                    dirs.append(dir)
                }
            }
        }
        return dirs
    }

    /// Directory names that held `.bundle` items in the older nested layout.
    private static let nestedSubdirectories = ["audiounits", "vst3", "vst", "strikes"]

    /// All `.bundle` plugin payloads under a single versioned directory.
    public static func bundles(in versionDirectory: URL) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        var visited = Set<String>()

        func collect(_ dir: URL) {
            guard visited.insert(dir.path).inserted,
                  let items = try? fm.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: nil,
                      options: [.skipsHiddenFiles]
                  )
            else { return }

            for url in items where url.pathExtension == "bundle" {
                found.append(url)
            }
        }

        collect(versionDirectory)

        let version = versionNumber(of: versionDirectory)
        if let version, version <= newestNestedLayout {
            for sub in nestedSubdirectories {
                let dir = versionDirectory.appending(path: sub)
                if fm.fileExists(atPath: dir.path) { collect(dir) }
            }
        }

        return found.sorted { $0.path < $1.path }
    }

    /// Parse the `V{n}` suffix of a versioned directory name.
    private static func versionNumber(of directory: URL) -> Int? {
        let name = directory.lastPathComponent
        guard let range = name.range(of: " V", options: .backwards) else { return nil }
        return Int(name[range.upperBound...])
    }

    /// Read `Contents/Info.plist` from a Waves plugin bundle.
    ///
    /// Waves bundles *do* ship a standard Info.plist, e.g.
    /// `CFBundleIdentifier = com.WavesAudio.Brauer Motion.16.7.33`,
    /// `CFBundleShortVersionString = 16.7.33`. Older/partial installs may lack
    /// it, so callers fall back to a name-derived identifier.
    public static func readInfoPlist(in bundle: URL) -> NSDictionary? {
        let plistURL = bundle.appending(path: "Contents/Info.plist")
        return NSDictionary(contentsOf: plistURL)
    }
}

// MARK: - WavesDirectoryHandler

/// Scans Waves versioned plugin directories for `.bundle` payloads and wraps
/// them as `ScannedPlugin` entries with format `.waves`.
///
/// Waves plugin payloads live outside the standard DAW scan paths (they are
/// loaded by `WaveShell*.vst3`), so they must be discovered explicitly — see
/// [[vendor#Waves Bundle Handler]]. Toggle uses the centralized
/// [[toggle#Disabled Directory]] for disabled state.
public struct WavesDirectoryHandler {
    public init() {}
    private let fm = FileManager.default

    /// Scan all known Waves directories and return `ScannedPlugin` entries,
    /// including bundles currently toggled off.
    public func scan() -> [ScannedPlugin] {
        var results: [ScannedPlugin] = []
        var seen = Set<String>()

        func append(_ url: URL, unusedPath: String?) {
            guard seen.insert(url.path).inserted else { return }
            results.append(makePlugin(at: url, unusedPath: unusedPath))
        }

        for versionDirectory in WavesInstallation.versionDirectories {
            for bundle in WavesInstallation.bundles(in: versionDirectory) {
                let disabledURL = disabledPath(for: bundle)
                let unused = fm.fileExists(atPath: disabledURL.path) ? disabledURL.path : nil
                append(bundle, unusedPath: unused)
            }
        }

        // Toggled-off Waves bundles sit in the disabled mirror under
        // `<disabled>/Applications/Waves/Plug-Ins V{n}/...`; surface them at
        // their original path so the library still lists them.
        let disabledWavesRoot = disabledDirectory.appending(path: "Applications/Waves")
        if fm.fileExists(atPath: disabledWavesRoot.path),
           let versions = try? fm.contentsOfDirectory(
               at: disabledWavesRoot,
               includingPropertiesForKeys: nil,
               options: [.skipsHiddenFiles]
           ) {
            for versionDirectory in versions where versionDirectory.lastPathComponent.hasPrefix("Plug-Ins V") {
                for bundle in WavesInstallation.bundles(in: versionDirectory) {
                    let original = revertDisabledPath(bundle)
                    append(original, unusedPath: bundle.path)
                }
            }
        }

        return results
    }

    /// Build a `ScannedPlugin` for a Waves bundle, preferring real Info.plist metadata.
    private func makePlugin(at url: URL, unusedPath: String?) -> ScannedPlugin {
        let fallbackName = url.deletingPathExtension().lastPathComponent
        let plist = WavesInstallation.readInfoPlist(in: url)

        let name = (plist?["CFBundleName"] as? String) ?? fallbackName
        let identifier = (plist?["CFBundleIdentifier"] as? String) ?? "com.waves.\(fallbackName)"
        let version = (plist?["CFBundleShortVersionString"] as? String)
            ?? (plist?["CFBundleVersion"] as? String)
            ?? "—"
        let category = plist.map {
            PluginCategory.detect(from: $0, name: name, identifier: identifier, format: .waves)
        } ?? .unknown

        let resourceValues = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let info = PluginInfo(
            name: name,
            identifier: identifier,
            version: version,
            format: .waves,
            path: url.path,
            category: category,
            creationDate: resourceValues?.creationDate,
            modificationDate: resourceValues?.contentModificationDate
        )
        return ScannedPlugin(
            info: info,
            unusedPath: unusedPath,
            thumbnailPath: findThumbnail(in: url)
        )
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
    if let largest = big.max(by: { a, b in
        let aSize = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let bSize = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return aSize < bSize
    }) {
        return largest.path
    }

    // Priority 6: Largest image (any size)
    if let largest = images.max(by: { a, b in
        let aSize = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let bSize = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return aSize < bSize
    }) {
        return largest.path
    }

    return nil
}
