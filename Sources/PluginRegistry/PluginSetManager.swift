import Foundation
import PluginFileManager

// MARK: - PluginSetEntry

/// A single plugin's desired state within a profile.
public struct PluginSetEntry: Codable, Sendable, Equatable {
    /// The bundle identifier (used for display / diagnostics).
    public let identifier: String
    /// The audio-plugin format.
    public let format: PluginFormat
    /// Absolute filesystem path to the plugin bundle.
    public let path: String
    /// `true` → the plugin should be enabled (at its original location);
    /// `false` → the plugin should be moved to `(Unused)`.
    public let enabled: Bool

    public init(identifier: String, format: PluginFormat, path: String, enabled: Bool) {
        self.identifier = identifier
        self.format = format
        self.path = path
        self.enabled = enabled
    }
}

// MARK: - PluginSet

/// A named profile that captures the desired enabled/disabled state for a
/// collection of plugins.
public struct PluginSet: Codable, Sendable {
    /// User-visible profile name (also used as the filename stem).
    public let name: String
    /// When this profile was first created.
    public let createdAt: Date
    /// When this profile was last saved.
    public var updatedAt: Date
    /// The entries that make up this profile.
    public var entries: [PluginSetEntry]

    public init(name: String, createdAt: Date = Date(), updatedAt: Date? = nil, entries: [PluginSetEntry]) {
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.entries = entries
    }
}

// MARK: - EntryChange / PluginSetDelta

/// A single entry's divergence between the current disk state and a profile target.
public struct EntryChange: Sendable {
    /// The profile entry being evaluated.
    public let entry: PluginSetEntry
    /// Whether the plugin is currently enabled on disk.
    public let currentEnabled: Bool
    /// The desired state from the profile.
    public let targetEnabled: Bool
    /// `true` when disk state differs from the profile target.
    public var willToggle: Bool { currentEnabled != targetEnabled }

    public init(entry: PluginSetEntry, currentEnabled: Bool, targetEnabled: Bool) {
        self.entry = entry
        self.currentEnabled = currentEnabled
        self.targetEnabled = targetEnabled
    }
}

/// The set of changes needed to bring the current disk state into alignment
/// with a profile, computed without modifying anything.
public struct PluginSetDelta: Sendable, CustomStringConvertible {
    /// The profile this delta was computed from.
    public let profile: PluginSet
    /// Per-entry results.  Only entries whose current state differs from the
    /// profile target are included.
    public let changes: [EntryChange]

    /// Number of entries that would be changed.
    public var totalChanges: Int { changes.count }
    /// How many plugins would be enabled (moved back from `(Unused)`).
    public var enableCount: Int { changes.filter { $0.willToggle && $0.targetEnabled }.count }
    /// How many plugins would be disabled (moved into `(Unused)`).
    public var disableCount: Int { changes.filter { $0.willToggle && !$0.targetEnabled }.count }
    /// How many entries already match the profile (no action needed).
    public var unchangedCount: Int { profile.entries.count - changes.count }

    public var description: String {
        "\(totalChanges) change(s) needed (\(enableCount) enable, \(disableCount) disable)"
    }

    public init(profile: PluginSet, changes: [EntryChange]) {
        self.profile = profile
        self.changes = changes
    }
}

// MARK: - PluginSetManager

/// Saves, loads, computes deltas for, and applies named profile configurations
/// (JSON manifests) that batch-toggle plugin states via `togglePluginState`.
///
/// Profiles are stored as individual JSON files under a configurable directory.
/// By default they live at `~/Library/Application Support/Pluginizer/`.
public struct PluginSetManager: Sendable {

    private let storageDirectory: URL

    // MARK: Init

    /// Create a manager backed by the given directory.
    ///
    /// - Parameter storageDirectory: Directory where profile JSON files are stored.
    ///   If `nil`, defaults to `~/Library/Application Support/Pluginizer`.
    public init(storageDirectory: URL? = nil) {
        if let dir = storageDirectory {
            self.storageDirectory = dir
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.storageDirectory = support.appendingPathComponent("Pluginizer", isDirectory: true)
        }
    }

