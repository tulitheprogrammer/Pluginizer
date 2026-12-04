import XCTest
@testable import PluginFileManager

/// Uses a stubbed `URLProtocol` so resolver/download tests never touch the network.
final class InstallerDownloaderTests: XCTestCase {

    // MARK: Stub protocol

    final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (HTTPURLResponse, Data))?
        nonisolated(unsafe) static var lastRequest: URLRequest?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lastRequest = request
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (response, data) = handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override func tearDown() {
        StubProtocol.handler = nil
        StubProtocol.lastRequest = nil
        super.tearDown()
    }

    private func product(_ vendor: VendorID, sku: String) -> VendorProduct {
        VendorProduct(
            vendor: vendor,
            sku: sku,
            productName: "Test Product",
            installerURL: nil,
            availableFormats: [.vst3]
        )
    }

    // MARK: Resolver behaviour

    func testUJAMResolverFollowsRedirect() async throws {
        StubProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": "https://delivery.ujam.com/production/BM-BERSERK_osx_348.pkg"]
            )!
            return (response, Data())
        }

        let downloader = InstallerDownloader(session: makeSession())
        let url = try await downloader.resolveInstaller(for: product(.ujam, sku: "BM-BERSERK"))

        XCTAssertEqual(url.absoluteString, "https://delivery.ujam.com/production/BM-BERSERK_osx_348.pkg")

        // The request must carry the SKU and the macOS platform.
        let query = StubProtocol.lastRequest?.url?.query ?? ""
        XCTAssertTrue(query.contains("sku=BM-BERSERK"), "query was: \(query)")
        XCTAssertTrue(query.contains("os=osx"), "query was: \(query)")
    }

    func testUJAMResolverReportsFailureStatus() async {
        StubProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let downloader = InstallerDownloader(session: makeSession())
        do {
            _ = try await downloader.resolveInstaller(for: product(.ujam, sku: "NOPE"))
            XCTFail("expected resolution to fail")
        } catch let error as CatalogError {
            guard case .downloadFailed(let status, _) = error else {
                return XCTFail("expected downloadFailed, got \(error)")
            }
            XCTAssertEqual(status, 404)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testResolverRefusesManuallyInstalledVendors() async {
        let downloader = InstallerDownloader(session: makeSession())

        for vendor in [VendorID.izotope, .nativeInstruments, .uvi, .softube] {
            do {
                _ = try await downloader.resolveInstaller(for: product(vendor, sku: "x"))
                XCTFail("\(vendor) should not be catalog-resolvable")
            } catch let error as CatalogError {
                guard case .notCatalogDriven = error else {
                    return XCTFail("expected notCatalogDriven for \(vendor), got \(error)")
                }
            } catch {
                XCTFail("unexpected error for \(vendor): \(error)")
            }
        }
    }

    func testResolverRefusesContentVendors() async {
        let downloader = InstallerDownloader(session: makeSession())
        for vendor in [VendorID.waves, .crowHill, .spitfire, .eightDio] {
            do {
                _ = try await downloader.resolveInstaller(for: product(vendor, sku: "x"))
                XCTFail("\(vendor) should have no resolver")
            } catch let error as CatalogError {
                guard case .noResolver = error else {
                    return XCTFail("expected noResolver for \(vendor), got \(error)")
                }
            } catch {
                XCTFail("unexpected error for \(vendor): \(error)")
            }
        }
    }

    // MARK: Product model

    func testProductIdentityIsVendorScoped() {
        let a = product(.ujam, sku: "UFX")
        let b = product(.arturia, sku: "UFX")
        XCTAssertNotEqual(a.id, b.id, "the same SKU under two vendors must not collide")
    }
}
