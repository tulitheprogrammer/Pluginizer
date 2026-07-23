import Foundation
import PluginFileManager

// MARK: - Identifier root helpers

/// Known audio-plugin format suffixes that may be appended to bundle identifiers.
private let knownFormatSuffixes: Set<String> = [
    ".vst3", ".vst", ".au", ".clap", ".component", ".aax"
]

/// Strip a known format suffix from a bundle identifier, returning the root.
///
/// Returns the original identifier unchanged when no suffix is matched.
///
/// ```swift
/// identifierRoot(from: "com.valhalla.ValhallaRoom.vst3")  // "com.valhalla.ValhallaRoom"
/// identifierRoot(from: "com.u-he.Diva.au")                // "com.u-he.Diva"
/// identifierRoot(from: "com.izotope.rx10")                // "com.izotope.rx10"
/// ```
public func identifierRoot(from identifier: String) -> String {
    for suffix in knownFormatSuffixes {
        if identifier.hasSuffix(suffix) {
            return String(identifier.dropLast(suffix.count))
        }
    }
    return identifier
}

/// Strip parenthetical format hints from a display name for matching.
///
/// ```swift
/// normalizedDisplayName("ValhallaRoom (VST3)")   // "ValhallaRoom"
/// normalizedDisplayName("Diva (AU)")             // "Diva"
/// ```
public func normalizedDisplayName(_ name: String) -> String {
    // Matches common parenthetical format tokens, case-insensitive
    let pattern = #"\s*\((?:VST3?|AU|CLAP|AAX|Component)\)\s*"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
        return name
    }
    let range = NSRange(name.startIndex..., in: name)
    return regex.stringByReplacingMatches(in: name, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
}

// MARK: - PluginRegistryResolver

/// Groups multi-format plugin variants into unified `PluginFamily` entities.
///
/// Variants are grouped by their bundle-identifier root (the identifier with any
/// known format suffix stripped) **and** their normalised display name (format
/// parentheticals removed).  A plugin that ships as VST3 + AU + CLAP will thus
/// produce a single `PluginFamily` with three variants.
public struct PluginRegistryResolver: Sendable {

    public init() {}

    /// Resolve a flat list of scanned plugins into grouped families.
    ///
    /// - Parameter plugins: The raw scan results (typically from `PluginScanner`).
    /// - Returns: Families sorted by canonical name.
    public func resolve(_ plugins: [ScannedPlugin]) -> [PluginFamily] {
        Dictionary(grouping: plugins) { plugin in
            let root = identifierRoot(from: plugin.info.identifier)
            let norm = normalizedDisplayName(plugin.info.name)
            return GroupKey(identifierRoot: root, normalizedName: norm)
        }
        .values
        .map { variants in
            // Use the first variant's data for the family-level fields
            let first = variants.first!
            let root = identifierRoot(from: first.info.identifier)
            let norm = normalizedDisplayName(first.info.name)
            return PluginFamily(
                name: norm,
                identifierRoot: root,
                variants: variants.sorted { $0.info.format.rawValue < $1.info.format.rawValue }
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Internal grouping key

private struct GroupKey: Hashable {
    let identifierRoot: String
    let normalizedName: String
}
