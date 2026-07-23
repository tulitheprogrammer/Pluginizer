import Foundation

// MARK: - VendorBundleError

public enum VendorBundleError: Error, LocalizedError {
    case dawIsRunning
    case bundleNotFound(URL)
    case toggleFailed(source: URL, destination: URL?, error: Swift.Error)
    case unsupportedFormat(String)
    case inaccessiblePath(String)

    public var errorDescription: String? {
        switch self {
        case .dawIsRunning:
            return "A DAW is currently running. Please close it before toggling plugin state."
        case .bundleNotFound(let url):
            return "Vendor bundle not found at \(url.path)"
        case .toggleFailed(let source, let destination, let error):
            let dst = destination.map { $0.path } ?? "<nil>"
            return "Failed to toggle \(source.path) → \(dst): \(error.localizedDescription)"
        case .unsupportedFormat(let format):
            return "Unsupported vendor format: \(format)"
        case .inaccessiblePath(let path):
            return "Cannot access path: \(path)"
        }
    }
}

// MARK: - VendorBundleHandlerProtocol

/// Protocol for toggling proprietary plugin bundles by moving them to/from an *(Unused)* sibling.
public protocol VendorBundleHandler {
    /// Scan all known vendor paths and return discovered bundle URLs.
    func scanBundles() -> [URL]
    /// Toggle a specific bundle enabled/disabled.
    func toggle(bundleAt url: URL, enable: Bool) throws
}

// MARK: - WavesBundleHandler

/// Handles Waves plugin bundles under `/Library/Application Support/Waves/Plug-Ins V15` (and adjacent versions).
///
/// Waves stores bundles in a versioned directory tree such as:
///   Plug-Ins V15/audiounits/
///   Plug-Ins V15/vst3/
///   Plug-Ins V14/…
///   Plug-Ins V13/…
public struct WavesBundleHandler: VendorBundleHandler {

    private let fileManager = FileManager.default

    /// Versioned base directories to scan.
    private var plugInBasePaths: [URL] {
        let appSupport = URL(fileURLWithPath: "/Library/Application Support")
        return (13...15).map { v in
            appSupport.appending(path: "Waves/Plug-Ins V\(v)")
        }
    }

    /// Subdirectories under a Waves V{n} base that typically hold bundles.
    private let subDirs = ["audiounits", "vst3", "vst", "strikes"]

    public func scanBundles() -> [URL] {
        var found: [URL] = []
        for basePath in plugInBasePaths where fileManager.fileExists(atPath: basePath.path) {
            for subDir in subDirs {
                let dir = basePath.appending(path: subDir)
                guard fileManager.fileExists(atPath: dir.path),
                      let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                else { continue }

                for url in items where url.pathExtension == "bundle" {
                    found.append(url)
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    public func toggle(bundleAt sourceURL: URL, enable: Bool) throws {
        guard !isAnyDAWRunning() else { throw VendorBundleError.dawIsRunning }
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw VendorBundleError.bundleNotFound(sourceURL)
        }

        let unusedDir = sourceURL.deletingLastPathComponent().appending(path: "(Unused)")

        if enable {
            let moveFrom = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
            guard fileManager.fileExists(atPath: moveFrom.path) else {
                throw VendorBundleError.bundleNotFound(sourceURL)
            }
            do {
                try fileManager.moveItem(at: moveFrom, to: sourceURL)
            } catch {
                throw VendorBundleError.toggleFailed(source: moveFrom, destination: sourceURL, error: error)
            }
        } else {
            if !fileManager.fileExists(atPath: unusedDir.path) {
                try fileManager.createDirectory(
                    at: unusedDir,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            }
            let moveTo = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
            do {
                try fileManager.moveItem(at: sourceURL, to: moveTo)
            } catch {
                throw VendorBundleError.toggleFailed(source: sourceURL, destination: moveTo, error: error)
            }
        }
    }
}

// MARK: - UADBundleHandler

/// Handles Universal Audio (UAD) DSP plugin bundles.
///
/// UAD stores plugins in several locations depending on the type:
///   `/Library/Application Support/UAD/Plug-Ins`  (shared UAD plugins)
///   `~/Library/Audio/Plug-Ins/VST3`               (VST3 wrappers)
///   `~/Library/Audio/Plug-Ins/Components`          (AU components for UAD)
public struct UADBundleHandler: VendorBundleHandler {

    private let fileManager = FileManager.default
    private let homeURL = FileManager.default.homeDirectoryForCurrentUser

    /// Known UAD paths, in scan order.
    private var uadPaths: [URL] {
        var paths: [URL] = []

        // Shared UAD Plug-Ins directory — may contain .bundle files for DSP-only plugins
        let uadPlugIns = URL(fileURLWithPath: "/Library/Application Support/UAD/Plug-Ins")
        if fileManager.fileExists(atPath: uadPlugIns.path) {
            paths.append(uadPlugIns)
        }

        // User-level VST3 and AU components often hold UAD wrapper bundles
        let userVST3 = homeURL.appending(path: "Library/Audio/Plug-Ins/VST3")
        if fileManager.fileExists(atPath: userVST3.path) {
            paths.append(userVST3)
        }

        let userAU = homeURL.appending(path: "Library/Audio/Plug-Ins/Components")
        if fileManager.fileExists(atPath: userAU.path) {
            paths.append(userAU)
        }

        return paths
    }

    /// Filter a directory's contents to only UAD-containing bundles.
    private func uadBundles(in dir: URL, fm: FileManager) -> [URL] {
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }

        // UAD bundles typically contain "UAD" or "Apollo" in the bundle name,
        // but DSP-only plugins are just .bundle files. We accept any .bundle here
        // and let callers filter further if needed.
        return items.filter { $0.pathExtension == "bundle" }
            .sorted { $0.path < $1.path }
    }

    public func scanBundles() -> [URL] {
        var found: [URL] = []
        for path in uadPaths {
            found.append(contentsOf: uadBundles(in: path, fm: fileManager))
        }
        // Deduplicate (in case paths overlap) and re-sort
        return Array(Set(found)).sorted { $0.path < $1.path }
    }

    public func toggle(bundleAt sourceURL: URL, enable: Bool) throws {
        guard !isAnyDAWRunning() else { throw VendorBundleError.dawIsRunning }
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw VendorBundleError.bundleNotFound(sourceURL)
        }

        let unusedDir = sourceURL.deletingLastPathComponent().appending(path: "(Unused)")

        if enable {
            let moveFrom = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
            guard fileManager.fileExists(atPath: moveFrom.path) else {
                throw VendorBundleError.bundleNotFound(sourceURL)
            }
            do {
                try fileManager.moveItem(at: moveFrom, to: sourceURL)
            } catch {
                throw VendorBundleError.toggleFailed(source: moveFrom, destination: sourceURL, error: error)
            }
        } else {
            if !fileManager.fileExists(atPath: unusedDir.path) {
                try fileManager.createDirectory(
                    at: unusedDir,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            }
            let moveTo = unusedDir.appendingPathComponent(sourceURL.lastPathComponent)
            do {
                try fileManager.moveItem(at: sourceURL, to: moveTo)
            } catch {
                throw VendorBundleError.toggleFailed(source: sourceURL, destination: moveTo, error: error)
            }
        }
    }
}
