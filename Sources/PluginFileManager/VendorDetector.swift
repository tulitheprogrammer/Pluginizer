import Foundation

// MARK: - VendorID

/// Vendors whose plugins Pluginizer can attribute, adopt, and (in some cases) install.
///
/// Install support and licensing support are **independent axes** (see
/// [[vendor#Manual Installation Support]]), so a vendor that cannot be installed
/// without its manager app may still be adopted and toggled.
public enum VendorID: String, Codable, Sendable, CaseIterable, Identifiable {
    public var id: String { rawValue }
    case ujam
    case arturia
    case izotope
    case nativeInstruments = "native-instruments"
    case waves
    case softube
    case uvi
    case crowHill = "crow-hill"
    case spitfire
    case eightDio = "8dio"

    /// Human-readable vendor name.
    public var displayName: String {
        switch self {
        case .ujam: return "UJAM"
        case .arturia: return "Arturia"
        case .izotope: return "iZotope"
        case .nativeInstruments: return "Native Instruments"
        case .waves: return "Waves"
        case .softube: return "Softube"
        case .uvi: return "UVI"
        case .crowHill: return "Crow Hill"
        case .spitfire: return "Spitfire Audio"
        case .eightDio: return "8dio"
        }
    }

    /// Lowercased dotted prefixes that identify this vendor's bundle identifiers.
    ///
    /// Matched against the *root* of the reverse-DNS identifier, i.e. every component
    /// up to and including the vendor segment. Crow Hill and Spitfire share an
    /// architecture but not a prefix, so both must be listed explicitly.
    public var identifierPrefixes: [String] {
        switch self {
        case .ujam: return ["com.ujam."]
        case .arturia: return ["com.arturia."]
        case .izotope: return ["com.izotope."]
        case .nativeInstruments: return ["com.native-instruments."]
        case .waves: return ["com.wavesaudio."]
        case .softube: return ["com.softube."]
        case .uvi: return ["com.uvisoundsource."]
        case .crowHill: return ["com.thecrowhillcompany."]
        case .spitfire: return ["com.spitfireaudio."]
        case .eightDio: return ["com.8dio.", "com.soundpaint."]
        }
    }

    /// Bundle identifier of the vendor's manager/downloader app, when it has one.
    /// Bundle identifier of the vendor's manager/downloader, verified against the
    /// apps installed on this machine rather than guessed from the vendor name.
    ///
    /// Several do not follow their vendor's reverse-DNS pattern at all — Softube is
    /// `org.softube.…`, UVI is `net.uvi.…`, and Crow Hill is `com.crowhill.…`.
    /// Comparison is case-insensitive, so Waves' mixed-case ID still matches.
    public var managerBundleIdentifier: String? {
        switch self {
        case .ujam: return "com.ujam.ujam"
        case .arturia: return "com.Arturia.ArturiaSoftwareCenter"
        case .izotope: return "com.izotope.productportal"
        case .nativeInstruments: return "com.native-instruments.nativeaccess2"
        case .waves: return "com.WavesAudio.central"
        case .softube: return "org.softube.com.softubecentral"
        case .uvi: return "net.uvi.UVIPortal"
        case .crowHill: return "com.crowhill.crowhillapp"
        case .spitfire: return "com.spitfireaudio.spitfireaudio"
        case .eightDio: return "com.8dio.downloader"
        }
    }

    /// Official page where the vendor's manager app is downloaded.
    ///
    /// Every URL here was fetched and confirmed to answer. Sites that bot-block plain
    /// curl (iZotope, 8dio) are recorded as researched rather than probe-verified, and
    /// are opened in the user's browser where that blocking does not apply.
    public var managerDownloadPage: URL? {
        switch self {
        case .ujam: return URL(string: "https://www.ujam.com/ujam-app/")
        case .arturia: return URL(string: "https://www.arturia.com/support/downloads-manuals")
        case .izotope: return URL(string: "https://www.izotope.com/en/products/downloads")
        case .nativeInstruments: return URL(string: "https://www.native-instruments.com/en/specials/native-access/")
        case .waves: return URL(string: "https://www.waves.com/downloads")
        // Softube has no dedicated Central page; Support is the confirmed entry point.
        case .softube: return URL(string: "https://www.softube.com/support")
        case .uvi: return URL(string: "https://www.uvi.net/uvi-portal")
        case .crowHill: return URL(string: "https://www.thecrowhillcompany.com/")
        case .spitfire: return URL(string: "https://www.spitfireaudio.com/")
        case .eightDio: return URL(string: "https://www.8dio.com/")
        }
    }

