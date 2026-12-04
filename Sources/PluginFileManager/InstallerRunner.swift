import Foundation

// MARK: - InstallerError

public enum InstallerError: Error, LocalizedError {
    case toolMissing(String)
    case toolFailed(tool: String, status: Int32, output: String)
    case signatureRejected(path: String, reason: String)
    case unsignedPackage(path: String)
    case unsupportedArchive(path: String)
    case noPayloads(path: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .toolMissing(let tool):
            return "Required system tool not found: \(tool)"
        case .toolFailed(let tool, let status, let output):
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(tool) failed (exit \(status)): \(detail)"
        case .signatureRejected(let path, let reason):
            return "Package signature rejected for \(path): \(reason)"
        case .unsignedPackage(let path):
            return "Package is not signed by a recognised developer: \(path)"
        case .unsupportedArchive(let path):
            return "Unsupported installer format: \(path)"
        case .noPayloads(let path):
            return "Package contains no installable payloads: \(path)"
        case .cancelled:
            return "Installation cancelled."
        }
    }
}

// MARK: - PackageSignature

/// Result of verifying an installer's signature with `spctl`.
public struct PackageSignature: Sendable, Equatable {
    /// `true` when Gatekeeper accepts the package.
    public let isAccepted: Bool
    /// e.g. "Apple System", "Developer ID Installer: Acme (TEAMID)".
    public let source: String?
    /// e.g. "macOS Software Signing".
    public let origin: String?

    public init(isAccepted: Bool, source: String?, origin: String?) {
        self.isAccepted = isAccepted
        self.source = source
        self.origin = origin
    }

    /// `true` when signed by a Developer ID rather than ad-hoc or unsigned.
    public var isDeveloperSigned: Bool {
        source?.localizedCaseInsensitiveContains("Developer ID") == true
    }
}

// MARK: - PackagePayload

/// One sub-package inside an installer, with its resolved install destinations.
public struct PackagePayload: Sendable, Identifiable, Equatable {
    /// e.g. `com.ujam.ufx.vst3.pkg`
    public let packageID: String
    public let version: String?
    /// The `location:` from `pkgutil --pkg-info`, e.g. `Library/Audio/Plug-Ins/VST3`.
    public let location: String
    /// Absolute destination paths, resolved from `location` + the package's file list.
    public let absolutePaths: [String]

    public var id: String { packageID }

    public init(packageID: String, version: String?, location: String, absolutePaths: [String]) {
        self.packageID = packageID
        self.version = version
        self.location = location
        self.absolutePaths = absolutePaths
    }

    /// The audio-plugin bundles this payload installs, if any.
    public var pluginBundles: [String] {
        absolutePaths.filter { path in
            ["vst3", "component", "clap", "bundle"].contains(where: { path.hasSuffix(".\($0)") })
        }
    }

    /// Human-readable format name for a sub-package, derived from its package ID.
    ///
    /// Vendors encode the format in the package identifier, e.g.
    /// `com.ujam.ufx.vst3.pkg` or `com.Arturia.ARP2600V3.au`. This label drives the
    /// format checkbox the user sees before approving.
    public var formatLabel: String {
        let id = packageID.lowercased()
        if id.hasSuffix(".vst3.pkg") || id.hasSuffix(".vst3") { return "VST3" }
        if id.hasSuffix(".au.pkg") || id.hasSuffix(".au") || id.contains("audiounit") { return "Audio Unit" }
        if id.contains("aax") { return "AAX (Pro Tools)" }
        if id.contains("standalone") { return "Standalone app" }
        if id.contains("preset") { return "Presets" }
        if id.contains("resources") || id.contains("images") || id.contains("samples") || id.contains("content") {
            return "Content"
        }
        return packageID
    }

    /// `true` when this sub-package installs an actual plugin binary.
    public var isPluginFormat: Bool {
        ["VST3", "Audio Unit", "AAX (Pro Tools)"].contains(formatLabel)
    }

