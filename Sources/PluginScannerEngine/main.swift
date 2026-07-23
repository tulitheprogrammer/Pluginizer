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

        let info = PluginInfo(
            name: name,
            identifier: identifier,
            version: version,
            format: format,
            path: url.path,
            category: category
        )

        // Check if toggled off — look for (dir) (Unused)/<name>
        let parentDir = url.deletingLastPathComponent()
        let unusedBundleURL = parentDir
            .appending(path: "(Unused)")
            .appendingPathComponent(url.lastPathComponent)
        let unusedPath = fm.fileExists(atPath: unusedBundleURL.path) ? unusedBundleURL.path : nil

        return ScannedPlugin(info: info, unusedPath: unusedPath)
    }

    /// Full scan entry point — prints each discovered plugin as a JSON line to stdout.
    func scanAll() async throws {
        var dirs = PluginPath.discoverDirectories()
        // Resolve symlinks — directories may be symlinks to external volumes.
        dirs = dirs.map { $0.resolvingSymlinksInPath() }
        var allPlugins: [URL] = []

        // Collect all bundle URLs first (fast enumeration, no plist reads yet)
        for dir in dirs where fm.fileExists(atPath: dir.path) {
            let bundles = await scanRecursive(dir)
            allPlugins.append(contentsOf: bundles)
        }

        // Deduplicate by absolute path — keep first occurrence, skip subsequent duplicates
        var seen: Set<String> = []
        var deduped: [URL] = []
        for url in allPlugins {
            let absPath = url.absoluteString
            if !seen.contains(absPath) {
                seen.insert(absPath)
                deduped.append(url)
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        // Read plists one-by-one and emit each plugin immediately as a JSON line
        for bundleURL in deduped {
            if let plugin = await readPlist(at: bundleURL) {
                let data = try encoder.encode(plugin)
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
        }

        // Also scan Waves proprietary bundles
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
