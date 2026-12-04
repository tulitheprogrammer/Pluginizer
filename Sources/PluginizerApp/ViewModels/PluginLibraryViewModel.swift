import AppKit
import Combine
import Foundation
import PluginFileManager
import PluginRegistry

// MARK: - Scanner Errors

enum ScannerError: Error, LocalizedError {
    case binaryNotFound
    case nonZeroExit(Int32)
    case decodeFailed(Error)
    case processLaunch(Error)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "PluginScannerEngine binary not found. Build it first with `swift build`."
        case .nonZeroExit(let code):
            return "Scanner exited with code \(code)."
        case .decodeFailed(let error):
            return "Failed to decode scanner output: \(error.localizedDescription)"
        case .processLaunch(let error):
            return "Failed to launch scanner: \(error.localizedDescription)"
        }
    }
}

// MARK: - PluginLibraryViewModel

// MARK: - Sort Order

enum PluginSortField: String, CaseIterable, Identifiable, Sendable {
    case name = "Name"
    case size = "Size"
    case format = "Type"
    case modified = "Last Modified"
    case added = "Last Added"
    case versionStatus = "Needs Update"
    case duplicates = "Duplicates"

    var id: String { rawValue }
}

enum PluginSortDirection: String, CaseIterable, Identifiable, Sendable {
    case ascending = "Ascending"
    case descending = "Descending"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .ascending:  "arrow.up"
        case .descending: "arrow.down"
        }
    }
}

struct PluginSortOrder: Sendable {
    var field: PluginSortField = .name
    var direction: PluginSortDirection = .ascending

    var id: String { "\(field.rawValue)-\(direction.rawValue)" }
}

@MainActor
class PluginLibraryViewModel: ObservableObject {
    @Published var families: [PluginFamily] = []
    @Published var isLoading = false
    @Published var errorMessage = ""
    @Published var profileNames: [String] = []
    @Published var currentActiveProfile: String? = nil
    @Published var isDAWActive = false
    @Published var dawAlertMessage: String?
    /// Pre-computed total disk size per family (keyed by family id).
    @Published var familyDiskSizes: [String: Int64] = [:]
    /// Family IDs that have at least one variant at an older version than cached.
    @Published var outdatedFamilyIDs: Set<String> = []
    /// Whether to filter and show only plugins that exist in multiple formats.
    @Published var showDuplicatesOnly = false

    // MARK: Vendor migration state

    /// Vendor manager apps detected on this machine.
    @Published var detectedManagers: [ManagerApp] = []
    /// Latest published version per manager, when the vendor exposes one.
    @Published var managerUpdates: [VendorID: ManagerUpdateStatus] = [:]
    /// Adopted plugin records, loaded from disk after each scan.
    @Published var managedPlugins: [ManagedPlugin] = []
    /// Per-vendor plugin counts from the most recent scan.
    @Published var vendorCounts: [VendorID: Int] = [:]
    /// Number of scanned plugins that no vendor could be attributed to.
    @Published var unattributedCount = 0

    let profileManager = PluginSetManager()
    private let managedPluginStore = ManagedPluginStore()
    private let vendorDetector = VendorDetector()
    private let versionCache = VersionCache()
    private var dawMonitor: DAWProcessMonitor?
    private var fsObserver: FileSystemObserverService?
    private var observerCancellables = Set<AnyCancellable>()
    private var autoScanSuppressionCount = 0

    // MARK: Init

    nonisolated init() {
        // Load version cache from disk
        Task { @MainActor in
            versionCache.load()
        }
    }

    /// Wire up the DAW monitor and file-system observer.
    func attachObserver() {
        // DAW monitoring via dedicated DAWProcessMonitor
        let monitor = DAWProcessMonitor()
        monitor.$isDAWActive
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                self?.isDAWActive = active
                self?.dawAlertMessage = monitor.lockReason
            }
            .store(in: &observerCancellables)
        monitor.start()
        self.dawMonitor = monitor

