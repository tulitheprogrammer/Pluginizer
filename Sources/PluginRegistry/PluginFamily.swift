import Foundation
import PluginFileManager

// MARK: - PluginFamily

/// A logical plugin that may exist in one or more audio-plugin formats (VST3, AU, CLAP).
///
/// Multi-format variants are identified by matching their bundle-identifier root
/// (the identifier with any known format suffix stripped) and their normalised
/// display name (parenthetical format hints removed).
public struct PluginFamily: Codable, Sendable, Identifiable {

    /// The canonical display name (format hints stripped).
    public let name: String

    /// The bundle-identifier root shared by all variants.
    public let identifierRoot: String

    /// The per-format variants discovered on disk.
    public var variants: [ScannedPlugin]

    // MARK: Computed

    public var id: String { identifierRoot }

    /// The set of formats this plugin is available in.
    public var availableFormats: Set<PluginFormat> {
        Set(variants.map(\.info.format))
    }

    /// The canonical category, derived from the first variant's metadata.
    /// All variants of a given family should share the same category.
    public var category: PluginCategory {
        variants.first?.info.category ?? .unknown
    }

    /// `true` when every variant is enabled (none sit in an `(Unused)` directory).
    public var isFullyEnabled: Bool {
        variants.allSatisfy { $0.unusedPath == nil }
    }

    /// `true` when this plugin exists in more than one format.
    public var isDuplicate: Bool {
        variants.count > 1
    }

    /// The subset of variants that are currently disabled.
    public var disabledVariants: [ScannedPlugin] {
        variants.filter { $0.unusedPath != nil }
    }

    /// The subset of variants that are currently enabled.
    public var enabledVariants: [ScannedPlugin] {
        variants.filter { $0.unusedPath == nil }
    }

    // MARK: Init

    public init(name: String, identifierRoot: String, variants: [ScannedPlugin]) {
        self.name = name
        self.identifierRoot = identifierRoot
        self.variants = variants
    }
}
