import Foundation
import PluginFileManager

// MARK: - Provenance

/// How a managed plugin came to be on this machine.
public enum PluginProvenance: String, Codable, Sendable {
    /// Pluginizer installed it; Pluginizer may uninstall it.
    case pluginizerInstall = "pluginizer-install"
    /// A vendor manager app installed it; treat as read-mostly (toggle yes, delete no).
    case vendorManager = "vendor-manager"
    /// On disk before Pluginizer first saw it.
    case preExisting = "pre-existing"
}

// MARK: - ManagedPlugin

/// Pluginizer's ownership record for one plugin family variant.
///
/// Adopting a plugin **records** it; it never moves files. Vendor managers expect
/// plugins at their original paths and will repair or overwrite them, so ownership
/// here means state, inventory, and provenance — not location. See
/// [[vendor#Adopt Moves Zero Files]].
public struct ManagedPlugin: Codable, Sendable, Identifiable, Hashable {
    /// Bundle identifier root, matching `PluginFamily.identifierRoot`.
    public let identifierRoot: String
    /// The full bundle identifier of the adopted variant.
    public let identifier: String
    public let vendor: VendorID
    public let format: PluginFormat
    /// Absolute path to the bundle as installed.
    public let installedPath: String
    public let installedVersion: String
    public let provenance: PluginProvenance
    public let adoptedAt: Date

    public var id: String { "\(identifierRoot)|\(format.rawValue)" }

    public init(
        identifierRoot: String,
        identifier: String,
        vendor: VendorID,
        format: PluginFormat,
        installedPath: String,
        installedVersion: String,
        provenance: PluginProvenance,
        adoptedAt: Date = Date()
    ) {
        self.identifierRoot = identifierRoot
        self.identifier = identifier
        self.vendor = vendor
        self.format = format
        self.installedPath = installedPath
        self.installedVersion = installedVersion
        self.provenance = provenance
        self.adoptedAt = adoptedAt
    }
}

// MARK: - AdoptionPlan

/// Result of planning an adoption: what would be written, and what was skipped.
public struct AdoptionPlan: Sendable {
    /// Records that adoption would add or refresh.
    public let additions: [ManagedPlugin]
    /// Records already present and unchanged.
    public let unchanged: [ManagedPlugin]
    /// Scanned plugins that could not be attributed to any vendor.
    public let unattributed: [ScannedPlugin]

    public init(additions: [ManagedPlugin], unchanged: [ManagedPlugin], unattributed: [ScannedPlugin]) {
        self.additions = additions
        self.unchanged = unchanged
        self.unattributed = unattributed
    }

    public var isNoOp: Bool { additions.isEmpty }
}

// MARK: - IntegrityCheck

/// The outcome of comparing adoption records against the current scan.
public enum IntegrityIssue: Sendable, Hashable {
    /// The plugin is no longer present anywhere on disk.
    case missing
    /// The plugin's version on disk differs from the version recorded at adoption.
    case versionChanged(recorded: String, onDisk: String)
    /// The plugin exists, but at a different path than when it was adopted.
    case relocated(from: String, to: String)

    public var isBlocking: Bool {
        switch self {
        case .missing: return true
        case .versionChanged, .relocated: return false
        }
    }

    public var description: String {
        switch self {
        case .missing:
            return "Not found on disk — the vendor app may have removed it."
        case .versionChanged(let recorded, let onDisk):
            return "Updated from \(recorded) to \(onDisk) — vendor app reinstalled it."
        case .relocated(let from, let to):
            return "Moved from \(from) to \(to)."
        }
    }
}

/// One adoption record plus every integrity problem detected for it.
public struct IntegrityFinding: Sendable, Identifiable {
    public let record: ManagedPlugin
    public let issues: [IntegrityIssue]

    public var id: String { record.id }

    public init(record: ManagedPlugin, issues: [IntegrityIssue]) {
        self.record = record
        self.issues = issues
    }
}

// MARK: - ManagedPluginStore

/// Persists `ManagedPlugin` records and computes adoption plans.
///
/// Stored as `ManagedPlugins.json` alongside profiles in
/// `~/Library/Application Support/Pluginizer/`.
public final class ManagedPluginStore {
    private let fileURL: URL
    private let fileManager: FileManager

