import Foundation

// MARK: - VendorCatalog

/// A curated, on-disk-cached catalog of installable vendor products.
///
/// The catalog is deliberately **shipped in-repo and versioned** rather than
/// fetched at runtime: a vendor HTML change then degrades to "catalog stale, use a
/// manual installer file" instead of silently breaking installs. See
/// [[vendor#Catalog Freshness]].
public struct VendorCatalog: Codable, Sendable {
    /// Bumped whenever the bundled catalog changes shape.
    public let schemaVersion: Int
    public let generatedAt: Date
    public let products: [VendorProduct]

    public init(schemaVersion: Int = 1, generatedAt: Date = Date(), products: [VendorProduct]) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.products = products
    }

    // MARK: Queries

    public func products(for vendor: VendorID) -> [VendorProduct] {
        products.filter { $0.vendor == vendor }
    }

    public func product(vendor: VendorID, sku: String) -> VendorProduct? {
        products.first { $0.vendor == vendor && $0.sku == sku }
    }

    public func search(_ query: String) -> [VendorProduct] {
        guard !query.isEmpty else { return products }
        return products.filter {
            $0.productName.localizedCaseInsensitiveContains(query)
                || $0.sku.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: Built-in catalog

    /// The catalog shipped with this build.
    ///
    /// SKUs verified against the live UJAM delivery API, which answers without
    /// authentication and redirects to `delivery.ujam.com`. Arturia entries carry a
    /// product slug, resolved by scraping that product's download page.
    public static var builtIn: VendorCatalog {
        var products: [VendorProduct] = []

        // MARK: UJAM
        //
        // UJAM ships one installer containing per-format sub-packages
        // (`…vst3.pkg`, `…au.pkg`, …), so a single download covers every format.
        let ujamSKUs: [(sku: String, name: String)] = [
            ("BM-BERSERK", "Beatmaker BERZERK"),
            ("BM-DUST", "Beatmaker DUST"),
            ("BM-HUSTLE", "Beatmaker HUSTLE"),
            ("BM-KANDY", "Beatmaker KANDY"),
            ("BM-NEMESIS", "Beatmaker NEMESIS"),
            ("BM-VICE", "Beatmaker VICE"),
            ("BF-ROW", "Beatmaker ROW"),
            ("USYNTH", "Usynth"),
            ("VP-PIANO", "Virtual Pianist"),
            ("UFX-REVERB", "UFX Reverb"),
            ("UFX-DELAY", "UFX Delay"),
            ("UFX-FILTER", "UFX Filter"),
            ("UFX-COMPRESSOR", "UFX Compressor"),
            ("UFX-LOOP", "UFX Loop"),
            ("FIN-CHORUS", "Finnegan Chorus"),
            ("FIN-DELAY", "Finnegan Delay"),
            ("FIN-REVERB", "Finnegan Reverb"),
            ("GLORY", "Glory"),
            ("GOLD", "Gold"),
            ("CARBON", "Carbon"),
            ("IRON", "Iron"),
            ("AMBER", "Amber"),
            ("DRUMMER", "Drummer"),
            ("SUBMISSION", "Submission"),
        ]

        for entry in ujamSKUs {
            products.append(VendorProduct(
                vendor: .ujam,
                sku: entry.sku,
                productName: entry.name,
                installerURL: nil,   // resolved at install time
                availableFormats: [.vst3, .au]
            ))
        }

        // MARK: Arturia
        //
        // Slugs verified to resolve to a macOS `.pkg` on the product page.
        let arturiaSlugs: [(slug: String, name: String)] = [
            ("pigments", "Pigments"),
            ("mini-v", "Mini V"),
            ("analog-lab", "Analog Lab"),
            ("v-collection", "V Collection"),
            ("fx-collection", "FX Collection"),
            ("prophet-v", "Prophet V"),
            ("jup-8-v", "Jup-8 V"),
            ("cs-80-v", "CS-80 V"),
            ("arp-2600-v", "ARP 2600 V"),
            ("buchla-easel-v", "Buchla Easel V"),
        ]

        for entry in arturiaSlugs {
            products.append(VendorProduct(
                vendor: .arturia,
                sku: entry.slug,
                productName: entry.name,
                installerURL: nil,
                availableFormats: [.vst3, .au]
            ))
        }

        return VendorCatalog(products: products)
    }
}

// MARK: - CatalogStore

/// Persists catalog refreshes so a vendor change is visible but non-fatal.
public struct CatalogStore: Sendable {
    private let fileURL: URL

    public init(cacheDirectory: URL? = nil) {
        let base = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.fileURL = base
            .appending(path: "Pluginizer", directoryHint: .isDirectory)
            .appending(path: "VendorCatalog.json")
    }

    /// Load the cached catalog, falling back to the built-in one.
    public func load() -> VendorCatalog {
        guard let data = try? Data(contentsOf: fileURL),
              let catalog = try? JSONDecoder().decode(VendorCatalog.self, from: data),
              catalog.schemaVersion == 1
        else {
            return .builtIn
        }

        // Merge in built-in products the cache does not know about, so a stale
        // cache never hides a product we ship.
        var byID = Dictionary(catalog.products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for product in VendorCatalog.builtIn.products where byID[product.id] == nil {
            byID[product.id] = product
        }

        return VendorCatalog(
            schemaVersion: catalog.schemaVersion,
            generatedAt: catalog.generatedAt,
            products: Array(byID.values)
        )
    }

    public func save(_ catalog: VendorCatalog) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(catalog).write(to: fileURL, options: .atomic)
    }
}