    /// Whether the vendor's manager app must stay installed for plugins to keep working.
    ///
    /// False when licensing is handled elsewhere (iLok) or is validated by the plugin
    /// itself, making the manager removable after installation.
    public var requiresManagerAfterInstall: Bool {
        switch self {
        case .softube, .uvi:
            // Licensing is iLok-only; the manager is pure file delivery.
            return false
        case .crowHill, .spitfire, .eightDio:
            // The manager owns sample-content delivery and integrity.
            return true
        default:
            return true
        }
    }

    /// Whether this vendor ships *content libraries* rather than only plugin code.
    ///
    /// Content vendors keep the bulk of their data outside the plugin bundle, so
    /// toggling the plugin does not reclaim meaningful disk space. See
    /// [[vendor#Content Vendors — Crow Hill & 8dio]].
    public var hasExternalContent: Bool {
        switch self {
        case .crowHill, .spitfire, .eightDio, .uvi:
            return true
        default:
            return false
        }
    }
}

// MARK: - InstallSupport

/// How far Pluginizer may go in managing a vendor's installation.
public enum InstallSupport: String, Codable, Sendable {
    /// Catalog-driven download and assisted install.
    case catalogDriven
    /// User supplies the installer file; Pluginizer inspects and runs it.
    case userSuppliedFile
    /// Adoption and toggling only; installing requires the vendor app.
    case adoptOnly
    /// Content vendor: out of scope for install management.
    case notSupported

    public var isSupported: Bool {
        self == .catalogDriven || self == .userSuppliedFile
    }
}

extension VendorID {
    public var installSupport: InstallSupport {
        switch self {
        case .ujam, .arturia, .softube:
            return .catalogDriven
        case .izotope, .nativeInstruments:
            return .userSuppliedFile
        case .uvi:
            // Soundware downloads are account-gated; the Portal DMG is public.
            return .userSuppliedFile
        case .waves:
            return .adoptOnly
        case .crowHill, .spitfire, .eightDio:
            return .notSupported
        }
    }
}

// MARK: - ManagerApp

/// A vendor manager/downloader application found on disk.
public struct ManagerApp: Codable, Sendable, Hashable, Identifiable {
    public let vendor: VendorID
    public let displayName: String
    public let bundleIdentifier: String
    public let path: String
    public let version: String?

    public var id: String { bundleIdentifier }
    /// Official download page, for when the manager is missing or outdated.
    public var downloadPage: URL? { vendor.managerDownloadPage }

    public init(vendor: VendorID, displayName: String, bundleIdentifier: String, path: String, version: String?) {
        self.vendor = vendor
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.path = path
        self.version = version
    }
}

// MARK: - VendorPluginAttribution

/// The vendor a scanned plugin belongs to, and how confident the attribution is.
public struct VendorPluginAttribution: Sendable, Hashable {
    public let vendor: VendorID
    /// `true` when derived from the bundle identifier, `false` when derived from the install path.
    public let matchedIdentifier: Bool

    public init(vendor: VendorID, matchedIdentifier: Bool) {
        self.vendor = vendor
        self.matchedIdentifier = matchedIdentifier
    }
}

// MARK: - VendorDetector

/// Detects installed vendor manager apps and attributes scanned plugins to vendors.
///
/// Attribution never touches the filesystem beyond existence checks, so it is safe
/// to run over every scanned plugin on every scan.
public struct VendorDetector: Sendable {
    private let applicationsDirectories: [URL]

