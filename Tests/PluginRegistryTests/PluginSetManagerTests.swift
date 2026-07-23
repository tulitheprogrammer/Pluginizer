import XCTest
import PluginFileManager
@testable import PluginRegistry

final class PluginSetManagerTests: XCTestCase {

    private var tempDir: URL!
    private var manager: PluginSetManager!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginSetManagerTests_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        manager = PluginSetManager(storageDirectory: tempDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        manager = nil
        super.tearDown()
    }

    // MARK: - Save / Load

    func testSaveAndLoad() throws {
        let entry = PluginSetEntry(identifier: "com.test.Plugin", format: .vst3, path: "/tmp/Plugin.vst3", enabled: true)
        let profile = PluginSet(name: "TestProfile", entries: [entry])

        try manager.save(profile)
        let loaded = try manager.load(name: "TestProfile")

        XCTAssertNotNil(loaded)
        XCTAssertEqual(loaded?.name, "TestProfile")
        XCTAssertEqual(loaded?.entries.count, 1)
        XCTAssertEqual(loaded?.entries[0].identifier, "com.test.Plugin")
        XCTAssertEqual(loaded?.entries[0].enabled, true)
    }

    func testLoad_nonexistentReturnsNil() throws {
        let loaded = try manager.load(name: "DoesNotExist")
        XCTAssertNil(loaded)
    }

    func testSave_updatesUpdatedAt() throws {
        let entry = PluginSetEntry(identifier: "com.test.Plugin", format: .vst3, path: "/tmp/Plugin.vst3", enabled: true)
        let profile = PluginSet(name: "DatingGame", entries: [entry])
        try manager.save(profile)

        let loaded = try manager.load(name: "DatingGame")
        XCTAssertNotNil(loaded)
        // It should have been updated recently
        let interval = Date().timeIntervalSince(loaded!.updatedAt)
        XCTAssertLessThan(interval, 2, "updatedAt should be very recent")
    }

    // MARK: - List

    func testListProfiles_emptyInitially() throws {
        let names = try manager.listProfiles()
        XCTAssertTrue(names.isEmpty)
    }

    func testListProfiles_returnsSavedNames() throws {
        let p1 = PluginSet(name: "ProfileA", entries: [])
        let p2 = PluginSet(name: "ProfileB", entries: [])
        try manager.save(p1)
        try manager.save(p2)

        let names = try manager.listProfiles()
        XCTAssertEqual(names, ["ProfileA", "ProfileB"])
    }

    // MARK: - Delete

    func testDelete_removesProfile() throws {
        let profile = PluginSet(name: "Temp", entries: [])
        try manager.save(profile)
        XCTAssertNotNil(try manager.load(name: "Temp"))

        try manager.delete(name: "Temp")
        XCTAssertNil(try manager.load(name: "Temp"))
    }

    func testDelete_nonexistentDoesNotThrow() throws {
        try manager.delete(name: "DoesNotExist")
    }

    // MARK: - Create Profile from ScannedPlugins

    func testCreateProfileFromScannedPlugins() {
        let plugins = [
            makePlugin(name: "Active", identifier: "com.test.Active", format: .vst3, unusedPath: nil),
            makePlugin(name: "Inactive", identifier: "com.test.Inactive", format: .au, unusedPath: "/Unused/Inactive.component"),
        ]

        let profile = manager.createProfile(named: "Snapshot", from: plugins)
        XCTAssertEqual(profile.name, "Snapshot")
        XCTAssertEqual(profile.entries.count, 2)

        let active = profile.entries.first { $0.identifier == "com.test.Active" }
        let inactive = profile.entries.first { $0.identifier == "com.test.Inactive" }

        XCTAssertNotNil(active)
        XCTAssertNotNil(inactive)
        XCTAssertEqual(active?.enabled, true)
        XCTAssertEqual(inactive?.enabled, false)
    }

    // MARK: - PluginSetError

    func testPluginSetErrorDescription() {
        let failure = PluginSetError.EntryFailure(
            identifier: "com.test.Fail",
            format: .vst3,
            path: "/tmp/Fail.vst3",
            underlying: CocoaError(.fileNoSuchFile)
        )
        let error = PluginSetError.partialFailure([failure])
        let desc = error.errorDescription ?? ""
        XCTAssertTrue(desc.contains("com.test.Fail"))
        XCTAssertTrue(desc.contains("vst3"))
    }

    // MARK: - Delta

    func testComputeDelta_emptyProfile() throws {
        let profile = PluginSet(name: "Empty", entries: [])
        try manager.save(profile)

        let delta = try manager.computeDelta(named: "Empty")
        XCTAssertNotNil(delta)
        XCTAssertEqual(delta?.totalChanges, 0)
        XCTAssertEqual(delta?.enableCount, 0)
        XCTAssertEqual(delta?.disableCount, 0)
    }

    func testComputeDelta_nonexistentProfileReturnsNil() throws {
        let delta = try manager.computeDelta(named: "Ghost")
        XCTAssertNil(delta)
    }

    func testComputeDeltaFromProfile() throws {
        // For a path that doesn't exist, pluginIsEnabled throws an error.
        // This means computeDelta should throw .partialFailure.
        let entry = PluginSetEntry(identifier: "com.test.Missing", format: .vst3, path: "/tmp/nonexistent.vst3", enabled: true)
        let profile = PluginSet(name: "Bad", entries: [entry])

        XCTAssertThrowsError(try manager.computeDelta(from: profile)) { error in
            guard case PluginSetError.partialFailure(let failures) = error else {
                return XCTFail("Expected .partialFailure, got \(error)")
            }
            XCTAssertEqual(failures.count, 1)
            // When pluginIsEnabled can't find the bundle, it uses the
            // filename (lastPathComponent) as the fallback identifier.
            XCTAssertEqual(failures[0].identifier, "nonexistent.vst3")
        }
    }

    func testApplyByName_convenience() throws {
        let entry = PluginSetEntry(identifier: "com.test.Nonexistent", format: .vst3, path: "/tmp/missing.vst3", enabled: true)
        let profile = PluginSet(name: "ApplyByNameTest", entries: [entry])
        try manager.save(profile)

        XCTAssertThrowsError(try manager.apply(named: "ApplyByNameTest")) { error in
            // Should fail because the bundle doesn't exist (and no DAW guard for the non-DAW case)
            // Actually, it may hit dawIsRunning first on CI, but locally will hit pluginNotFound.
            // We just ensure it doesn't crash and throws something.
            XCTAssertTrue(error is PluginSetError || error is PluginError)
        }
    }

    func testApplyByName_nonexistentProfileThrows() {
        XCTAssertThrowsError(try manager.apply(named: "NeverSaved")) { error in
            XCTAssertTrue(error is CocoaError)
        }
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
