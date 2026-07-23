import XCTest
import PluginFileManager
@testable import PluginRegistry

final class PluginRegistryResolverTests: XCTestCase {

    // MARK: - identifierRoot

    func testIdentifierRoot_stripsVST3Suffix() {
        XCTAssertEqual(identifierRoot(from: "com.valhalla.ValhallaRoom.vst3"),
                       "com.valhalla.ValhallaRoom")
    }

    func testIdentifierRoot_stripsAUSuffix() {
        XCTAssertEqual(identifierRoot(from: "com.valhalla.ValhallaRoom.au"),
                       "com.valhalla.ValhallaRoom")
    }

    func testIdentifierRoot_stripsCLAPSuffix() {
        XCTAssertEqual(identifierRoot(from: "com.u-he.Diva.clap"),
                       "com.u-he.Diva")
    }

    func testIdentifierRoot_returnsIdenticalWhenNoSuffix() {
        XCTAssertEqual(identifierRoot(from: "com.izotope.rx10"),
                       "com.izotope.rx10")
    }

    func testIdentifierRoot_stripsVST() {
        XCTAssertEqual(identifierRoot(from: "com.audio-something.OldPlugin.vst"),
                       "com.audio-something.OldPlugin")
    }

    // MARK: - normalizedDisplayName

    func testNormalizedDisplayName_stripsVST3() {
        XCTAssertEqual(normalizedDisplayName("ValhallaRoom (VST3)"), "ValhallaRoom")
    }

    func testNormalizedDisplayName_stripsAU() {
        XCTAssertEqual(normalizedDisplayName("Diva (AU)"), "Diva")
    }

    func testNormalizedDisplayName_stripsCLAP() {
        XCTAssertEqual(normalizedDisplayName("PhasePlant (CLAP)"), "PhasePlant")
    }

    func testNormalizedDisplayName_noChangeWhenNoSuffix() {
        XCTAssertEqual(normalizedDisplayName("ValhallaRoom"), "ValhallaRoom")
    }

    func testNormalizedDisplayName_caseInsensitive() {
        XCTAssertEqual(normalizedDisplayName("Diva (vst3)"), "Diva")
        XCTAssertEqual(normalizedDisplayName("Diva (Au)"), "Diva")
        XCTAssertEqual(normalizedDisplayName("Diva (clap)"), "Diva")
    }

    // MARK: - resolve

    func testResolve_groupsMultiFormatVariants() {
        let plugins = [
            makePlugin(name: "ValhallaRoom", identifier: "com.valhalla.ValhallaRoom.vst3", format: .vst3),
            makePlugin(name: "ValhallaRoom", identifier: "com.valhalla.ValhallaRoom.au", format: .au),
            makePlugin(name: "ValhallaRoom", identifier: "com.valhalla.ValhallaRoom.clap", format: .clap),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.count, 1)
        XCTAssertEqual(families[0].name, "ValhallaRoom")
        XCTAssertEqual(families[0].identifierRoot, "com.valhalla.ValhallaRoom")
        XCTAssertEqual(families[0].variants.count, 3)
        XCTAssertEqual(families[0].availableFormats, [.vst3, .au, .clap])
    }

    func testResolve_separatesDifferentPlugins() {
        let plugins = [
            makePlugin(name: "ValhallaRoom", identifier: "com.valhalla.ValhallaRoom.vst3", format: .vst3),
            makePlugin(name: "Diva", identifier: "com.u-he.Diva.vst3", format: .vst3),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.count, 2)
        XCTAssertEqual(families[0].name, "Diva")
        XCTAssertEqual(families[1].name, "ValhallaRoom")
    }

    func testResolve_handlesSingleFormatPlugin() {
        let plugins = [
            makePlugin(name: "RX 10", identifier: "com.izotope.rx10", format: .vst3),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.count, 1)
        XCTAssertEqual(families[0].variants.count, 1)
    }

    func testResolve_matchesByNameAndIdentifierRoot() {
        // Two plugins with same name but different identifier roots → separate families
        let plugins = [
            makePlugin(name: "Compressor", identifier: "com.izotope.Compressor.vst3", format: .vst3),
            makePlugin(name: "Compressor", identifier: "com.waves.Compressor.au", format: .au),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.count, 2)
    }

    func testResolve_sortsLexicographically() {
        let plugins = [
            makePlugin(name: "Zebra", identifier: "com.u-he.Zebra.vst3", format: .vst3),
            makePlugin(name: "Diva", identifier: "com.u-he.Diva.vst3", format: .vst3),
            makePlugin(name: "Arturia", identifier: "com.arturia.Arturia.vst3", format: .vst3),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.map(\.name), ["Arturia", "Diva", "Zebra"])
    }

    func testResolve_treatsFormatHintsInNameAsSamePlugin() {
        let plugins = [
            makePlugin(name: "ValhallaRoom (VST3)", identifier: "com.valhalla.ValhallaRoom.vst3", format: .vst3),
            makePlugin(name: "ValhallaRoom (AU)", identifier: "com.valhalla.ValhallaRoom.au", format: .au),
        ]

        let resolver = PluginRegistryResolver()
        let families = resolver.resolve(plugins)

        XCTAssertEqual(families.count, 1)
        XCTAssertEqual(families[0].variants.count, 2)
    }

    // MARK: - PluginFamily.isFullyEnabled

    func testIsFullyEnabled_allVariantsEnabled() {
        let family = PluginFamily(
            name: "Test",
            identifierRoot: "com.test",
            variants: [
                makePlugin(name: "Test", identifier: "com.test.vst3", format: .vst3, unusedPath: nil),
                makePlugin(name: "Test", identifier: "com.test.au", format: .au, unusedPath: nil),
            ]
        )
        XCTAssertTrue(family.isFullyEnabled)
        XCTAssertTrue(family.enabledVariants.count == 2)
        XCTAssertTrue(family.disabledVariants.isEmpty)
    }

    func testIsFullyEnabled_oneVariantDisabled() {
        let family = PluginFamily(
            name: "Test",
            identifierRoot: "com.test",
            variants: [
                makePlugin(name: "Test", identifier: "com.test.vst3", format: .vst3, unusedPath: nil),
                makePlugin(name: "Test", identifier: "com.test.au", format: .au, unusedPath: "/Unused/Test.component"),
            ]
        )
        XCTAssertFalse(family.isFullyEnabled)
        XCTAssertEqual(family.disabledVariants.count, 1)
        XCTAssertEqual(family.enabledVariants.count, 1)
    }

    // MARK: - Helpers

    private func makePlugin(
        name: String,
        identifier: String,
        format: PluginFormat,
        unusedPath: String? = nil
    ) -> ScannedPlugin {
        let info = PluginInfo(
            name: name,
            identifier: identifier,
            version: "1.0.0",
            format: format,
            path: "/Library/Audio/Plug-Ins/\(format.rawValue)/\(name).\(bundleExt(for: format))"
        )
        return ScannedPlugin(info: info, unusedPath: unusedPath)
    }

    private func bundleExt(for format: PluginFormat) -> String {
        switch format {
        case .vst3: return "vst3"
        case .au:   return "component"
        case .clap: return "clap"
        case .waves: return "bundle"
        }
    }
}
