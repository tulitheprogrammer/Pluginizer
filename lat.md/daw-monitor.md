# DAW Monitor

Prevents plugin toggle operations while a known DAW is running.

## DAW Detection

Both Swift and Rust implementations iterate the running process list and match against known DAW process names (case-insensitive, partial match):

- Logic Pro, Ableton Live, Reason, Pro Tools, REAPER, Cubase, Studio One, Bitwig Studio, FL Studio

Swift uses `NSWorkspace.shared.runningApplications`. Rust uses the `sysinfo` crate.

## Auto-Scan Suppression

Auto-scans are suppressed during toggle operations via a count-based guard with a 5-second window. This prevents race conditions where a filesystem event triggers a rescan while the toggle filesystem move is in progress.

## DAWProcessMonitor (Swift)

Dedicated `ObservableObject` that polls running applications on a timer and publishes `isDAWActive`. Wired up in the SwiftUI view model at init time.