        // File-system observer (pure FSEvent stream, no DAW logic)
        let fsObs = FileSystemObserverService()
        let scanDebounce = Debouncer(delay: .milliseconds(1500))
        fsObs.onFileSystemChange = { [weak self] in
            scanDebounce.fire {
                Task { [weak self] in
                    guard let self else { return }
                    guard !self.isLoading, self.autoScanSuppressionCount == 0 else { return }
                    await self.scan()
                }
            }
        }
        fsObs.start()
        self.fsObserver = fsObs
    }

    // MARK: Computed groupings

    var categories: [(PluginCategory, [PluginFamily])] {
        Dictionary(grouping: families) { family in
            family.category
        }
        .sorted { lhs, rhs in
            let order: [PluginCategory: Int] = [
                .instrument: 0,
                .dynamicEffect: 1,
                .timeEffect: 2,
                .utility: 3,
                .unknown: 4,
            ]
            return (order[lhs.key] ?? 5) < (order[rhs.key] ?? 5)
        }
    }

    var familiesByCategory: [PluginCategory: [PluginFamily]] {
        Dictionary(grouping: families) { family in
            family.category
        }
    }

    var vendors: [(String, [PluginFamily])] {
        Dictionary(grouping: families) { family in
            vendorName(from: family.identifierRoot)
        }
        .sorted { $0.key < $1.key }
    }

    var familiesByVendor: [String: [PluginFamily]] {
        Dictionary(grouping: families) { family in
            vendorName(from: family.identifierRoot)
        }
    }

    /// Total plugin count (all variants across all families).
    var totalPluginCount: Int {
        families.reduce(0) { $0 + $1.variants.count }
    }

    /// Number of families that have at least one outdated variant.
    var outdatedCount: Int {
        families.filter { outdatedFamilyIDs.contains($0.id) }.count
    }

    /// Return the cached latest version for a family (identifier root), if any.
    func latestVersion(for familyID: String) -> String? {
        versionCache.latestVersion(for: familyID)
    }

    /// Sort families by the given sort order (assigns a new array to trigger publish).
    func sortFamilies(by order: PluginSortOrder) {
        setSortOrder(order)
    }

    /// Pure sort — returns a new array without mutating published state.
    private func sorted(_ input: [PluginFamily], by order: PluginSortOrder) -> [PluginFamily] {
        input.sorted { lhs, rhs in
            let result: Bool
            switch order.field {
            case .name:
                result = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .size:
                let lSize = familyDiskSizes[lhs.id] ?? 0
                let rSize = familyDiskSizes[rhs.id] ?? 0
                result = lSize < rSize
            case .format:
                result = lhs.availableFormats.sorted(by: { $0.rawValue < $1.rawValue }).first?.rawValue ?? ""
                    < rhs.availableFormats.sorted(by: { $0.rawValue < $1.rawValue }).first?.rawValue ?? ""
            case .modified:
                let ld = lhs.variants.compactMap(\.info.modificationDate).max() ?? .distantPast
                let rd = rhs.variants.compactMap(\.info.modificationDate).max() ?? .distantPast
                result = ld < rd
            case .added:
                let ld = lhs.variants.compactMap(\.info.creationDate).min() ?? .distantPast
                let rd = rhs.variants.compactMap(\.info.creationDate).min() ?? .distantPast
                result = ld < rd
            case .versionStatus:
                let lOutdated = outdatedFamilyIDs.contains(lhs.id)
                let rOutdated = outdatedFamilyIDs.contains(rhs.id)
                result = lOutdated && !rOutdated  // outdated first
            case .duplicates:
                result = lhs.variants.count > rhs.variants.count  // more formats first
            }
            return order.direction == .ascending ? result : !result
        }
    }

    /// Number of currently disabled variants.
    var disabledCount: Int {
        families.reduce(0) { $0 + $1.disabledVariants.count }
    }

    // MARK: Scanning (Process-based IPC, streaming)

    /// Incremental grouping dictionary — maps "identifierRoot\u{0}normalizedName" to variants.
    private var pluginGroups: [String: [ScannedPlugin]] = [:]
    private let decoder = JSONDecoder()

    /// Throttle for progressive UI updates during streaming.
    ///
    /// The scanner emits one JSON line per plugin (~450 on a full machine). Publishing
    /// `families` on every line rebuilds and re-sorts the entire array and invalidates
    /// the whole grid each time, which reads as flickering / multiple renders. Coalesce
    /// updates to a fixed cadence, then always publish once more when the stream ends.
    private var lastFamilyPublish = Date.distantPast
    private static let familyPublishInterval: TimeInterval = 0.25

    // @lat: [[scanning#Full Scan Flow]]
    func scan() async {
        isLoading = true
        errorMessage = ""
        families = []
        pluginGroups = [:]
        familyDiskSizes = [:]

        do {
            for try await plugin in runScannerStream() {
                addPlugin(plugin)
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        // Flush any updates suppressed by the throttle before the post-scan work runs.
        publishFamilies()
        lastFamilyPublish = .distantPast

        isLoading = false
        reloadProfiles()

        // Attribute scanned plugins to vendors and load adoption records.
        refreshVendorState()

        // Refresh version cache with newly scanned versions
        // Key by familyID (identifier root) — enables cross-format outdating
        let entries = families.flatMap { family in
            family.variants.map { (family.id, $0.info.version) }
        }
        outdatedFamilyIDs = versionCache.refresh(with: entries)

        // Compute disk sizes in background after scan completes
        Task { await computeAllDiskSizes() }
    }

    /// Pre-compute disk sizes for all families so sorting by size works.
    private func computeAllDiskSizes() async {
        var sizes: [String: Int64] = [:]
        for family in families {
            let size = await DiskFootprint.totalSize(for: family.variants.map(\.info.path))
            sizes[family.id] = size
        }
        familyDiskSizes = sizes
    }

    // MARK: - Vendor adoption

    /// Recompute vendor counts and reload adoption records from disk.
    ///
    /// Pure bookkeeping: reads the scan result and the store, never moves files.
    private func refreshVendorState() {
        detectedManagers = vendorDetector.detectManagers()
        managedPlugins = (try? managedPluginStore.load()) ?? []

        let allPlugins = families.flatMap(\.variants)
        var counts: [VendorID: Int] = [:]
        var unattributed = 0

        for plugin in allPlugins {
            if let attribution = vendorDetector.attribute(
                identifier: plugin.info.identifier,
                path: plugin.info.path
            ) {
                counts[attribution.vendor, default: 0] += 1
            } else {
                unattributed += 1
            }
        }

        vendorCounts = counts
        unattributedCount = unattributed
    }

    /// Adopt every plugin from `vendor` that is present in the current scan.
    ///
    /// Adoption records the plugin; it never relocates it, so vendor managers keep
    /// working. Idempotent — re-adopting produces no changes.
    func adoptPlugins(from vendor: VendorID) {
        let plugins = families.flatMap(\.variants)
        let plan = managedPluginStore.planAdoption(
            of: plugins,
            vendor: vendor,
            detector: vendorDetector,
            existing: managedPlugins
        )

        do {
            managedPlugins = try managedPluginStore.apply(plan, to: managedPlugins)
            if plan.isNoOp {
                errorMessage = ""
            }
        } catch {
            errorMessage = "Failed to adopt \(vendor.displayName) plugins: \(error.localizedDescription)"
        }
    }

    /// Remove adoption records for a vendor without touching the plugins themselves.
    func releaseAdoption(for vendor: VendorID) {
        let remaining = managedPlugins.filter { $0.vendor != vendor }
        do {
            try managedPluginStore.save(remaining)
            managedPlugins = remaining
        } catch {
            errorMessage = "Failed to release \(vendor.displayName): \(error.localizedDescription)"
        }
    }

    /// `true` when every plugin of `vendor` in the current scan has been adopted.
    /// Check every detected manager for a newer published build.
    ///
    /// Vendors without a reliable public version source report `.unknown` and never
    /// badge, so a stale or missing feed cannot produce a false "update available".
    func checkManagerUpdates() async {
        let checker = ManagerUpdateChecker()
        var results: [VendorID: ManagerUpdateStatus] = [:]

        for manager in detectedManagers {
            results[manager.vendor] = await checker.check(manager, installedVersion: manager.version)
        }

        managerUpdates = results
    }

    /// Vendors with a genuinely newer manager build published.
    var managersWithUpdates: Int {
        managerUpdates.values.filter {
            if case .updateAvailable = $0 { return true }
            return false
        }.count
    }

    func isVendorFullyAdopted(_ vendor: VendorID) -> Bool {
        let count = managedPluginStore.plugins(from: managedPlugins, vendor: vendor).count
        return count > 0 && count >= (vendorCounts[vendor] ?? 0)
    }

    /// Spawn `PluginScannerEngine` as a subprocess and stream each JSON line as it arrives.
    // @lat: [[scanning#Subprocess IPC (Swift)]]
    private func runScannerStream() -> AsyncThrowingStream<ScannedPlugin, Error> {
        AsyncThrowingStream { continuation in
            Task {
                guard let binaryURL = locateScannerBinary() else {
                    continuation.finish(throwing: ScannerError.binaryNotFound)
                    return
                }

                let process = Process()
                process.executableURL = binaryURL

                let outputPipe = Pipe()
                process.standardOutput = outputPipe
                process.standardError = Pipe()

                do {
                    try process.run()
                } catch {
                    continuation.finish(throwing: ScannerError.processLaunch(error))
                    return
                }

                // Read lines as they arrive from the pipe.
                // The loop ends naturally when the process exits and the pipe closes.
                do {
                    for try await line in outputPipe.fileHandleForReading.bytes.lines {
                        guard !line.isEmpty else { continue }
                        let plugin = try decoder.decode(ScannedPlugin.self, from: Data(line.utf8))
                        continuation.yield(plugin)
                    }

                    // Process has exited — wait for full reaping, then check status
                    process.waitUntilExit()
                    if process.terminationStatus != 0 {
                        continuation.finish(throwing: ScannerError.nonZeroExit(process.terminationStatus))
                    } else {
                        continuation.finish()
                    }
                } catch {
                    continuation.finish(throwing: ScannerError.decodeFailed(error))
                }
            }
        }
    }

    /// Add a single scanned plugin to the incremental family grouping and update `families`.
    private func addPlugin(_ plugin: ScannedPlugin) {
        let root = identifierRoot(from: plugin.info.identifier)
        let norm = normalizedDisplayName(plugin.info.name)
        let key = "\(root)\u{0000}\(norm)"

        pluginGroups[key, default: []].append(plugin)

        // Publish at most every `familyPublishInterval` so the grid is not rebuilt
        // and re-sorted once per scanned plugin.
        guard Date().timeIntervalSince(lastFamilyPublish) >= Self.familyPublishInterval else { return }
        lastFamilyPublish = Date()
        publishFamilies()
    }

    /// Active sort order, applied when publishing families.
    ///
    /// Kept in the view model so the sort happens inside a single `families` write
    /// instead of in a `.onChange` handler — the handler would publish `families` a
    /// second time per update and double every re-render during a scan.
    private(set) var sortOrder = PluginSortOrder()

    /// Apply a new sort order and republish once.
    func setSortOrder(_ order: PluginSortOrder) {
        guard order.field != sortOrder.field || order.direction != sortOrder.direction else { return }
        sortOrder = order
        publishFamilies()
    }

    /// Rebuild the published `families` array from the incrementally built groups.
    private func publishFamilies() {
        let grouped = pluginGroups.values.map { variants in
            let first = variants.first!
            let root = identifierRoot(from: first.info.identifier)
            let norm = normalizedDisplayName(first.info.name)
            return PluginFamily(
                name: norm,
                identifierRoot: root,
                variants: variants.sorted { $0.info.format.rawValue < $1.info.format.rawValue }
            )
        }

        families = sorted(grouped, by: sortOrder)
    }

    // MARK: - Test hooks

    /// Feed one plugin through the same path the scanner stream uses.
    func ingestForTesting(_ plugin: ScannedPlugin) {
        addPlugin(plugin)
    }

    /// Force the end-of-scan flush.
    func flushForTesting() {
        publishFamilies()
        lastFamilyPublish = .distantPast
    }

    /// Find the compiled `PluginScannerEngine` binary.
    private func locateScannerBinary() -> URL? {
        let fm = FileManager.default

        if let execURL = Bundle.main.executableURL {
            let sibling = execURL
                .deletingLastPathComponent()
                .appendingPathComponent("PluginScannerEngine")
            if fm.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
            let parentSibling = execURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("PluginScannerEngine")
            if fm.isExecutableFile(atPath: parentSibling.path) {
                return parentSibling
            }
        }

        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for dir in ["debug", "release"] {
            let candidate = cwd
                .appendingPathComponent(".build")
                .appendingPathComponent(dir)
                .appendingPathComponent("PluginScannerEngine")
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        return nil
    }

    // MARK: Toggle

    // @lat: [[architecture#Toggle Contract]]
    func toggleFamily(_ family: PluginFamily, enable: Bool) async {
        guard !isAnyDAWRunning() else {
            errorMessage = "A DAW is currently running. Please close it first."
            return
        }

        // Suppress FSEvents-triggered auto-scan during our own disk changes.
        // Each toggle bumps the count; a delayed task decrements it.
        // Use a generous window — macOS coalesces FSEvents over multiple seconds.
        autoScanSuppressionCount += 1
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            autoScanSuppressionCount -= 1
        }

        let variants = enable ? family.disabledVariants : family.enabledVariants

        // 1. Optimistic update — flip model instantly.
        var snapshots: [(index: Int, oldUnusedPath: String?)] = []
        if let idx = families.firstIndex(where: { $0.id == family.id }) {
            var updated = families[idx]
            for i in updated.variants.indices {
                let variant = updated.variants[i]
                let isDisabled = variant.unusedPath != nil
                if enable ? isDisabled : !isDisabled {
                    snapshots.append((i, variant.unusedPath))
                    let url = URL(fileURLWithPath: variant.info.path)
                    updated.variants[i].unusedPath = enable ? nil : disabledPath(for: url).path
                }
            }
            families[idx] = updated
        }

        currentActiveProfile = nil

        // 2. Perform the actual file moves in background, revert on failure.
        for variant in variants {
            let url = URL(fileURLWithPath: variant.info.path)
            do {
                try togglePluginState(at: url, enable: enable)
            } catch {
                if let idx = families.firstIndex(where: { $0.id == family.id }) {
                    var updated = families[idx]
                    for snap in snapshots {
                        updated.variants[snap.index].unusedPath = snap.oldUnusedPath
                    }
                    families[idx] = updated
                }
                errorMessage = "Failed to \(enable ? "enable" : "disable") \(family.name): \(error.localizedDescription)"
                return
            }
        }
    }

    // MARK: Profiles

    func reloadProfiles() {
        profileNames = (try? profileManager.listProfiles()) ?? []
    }

    /// Load a profile by name without applying it (inspection only).
    func loadProfile(named name: String) -> PluginSet? {
        try? profileManager.load(name: name)
    }

    /// Apply a saved profile's plugin states.
    func applyProfile(named name: String) {
        guard !isAnyDAWRunning() else {
            errorMessage = "A DAW is currently running. Please close it first."
            return
        }

        do {
            guard let profile = try profileManager.load(name: name) else {
                errorMessage = "Profile \"\(name)\" not found."
                return
            }
            try profileManager.apply(profile)
            currentActiveProfile = name
            Task { await scan() }
        } catch {
            errorMessage = "Failed to apply profile \"\(name)\": \(error.localizedDescription)"
        }
    }

    /// Delete a saved profile.
    func deleteProfile(named name: String) {
        do {
            try profileManager.delete(name: name)
            if currentActiveProfile == name { currentActiveProfile = nil }
            reloadProfiles()
        } catch {
            errorMessage = "Failed to delete profile \"\(name)\": \(error.localizedDescription)"
        }
    }

    /// Save the current plugin state as a named profile.
    func saveCurrentStateAsProfile(named name: String) {
        guard !name.isEmpty else { return }

        // Prevent overwriting without confirmation (handled by caller UI)
        let entries = families.flatMap { family -> [PluginSetEntry] in
            family.variants.map { variant in
                PluginSetEntry(
                    identifier: variant.info.identifier,
                    format: variant.info.format,
                    path: variant.info.path,
                    enabled: variant.unusedPath == nil
                )
            }
        }

        let profile = PluginSet(name: name, entries: entries)
        do {
            try profileManager.save(profile)
            reloadProfiles()
        } catch {
            errorMessage = "Failed to save profile: \(error.localizedDescription)"
        }
    }

    /// Prompt the user via NSAlert to name and save a profile.
    func promptSaveProfile() {
        let alert = NSAlert()
        alert.messageText = "Save Current State"
        alert.informativeText = "Enter a name for the new profile:"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        textField.placeholderString = "Profile name"
        alert.accessoryView = textField
        alert.window.initialFirstResponder = textField

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = textField.stringValue.trimmingCharacters(in: CharacterSet.whitespaces)
        guard !name.isEmpty else { return }

        saveCurrentStateAsProfile(named: name)
    }
}

// MARK: - Debouncer

/// Fires a closure after a delay, canceling any pending fire on a new request.
class Debouncer {
    private let delay: DispatchTimeInterval
    private var workItem: DispatchWorkItem?

    init(delay: DispatchTimeInterval) {
        self.delay = delay
    }

    func fire(_ action: @escaping () -> Void) {
        workItem?.cancel()
        let item = DispatchWorkItem(block: action)
        workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

// MARK: - Vendor name derivation

/// Derive a human-readable vendor name from a reverse-DNS bundle identifier root.
///
/// `"com.valhalla.ValhallaRoom"` → `"Valhalla"`
/// `"com.u-he.Diva"`            → `"u-he"`
/// `"com.izotope.rx10"`        → `"iZotope"`
package func vendorName(from identifierRoot: String) -> String {
    let parts = identifierRoot.split(separator: ".")
    guard parts.count >= 2 else { return identifierRoot }

    let tlds: Set<String> = ["com", "org", "net", "io", "co", "uk", "de", "fr", "jp"]
    let meaningful = parts.drop { tlds.contains($0.lowercased()) }

    guard let first = meaningful.first else {
        return parts.dropFirst().first.map(String.init) ?? identifierRoot
    }

    let raw = String(first)
    let overrides: [String: String] = [
        "u-he": "u-he",
        "izotope": "iZotope",
        "ableton": "Ableton",
        "native-instruments": "Native Instruments",
        "valhalla": "Valhalla",
        "soundtoys": "Soundtoys",
        "fabfilter": "FabFilter",
        "waves": "Waves",
        "wavesaudio": "Waves",
        "ceremony": "Ceremony",
        "audiothing": "AudioThing",
        "xlnaudio": "XLN Audio",
        "arturia": "Arturia",
        "ujam": "UJAM",
        "softube": "Softube",
        "uvisoundsource": "UVI",
        "8dio": "8dio",
        "soundpaint": "8dio",
        "spitfireaudio": "Spitfire Audio",
        "thecrowhillcompany": "Crow Hill",
    ]

    return overrides[raw.lowercased()] ?? raw.prefix(1).uppercased() + raw.dropFirst()
}
