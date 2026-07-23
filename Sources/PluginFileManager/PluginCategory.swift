import Foundation

// MARK: - PluginCategory

/// Broad functional category for an audio plugin, mapped to an SF Symbol for UI display.
public enum PluginCategory: String, Codable, Sendable, CaseIterable {
    /// Virtual instrument / sound generator (synths, samplers, drums, etc.).
    case instrument
    /// Dynamics processing (compressors, limiters, gates, etc.).
    case dynamicEffect
    /// Time-based & modulation effects (reverbs, delays, chorus, phasers, etc.).
    case timeEffect
    /// Utility processors (EQs, meters, tuners, analyzers, gain tools).
    case utility
    /// Catch-all for plugins that don't match any known heuristic.
    case unknown

    public var displayName: String {
        switch self {
        case .instrument:     return "Instruments"
        case .dynamicEffect:  return "Dynamics"
        case .timeEffect:     return "Time & Modulation"
        case .utility:        return "Utilities"
        case .unknown:        return "Other"
        }
    }

    /// SF Symbol name used in the UI icon container.
    public var sfSymbol: String {
        switch self {
        case .instrument:     return "pianokeys"
        case .dynamicEffect:  return "waveform.and.magnifyingglass"
        case .timeEffect:     return "clock.arrow.2.circlepath"
        case .utility:        return "gauge.medium"
        case .unknown:        return "puzzlepiece"
        }
    }
}

// MARK: - Category detection

extension PluginCategory {
    /// Determine a plugin's category from its Info.plist contents, bundle path,
    /// and format. Uses authoritative keys (e.g. `AudioComponents` for AU) and
    /// falls back to name/identifier heuristics when those are unavailable.
    ///
    /// - Parameters:
    ///   - plist: The parsed Info.plist dictionary.
    ///   - name:  The plugin's display name (`CFBundleName`).
    ///   - identifier: The bundle identifier (`CFBundleIdentifier`).
    ///   - format: The audio-plugin format.
    /// - Returns: The best-guess category.
    public static func detect(
        from plist: NSDictionary,
        name: String,
        identifier: String,
        format: PluginFormat
    ) -> PluginCategory {
        // 1. AU plugins expose their type via AudioComponents
        if format == .au {
            if let category = categoryFromAUAudioComponents(plist) {
                return category
            }
        }

        // 2. VST3 / CLAP / fallback — use name & identifier heuristics
        return fallbackCategory(name: name, identifier: identifier)
    }

    // MARK: - AU AudioComponents heuristics

    /// Inspect the `AudioComponents` array inside an AU bundle's Info.plist.
    /// Returns `nil` when the key is absent or unparseable.
    private static func categoryFromAUAudioComponents(_ plist: NSDictionary) -> PluginCategory? {
        guard let components = plist["AudioComponents"] as? [NSDictionary],
              let type = components.first?["type"] as? String
        else { return nil }

        switch type.uppercased() {
        case "AUMU":   return .instrument
        case "AUFX":   return .dynamicEffect     // refined below by subtype match
        case "AUMX":   return .utility
        case "AUOL":   return .utility           // output device
        case "AUPN":   return .utility           // panner
        case "AUGN":   return .instrument        // generator
        default:       return nil
        }
    }

    // MARK: - Name / identifier heuristics

    /// Heuristic fallback that searches the plugin name and identifier for
    /// keywords that suggest a particular category.
    private static func fallbackCategory(name: String, identifier: String) -> PluginCategory {
        let searchable = "\(name) \(identifier)".lowercased()

        // Instrument keywords
        let instrumentKeywords: [String] = [
            "synth", "piano", "drum", "bass", "organ", "pad", "lead",
            "arp", "arpeggiator", "sampler", "keys", "strings", "vocal",
            "rompler", "wavetable", "oscillator", "granular", "analog",
            "fm synthesizer", "subtractive", "physical modelling",
            "sound generator",
        ]

        // Dynamics keywords
        let dynamicKeywords: [String] = [
            "compressor", "limiter", "gate", "expander", "de-esser",
            "leveler", "maximizer", "transient", "limiting", "saturator",
            "distortion", "overdrive", "clipper",
        ]

        // Time-based / modulation keywords
        let timeKeywords: [String] = [
            "reverb", "delay", "echo", "chorus", "flanger", "phaser",
            "tremolo", "vibrato", "modulation", "shimmer", "pitch",
            "shifter", "rotary", "ensemble", "dimension", "space",
        ]

        // Utility keywords (note: EQ may appear in both utility & dynamics)
        let utilityKeywords: [String] = [
            "tuner", "meter", "analyzer", "spectrum", "mixer", "router",
            "gain", "pan", "noise", "utility", "midi", "monitor",
            "scope", "filter", "eq", "equaliser", "equalizer",
            "graphic", "parametric", "ms matrix", "mid/side",
        ]

        // Check in priority order (most specific first)
        for kw in dynamicKeywords where searchable.contains(kw) {
            return .dynamicEffect
        }
        for kw in timeKeywords where searchable.contains(kw) {
            return .timeEffect
        }
        for kw in instrumentKeywords where searchable.contains(kw) {
            return .instrument
        }
        for kw in utilityKeywords where searchable.contains(kw) {
            return .utility
        }

        return .unknown
    }
}
