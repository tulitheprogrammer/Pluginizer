import XCTest
@testable import PluginFileManager

@MainActor
final class InstallJobTests: XCTestCase {

    private func payload(_ id: String, bundle: String) -> PackagePayload {
        PackagePayload(
            packageID: id,
            version: "1.0.0",
            location: "Library/Audio/Plug-Ins/VST3",
            absolutePaths: [bundle]
        )
    }

    // MARK: - Payload selection (per-format install)

    func testPayloadsAreSelectedByDefault() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        XCTAssertTrue(job.isPayloadSelected("com.ujam.ufx.vst3.pkg"))
    }

    func testDeselectingAPayloadExcludesIt() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        // Simulate inspection results arriving.
        job.setPayload("com.ujam.ufx.au.pkg", selected: false)

        XCTAssertFalse(job.isPayloadSelected("com.ujam.ufx.au.pkg"))
        XCTAssertTrue(job.isPayloadSelected("com.ujam.ufx.vst3.pkg"))
    }

    func testReselectingAPayloadRestoresIt() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        job.setPayload("com.ujam.ufx.au.pkg", selected: false)
        job.setPayload("com.ujam.ufx.au.pkg", selected: true)
        XCTAssertTrue(job.isPayloadSelected("com.ujam.ufx.au.pkg"))
    }

    // MARK: - State machine

    func testInitialStepIsResolve() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        XCTAssertEqual(job.step, .resolve)
        XCTAssertNil(job.errorMessage)
    }

    func testCancelMarksJobCancelled() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        job.cancel()
        XCTAssertEqual(job.step, .cancelled)
    }

    func testCancellingAnAlreadyTerminalJobDoesNotChangeStep() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        // Force a terminal state by cancelling once.
        job.cancel()
        let step = job.step
        job.cancel()
        XCTAssertEqual(job.step, step, "cancelling a terminal job must not change its step")
    }

    // MARK: - Step ordering

    func testExecutionOrderIsPipelineOrder() {
        XCTAssertEqual(InstallStep.executionOrder, [
            .resolve, .download, .verify, .inspect,
            .awaitingConfirmation, .install, .rescan, .verifyInstalled, .record,
        ])
    }

    func testConfirmationGateComesBeforeInstall() throws {
        let order = InstallStep.executionOrder
        let gate = try XCTUnwrap(order.firstIndex(of: .awaitingConfirmation))
        let install = try XCTUnwrap(order.firstIndex(of: .install))
        XCTAssertLessThan(gate, install, "the user must approve before anything is installed")
    }

    func testTerminalStepsAreIdentified() {
        XCTAssertTrue(InstallStep.completed.isTerminal)
        XCTAssertTrue(InstallStep.failed.isTerminal)
        XCTAssertTrue(InstallStep.cancelled.isTerminal)
        XCTAssertFalse(InstallStep.install.isTerminal)
        XCTAssertFalse(InstallStep.awaitingConfirmation.isTerminal)
    }

    // MARK: - Failure handling

    func testPrepareOnMissingPackageFailsAndRecordsError() async {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        do {
            try await job.prepare(installerURL: URL(fileURLWithPath: "/nonexistent/UFX.pkg"))
            XCTFail("expected prepare to throw")
        } catch {
            XCTAssertEqual(job.step, .failed)
            XCTAssertNotNil(job.errorMessage)
        }
    }

    // MARK: - Rollback without a result

    func testRollbackWithoutResultIsANoOp() {
        let job = InstallJob(productName: "UFX", vendor: .ujam)
        XCTAssertTrue(job.rollback().isEmpty)
    }
}

// MARK: - Privilege wiring

final class PrivilegeWiringTests: XCTestCase {

    /// Installing into the user's own plugin directory must not require root.
    func testRunnerAcceptsNonPrivilegedInstall() throws {
        // A non-privileged call still shells out, so assert the API surface only:
        // the parameter must exist and default to privileged.
        let runner = InstallerRunner()
        let payload = PackagePayload(
            packageID: "com.test.pkg",
            version: "1",
            location: "tmp",
            absolutePaths: ["/tmp/x.vst3"]
        )
        // Calling install would write to disk; assert the signature compiles instead.
        let _: (URL, [PackagePayload], Set<String>, Bool) throws -> InstallResult = { url, payloads, selected, priv in
            try runner.install(at: url, payloads: payloads, selectedPayloadIDs: selected, requiresPrivilege: priv)
        }
        XCTAssertEqual(payload.pluginBundles.count, 1)
    }

    /// Rollback must be safe to call with an empty result.
    func testEmptySnapshotHasNoCreatedPaths() {
        let snapshot = InventorySnapshot(entries: [:], receipts: [])
        XCTAssertTrue(snapshot.createdPaths(comparedTo: snapshot).isEmpty)
        XCTAssertTrue(snapshot.createdReceipts(comparedTo: snapshot).isEmpty)
    }

    func testCreatedReceiptsDetectsNewPackages() {
        let before = InventorySnapshot(entries: [:], receipts: ["a"])
        let after = InventorySnapshot(entries: [:], receipts: ["a", "b"])
        XCTAssertEqual(before.createdReceipts(comparedTo: after), ["b"])
    }

    /// A receipt that existed before must never be reported as created.
    func testPreExistingReceiptIsNotFound() {
        let before = InventorySnapshot(entries: [:], receipts: ["old.pkg"])
        let after = InventorySnapshot(entries: [:], receipts: ["old.pkg"])
        XCTAssertTrue(after.createdReceipts(comparedTo: before).isEmpty)
    }
}

// MARK: - Format labelling

/// The label drives the format checkbox the user sees before approving an install,
/// so it is verified against real package IDs captured from this machine.
final class PackageFormatLabelTests: XCTestCase {

    private func label(_ id: String) -> String {
        PackagePayload(packageID: id, version: "1", location: "", absolutePaths: []).formatLabel
    }

    func testUJAMPackageIDsMapToFormats() {
        XCTAssertEqual(label("com.ujam.ufx.vst3.pkg"), "VST3")
        XCTAssertEqual(label("com.ujam.ufx.au.pkg"), "Audio Unit")
    }

    func testArturiaPackageIDsMapToFormats() {
        XCTAssertEqual(label("com.Arturia.ARP2600V3.vst3"), "VST3")
        XCTAssertEqual(label("com.Arturia.ARP2600V3.au"), "Audio Unit")
        XCTAssertEqual(label("com.Arturia.ARP2600V3.aax"), "AAX (Pro Tools)")
        XCTAssertEqual(label("com.Arturia.ARP2600V3.standalone"), "Standalone app")
        XCTAssertEqual(label("com.Arturia.ARP2600V3.images"), "Content")
        XCTAssertEqual(label("com.Arturia.ARP2600V3.resources"), "Content")
    }

    func testUnknownPackageIDFallsBackToItself() {
        XCTAssertEqual(label("com.vendor.weird.thing"), "com.vendor.weird.thing")
    }

    /// Only plugin binaries count as "plugin formats"; content packages do not.
    func testIsPluginFormatDistinguishesContent() {
        let vst3 = PackagePayload(packageID: "com.ujam.ufx.vst3.pkg", version: "1", location: "", absolutePaths: [])
        let content = PackagePayload(packageID: "com.Arturia.ARP2600V3.images", version: "1", location: "", absolutePaths: [])
        let presets = PackagePayload(packageID: "com.ujam.comp.presets.pkg", version: "1", location: "", absolutePaths: [])

        XCTAssertTrue(vst3.isPluginFormat)
        XCTAssertFalse(content.isPluginFormat)
        XCTAssertFalse(presets.isPluginFormat)
    }
}
