import XCTest
@testable import PluginFileManager
@testable import PluginRegistry

/// Live-machine check for the two Milestone-1 guarantees:
/// adoption attributes real plugins and **changes zero files on disk**.
///
/// Skipped unless plugins actually exist, so it is inert on CI.
final class AdoptionLiveMachineTests: XCTestCase {

    private static let roots = [
        "/Library/Audio/Plug-Ins/VST3",
        "/Library/Audio/Plug-Ins/Components",
        "/Applications/Waves",
    ]

    private func snapshot() -> [String: Int] {
        var out: [String: Int] = [:]
        let fm = FileManager.default
        for root in Self.roots {
            guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let url as URL in enumerator {
                out[url.path] = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            }
        }
        return out
    }

    private func scanCurrentMachine() -> [ScannedPlugin] {
        var plugins: [ScannedPlugin] = []
        let fm = FileManager.default

        for root in Self.roots where fm.fileExists(atPath: root) {
            guard let enumerator = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in enumerator {
                let ext = url.pathExtension
                guard ext == "vst3" || ext == "component" || ext == "bundle" else { continue }
                enumerator.skipDescendants()

                let plistURL = url.appending(path: "Contents/Info.plist")
                guard let dict = NSDictionary(contentsOf: plistURL),
                      let name = dict["CFBundleName"] as? String,
                      let identifier = dict["CFBundleIdentifier"] as? String
                else { continue }

                let format: PluginFormat = ext == "vst3" ? .vst3 : ext == "component" ? .au : .waves
                plugins.append(ScannedPlugin(
                    info: PluginInfo(
                        name: name,
                        identifier: identifier,
                        version: (dict["CFBundleShortVersionString"] as? String) ?? "0",
                        format: format,
                        path: url.path
                    ),
                    unusedPath: nil
                ))
            }
        }
        return plugins
    }

    func testAdoptionAttributesRealPluginsWithoutTouchingDisk() throws {
        let plugins = scanCurrentMachine()
        try XCTSkipIf(plugins.isEmpty, "no plugins installed on this machine")

        let before = snapshot()
        XCTAssertFalse(before.isEmpty, "snapshot should capture plugin tree")

        let tempDir = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID())")
        let store = ManagedPluginStore(storageDirectory: tempDir)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var adopted = 0
        for vendor in VendorID.allCases {
            let plan = store.planAdoption(of: plugins, vendor: vendor, existing: [])
            adopted += plan.additions.count
        }

        let after = snapshot()

        print("Adoption attribution: \(adopted) / \(plugins.count) plugins")
        XCTAssertGreaterThan(adopted, 0, "at least one vendor plugin should be attributable")

        // The guarantee: adoption is bookkeeping only.
        XCTAssertEqual(Set(before.keys), Set(after.keys), "adoption must not create or delete files")
        for (path, size) in before {
            XCTAssertEqual(after[path], size, "adoption must not modify \(path)")
        }
    }

    func testWavesPayloadsAreAttributable() throws {
        let plugins = scanCurrentMachine()
        try XCTSkipIf(plugins.isEmpty, "no plugins installed")

        let waves = plugins.filter { $0.info.identifier.lowercased().hasPrefix("com.wavesaudio.") }
        try XCTSkipIf(waves.isEmpty, "no Waves plugins installed")

        // WaveShell entries come from the standard scan; payloads from the vendor scan.
        let plan = ManagedPluginStore(storageDirectory: FileManager.default.temporaryDirectory)
            .planAdoption(of: plugins, vendor: .waves, existing: [])
        XCTAssertFalse(plan.additions.isEmpty)
        print("Waves attributable: \(plan.additions.count)")
    }
}
