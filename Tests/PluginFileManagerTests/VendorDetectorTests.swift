import XCTest
@testable import PluginFileManager

final class VendorDetectorTests: XCTestCase {

    private let detector = VendorDetector()

    // MARK: - Identifier attribution

    func testEveryVendorResolvesFromItsIdentifierPrefix() {
        let cases: [(String, VendorID)] = [
            ("com.ujam.ufx", .ujam),
            ("com.Arturia.Pigments", .arturia),
            ("com.izotope.VST3.OZONE12EXCR", .izotope),
            ("com.native-instruments.Raum.vst3", .nativeInstruments),
            ("com.WavesAudio.Brauer Motion.16.7.33", .waves),
            ("com.softube.Model77", .softube),
            ("com.uvisoundsource.UVIWorkstation", .uvi),
            ("com.thecrowhillcompany.VAULTS", .crowHill),
            ("com.spitfireaudio.Labs", .spitfire),
            ("com.8dio.Soundpaint", .eightDio),
        ]

        for (identifier, expected) in cases {
            let result = detector.attribute(identifier: identifier, path: "/Library/Audio/Plug-Ins/VST3/X.vst3")
            XCTAssertEqual(result?.vendor, expected, "failed to attribute \(identifier)")
            XCTAssertEqual(result?.matchedIdentifier, true, "\(identifier) should match on identifier")
        }
    }

    func testAttributionIsCaseInsensitive() {
        // Waves reports mixed-case identifiers; Arturia capitalises the vendor segment.
        XCTAssertEqual(detector.attribute(identifier: "com.WAVESAUDIO.Thing", path: "/x")?.vendor, .waves)
        XCTAssertEqual(detector.attribute(identifier: "COM.ARTURIA.Thing", path: "/x")?.vendor, .arturia)
    }

    func testUnknownVendorReturnsNil() {
        XCTAssertNil(detector.attribute(identifier: "com.valhalla.ValhallaRoom", path: "/Library/Audio/Plug-Ins/VST3/X.vst3"))
    }

    // MARK: - Path fallback

    func testFallsBackToPathWhenIdentifierIsUnrecognised() {
        let result = detector.attribute(
            identifier: "com.example.unknown",
            path: "/Applications/Waves/Plug-Ins V16/Brauer Motion.bundle"
        )
        XCTAssertEqual(result?.vendor, .waves)
        XCTAssertEqual(result?.matchedIdentifier, false)
    }

    func testPathFallbackForContentVendors() {
        XCTAssertEqual(
            detector.attribute(path: "/Library/Application Support/Crow Hill/VAULTS-LOFI-STRINGS/x.blob"),
            .crowHill
        )
        XCTAssertEqual(
            detector.attribute(path: "/Library/Application Support/UVISoundBanks/UVI Starter.ufs"),
            .uvi
        )
    }

    func testStandardPluginPathDoesNotAttribute() {
        XCTAssertNil(detector.attribute(path: "/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3"))
    }

    // MARK: - Vendor capability flags

    func testILokLicensedVendorsDoNotRequireTheirManager() {
        // Softube and UVI license through iLok, so the manager is removable.
        XCTAssertFalse(VendorID.softube.requiresManagerAfterInstall)
        XCTAssertFalse(VendorID.uvi.requiresManagerAfterInstall)
    }

    func testContentVendorsRequireManagerAndFlagExternalContent() {
        for vendor in [VendorID.crowHill, .spitfire, .eightDio] {
            XCTAssertTrue(vendor.requiresManagerAfterInstall)
            XCTAssertTrue(vendor.hasExternalContent)
        }
    }

    func testContentVendorsAreNotInstallableByPluginizer() {
        for vendor in [VendorID.crowHill, .spitfire, .eightDio] {
            XCTAssertEqual(vendor.installSupport, .notSupported)
        }
        XCTAssertEqual(VendorID.waves.installSupport, .adoptOnly)
    }

    func testCatalogDrivenVendorsAreInstallable() {
        for vendor in [VendorID.ujam, .arturia, .softube] {
            XCTAssertEqual(vendor.installSupport, .catalogDriven)
            XCTAssertTrue(vendor.installSupport.isSupported)
        }
    }

    // MARK: - Manager detection

    func testDetectManagersFindsInstalledAppsByBundleIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Detect-\(UUID().uuidString)")
        let app = root.appending(path: "Some Renamed App.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            // Real bundle ID, verified from /Applications/Softube Central.app.
            "CFBundleIdentifier": "org.softube.com.softubecentral",
            "CFBundleShortVersionString": "3.4.1",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appending(path: "Info.plist"))

        defer { try? FileManager.default.removeItem(at: root) }

        let found = VendorDetector(applicationsDirectories: [root]).detectManagers()

        // Detected by identifier, not by the (deliberately wrong) folder name.
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.vendor, .softube)
        XCTAssertEqual(found.first?.version, "3.4.1")
    }

    /// Vendors install below /Applications: Arturia puts its Software Center inside
    /// /Applications/Arturia/. Detection must recurse, not just scan the top level.
    func testDetectManagersFindsAppNestedInVendorFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Nested-\(UUID().uuidString)")
        let app = root.appending(path: "Arturia/Arturia Software Center.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.Arturia.ArturiaSoftwareCenter",
            "CFBundleShortVersionString": "2.13.0",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: app.appending(path: "Info.plist"))

        let found = VendorDetector(applicationsDirectories: [root]).detectManagers()

        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.vendor, .arturia)
        XCTAssertEqual(found.first?.version, "2.13.0")
    }
}
