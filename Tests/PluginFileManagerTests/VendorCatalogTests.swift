import XCTest
@testable import PluginFileManager

final class VendorCatalogTests: XCTestCase {

    // MARK: - Built-in catalog

    func testBuiltInCatalogContainsUJAMProducts() {
        let catalog = VendorCatalog.builtIn
        let ujam = catalog.products(for: .ujam)
        XCTAssertFalse(ujam.isEmpty)
        XCTAssertTrue(ujam.contains { $0.sku == "UFX-REVERB" })
    }

    func testBuiltInCatalogContainsArturiaProducts() {
        let arturia = VendorCatalog.builtIn.products(for: .arturia)
        XCTAssertFalse(arturia.isEmpty)
        XCTAssertTrue(arturia.contains { $0.sku == "pigments" })
    }

    /// Only catalog-driven vendors belong in the catalog.
    func testBuiltInCatalogHasNoNonCatalogVendors() {
        let vendors = Set(VendorCatalog.builtIn.products.map(\.vendor))
        XCTAssertEqual(vendors, [.ujam, .arturia])
    }

    func testLookupByVendorAndSKU() {
        let catalog = VendorCatalog.builtIn
        XCTAssertEqual(catalog.product(vendor: .ujam, sku: "BM-BERSERK")?.productName, "Beatmaker BERZERK")
        XCTAssertNil(catalog.product(vendor: .arturia, sku: "BM-BERSERK"), "SKUs are vendor-scoped")
    }

    func testSearchMatchesNameAndSKU() {
        let catalog = VendorCatalog.builtIn
        XCTAssertTrue(catalog.search("berserk").contains { $0.sku == "BM-BERSERK" })
        XCTAssertTrue(catalog.search("UFX-REV").contains { $0.sku == "UFX-REVERB" })
        XCTAssertEqual(catalog.search("").count, catalog.products.count)
    }

    // MARK: - Persistence

    func testSaveAndLoadRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Cat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CatalogStore(cacheDirectory: dir)
        let original = VendorCatalog(products: [
            VendorProduct(vendor: .ujam, sku: "X", productName: "X", installerURL: nil, availableFormats: [.vst3])
        ])
        try store.save(original)

        let loaded = store.load()
        // load() merges built-in products, so assert membership rather than position.
        XCTAssertTrue(loaded.products.contains { $0.sku == "X" })
    }

    /// A stale cache must never hide a product we ship.
    func testLoadMergesBuiltInProductsMissingFromCache() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "CatM-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CatalogStore(cacheDirectory: dir)
        try store.save(VendorCatalog(products: [
            VendorProduct(vendor: .ujam, sku: "ONLY-ONE", productName: "One", installerURL: nil, availableFormats: [.vst3])
        ]))

        let loaded = store.load()
        XCTAssertTrue(loaded.products.contains { $0.sku == "ONLY-ONE" }, "cached product must survive")
        XCTAssertTrue(loaded.products.contains { $0.sku == "UFX-REVERB" }, "built-in product must be merged in")
    }

    func testLoadFallsBackToBuiltInWhenCacheMissing() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "CatNone-\(UUID().uuidString)")
        let loaded = CatalogStore(cacheDirectory: dir).load()
        XCTAssertEqual(loaded.products.count, VendorCatalog.builtIn.products.count)
    }

    // MARK: - Arturia page parsing

    /// Captured from https://www.arturia.com/support/downloads-manuals/product/mini-v
    func testExtractsMacOSPackagePathFromProductPage() {
        let html = """
        <a href="/api/download/products/mini-v/soft/Mini_V4__4_0_4_6366.pkg">Mac</a>
        <a href="/api/download/products/mini-v/soft/Mini_V4__4_0_4_6366.exe">Win</a>
        <a href="/api/download/products/mini-v/manual/mini_Manual_EN.pdf">Manual</a>
        """
        XCTAssertEqual(
            InstallerDownloader.macOSPackagePath(inHTML: html),
            "/api/download/products/mini-v/soft/Mini_V4__4_0_4_6366.pkg"
        )
    }

    func testIgnoresWindowsInstallerAndManuals() {
        let html = """
        <a href="/api/download/products/x/soft/Thing.exe">Win</a>
        <a href="/api/download/products/x/manual/Thing.pdf">Manual</a>
        """
        XCTAssertNil(InstallerDownloader.macOSPackagePath(inHTML: html))
    }

    func testReturnsNilWhenPageHasNoInstaller() {
        XCTAssertNil(InstallerDownloader.macOSPackagePath(inHTML: "<html>nothing here</html>"))
    }
}
