import XCTest
@testable import PluginFileManager
@testable import PluginRegistry

final class ManagedPluginStoreTests: XCTestCase {

    private let store = ManagedPluginStore(storageDirectory: FileManager.default.temporaryDirectory)
    private let detector = VendorDetector()

    private func plugin(
        name: String,
        identifier: String,
        format: PluginFormat,
        version: String = "1.0.0",
        path: String? = nil
    ) -> ScannedPlugin {
        ScannedPlugin(
            info: PluginInfo(
                name: name,
                identifier: identifier,
                version: version,
                format: format,
                path: path ?? "/Library/Audio/Plug-Ins/VST3/\(name).vst3"
            ),
            unusedPath: nil
        )
    }

    // MARK: - Planning

    func testPlanIncludesOnlyTheRequestedVendor() {
        let plugins = [
            plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3),
            plugin(name: "Pigments", identifier: "com.Arturia.Pigments", format: .vst3),
            plugin(name: "Ozone", identifier: "com.izotope.VST3.OZONE", format: .vst3),
        ]

        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: [])

        XCTAssertEqual(plan.additions.count, 1)
        XCTAssertEqual(plan.additions.first?.vendor, .ujam)
        XCTAssertEqual(plan.additions.first?.identifierRoot, "com.ujam.ufx")
    }

    func testPlanRecordsVendorManagerProvenance() {
        let plugins = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3)]
        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: [])

        XCTAssertEqual(plan.additions.first?.provenance, .vendorManager)
    }

    func testEveryFormatOfAFamilyIsAdoptedSeparately() {
        let plugins = [
            plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3),
            plugin(name: "UFX", identifier: "com.ujam.ufx", format: .au, path: "/Library/Audio/Plug-Ins/Components/UFX.component"),
        ]

        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: [])

        // Same identifierRoot, different format → two distinct managed records.
        XCTAssertEqual(plan.additions.count, 2)
        XCTAssertEqual(Set(plan.additions.map(\.identifierRoot)), ["com.ujam.ufx"])
        XCTAssertEqual(Set(plan.additions.map(\.format)), [.vst3, .au])
    }

    /// The central guarantee: adoption is a bookkeeping operation.
    func testPlanIsPureAndReportsUnattributedPlugins() {
        let plugins = [
            plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3),
            plugin(name: "Valhalla", identifier: "com.valhalla.ValhallaRoom", format: .vst3),
        ]

        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: [])

        XCTAssertEqual(plan.additions.count, 1)
        XCTAssertEqual(plan.unattributed.count, 1)
        XCTAssertEqual(plan.unattributed.first?.info.name, "Valhalla")
    }

    // MARK: - Idempotency

    func testReplanningAnAlreadyAdoptedPluginIsANoOp() {
        let plugins = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3)]

        let first = store.planAdoption(of: plugins, vendor: .ujam, existing: [])
        XCTAssertFalse(first.isNoOp)

        let applied = first.additions
        let second = store.planAdoption(of: plugins, vendor: .ujam, existing: applied)

        XCTAssertTrue(second.isNoOp, "adopting twice must produce no changes")
        XCTAssertEqual(second.unchanged.count, 1)
    }

    func testReplanningPreservesOriginalAdoptionDate() {
        let plugins = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3)]
        let adoptedAt = Date(timeIntervalSince1970: 1_000_000)

        let existing = [ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager,
            adoptedAt: adoptedAt
        )]

        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: existing)
        XCTAssertEqual(plan.unchanged.first?.adoptedAt, adoptedAt)
    }

    func testVersionChangeIsReportedAsAnUpdate() {
        let plugins = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3, version: "2.0.0")]
        let existing = [ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager
        )]

        let plan = store.planAdoption(of: plugins, vendor: .ujam, existing: existing)
        XCTAssertEqual(plan.additions.first?.installedVersion, "2.0.0")
        XCTAssertEqual(plan.additions.first?.provenance, .vendorManager, "provenance must survive a version bump")
    }

    // MARK: - Staleness (vendor manager fought back)

    func testStaleRecordsDetectVendorReinstall() {
        let records = [ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager
        )]

        let current = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3, version: "2.0.0")]
        XCTAssertEqual(store.staleRecords(in: records, currentPlugins: current).count, 1)

        let matching = [plugin(name: "UFX", identifier: "com.ujam.ufx", format: .vst3, version: "1.0.0")]
        XCTAssertTrue(store.staleRecords(in: records, currentPlugins: matching).isEmpty)
    }

    func testMissingPluginIsStale() {
        let records = [ManagedPlugin(
            identifierRoot: "com.ujam.gone",
            identifier: "com.ujam.gone",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/Library/Audio/Plug-Ins/VST3/Gone.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager
        )]
        XCTAssertEqual(store.staleRecords(in: records, currentPlugins: []).count, 1)
    }

    // MARK: - Persistence

    func testSaveAndLoadRoundTrips() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MPS-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let scoped = ManagedPluginStore(storageDirectory: directory)
        let record = ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
            installedVersion: "1.2.3",
            provenance: .pluginizerInstall
        )

        try scoped.save([record])
        let loaded = try scoped.load()

        XCTAssertEqual(loaded, [record])
    }

    func testLoadReturnsEmptyWhenFileAbsent() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Empty-\(UUID().uuidString)")
        XCTAssertEqual(try ManagedPluginStore(storageDirectory: directory).load(), [])
    }

    func testApplyMergesWithoutDroppingExistingRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Apply-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let scoped = ManagedPluginStore(storageDirectory: directory)
        let existing = ManagedPlugin(
            identifierRoot: "com.Arturia.Pigments",
            identifier: "com.Arturia.Pigments",
            vendor: .arturia,
            format: .vst3,
            installedPath: "/x/Pigments.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager
        )
        let incoming = ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/x/UFX.vst3",
            installedVersion: "1.0.0",
            provenance: .vendorManager
        )

        let plan = AdoptionPlan(additions: [incoming], unchanged: [], unattributed: [])
        let merged = try scoped.apply(plan, to: [existing])

        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(try scoped.load().count, 2)
    }

    // MARK: - Queries

    func testPluginsFilteredByVendor() {
        let records = [
            ManagedPlugin(identifierRoot: "a", identifier: "a", vendor: .ujam, format: .vst3, installedPath: "/a", installedVersion: "1", provenance: .vendorManager),
            ManagedPlugin(identifierRoot: "b", identifier: "b", vendor: .arturia, format: .vst3, installedPath: "/b", installedVersion: "1", provenance: .vendorManager),
        ]
        XCTAssertEqual(store.plugins(from: records, vendor: .ujam).count, 1)
    }
}

