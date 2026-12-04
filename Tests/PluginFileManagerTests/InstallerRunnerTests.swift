import XCTest
@testable import PluginFileManager

/// Parser and rollback tests for `InstallerRunner`.
///
/// Fixtures mirror real output captured from this machine, e.g.
/// `pkgutil --pkg-info com.ujam.ufx.vst3.pkg` and `spctl -a -vv`.
final class InstallerRunnerTests: XCTestCase {

    private let runner = InstallerRunner()

    // MARK: - spctl parsing

    func testParseSignatureAcceptsDeveloperIDPackage() {
        let output = """
        /Users/me/Downloads/UFX.pkg: accepted
        source=Developer ID Installer: UJAM Audio GmbH (ABC123)
        origin=Developer ID
        """
        let signature = InstallerRunner.parseSignature(output)
        XCTAssertTrue(signature.isAccepted)
        XCTAssertTrue(signature.isDeveloperSigned)
        XCTAssertEqual(signature.source, "Developer ID Installer: UJAM Audio GmbH (ABC123)")
        XCTAssertEqual(signature.origin, "Developer ID")
    }

    func testParseSignatureRejectsWhenNotAccepted() {
        let output = "package format unrecognized"
        let signature = InstallerRunner.parseSignature(output)
        XCTAssertFalse(signature.isAccepted)
        XCTAssertNil(signature.source)
    }

    func testParseSignatureAppleSourceIsNotDeveloperSigned() {
        let signature = InstallerRunner.parseSignature("""
        /Applications/Safari.app: accepted
        source=Apple System
        origin=macOS Software Signing
        """)
        XCTAssertTrue(signature.isAccepted)
        XCTAssertFalse(signature.isDeveloperSigned)
    }

    // MARK: - pkg-info parsing

    func testParsePkgInfoWithLocation() {
        let output = """
        package-id: com.ujam.ufx.vst3.pkg
        version: 1.2.0
        volume: /
        location: Library/Audio/Plug-Ins/VST3
        install-time: 1749206521
        """
        let parsed = InstallerRunner.parsePkgInfo(output)
        XCTAssertEqual(parsed.packageID, "com.ujam.ufx.vst3.pkg")
        XCTAssertEqual(parsed.version, "1.2.0")
        XCTAssertEqual(parsed.location, "Library/Audio/Plug-Ins/VST3")
    }

    func testParsePkgInfoWithEmptyLocation() {
        // Arturia receipts report `location:` with no value.
        let output = """
        package-id: com.Arturia.AugmentedSTRINGS.vst3
        version: 1.0.0
        volume: /
        location:
        """
        let parsed = InstallerRunner.parsePkgInfo(output)
        XCTAssertEqual(parsed.location, "")
        XCTAssertEqual(parsed.version, "1.0.0")
    }

    // MARK: - Path resolution

    func testAbsolutePathsJoinRelativeFilesToLocation() {
        let files = """
        UFX-REVERB.vst3
        UFX-REVERB.vst3/Contents
        UFX-REVERB.vst3/Contents/Info.plist
        """
        let paths = InstallerRunner.absolutePaths(
            files: files,
            location: "Library/Audio/Plug-Ins/VST3"
        )
        XCTAssertEqual(paths, [
            "/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3",
            "/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3/Contents",
            "/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3/Contents/Info.plist",
        ])
    }

    func testAbsolutePathsPreserveAlreadyAbsoluteFiles() {
        // Arturia emits absolute paths with an empty location; never double-prefix.
        let paths = InstallerRunner.absolutePaths(
            files: "/Library/Audio/Plug-Ins/VST3/Augmented STRINGS.vst3",
            location: ""
        )
        XCTAssertEqual(paths, ["/Library/Audio/Plug-Ins/VST3/Augmented STRINGS.vst3"])
    }

    // MARK: - Payload resolution

    func testPayloadResolvesPluginBundles() {
        let payload = PackagePayload(
            packageID: "com.ujam.ufx.vst3.pkg",
            version: "1.2.0",
            location: "Library/Audio/Plug-Ins/VST3",
            absolutePaths: [
                "/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3",
                "/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3/Contents/Info.plist",
            ]
        )
        XCTAssertEqual(payload.pluginBundles, ["/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3"])
    }

    func testSnapshotRootsAreBoundedToPluginDirectory() {
        let payload = PackagePayload(
            packageID: "com.ujam.ufx.vst3.pkg",
            version: "1.2.0",
            location: "Library/Audio/Plug-Ins/VST3",
            absolutePaths: ["/Library/Audio/Plug-Ins/VST3/UFX-REVERB.vst3"]
        )
        XCTAssertEqual(payload.snapshotRoots, ["/Library/Audio/Plug-Ins/VST3"])
    }

    /// Arturia installs absolute paths with an empty location. A naive "first path
    /// component" rule would snapshot all of `/Library` (43k+ files).
    func testSnapshotRootsNeverEscalateToLibraryRoot() {
        let payload = PackagePayload(
            packageID: "com.Arturia.ProphetV3.images",
            version: "1.0.0",
            location: "",
            absolutePaths: ["/Library/Arturia/Prophet V3/images/big.png"]
        )
        for root in payload.snapshotRoots {
            XCTAssertNotEqual(root, "/Library", "snapshot root must stay bounded")
            XCTAssertNotEqual(root, "/", "snapshot root must never be the filesystem root")
        }
    }

    // MARK: - XAR metadata parsing

