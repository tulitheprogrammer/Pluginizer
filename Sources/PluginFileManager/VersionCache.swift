import Foundation

// MARK: - Version comparison

/// Compare two version strings using semantic-version-like rules.
/// Splits on `.`, parses numeric components, falls back to string comparison for suffixes.
/// Returns `.orderedAscending` when `lhs < rhs`.
private func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let aParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
    let bParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
    let maxLen = max(aParts.count, bParts.count)

    for i in 0..<maxLen {
        let aPart = i < aParts.count ? aParts[i] : "0"
        let bPart = i < bParts.count ? bParts[i] : "0"
        let aNum = Int(aPart) ?? 0
        let bNum = Int(bPart) ?? 0
        if aNum != bNum {
            return aNum < bNum ? .orderedAscending : .orderedDescending
        }
    }
    return .orderedSame
}

// MARK: - VersionState

/// The upgrade status of a plugin identifier relative to the cached latest version.
public enum VersionState: Equatable {
    /// The plugin is at the latest known version (matches the cache).
    case current
    /// A newer version exists in the cache.
    case outdated(latest: String)
    /// First time seeing this plugin or version is unknown (e.g. Waves `"—"`).
    case unknown
}

// MARK: - VersionCache

/// Tracks the highest version ever seen for each **family** (keyed by `identifierRoot`).
///
/// This means a plugin installed in multiple formats (VST3 + AU) is tracked as one entry.
/// If the AU variant reports a higher version, the VST3 variant will correctly be flagged
/// as outdated — no external API needed.
///
/// Persisted as a JSON dictionary (`[identifierRoot: latestVersion]`) inside
/// `~/Library/Application Support/Pluginizer/VersionCache.json`.
public final class VersionCache {
    /// Per-family cache: identifierRoot → highest version ever seen.
    private var cache: [String: String] = [:]
    private let fileURL: URL

    // MARK: Init

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "/tmp/PluginizerDisabled")
        let dir = appSupport.appending(path: "Pluginizer")
        fileURL = dir.appending(path: "VersionCache.json")

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: Persistence

    /// Load the cache from disk (silent if missing or corrupt).
    public func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return }
        cache = decoded
    }

    /// Save the cache to disk immediately.
    public func save() {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Query

    /// Return the cached latest version for a family (identifier root), if any.
    public func latestVersion(for familyID: String) -> String? {
        cache[familyID]
    }

    /// Bulk-evaluate all plugin variants, updating the cache and saving to disk.
    ///
    /// The cache is keyed by `familyID` (the `identifierRoot` shared by all variants).
    /// The algorithm:
    ///   1. Computes the **per-family max version** from the current scan data.
    ///   2. Updates the persistent cache if the family max exceeds the stored value.
    ///   3. If any variant's version trails the *family max* (from **this** scan),
    ///      the family is marked outdated — this catches cross-format mismatches.
    ///   4. If no variant trails the family max, but the persistent cache holds an
    ///      even higher version (from a previous scan), the family is still outdated.
    ///
    /// - Parameter entries: Each entry is `(familyID, version)` — the family identifier
    ///   root and the variant's version string.
    /// - Returns: The set of family IDs that are currently outdated.
    @discardableResult
    public func refresh(with entries: [(familyID: String, version: String)]) -> Set<String> {
        var outdatedIDs = Set<String>()

        // 1. Group versions by family and find the max version in this scan
        var scanMax: [String: String] = [:]
        for (familyID, version) in entries {
            guard version != "—" else { continue }
            if let current = scanMax[familyID] {
                if compareVersions(version, current) == .orderedDescending {
                    scanMax[familyID] = version
                }
            } else {
                scanMax[familyID] = version
            }
        }

        // 2. Update persistent cache with family max values
        for (familyID, maxVersion) in scanMax {
            if let cached = cache[familyID] {
                if compareVersions(maxVersion, cached) == .orderedDescending {
                    cache[familyID] = maxVersion
                }
            } else {
                cache[familyID] = maxVersion
            }
        }

        // 3. Determine outdated families
        for (familyID, version) in entries {
            guard version != "—" else { continue }

            // Compare against this-scan family max first (catches cross-format)
            if let familyMax = scanMax[familyID],
               compareVersions(version, familyMax) == .orderedAscending {
                outdatedIDs.insert(familyID)
                continue
            }

            // Then compare against persistent cache (catches cross-scan upgrades)
            if let cachedMax = cache[familyID],
               compareVersions(version, cachedMax) == .orderedAscending {
                outdatedIDs.insert(familyID)
            }
        }

        save()
        return outdatedIDs
    }
}