    public init(storageDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let directory: URL
        if let storageDirectory {
            directory = storageDirectory
        } else if let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            directory = support.appendingPathComponent("Pluginizer", isDirectory: true)
        } else {
            directory = URL(fileURLWithPath: "/tmp/Pluginizer")
        }
        self.fileURL = directory.appendingPathComponent("ManagedPlugins.json")
    }

    // MARK: Load / save

    public func load() throws -> [ManagedPlugin] {
        guard fileManager.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([ManagedPlugin].self, from: data)
    }

    public func save(_ plugins: [ManagedPlugin]) throws {
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let sorted = plugins.sorted { $0.id < $1.id }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(sorted).write(to: fileURL, options: .atomic)
    }

    // MARK: Planning

    /// Compute what adopting every plugin from `vendor` would change.
    ///
    /// Pure: reads no state from disk beyond the caller-supplied `existing` records,
    /// which makes it directly testable.
    public func planAdoption(
        of plugins: [ScannedPlugin],
        vendor: VendorID,
        detector: VendorDetector = VendorDetector(),
        existing: [ManagedPlugin],
        now: Date = Date()
    ) -> AdoptionPlan {
        let existingByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var additions: [ManagedPlugin] = []
        var unchanged: [ManagedPlugin] = []
        var unattributed: [ScannedPlugin] = []

        for plugin in plugins {
            guard let attribution = detector.attribute(
                identifier: plugin.info.identifier,
                path: plugin.info.path
            ) else {
                unattributed.append(plugin)
                continue
            }
            guard attribution.vendor == vendor else { continue }

            let root = Self.identifierRoot(plugin.info.identifier)
            let record = ManagedPlugin(
                identifierRoot: root,
                identifier: plugin.info.identifier,
                vendor: attribution.vendor,
                format: plugin.info.format,
                installedPath: plugin.info.path,
                installedVersion: plugin.info.version,
                provenance: .vendorManager,
                adoptedAt: now
            )

            if let current = existingByID[record.id] {
                // Keep the original adoption date; refresh only the mutable facts.
                let refreshed = ManagedPlugin(
                    identifierRoot: current.identifierRoot,
                    identifier: current.identifier,
                    vendor: current.vendor,
                    format: current.format,
                    installedPath: record.installedPath,
                    installedVersion: record.installedVersion,
                    provenance: current.provenance,
                    adoptedAt: current.adoptedAt
                )
                if refreshed == current {
                    unchanged.append(current)
                } else {
                    additions.append(refreshed)
                }
            } else {
                additions.append(record)
            }
        }

        return AdoptionPlan(additions: additions, unchanged: unchanged, unattributed: unattributed)
    }

    /// Apply a plan, merging additions into the existing record set.
    @discardableResult
    public func apply(_ plan: AdoptionPlan, to existing: [ManagedPlugin]) throws -> [ManagedPlugin] {
        var merged = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for record in plan.additions {
            merged[record.id] = record
        }
        let result = Array(merged.values)
        try save(result)
        return result
    }

    // MARK: Queries

    /// Every managed plugin belonging to a vendor.
    public func plugins(from records: [ManagedPlugin], vendor: VendorID) -> [ManagedPlugin] {
        records.filter { $0.vendor == vendor }
    }

    /// Detect managed plugins whose version on disk no longer matches the adoption record.
    ///
    /// A mismatch usually means the vendor manager reinstalled or updated the plugin,
    /// which also silently undoes a disabled state.
    public func staleRecords(
        in records: [ManagedPlugin],
        currentPlugins: [ScannedPlugin]
    ) -> [ManagedPlugin] {
        integrityFindings(in: records, currentPlugins: currentPlugins).map(\.record)
    }

    /// Full integrity comparison of adoption records against the current scan.
    ///
    /// Detects plugins that vanished, changed version, or moved. Never modifies
    /// anything — the caller decides what to do with the findings.
    public func integrityFindings(
        in records: [ManagedPlugin],
        currentPlugins: [ScannedPlugin]
    ) -> [IntegrityFinding] {
        let byID = Dictionary(
            currentPlugins.map { ("\(Self.identifierRoot($0.info.identifier))|\($0.info.format.rawValue)", $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var findings: [IntegrityFinding] = []

        for record in records {
            guard let current = byID[record.id] else {
                findings.append(IntegrityFinding(record: record, issues: [.missing]))
                continue
            }

            var issues: [IntegrityIssue] = []

            if current.info.version != record.installedVersion {
                issues.append(.versionChanged(recorded: record.installedVersion, onDisk: current.info.version))
            }
            if current.info.path != record.installedPath {
                issues.append(.relocated(from: record.installedPath, to: current.info.path))
            }

            if !issues.isEmpty {
                findings.append(IntegrityFinding(record: record, issues: issues))
            }
        }

        return findings
    }

    /// Refresh adoption records to match the current scan after the user reviews findings.
    ///
    /// Only path and version are updated; `provenance` and `adoptedAt` are preserved so
    /// Pluginizer never silently rewrites who owns a plugin.
    @discardableResult
    public func reconcile(
        _ findings: [IntegrityFinding],
        in records: [ManagedPlugin],
        currentPlugins: [ScannedPlugin]
    ) throws -> [ManagedPlugin] {
        let byID = Dictionary(
            currentPlugins.map { ("\(Self.identifierRoot($0.info.identifier))|\($0.info.format.rawValue)", $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let refreshedIDs = Set(findings.map(\.id))
        var updated = records

        for index in updated.indices where refreshedIDs.contains(updated[index].id) {
            let existing = updated[index]
            guard let current = byID[existing.id] else { continue }
            updated[index] = ManagedPlugin(
                identifierRoot: existing.identifierRoot,
                identifier: existing.identifier,
                vendor: existing.vendor,
                format: existing.format,
                installedPath: current.info.path,
                installedVersion: current.info.version,
                provenance: existing.provenance,
                adoptedAt: existing.adoptedAt
            )
        }

        try save(updated)
        return updated
    }

    // MARK: Helpers

    /// Strip a known format suffix from a bundle identifier.
    ///
    /// Mirrors `identifierRoot(from:)` in `PluginRegistry` without introducing a
    /// dependency from the persistence layer onto the resolver.
    static func identifierRoot(_ identifier: String) -> String {
        for suffix in [".vst3", ".au", ".clap", ".bundle"] where identifier.hasSuffix(suffix) {
            return String(identifier.dropLast(suffix.count))
        }
        return identifier
    }
}