    public init(
        fileManager: FileManager = .default,
        applicationsDirectories: [URL]? = nil
    ) {
        self.applicationsDirectories = applicationsDirectories ?? [
            URL(fileURLWithPath: "/Applications"),
            fileManager.homeDirectoryForCurrentUser.appending(path: "Applications"),
        ]
    }

    private var fileManager: FileManager { .default }

    /// Lowercased path fragments that identify a vendor's own directory tree.
    ///
    /// Waves is the important case: its payloads live under
    /// `/Applications/Waves/Plug-Ins V{n}/`, not Application Support.
    private static let pathMarkers: [VendorID: [String]] = [
        .ujam: ["/application support/ujam/"],
        .izotope: ["/application support/izotope/"],
        .nativeInstruments: ["/application support/native instruments/"],
        .waves: ["/applications/waves/", "/application support/waves/"],
        .softube: ["/application support/softube/"],
        .uvi: ["/application support/uvisoundbanks/"],
        .crowHill: ["/application support/crow hill/"],
        .eightDio: ["/application support/8dio/", "/application support/soundpaint/"],
    ]

    /// Locate every known vendor manager app.
    ///
    /// Matches by bundle identifier rather than by app name so renamed or
    /// localised app bundles are still detected.
    public func detectManagers() -> [ManagerApp] {
        var found: [ManagerApp] = []

        for directory in applicationsDirectories {
            guard let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: nil
            ) else { continue }

            // Vendors do not always install at the top level: Arturia puts every app
            // — including its Software Center — inside /Applications/Arturia, and a
            // product's standalone app can sit beside it. Depth 3 covers those without
            // walking into plugin bundles.
            var depthLimit = 3

            for case let item as URL in enumerator where item.pathExtension == "app" {
                // Only look a few levels down; stop descending past the limit.
                let relative = item.path.replacingOccurrences(of: directory.path, with: "")
                if relative.split(separator: "/").count > depthLimit { continue }

                guard let bundle = Bundle(url: item),
                      let identifier = bundle.bundleIdentifier
                else { continue }

                for vendor in VendorID.allCases {
                    guard let expected = vendor.managerBundleIdentifier,
                          expected.caseInsensitiveCompare(identifier) == .orderedSame
                    else { continue }

                    found.append(ManagerApp(
                        vendor: vendor,
                        displayName: vendor.displayName,
                        bundleIdentifier: identifier,
                        path: item.path,
                        version: bundle.infoDictionary?["CFBundleShortVersionString"] as? String
                    ))
                }
            }
        }

        return found.sorted { $0.vendor.displayName.localizedCaseInsensitiveCompare($1.vendor.displayName) == .orderedAscending }
    }

    /// Attribute a scanned plugin to a vendor.
    ///
    /// Uses the bundle identifier first (authoritative), falling back to the install
    /// path so plugins with an unexpected identifier are still grouped correctly.
    ///
    /// - Parameters:
    ///   - identifier: The plugin's `CFBundleIdentifier`.
    ///   - path: Absolute path to the plugin bundle.
    public func attribute(identifier: String, path: String) -> VendorPluginAttribution? {
        let lowered = identifier.lowercased()

        for vendor in VendorID.allCases {
            if vendor.identifierPrefixes.contains(where: { lowered.hasPrefix($0) }) {
                return VendorPluginAttribution(vendor: vendor, matchedIdentifier: true)
            }
        }

        return attribute(path: path).map {
            VendorPluginAttribution(vendor: $0, matchedIdentifier: false)
        }
    }

    /// Attribute by install path alone.
    public func attribute(path: String) -> VendorID? {
        let lowered = path.lowercased()

        for vendor in VendorID.allCases {
            guard let markers = Self.pathMarkers[vendor] else { continue }
            if markers.contains(where: { lowered.contains($0) }) {
                return vendor
            }
        }

        return nil
    }
}
