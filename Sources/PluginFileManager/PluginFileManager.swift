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

    public init(name: String, identifier: String, version: String, format: PluginFormat, path: String, category: PluginCategory = .unknown) {
        self.name = name
        self.identifier = identifier
        self.version = version
        self.format = format
        self.path = path
        self.category = category
    }
}

// MARK: - ScannedPlugin

/// A plugin that was discovered during scanning.
public struct ScannedPlugin: Codable, Sendable {
    public let info: PluginInfo
    /// Path of the `(Unused)` sibling if this plugin was toggled off.
    public var unusedPath: String?

    public init(info: PluginInfo, unusedPath: String?) {
        self.info = info
        self.unusedPath = unusedPath
    }
}

/// Disables or re-enables a plugin bundle by moving it to/from an adjacent **"(Unused)"** directory.
///
/// - Parameter sourceURL: The URL of the plugin bundle (.vst3, .component, .clap).
/// - Parameter enable: `false` → move *to* `(dir) (Unused)`; `true` → move *back from it.*
public func togglePluginState(at sourceURL: URL, enable: Bool) throws {
    guard !isAnyDAWRunning() else { throw PluginError.dawIsRunning }

    let fm = FileManager.default
    guard fm.fileExists(atPath: sourceURL.path) else {
        throw PluginError.pluginNotFound(sourceURL)
    }

    // The "Unused" sibling lives in the same parent directory.
    let unusedDir = sourceURL.deletingLastPathComponent().appending(path: "(Unused)")

    if enable {
        // Re-enable: move from (dir) (Unused)/bundle → original location
        let moveFrom = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
        guard fm.fileExists(atPath: moveFrom.path) else {
            throw PluginError.invalidBundle(sourceURL)
        }
        try fm.moveItem(at: moveFrom, to: sourceURL)
    } else {
        // Disable: move from original location → (dir) (Unused)/bundle
        if !fm.fileExists(atPath: unusedDir.path) {
            try fm.createDirectory(at: unusedDir, withIntermediateDirectories: true)
        }
        let moveTo = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
        try fm.moveItem(at: sourceURL, to: moveTo)
    }
}

// MARK: - WavesDirectoryHandler

/// Scans Waves versioned plugin directories (e.g. `/Library/Application Support/Waves/Plug-Ins V{n}/`)
/// for `.bundle` items and wraps them as `ScannedPlugin` entries with format `.waves`.
///
/// Waves bundles do not carry standard `Info.plist` files, so versions are not available.
/// Toggle uses the same `(Unused)` sibling directory strategy as standard plugins.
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
                    let unusedDir = dir.appending(path: "(Unused)")
                    let unusedPath = unusedDir.appendingPathComponent(url.lastPathComponent)

                    let info = PluginInfo(
                        name: name,
                        identifier: identifier,
                        version: "—",
                        format: .waves,
                        path: url.path
                    )
                    results.append(ScannedPlugin(
                        info: info,
                        unusedPath: fm.fileExists(atPath: unusedPath.path) ? unusedPath.path : nil
                    ))
                }
            }
        }
        return results
    }
}
