import XCTest
import Combine
@testable import PluginFileManager
@testable import PluginizerApp

/// Guards the scan-time render behaviour: a 450-plugin scan must not publish
/// `families` 450 times, and each publish must be sorted exactly once.
@MainActor
final class PublishThrottleTests: XCTestCase {

    private func makePlugins(_ count: Int) -> [ScannedPlugin] {
        (0..<count).map { i in
            ScannedPlugin(
                info: PluginInfo(
                    name: "Plugin \(i)",
                    identifier: "com.vendor.plugin\(i)",
                    version: "1.0.0",
                    format: .vst3,
                    path: "/Library/Audio/Plug-Ins/VST3/Plugin\(i).vst3"
                ),
                unusedPath: nil
            )
        }
    }

    /// Rapid successive updates must coalesce.
    func testRapidUpdatesCoalesceIntoFewPublishes() async {
        let vm = PluginLibraryViewModel()
        var publishCount = 0
        let cancellable = vm.$families.dropFirst().sink { _ in publishCount += 1 }
        defer { cancellable.cancel() }

        // Simulate the scanner stream: many plugins delivered back to back.
        for plugin in makePlugins(450) {
            vm.ingestForTesting(plugin)
        }
        vm.flushForTesting()

        // Without coalescing this would be >= 450.
        XCTAssertLessThan(publishCount, 30, "families published \(publishCount) times for 450 plugins")
        XCTAssertGreaterThan(publishCount, 0, "families should be published at least once")
    }

    /// No plugin may be lost to the throttle.
    func testFlushPublishesEveryPlugin() async {
        let vm = PluginLibraryViewModel()
        for plugin in makePlugins(120) {
            vm.ingestForTesting(plugin)
        }
        vm.flushForTesting()

        XCTAssertEqual(vm.families.count, 120, "every ingested plugin must survive throttling")
    }

    /// Changing sort order must republish exactly once.
    func testSortOrderChangeRepublishesOnce() async {
        let vm = PluginLibraryViewModel()
        for plugin in makePlugins(10) { vm.ingestForTesting(plugin) }
        vm.flushForTesting()

        var publishCount = 0
        let cancellable = vm.$families.dropFirst().sink { _ in publishCount += 1 }
        defer { cancellable.cancel() }

        vm.setSortOrder(PluginSortOrder(field: .name, direction: .descending))

        XCTAssertEqual(publishCount, 1, "sort change should publish exactly once, got \(publishCount)")
    }

    /// Re-applying the same sort order must not republish.
    func testIdempotentSortOrderDoesNotRepublish() async {
        let vm = PluginLibraryViewModel()
        for plugin in makePlugins(5) { vm.ingestForTesting(plugin) }
        vm.flushForTesting()

        var publishCount = 0
        let cancellable = vm.$families.dropFirst().sink { _ in publishCount += 1 }
        defer { cancellable.cancel() }

        vm.setSortOrder(PluginSortOrder(field: .name, direction: .ascending)) // already the default

        XCTAssertEqual(publishCount, 0)
    }

    /// Descending sort must actually reverse the result.
    func testSortDirectionIsApplied() async {
        let vm = PluginLibraryViewModel()
        for plugin in makePlugins(3) { vm.ingestForTesting(plugin) }
        vm.flushForTesting()

        let ascending = vm.families.map(\.name)
        vm.setSortOrder(PluginSortOrder(field: .name, direction: .descending))

        XCTAssertEqual(vm.families.map(\.name), ascending.reversed())
    }
}