    // MARK: URL helpers

    private func url(for profileName: String) -> URL {
        storageDirectory.appendingPathComponent("\(profileName).json")
    }

    // MARK: CRUD

    /// Save a profile to disk.  Creates the storage directory if needed and
    /// updates `updatedAt` to the current time.
    public func save(_ profile: inout PluginSet) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storageDirectory, withIntermediateDirectories: true)

        profile.updatedAt = Date()
        let data = try JSONEncoder().encode(profile)
        try data.write(to: url(for: profile.name), options: .atomic)
    }

    /// Save an immutable profile (convenience when the caller doesn't need
    /// the in-memory copy updated).
    public func save(_ profile: PluginSet) throws {
        var mutable = profile
        try save(&mutable)
    }

    /// Load a named profile.
    ///
    /// - Returns: The profile, or `nil` if no file exists for that name.
    public func load(name: String) throws -> PluginSet? {
        let fileURL = url(for: name)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(PluginSet.self, from: data)
    }

    /// List all available profile names, sorted alphabetically.
    public func listProfiles() throws -> [String] {
        guard FileManager.default.fileExists(atPath: storageDirectory.path) else { return [] }
        let contents = try FileManager.default.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: nil
        )
        return contents
            .filter { $0.pathExtension == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted()
    }

    /// Delete a named profile from disk.
    public func delete(name: String) throws {
        let fileURL = url(for: name)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Delta

    /// Compute the delta between a saved profile and the current disk state
    /// without modifying any files.
    ///
    /// - Parameter name: Profile name (without `.json` extension).
    /// - Returns: A delta describing what would change, or `nil` if the
    ///   profile does not exist.
    /// - Throws: `PluginSetError.partialFailure` if one or more entries
    ///   cannot be found on disk.
    public func computeDelta(named name: String) throws -> PluginSetDelta? {
        guard let profile = try load(name: name) else { return nil }
        return try computeDelta(from: profile)
    }

    /// Compute the delta between a profile (in memory) and the current disk
    /// state without modifying any files.
    ///
    /// For each entry the current enabled/disabled state is probed on disk.
    /// Only entries whose state *differs* from the profile target are
    /// included in the delta's `changes` array.
    ///
    /// - Parameter profile: The profile to evaluate.
    /// - Throws: `PluginSetError.partialFailure` if one or more entries
    ///   cannot be found on disk.
    public func computeDelta(from profile: PluginSet) throws -> PluginSetDelta {
        var errors: [PluginSetError.EntryFailure] = []
        var changes: [EntryChange] = []

        for entry in profile.entries {
            let url = URL(fileURLWithPath: entry.path)
            do {
                let currentEnabled = try pluginIsEnabled(at: url)
                let change = EntryChange(
                    entry: entry,
                    currentEnabled: currentEnabled,
                    targetEnabled: entry.enabled
                )
                if change.willToggle {
                    changes.append(change)
                }
            } catch let error as PluginSetError.EntryFailure {
                errors.append(error)
            } catch {
                errors.append(PluginSetError.EntryFailure(
                    identifier: entry.identifier,
                    format: entry.format,
                    path: entry.path,
                    underlying: error
                ))
            }
        }

        if !errors.isEmpty {
            throw PluginSetError.partialFailure(errors)
        }

        return PluginSetDelta(profile: profile, changes: changes)
    }

    // MARK: Apply

    /// Apply a profile's desired states, toggling only entries whose current
    /// state differs from the profile.
    ///
    /// Skips entries whose bundle is no longer on disk and collects any errors
    /// encountered during toggling.  This method does **not** bail on the first
    /// failure — it attempts every entry and returns all errors at once.
    ///
    /// - Parameter profile: The profile to enforce.
    /// - Throws: `PluginError.dawIsRunning` if a DAW is running.
    ///           `PluginSetError.partialFailure` if one or more toggles failed.
    public func apply(_ profile: PluginSet) throws {
        guard !isAnyDAWRunning() else { throw PluginError.dawIsRunning }

        var errors: [PluginSetError.EntryFailure] = []

        for entry in profile.entries {
            let url = URL(fileURLWithPath: entry.path)
            do {
                let currentEnabled = try pluginIsEnabled(at: url)
                guard currentEnabled != entry.enabled else { continue }

                try togglePluginState(at: url, enable: entry.enabled)
            } catch let error as PluginSetError.EntryFailure {
                errors.append(error)
            } catch {
                errors.append(PluginSetError.EntryFailure(
                    identifier: entry.identifier,
                    format: entry.format,
                    path: entry.path,
                    underlying: error
                ))
            }
        }

        if !errors.isEmpty {
            throw PluginSetError.partialFailure(errors)
        }
    }

    /// Apply a profile by name — a convenience that loads, computes delta,
    /// then executes the move operations.
    ///
    /// - Parameter name: Profile name (without `.json` extension).
    /// - Throws: `PluginError.dawIsRunning` if a DAW is running.
    ///           `PluginSetError.partialFailure` if one or more toggles failed.
    ///           Also throws if the profile cannot be loaded.
    public func apply(named name: String) throws {
        guard let profile = try load(name: name) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url(for: name).path])
        }
        try apply(profile)
    }

    /// Create a profile from the current state of scanned plugins.
    ///
    /// Each `ScannedPlugin`'s `unusedPath` determines whether the entry is
    /// marked as enabled (`nil`) or disabled.
    public func createProfile(named name: String, from plugins: [ScannedPlugin]) -> PluginSet {
        let entries = plugins.map { plugin in
            PluginSetEntry(
                identifier: plugin.info.identifier,
                format: plugin.info.format,
                path: plugin.info.path,
                enabled: plugin.unusedPath == nil
            )
        }
        return PluginSet(name: name, entries: entries)
    }
}