// MARK: - Integrity Checks

final class ManagedPluginIntegrityTests: XCTestCase {

    private let store = ManagedPluginStore(storageDirectory: FileManager.default.temporaryDirectory)

    private func record(
        root: String = "com.ujam.ufx",
        version: String = "1.0.0",
        path: String = "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
        format: PluginFormat = .vst3
    ) -> ManagedPlugin {
        ManagedPlugin(
            identifierRoot: root,
            identifier: root,
            vendor: .ujam,
            format: format,
            installedPath: path,
            installedVersion: version,
            provenance: .vendorManager
        )
    }

    private func scanned(
        root: String = "com.ujam.ufx",
        version: String = "1.0.0",
        path: String = "/Library/Audio/Plug-Ins/VST3/UFX.vst3",
        format: PluginFormat = .vst3
    ) -> ScannedPlugin {
        ScannedPlugin(
            info: PluginInfo(
                name: "UFX",
                identifier: root,
                version: version,
                format: format,
                path: path
            ),
            unusedPath: nil
        )
    }

    func testMatchingPluginProducesNoFinding() {
        let findings = store.integrityFindings(in: [record()], currentPlugins: [scanned()])
        XCTAssertTrue(findings.isEmpty)
    }

    func testMissingPluginIsReported() {
        let findings = store.integrityFindings(in: [record()], currentPlugins: [])
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.issues, [.missing])
        XCTAssertTrue(findings.first?.issues.first?.isBlocking == true)
    }

    func testVersionChangeIsReportedAsNonBlocking() {
        let findings = store.integrityFindings(
            in: [record(version: "1.0.0")],
            currentPlugins: [scanned(version: "2.0.0")]
        )
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.issues, [.versionChanged(recorded: "1.0.0", onDisk: "2.0.0")])
        XCTAssertFalse(findings.first!.issues[0].isBlocking)
    }

    func testRelocationIsReported() {
        let findings = store.integrityFindings(
            in: [record(path: "/Library/Audio/Plug-Ins/VST3/UFX.vst3")],
            currentPlugins: [scanned(path: "/Volumes/Ext/Plug-Ins/VST3/UFX.vst3")]
        )
        XCTAssertEqual(findings.count, 1)
        guard case .relocated(let from, let to) = findings.first?.issues.first else {
            return XCTFail("expected relocated issue")
        }
        XCTAssertEqual(from, "/Library/Audio/Plug-Ins/VST3/UFX.vst3")
        XCTAssertEqual(to, "/Volumes/Ext/Plug-Ins/VST3/UFX.vst3")
    }

    func testVersionChangeAndRelocationReportedTogether() {
        let findings = store.integrityFindings(
            in: [record(version: "1.0", path: "/a/UFX.vst3")],
            currentPlugins: [scanned(version: "2.0", path: "/b/UFX.vst3")]
        )
        XCTAssertEqual(findings.first?.issues.count, 2)
    }

    /// Reconcile must update path/version but never provenance or adoption date.
    func testReconcilePreservesProvenanceAndAdoptionDate() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Rec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let scoped = ManagedPluginStore(storageDirectory: directory)

        let adoptedAt = Date(timeIntervalSince1970: 500_000)
        let existing = ManagedPlugin(
            identifierRoot: "com.ujam.ufx",
            identifier: "com.ujam.ufx",
            vendor: .ujam,
            format: .vst3,
            installedPath: "/old/UFX.vst3",
            installedVersion: "1.0.0",
            provenance: .pluginizerInstall,
            adoptedAt: adoptedAt
        )

        try scoped.save([existing])

        let current = [scanned(version: "2.0.0", path: "/new/UFX.vst3")]
        let findings = scoped.integrityFindings(in: [existing], currentPlugins: current)
        let reconciled = try scoped.reconcile(findings, in: [existing], currentPlugins: current)

        XCTAssertEqual(reconciled.first?.installedVersion, "2.0.0")
        XCTAssertEqual(reconciled.first?.installedPath, "/new/UFX.vst3")
        XCTAssertEqual(reconciled.first?.provenance, .pluginizerInstall, "reconcile must not rewrite ownership")
        XCTAssertEqual(reconciled.first?.adoptedAt, adoptedAt)
    }

    func testReconcileLeavesMissingRecordsUntouched() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Miss-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let scoped = ManagedPluginStore(storageDirectory: directory)

        let existing = record()
        try scoped.save([existing])

        let findings = scoped.integrityFindings(in: [existing], currentPlugins: [])
        let reconciled = try scoped.reconcile(findings, in: [existing], currentPlugins: [])

        XCTAssertEqual(reconciled, [existing])
    }
}
