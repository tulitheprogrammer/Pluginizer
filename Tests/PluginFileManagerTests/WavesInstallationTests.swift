import XCTest
@testable import PluginFileManager

// @lat: [[vendor#Waves Bundle Handler]]
final class WavesInstallationTests: XCTestCase {

    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appending(path: "WavesTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func makeBundle(_ relativePath: String, identifier: String? = nil, version: String? = nil) throws {
        let bundle = root.appending(path: relativePath)
        try fm.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)

        guard identifier != nil || version != nil else { return }
        var plist: [String: String] = [:]
        if let identifier {
            plist["CFBundleIdentifier"] = identifier
            plist["CFBundleName"] = bundle.deletingPathExtension().lastPathComponent
        }
        if let version { plist["CFBundleShortVersionString"] = version }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: bundle.appending(path: "Contents/Info.plist"))
    }

    // MARK: - Modern layout (bundles directly under Plug-Ins V{n})

    func testBundles_findsTopLevelBundlesInModernLayout() throws {
        try makeBundle("Plug-Ins V16/Brauer Motion.bundle")
        try makeBundle("Plug-Ins V16/NX.bundle")

        let found = WavesInstallation.bundles(in: root.appending(path: "Plug-Ins V16"))
            .map(\.lastPathComponent)
            .sorted()

        XCTAssertEqual(found, ["Brauer Motion.bundle", "NX.bundle"])
    }

    func testBundles_ignoresFrameworksAndNonBundles() throws {
        try makeBundle("Plug-Ins V16/Enigma.bundle")
        try fm.createDirectory(
            at: root.appending(path: "Plug-Ins V16/WavesLib1_16.7.33.framework"),
            withIntermediateDirectories: true
        )

        let found = WavesInstallation.bundles(in: root.appending(path: "Plug-Ins V16"))
        XCTAssertEqual(found.map(\.lastPathComponent), ["Enigma.bundle"])
    }

    // MARK: - Legacy nested layout

    func testBundles_probesNestedLayoutForOldVersions() throws {
        try makeBundle("Plug-Ins V9/vst3/Legacy.vst3.bundle")
        try makeBundle("Plug-Ins V9/audiounits/Legacy.bundle")

        let found = WavesInstallation.bundles(in: root.appending(path: "Plug-Ins V9"))
        XCTAssertEqual(found.count, 2)
    }

    func testBundles_doesNotProbeNestedLayoutForModernVersions() throws {
        // A stray nested directory on a modern install must not cause double-reporting.
        try makeBundle("Plug-Ins V16/vst3/Stray.bundle")

        let found = WavesInstallation.bundles(in: root.appending(path: "Plug-Ins V16"))
        XCTAssertTrue(found.isEmpty)
    }

    // MARK: - Metadata

    func testReadInfoPlist_returnsRealWavesIdentifierAndVersion() throws {
        try makeBundle(
            "Plug-Ins V16/Brauer Motion.bundle",
            identifier: "com.WavesAudio.Brauer Motion.16.7.33",
            version: "16.7.33"
        )

        let plist = WavesInstallation.readInfoPlist(
            in: root.appending(path: "Plug-Ins V16/Brauer Motion.bundle")
        )

        XCTAssertEqual(plist?["CFBundleIdentifier"] as? String, "com.WavesAudio.Brauer Motion.16.7.33")
        XCTAssertEqual(plist?["CFBundleShortVersionString"] as? String, "16.7.33")
    }

    func testReadInfoPlist_returnsNilWhenBundleHasNoPlist() throws {
        try makeBundle("Plug-Ins V16/NoMeta.bundle")
        let plist = WavesInstallation.readInfoPlist(in: root.appending(path: "Plug-Ins V16/NoMeta.bundle"))
        XCTAssertNil(plist)
    }
}
