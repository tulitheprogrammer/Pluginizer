#!/usr/bin/env swift
// Plugin Scanner Engine — standalone CLI
import Foundation
import PluginFileManager

// MARK: - PluginScanner

actor PluginScanner {
    private let fm = FileManager.default

    /// Sync-only helper — enumerates a single root directory.
    private func enumerateBundles(root: URL) -> [URL] {
        var results: [URL] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension
            guard ext == "vst3" || ext == "component" || ext == "clap" else { continue }
            results.append(fileURL)
            // Plugin bundles are packaged directories — don't enumerate their internals.
            enumerator.skipDescendants()
        }
        return results
    }

    /// Recursively find all plugin bundles (.vst3, .component, .clap) under `root`.
    func scanRecursive(_ root: URL) async -> [URL] {
        return enumerateBundles(root: root)
    }

    /// Read Info.plist from a bundle and extract name, identifier, version, and category.
    // @lat: [[thumbnails#Thumbnail Selection]]
    func readPlist(at url: URL) async -> ScannedPlugin? {
        let plistURL = url.appending(path: "Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plistURL),
              let name = dict["CFBundleName"] as? String,
              let identifier = dict["CFBundleIdentifier"] as? String,
              let version = dict["CFBundleShortVersionString"] as? String
        else {
            return nil
        }

        let format: PluginFormat
        let ext = url.pathExtension
        if ext == "vst3" { format = .vst3 }
        else if ext == "component" { format = .au }
        else if ext == "clap" { format = .clap }
        else { return nil }

        let category = PluginCategory.detect(
            from: dict,
            name: name,
            identifier: identifier,
            format: format
        )

        // Probe for a disabled copy in the centralized Pluginizer/Disabled/ directory.
        let disabledURL = disabledPath(for: url)
        let unusedPath = fm.fileExists(atPath: disabledURL.path) ? disabledURL.path : nil

        // Capture file dates from the bundle's actual location
        let resourceValues = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])

        let info = PluginInfo(
            name: name,
            identifier: identifier,
            version: version,
            format: format,
            path: url.path,
            category: category,
            creationDate: resourceValues?.creationDate,
            modificationDate: resourceValues?.contentModificationDate
        )

        let thumbnailPath = PluginFileManager.findThumbnail(in: url)

        return ScannedPlugin(info: info, unusedPath: unusedPath, thumbnailPath: thumbnailPath)
    }

    /// Full scan entry point — prints each discovered plugin as a JSON line to stdout.
    // @lat: [[scanning#Full Scan Flow]]
    func scanAll() async throws {
        var dirs = PluginPath.discoverDirectories()
        dirs = dirs.map { $0.resolvingSymlinksInPath() }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        var seenOriginalPaths: Set<String> = []

        // 1. Standard plugin directories
        for dir in dirs where fm.fileExists(atPath: dir.path) {
            let bundles = await scanRecursive(dir)
            for bundleURL in bundles {
                guard let plugin = await readPlist(at: bundleURL) else { continue }
                guard seenOriginalPaths.insert(plugin.info.path).inserted else { continue }
                let data = try encoder.encode(plugin)
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }

        // 2. Disabled directory — remap paths back to original
        let disabledDir = disabledDirectory
        if fm.fileExists(atPath: disabledDir.path) {
            let bundles = await scanRecursive(disabledDir)
            for bundleURL in bundles {
                guard let plugin = await readPlist(at: bundleURL) else { continue }
                let original = revertDisabledPath(bundleURL)
                // Only emit if we haven't seen the original path yet
                guard seenOriginalPaths.insert(original.path).inserted else { continue }
                let remapped = ScannedPlugin(
                    info: PluginInfo(
                        name: plugin.info.name,
                        identifier: plugin.info.identifier,
                        version: plugin.info.version,
                        format: plugin.info.format,
                        path: original.path,
                        category: plugin.info.category,
                        creationDate: plugin.info.creationDate,
                        modificationDate: plugin.info.modificationDate
                    ),
                    unusedPath: bundleURL.path,
                    thumbnailPath: plugin.thumbnailPath
                )
                let data = try encoder.encode(remapped)
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }

        // 3. Waves proprietary bundles
        for plugin in WavesDirectoryHandler().scan() {
            let data = try encoder.encode(plugin)
            print(String(decoding: data, as: UTF8.self))
            fflush(stdout)
        }
    }
}

// MARK: - CLI entry point

private func main() async throws {
    let scanner = PluginScanner()
    try await scanner.scanAll()
}

try await main()
