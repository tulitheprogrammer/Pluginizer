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

@MainActor
class PluginLibraryViewModel: ObservableObject {
    @Published var families: [PluginFamily] = []
    @Published var isLoading = false
    @Published var errorMessage = ""
    @Published var profileNames: [String] = []
    @Published var currentActiveProfile: String? = nil
    @Published var isDAWActive = false
    @Published var dawAlertMessage: String?

    let profileManager = PluginSetManager()
    private var dawMonitor: DAWProcessMonitor?
    private var fsObserver: FileSystemObserverService?
    private var observerCancellables = Set<AnyCancellable>()
    private var autoScanSuppressionCount = 0

    // MARK: Init

    nonisolated init() {}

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

    /// Number of currently disabled variants.
    var disabledCount: Int {
        families.reduce(0) { $0 + $1.disabledVariants.count }
    }

    // MARK: Scanning (Process-based IPC, streaming)

    /// Incremental grouping dictionary — maps "identifierRoot\u{0}normalizedName" to variants.
    private var pluginGroups: [String: [ScannedPlugin]] = [:]
    private let decoder = JSONDecoder()

    func scan() async {
        isLoading = true
        errorMessage = ""
        families = []
        pluginGroups = [:]

        do {
            for try await plugin in runScannerStream() {
                addPlugin(plugin)
            }
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
        reloadProfiles()
    }

    /// Spawn `PluginScannerEngine` as a subprocess and stream each JSON line as it arrives.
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

        // Rebuild families from the accumulated groups
        families = pluginGroups.values.map { variants in
            let first = variants.first!
            let root = identifierRoot(from: first.info.identifier)
            let norm = normalizedDisplayName(first.info.name)
            return PluginFamily(
                name: norm,
                identifierRoot: root,
                variants: variants.sorted { $0.info.format.rawValue < $1.info.format.rawValue }
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    func toggleFamily(_ family: PluginFamily, enable: Bool) async {
        guard !isAnyDAWRunning() else {
            errorMessage = "A DAW is currently running. Please close it first."
            return
        }

        // Suppress FSEvents-triggered auto-scan during our own disk changes.
        // Each toggle bumps the count; a delayed task decrements it.
        autoScanSuppressionCount += 1
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            autoScanSuppressionCount -= 1
        }

        let variants = enable ? family.disabledVariants : family.enabledVariants

        for variant in variants {
            let url = enable
                ? URL(fileURLWithPath: variant.unusedPath ?? variant.info.path)
                : URL(fileURLWithPath: variant.info.path)

            do {
                try togglePluginState(at: url, enable: enable)
            } catch {
                errorMessage = "Failed to \(enable ? "enable" : "disable") \(family.name): \(error.localizedDescription)"
                return
            }
        }

        currentActiveProfile = nil

        // Update model in-memory instead of re-scanning
        if let idx = families.firstIndex(where: { $0.id == family.id }) {
            var updated = families[idx]
            for i in updated.variants.indices {
                let variant = updated.variants[i]
                let isDisabled = variant.unusedPath != nil
                if enable ? isDisabled : !isDisabled {
                    let url = URL(fileURLWithPath: variant.info.path)
                    let unusedDir = url.deletingLastPathComponent().appending(path: "(Unused)")
                    updated.variants[i].unusedPath = enable
                        ? nil
                        : unusedDir.appendingPathComponent(url.lastPathComponent).path
                }
            }
            families[idx] = updated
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
        "ceremony": "Ceremony",
        "audiothing": "AudioThing",
        "xlnaudio": "XLN Audio",
    ]

    return overrides[raw.lowercased()] ?? raw.prefix(1).uppercased() + raw.dropFirst()
}