// MARK: - PluginSetError

public enum PluginSetError: Error, LocalizedError {
    /// One or more entries failed to toggle.
    case partialFailure([EntryFailure])

    public struct EntryFailure: Error, Sendable {
        public let identifier: String
        public let format: PluginFormat
        public let path: String
        public let underlying: Error

        public init(identifier: String, format: PluginFormat, path: String, underlying: Error) {
            self.identifier = identifier
            self.format = format
            self.path = path
            self.underlying = underlying
        }
    }

    public var errorDescription: String? {
        switch self {
        case .partialFailure(let failures):
            let details = failures.map {
                "  • \($0.identifier) (\($0.format.rawValue)): \($0.underlying.localizedDescription)"
            }.joined(separator: "\n")
            return "Failed to apply \(failures.count) plugin state(s):\n\(details)"
        }
    }
}

// MARK: - Private helpers

/// Check whether a plugin bundle is currently enabled by probing for an
/// `(Unused)` sibling.
///
/// - Returns: `true` when the plugin sits at its original location (enabled).
/// - Throws: `PluginSetError.EntryFailure` if the bundle doesn't exist.
private func pluginIsEnabled(at url: URL) throws -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: url.path) else {
        // The bundle might be in the (Unused) directory — check there.
        let parent = url.deletingLastPathComponent()
        let unusedDir = parent.appendingPathComponent("(Unused)")
        let unusedURL = unusedDir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: unusedURL.path) {
            return false
        }
        // Not found anywhere — this is an error from the caller's perspective.
        throw PluginSetError.EntryFailure(
            identifier: url.lastPathComponent,
            format: .vst3, // best guess; caller can inspect the entry for the real value
            path: url.path,
            underlying: CocoaError(.fileNoSuchFile)
        )
    }

    let unusedDir = url.deletingLastPathComponent().appendingPathComponent("(Unused)")
    let unusedURL = unusedDir.appendingPathComponent(url.lastPathComponent)
    return !fm.fileExists(atPath: unusedURL.path)
}
