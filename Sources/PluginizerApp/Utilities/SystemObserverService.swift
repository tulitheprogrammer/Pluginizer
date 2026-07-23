import AppKit
import CoreServices
import Foundation

// MARK: - FileSystemObserverService

/// Observes file-system changes under standard plugin installation directories
/// (`/Library/Audio/Plug-Ins/…`) via an `FSEventStream` and fires a callback
/// so the caller can debounce and re-scan.
///
/// DAW process monitoring has been extracted into `DAWProcessMonitor`.
final class FileSystemObserverService: ObservableObject {
    /// Called when a file system event is detected under one of the watched
    /// plugin directories.  The caller should debounce.
    var onFileSystemChange: (() -> Void)?

    private var fsStream: FSEventStreamRef?
    private let fsQueue = DispatchQueue(label: "com.pluginizer.fsevents", qos: .utility)

    deinit {
        stop()
    }

    // MARK: Start / Stop

    func start() {
        startFSEventStream()
    }

    func stop() {
        if let stream = fsStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            fsStream = nil
        }
    }

    // MARK: - FSEventStream

    /// Watch standard plugin directories for file system changes.
    private func startFSEventStream() {
        let dirs = [
            "/Library/Audio/Plug-Ins/VST3",
            "\(NSHomeDirectory())/Library/Audio/Plug-Ins/VST3",
            "/Library/Audio/Plug-Ins/Components",
            "\(NSHomeDirectory())/Library/Audio/Plug-Ins/Components",
            "/Library/Audio/Plug-Ins/CLAP",
            "\(NSHomeDirectory())/Library/Audio/Plug-Ins/CLAP",
            "/Library/Application Support/Waves",
        ]

        let exists = dirs.filter { FileManager.default.fileExists(atPath: $0) }
        guard !exists.isEmpty else { return }

        let context = Unmanaged.passUnretained(self).toOpaque()
        var ctx = FSEventStreamContext(
            version: 0,
            info: context,
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, _, _, _ in
                guard let info else { return }
                let observer = Unmanaged<FileSystemObserverService>.fromOpaque(info).takeUnretainedValue()
                observer.onFileSystemChange?()
            },
            &ctx,
            exists as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0, // 1-second coalescing latency
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        ) else { return }

        fsStream = stream
        FSEventStreamSetDispatchQueue(stream, fsQueue)
        FSEventStreamStart(stream)
    }
}