    /// Directories to snapshot for rollback.
    ///
    /// Deliberately **bounded**: a plugin bundle contributes its parent directory
    /// (e.g. `/Library/Audio/Plug-Ins/VST3`), never `/Library`. Arturia packages
    /// install absolute paths with an empty `location`, so a naive "first path
    /// component" rule would snapshot the entire disk.
    public var snapshotRoots: [String] {
        var roots: Set<String> = []

        for path in absolutePaths {
            let components = path.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }

            if ["vst3", "component", "clap", "bundle"].contains(where: { path.hasSuffix(".\($0)") }) {
                // Parent directory of the bundle.
                let parent = components.dropLast().joined(separator: "/")
                if !parent.isEmpty { roots.insert("/" + parent) }
            } else {
                // Deepest stable directory: cap at three components so we get
                // /Library/Application Support/UJAM rather than /Library.
                let depth = min(components.count, 3)
                roots.insert("/" + components.prefix(depth).joined(separator: "/"))
            }
        }

        return roots.sorted()
    }
}

// MARK: - InventorySnapshot

/// A point-in-time record of what exists under the paths an install will touch.
///
/// Rollback uses this to delete **only** files that did not exist before, so a
/// failed install can never remove a plugin the user already had.
public struct InventorySnapshot: Sendable {
    /// Absolute path → size in bytes.
    public let entries: [String: Int64]
    /// Receipt package IDs present before the install.
    public let receipts: Set<String>

    public init(entries: [String: Int64], receipts: Set<String>) {
        self.entries = entries
        self.receipts = receipts
    }

    /// Paths that appeared since the snapshot — the only ones rollback may delete.
    public func createdPaths(comparedTo current: InventorySnapshot) -> [String] {
        Set(current.entries.keys).subtracting(entries.keys).sorted()
    }

    /// Receipts installed since the snapshot.
    public func createdReceipts(comparedTo current: InventorySnapshot) -> [String] {
        current.receipts.subtracting(receipts).sorted()
    }
}

// MARK: - InstallResult

/// Outcome of a completed install.
public struct InstallResult: Sendable {
    public let installedPackageIDs: [String]
    public let pluginBundles: [String]
    public let before: InventorySnapshot
    public let after: InventorySnapshot

    public init(installedPackageIDs: [String], pluginBundles: [String], before: InventorySnapshot, after: InventorySnapshot) {
        self.installedPackageIDs = installedPackageIDs
        self.pluginBundles = pluginBundles
        self.before = before
        self.after = after
    }
}

// MARK: - InstallerRunner

/// Verifies, inspects, installs, and rolls back vendor `.pkg` installers.
///
/// The runner never reimplements a vendor installer: it drives the system's own
/// `pkgutil`, `spctl`, and `installer` tools, so the vendor's scripts and receipts
/// stay authoritative. See [[vendor#Assisted Install Pipeline]].
public struct InstallerRunner: Sendable {
    public init() {}

    /// `FileManager` is not `Sendable`; resolve it per call instead of storing it.
    private var fileManager: FileManager { .default }

    // MARK: Tool plumbing

    /// Invoke `installer` — as root when `requiresPrivilege` is set.
    ///
    /// Installing into `/Library/Audio/Plug-Ins` needs root, which is obtained via
    /// the system authorisation prompt (Pluginizer never sees the password). A
    /// user-writable target is installed without escalating.
    private func runInstaller(_ arguments: [String], requiresPrivilege: Bool) throws -> String {
        if requiresPrivilege {
            return try PrivilegedInstaller().runInstaller(arguments: arguments)
        }
        return try run("installer", arguments)
    }

