import XCTest
@testable import PluginFileManager

final class ManagerUpdateCheckerTests: XCTestCase {

    // MARK: - Version comparison

    /// The classic string-comparison trap: "1.10" must be newer than "1.9".
    func testNumericComparisonBeatsLexicalOrder() {
        XCTAssertEqual(
            ManagerUpdateChecker.compareVersions("1.10.0", "1.9.0"),
            .orderedDescending
        )
        XCTAssertEqual(
            ManagerUpdateChecker.compareVersions("1.9.0", "1.10.0"),
            .orderedAscending
        )
    }

    func testEqualVersionsCompareSame() {
        XCTAssertEqual(ManagerUpdateChecker.compareVersions("2.13.0", "2.13.0"), .orderedSame)
    }

    func testMissingComponentsCountAsZero() {
        XCTAssertEqual(ManagerUpdateChecker.compareVersions("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(ManagerUpdateChecker.compareVersions("1.2.1", "1.2"), .orderedDescending)
    }

    // MARK: - Status decision

    func testNewerPublishedVersionRaisesBadge() {
        let status = ManagerUpdateChecker.compare(installed: "2.12.0", published: "2.13.0")
        XCTAssertEqual(status, .updateAvailable(latest: "2.13.0"))
    }

    /// A stale vendor page must never produce a false badge.
    func testStalePublishedVersionIsUpToDate() {
        let status = ManagerUpdateChecker.compare(installed: "1.2.13", published: "1.2.12")
        XCTAssertEqual(status, .upToDate)
    }

    func testIdenticalVersionIsUpToDate() {
        XCTAssertEqual(ManagerUpdateChecker.compare(installed: "2.13.0", published: "2.13.0"), .upToDate)
    }

    // MARK: - Arturia parsing

    /// Real filename from arturia.com: the trailing `3440` is a build number.
    func testParsesArturiaASCFilename() {
        let html = #"<a href="/api/download/products/asc/soft/Arturia_Software_Center__2_13_0_3440.pkg">Mac</a>"#
        XCTAssertEqual(ManagerUpdateChecker.macOSASCVersion(inHTML: html), "2.13.0")
    }

    /// End-to-end against the real published version and the real installed one.
    func testArturiaInstalledVersionIsUpToDate() {
        let html = #"/api/download/products/asc/soft/Arturia_Software_Center__2_13_0_3440.pkg"#
        let published = ManagerUpdateChecker.macOSASCVersion(inHTML: html)
        XCTAssertEqual(published, "2.13.0")
        // The machine being developed on runs ASC 2.13.0.
        XCTAssertEqual(ManagerUpdateChecker.compare(installed: "2.13.0", published: published!), .upToDate)
    }

    func testIgnoresWindowsArturiaInstaller() {
        let html = #"/api/download/products/asc/soft/Arturia_Software_Center__2_13_0_3440.exe"#
        XCTAssertNil(ManagerUpdateChecker.macOSASCVersion(inHTML: html))
    }

    func testReturnsNilWhenArturiaPageHasNoASC() {
        XCTAssertNil(ManagerUpdateChecker.macOSASCVersion(inHTML: "<html>nothing</html>"))
    }

    // MARK: - UJAM parsing

    /// The real markup: a standalone paragraph.
    func testParsesUJAMVersionFromParagraph() {
        let html = #"<div><p>v1.2.12</p></div>"#
        XCTAssertEqual(ManagerUpdateChecker.ujamAppVersion(inHTML: html), "1.2.12")
    }

    func testParsesUJAMVersionWithoutVPrefix() {
        XCTAssertEqual(ManagerUpdateChecker.ujamAppVersion(inHTML: "<p>1.2.12</p>"), "1.2.12")
    }

    /// Regression: image timestamps and IDs on the real page look like versions.
    /// A looser parser resolved to 88.11.88 and raised a false badge.
    func testIgnoresUnrelatedDottedNumbersOnUJAMPage() {
        let html = """
        <div data-id="05.19.19"><img src="/a/88.11.88.png"></div>
        <p>v1.2.12</p>
        <span>09.64.12</span>
        """
        XCTAssertEqual(
            ManagerUpdateChecker.ujamAppVersion(inHTML: html),
            "1.2.12",
            "must anchor on the paragraph, not any dotted number"
        )
    }

    /// The live UJAM page publishes a version older than the installed app.
    /// That must resolve to up-to-date, not a badge.
    func testStaleUJAMPageDoesNotRaiseBadge() {
        let html = "<p>v1.2.12</p>"
        let published = ManagerUpdateChecker.ujamAppVersion(inHTML: html)
        XCTAssertEqual(published, "1.2.12")
        XCTAssertEqual(
            ManagerUpdateChecker.compare(installed: "1.2.13", published: published!),
            .upToDate
        )
    }

    // MARK: - Unsupported vendors

    func testUnsupportedVendorReportsUnknownNotBadge() async {
        let checker = ManagerUpdateChecker()
        let manager = ManagerApp(
            vendor: .waves,
            displayName: "Waves Central",
            bundleIdentifier: "com.WavesAudio.central",
            path: "/Applications/Waves Central.app",
            version: "1.0"
        )
        let status = await checker.check(manager, installedVersion: "1.0")
        guard case .unknown = status else {
            return XCTFail("expected .unknown, got \(status)")
        }
    }

    func testMissingInstalledVersionIsUnknown() async {
        let checker = ManagerUpdateChecker()
        let manager = ManagerApp(
            vendor: .arturia,
            displayName: "ASC",
            bundleIdentifier: "com.Arturia.ArturiaSoftwareCenter",
            path: "/Applications/Arturia/Arturia Software Center.app",
            version: nil
        )
        let status = await checker.check(manager, installedVersion: nil)
        guard case .unknown = status else {
            return XCTFail("expected .unknown, got \(status)")
        }
    }

    // MARK: - Manager metadata

    /// These were wrong before: only UJAM matched its vendor's reverse-DNS guess.
    func testManagerBundleIdentifiersMatchInstalledApps() {
        XCTAssertEqual(VendorID.ujam.managerBundleIdentifier, "com.ujam.ujam")
        XCTAssertEqual(VendorID.arturia.managerBundleIdentifier, "com.Arturia.ArturiaSoftwareCenter")
        XCTAssertEqual(VendorID.izotope.managerBundleIdentifier, "com.izotope.productportal")
        XCTAssertEqual(VendorID.nativeInstruments.managerBundleIdentifier, "com.native-instruments.nativeaccess2")
        XCTAssertEqual(VendorID.waves.managerBundleIdentifier, "com.WavesAudio.central")
        XCTAssertEqual(VendorID.softube.managerBundleIdentifier, "org.softube.com.softubecentral")
        XCTAssertEqual(VendorID.uvi.managerBundleIdentifier, "net.uvi.UVIPortal")
        XCTAssertEqual(VendorID.crowHill.managerBundleIdentifier, "com.crowhill.crowhillapp")
        XCTAssertEqual(VendorID.spitfire.managerBundleIdentifier, "com.spitfireaudio.spitfireaudio")
        XCTAssertEqual(VendorID.eightDio.managerBundleIdentifier, "com.8dio.downloader")
    }

    func testEveryVendorHasADownloadPage() {
        for vendor in VendorID.allCases {
            XCTAssertNotNil(vendor.managerDownloadPage, "\(vendor.displayName) needs a download page")
        }
    }
}