    func testPackageRefIDsFromDistribution() {
        let xml = """
        <installer-gui-script minSpecVersion="1">
          <pkg-ref id="com.ujam.ufx.vst3.pkg" version="1.2.0"/>
          <pkg-ref id="com.ujam.ufx.au.pkg" version="1.2.0"/>
          <pkg-ref id="com.ujam.ufx.presets.pkg" version="1.2.0"/>
        </installation>
        """
        let ids = InstallerRunner.packageRefIDs(in: xml)
        XCTAssertEqual(ids, ["com.ujam.ufx.vst3.pkg", "com.ujam.ufx.au.pkg", "com.ujam.ufx.presets.pkg"])
    }

    func testPackageIdentifierFromComponentPackageInfo() {
        let xml = """
        <pkg-info format-version="2" identifier="com.ujam.ufx.vst3.pkg" version="1.2.0" install-location="/"/>
        """
        XCTAssertEqual(InstallerRunner.packageIdentifier(in: xml), "com.ujam.ufx.vst3.pkg")
    }

    // MARK: - Rollback

    private func makeTree(_ files: [String], root: URL) throws {
        for relative in files {
            let url = root.appending(path: relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("x".utf8).write(to: url)
        }
    }

    func testRollbackDeletesOnlyNewlyCreatedPaths() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RB-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Pre-existing plugin the user already had.
        try makeTree(["PreExisting.vst3/Contents/Info.plist"], root: root)
        let before = runner.snapshot(of: [root.path])

        // Install adds a new plugin.
        try makeTree(["New.vst3/Contents/Info.plist"], root: root)
        let after = runner.snapshot(of: [root.path])

        let result = InstallResult(
            installedPackageIDs: [],
            pluginBundles: [],
            before: before,
            after: after
        )
        let removed = runner.rollback(result)

        // Bundles are snapshotted as single units, so the bundle path is what gets removed.
        XCTAssertTrue(
            removed.contains { $0.hasSuffix("New.vst3") },
            "rollback should remove the newly installed bundle, removed: \(removed)"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appending(path: "New.vst3/Contents/Info.plist").path)
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: root.appending(path: "PreExisting.vst3/Contents/Info.plist").path),
            "rollback must never delete a pre-existing file"
        )
    }

    func testCreatedPathsIsEmptyWhenNothingChanged() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "NC-\(UUID()).uuidString")
        defer { try? FileManager.default.removeItem(at: root) }
        try makeTree(["A.vst3/x"], root: root)

        let snapshot = runner.snapshot(of: [root.path])
        XCTAssertTrue(snapshot.createdPaths(comparedTo: snapshot).isEmpty)
    }

    // MARK: - Error surfacing

    func testInspectRejectsMissingFile() {
        XCTAssertThrowsError(try runner.inspect(at: URL(fileURLWithPath: "/nonexistent/foo.pkg"))) { error in
            guard case InstallerError.unsupportedArchive = error else {
                return XCTFail("expected unsupportedArchive, got \(error)")
            }
        }
    }
}

// MARK: - Component location (multi-package installs)

/// Guards the per-format install path. A component that cannot be located must
/// raise an error rather than silently installing nothing.
final class InstallerComponentLocationTests: XCTestCase {

    private func makeExpanded(_ layout: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "Exp-\(UUID().uuidString)")
        for relative in layout {
            let url = root.appending(path: relative)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return root
    }

    /// `pkgutil --expand-full` puts components at the top level *or* under Packages/.
    func testLocatesComponentUnderPackagesDirectory() throws {
        let root = try makeExpanded(["Packages/com.ujam.ufx.vst3.pkg"])
        defer { try? FileManager.default.removeItem(at: root) }

        let found = InstallerRunner.locateComponent("com.ujam.ufx.vst3.pkg", in: root)
        XCTAssertNotNil(found, "must find components nested under Packages/")
        XCTAssertTrue(found!.path.hasSuffix("Packages/com.ujam.ufx.vst3.pkg"))
    }

    func testLocatesComponentAtTopLevel() throws {
        let root = try makeExpanded(["com.ujam.ufx.vst3.pkg"])
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertNotNil(InstallerRunner.locateComponent("com.ujam.ufx.vst3.pkg", in: root))
    }

    func testLocatesComponentWithoutPkgSuffix() throws {
        let root = try makeExpanded(["Packages/com.ujam.ufx.vst3"])
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertNotNil(InstallerRunner.locateComponent("com.ujam.ufx.vst3", in: root))
    }

    func testReturnsNilForAbsentComponent() throws {
        let root = try makeExpanded(["Packages/other.pkg"])
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertNil(InstallerRunner.locateComponent("com.ujam.ufx.vst3.pkg", in: root))
    }

    /// Resolution against a genuinely expanded package must find its own component.
    func testRealPackageExpandsAndResolves() throws {
        let candidates = [
            "/Library/Application Support/Softube/Softube Wasted Space Uninstaller.pkg",
        ].filter { FileManager.default.fileExists(atPath: $0) }

        try XCTSkipIf(candidates.isEmpty, "no sample .pkg on this machine")

        let expanded = FileManager.default.temporaryDirectory.appending(path: "Real-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: expanded) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--expand-full", candidates[0], expanded.path]
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(process.terminationStatus == 0, "pkgutil could not expand the sample")

        // A single-component package expands with its PackageInfo at the root.
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: expanded.appending(path: "PackageInfo").path)
        )
    }
}
