use std::sync::LazyLock;

/// Known DAW process names (lowercased for case-insensitive matching).
static DAW_PROCESS_NAMES: LazyLock<Vec<&'static str>> = LazyLock::new(|| {
    vec![
        "logic pro",
        "ableton live",
        "reason",
        "pro tools",
        "reaper",
        "cubase",
        "studio one",
        "bitwig studio",
        "fl studio",
    ]
});

/// Returns `true` if any known DAW process is currently running.
///
/// Uses [`sysinfo`] to iterate the running process list.  On macOS this
/// mirrors the Swift `NSWorkspace.shared.runningApplications` check.
pub fn is_any_daw_running() -> bool {
    use sysinfo::{ProcessExt, System, ProcessesToUpdate};

    let mut system = System::new();
    system.refresh_processes(ProcessesToUpdate::All, true);

    for process in system.processes().values() {
        let name = process.name().to_lowercase();
        if DAW_PROCESS_NAMES.iter().any(|daw| name.contains(daw)) {
            return true;
        }
    }
    false
}
