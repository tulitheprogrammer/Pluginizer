import AppKit
import Combine
import Foundation

// MARK: - DAWProcessMonitor

/// Monitors the system for running DAW (Digital Audio Workstation)
/// applications using `NSWorkspace.shared.runningApplications` and publishes
/// the lock state so the UI layer can gate file moves and show alerts.
///
/// ## Approach
///
/// 1. **Snapshot on start** – queries `runningApplications` immediately.
/// 2. **Real-time via notifications** – subscribes to
///    `NSWorkspace.didLaunchApplicationNotification` and
///    `NSWorkspace.didTerminateApplicationNotification`.
/// 3. **Polling safety net** – a low-frequency timer re-checks every few
///    seconds in case a notification is missed (defensive – the OS rarely
///    drops these, but the cost of a false-negative lock release is high).
///
/// ## Integration
///
/// - `PluginLibraryViewModel` creates one instance and calls `start()` /
///   `stop()` in the observer lifecycle.
/// - The `isLocked` / `lockReason` properties flow via Combine so
///   `MenuBarContentView` and `PluginSetManager` call sites can react.
final class DAWProcessMonitor: ObservableObject {

    // MARK: Published state

    /// `true` when at least one known DAW process is running.
    @Published private(set) var isDAWActive = false

    /// The display names of every running DAW (e.g. `["Logic Pro"]`).
    @Published private(set) var activeDAWNames: [String] = []

    /// Convenience — `true` when the guard is engaged.
    var isLocked: Bool { isDAWActive }

    /// Human-readable alert suitable for menu-bar or banner display.
    /// Returns `nil` when no DAW is running.
    var lockReason: String? {
        guard isDAWActive else { return nil }
        let names = activeDAWNames.joined(separator: ", ")
        if activeDAWNames.count == 1 {
            return "⚠️ \(names) is running — toggling and profile changes are disabled."
        }
        return "⚠️ \(names) are running — toggling and profile changes are disabled."
    }

    // MARK: Configuration

    /// Known DAW bundle display names.  Case-sensitive (macOS uses the
    /// canonical name from the app's `Info.plist`).
    static let knownDAWNames: Set<String> = [
        "Logic Pro",
        "Ableton Live",
        "Reason",
        "Pro Tools",
        "REAPER",
        "Cubase",
        "Studio One",
    ]

    /// How often (in seconds) the polling safety net re-checks running apps.
    /// Kept long to avoid wasting energy — the notification path handles the
    /// common case.
    static let pollInterval: TimeInterval = 3.0

    // MARK: Private state

    private var notificationObservers: [NSObjectProtocol] = []
    private weak var pollTimer: Timer?

    deinit {
        stop()
    }

    // MARK: Lifecycle

    /// Start monitoring.  Safe to call multiple times — subsequent calls
    /// are no-ops while the monitor is already running.
    func start() {
        guard notificationObservers.isEmpty else { return }

        // 1. Snapshot current state
        refresh()

        // 2. Real-time notifications
        let nc = NSWorkspace.shared.notificationCenter

        notificationObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refresh()
            }
        )

        notificationObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refresh()
            }
        )

        // 3. Polling safety net
        let timer = Timer.scheduledTimer(
            withTimeInterval: Self.pollInterval,
            repeats: true
        ) { [weak self] _ in
            self?.refresh()
        }
        pollTimer = timer
    }

    /// Stop monitoring and release all observers.  Safe to call from
    /// deinit or when the app goes to the background.
    func stop() {
        notificationObservers.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        notificationObservers.removeAll()

        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: Internal

    /// Re-query `NSWorkspace` for running DAW processes and update
    /// published properties.
    private func refresh() {
        let active = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard let name = app.localizedName,
                  Self.knownDAWNames.contains(name)
            else { return nil }
            return name
        }

        // Sort for deterministic display order.
        activeDAWNames = active.sorted()
        isDAWActive = !active.isEmpty
    }
}