    /// Run a system tool and capture stdout.
    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let path = "/usr/sbin/\(executable)"
        let fallback = "/usr/bin/\(executable)"
        let resolved = fileManager.fileExists(atPath: path) ? path : fallback
        guard fileManager.fileExists(atPath: resolved) else {
            throw InstallerError.toolMissing(executable)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved)
        process.arguments = arguments

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        try process.run()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(decoding: outData, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let stderr = String(decoding: errData, as: UTF8.self)
            throw InstallerError.toolFailed(
                tool: executable,
                status: process.terminationStatus,
                output: stderr.isEmpty ? stdout : stderr
            )
        }
        return stdout
    }

    // MARK: Verify

    /// Verify Gatekeeper acceptance of an installer.
    ///
    /// Throws when the package is unsigned or its signature is invalid. A package
    /// signed by an unknown-but-valid Developer ID is reported, not thrown, so the
    /// UI can show the identity to the user before they approve the install.
    public func verifySignature(at url: URL) throws -> PackageSignature {
        let output: String
        do {
            output = try run("spctl", ["-a", "-vv", "--type", "install", url.path])
        } catch let error as InstallerError {
            // spctl writes its reason to stderr with a non-zero exit for rejected packages.
            if case .toolFailed(_, _, let message) = error {
                if message.localizedCaseInsensitiveContains("unrecognized")
                    || message.localizedCaseInsensitiveContains("invalid")
                    || message.localizedCaseInsensitiveContains("no usable signature") {
                    throw InstallerError.unsignedPackage(path: url.path)
                }
            }
            throw error
        }

        let signature = Self.parseSignature(output)
        guard signature.isAccepted else {
            throw InstallerError.signatureRejected(
                path: url.path,
                reason: signature.source ?? "not accepted by Gatekeeper"
            )
        }
        return signature
    }

    /// Parse `spctl -a -vv` output.
    ///
    /// ```
    /// /Applications/Safari.app: accepted
    /// source=Apple System
    /// origin=macOS Software Signing
    /// ```
    static func parseSignature(_ output: String) -> PackageSignature {
        var accepted = false
        var source: String?
        var origin: String?

        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(": accepted") {
                accepted = true
            } else if trimmed.hasPrefix("source=") {
                source = String(trimmed.dropFirst("source=".count))
            } else if trimmed.hasPrefix("origin=") {
                origin = String(trimmed.dropFirst("origin=".count))
            }
        }

        return PackageSignature(isAccepted: accepted, source: source, origin: origin)
    }

    // MARK: Inspect

    /// Parse `pkgutil --pkg-info` output into (packageID, version, location).
    ///
    /// ```
    /// package-id: com.ujam.ufx.vst3.pkg
    /// version: 1.2.0
    /// volume: /
    /// location: Library/Audio/Plug-Ins/VST3
    /// ```
    static func parsePkgInfo(_ output: String) -> (packageID: String?, version: String?, location: String) {
        var packageID: String?
        var version: String?
        var location = ""

        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "package-id": packageID = value
            case "version": version = value
            case "location": location = value
            default: break
            }
        }

        return (packageID, version, location)
    }

    /// Resolve a package's file list to absolute paths.
    ///
    /// `pkgutil --files` lists paths relative to the package's `location`, e.g.
    /// `UFX-REVERB.vst3` under `location: Library/Audio/Plug-Ins/VST3` becomes
    /// `/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3`.
    static func absolutePaths(files: String, location: String) -> [String] {
        let root = location.hasPrefix("/") ? String(location.dropFirst()) : location
        let prefix = root.isEmpty ? "/" : "/\(root)/"

        return files
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { $0.hasPrefix("/") ? $0 : prefix + $0 }
    }

    /// Every payload an installer would write, without installing anything.
    public func inspect(at url: URL) throws -> [PackagePayload] {
        guard fileManager.fileExists(atPath: url.path) else {
            throw InstallerError.unsupportedArchive(path: url.path)
        }

        let packageIDs = try Self.containedPackageIDs(in: url, runner: self)
        guard !packageIDs.isEmpty else {
            throw InstallerError.noPayloads(path: url.path)
        }

        return packageIDs.map { packageID in
            let info = (try? run("pkgutil", ["--pkg-info", packageID])) ?? ""
            let parsed = Self.parsePkgInfo(info)
            let files = (try? run("pkgutil", ["--files", packageID])) ?? ""
            return PackagePayload(
                packageID: packageID,
                version: parsed.version,
                location: parsed.location,
                absolutePaths: Self.absolutePaths(files: files, location: parsed.location)
            )
        }
    }

    /// Determine which sub-packages an installer contains.
    ///
    /// For a flat component package the package ID is read from its own
    /// distribution; for a product archive we expand the metadata only (no payloads)
    /// and read the `pkg-ref` entries.
    private static func containedPackageIDs(in url: URL, runner: InstallerRunner) throws -> [String] {
        let expanded = FileManager.default.temporaryDirectory
            .appending(path: "PluginizerInspect-\(UUID().uuidString)")

        defer { try? FileManager.default.removeItem(at: expanded) }

        do {
            try runner.run("pkgutil", ["--expand", url.path, expanded.path])
        } catch {
            // Not a flat package we can expand; fall back to treating it as one package.
            return []
        }

        // A distribution defines <pkg-ref id="..."> for each component.
        let distribution = expanded.appending(path: "Distribution")
        if let xml = try? String(contentsOf: distribution, encoding: .utf8) {
            let ids = Self.packageRefIDs(in: xml)
            if !ids.isEmpty { return ids }
        }

        // Otherwise a bare component package has a PackageInfo with its identifier.
        let packageInfo = expanded.appending(path: "PackageInfo")
        if let xml = try? String(contentsOf: packageInfo, encoding: .utf8),
           let id = Self.packageIdentifier(in: xml) {
            return [id]
        }

        return []
    }

    /// Extract `id="..."` values from `<pkg-ref>` elements.
    static func packageRefIDs(in xml: String) -> [String] {
        matches(in: xml, pattern: #"<pkg-ref[^>]*\bid\s*=\s*"([^"]+)""#)
    }

    /// Extract the `identifier` from a `PackageInfo` file.
    static func packageIdentifier(in xml: String) -> String? {
        if let value = matches(in: xml, pattern: #"<pkg-info[^>]*\bidentifier\s*=\s*"([^"]+)""#).first {
            return value
        }
        return matches(in: xml, pattern: #"<bundle-version>[\s\S]*?<bundle[^>]*\bid\s*=\s*"([^"]+)""#).first
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { result in
            guard let r = Range(result.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }

    // MARK: Snapshot

    /// Record what currently exists under the given roots, plus installed receipts.
    ///
    /// Plugin bundles are recorded as single units (the walk does not descend into a
    /// `.vst3`/`.component`/`.clap`/`.bundle`), which keeps the snapshot fast. Other
    /// directories are walked normally so files added *inside* an existing preset or
    /// resource directory are still tracked and can be rolled back.
    public func snapshot(of roots: [String]) -> InventorySnapshot {
        var entries: [String: Int64] = [:]
        let bundleExtensions: Set<String> = ["vst3", "component", "clap", "bundle"]
        // Safety valve: never let a pathological tree stall the install.
        let entryLimit = 200_000

        for root in roots {
            guard fileManager.fileExists(atPath: root) else { continue }
            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for case let item as URL in enumerator {
                if entries.count >= entryLimit { break }

                let values = try? item.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                entries[item.path] = Int64(values?.fileSize ?? 0)

                if values?.isDirectory == true && bundleExtensions.contains(item.pathExtension) {
                    enumerator.skipDescendants()
                }
            }
        }

        return InventorySnapshot(entries: entries, receipts: installedReceipts())
    }

    /// All package IDs currently installed.
    public func installedReceipts() -> Set<String> {
        guard let output = try? run("pkgutil", ["--pkgs"]) else { return [] }
        return Set(output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    // MARK: Install

    /// Install a package, recording an inventory snapshot for rollback.
    ///
    /// - Parameters:
    ///   - url: The `.pkg` to install.
    ///   - payloads: Inspected payloads, used to choose which roots to snapshot.
    ///   - payloadIDs: When non-empty, install only the matching sub-packages.
    ///
    /// Requires administrator privileges; the caller obtains them before calling.
    public func install(
        at url: URL,
        payloads: [PackagePayload],
        selectedPayloadIDs: Set<String> = [],
        requiresPrivilege: Bool = true
    ) throws -> InstallResult {
        // Snapshot only the directories this install can touch, not the whole disk.
        let roots = Array(Set(payloads.flatMap(\.snapshotRoots))).sorted()
        let before = snapshot(of: roots.isEmpty ? ["/Library/Audio/Plug-Ins"] : roots)

        // When nothing was deselected, install the archive as-is. Expanding it first
        // would need a second copy on disk (1.9 GB for an Arturia product) for no
        // benefit, and the vendor's own scripts expect an unmodified package.
        let wantsEverything = selectedPayloadIDs.isEmpty
            || selectedPayloadIDs.count >= payloads.count

        if wantsEverything {
            try runInstaller(["-pkg", url.path, "-target", "/"], requiresPrivilege: requiresPrivilege)
        } else {
            try installSelected(url: url, payloadIDs: selectedPayloadIDs, requiresPrivilege: requiresPrivilege)
        }

        let after = snapshot(of: roots.isEmpty ? ["/Library/Audio/Plug-Ins"] : roots)

        let installedIDs = after.createdReceipts(comparedTo: before)
        let bundles = payloads
            .filter { selectedPayloadIDs.isEmpty || selectedPayloadIDs.contains($0.packageID) }
            .flatMap(\.pluginBundles)

        return InstallResult(
            installedPackageIDs: installedIDs,
            pluginBundles: bundles,
            before: before,
            after: after
        )
    }

    /// Install only specific sub-packages from a product archive.
    ///
    /// This is how per-format selection works: UJAM and Arturia ship
    /// `…vst3.pkg` / `…au.pkg` as separate receipts, so installing a subset
    /// gives exactly the formats the user asked for.
    private func installSelected(url: URL, payloadIDs: Set<String>, requiresPrivilege: Bool) throws {
        let expanded = fileManager.temporaryDirectory
            .appending(path: "PluginizerExpand-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: expanded) }

        try run("pkgutil", ["--expand-full", url.path, expanded.path])

        var installed: [String] = []

        for packageID in payloadIDs.sorted() {
            guard let component = Self.locateComponent(packageID, in: expanded) else { continue }
            try runInstaller(["-pkg", component.path, "-target", "/"], requiresPrivilege: requiresPrivilege)
            installed.append(packageID)
        }

        // Never report success for an install that wrote nothing: silently skipping
        // every component would leave the user believing the product was installed.
        guard !installed.isEmpty else {
            throw InstallerError.noPayloads(path: url.path)
        }
    }

    /// Find an expanded component by package ID.
    ///
    /// `pkgutil --expand-full` places components either directly at the top level
    /// (named by package ID) or under a `Packages/` directory, and may or may not
    /// keep the `.pkg` suffix. All four shapes are probed rather than assuming one.
    static func locateComponent(_ packageID: String, in expanded: URL) -> URL? {
        let candidates = [
            expanded.appending(path: packageID),
            expanded.appending(path: "\(packageID).pkg"),
            expanded.appending(path: "Packages").appending(path: packageID),
            expanded.appending(path: "Packages").appending(path: "\(packageID).pkg"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Rollback

    /// Delete only what the install created, and forget its receipts.
    ///
    /// Pre-existing files are never removed — a failed install must not destroy a
    /// plugin the user already had. Returns the paths that were removed.
    @discardableResult
    public func rollback(_ result: InstallResult) -> [String] {
        let created = result.before.createdPaths(comparedTo: result.after)

        // Delete deepest paths first so directories are empty when removed.
        var removed: [String] = []
        for path in created.sorted(by: { $0.count > $1.count }) {
            do {
                try fileManager.removeItem(atPath: path)
                removed.append(path)
            } catch {
                continue
            }
        }

        for receipt in result.after.createdReceipts(comparedTo: result.before) {
            _ = try? run("pkgutil", ["--forget", receipt])
        }

        return removed
    }
}
