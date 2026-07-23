import Foundation

// MARK: - Disk Footprint Helper

enum DiskFootprint {
    /// Calculate the total logical size (in bytes) of the file or directory
    /// at the given paths.  Uses `FileManager` enumeration for directories
    /// so it works with bundles (.vst3, .component, .clap).
    ///
    /// - Parameter paths: Absolute filesystem paths to plugin bundles.
    /// - Returns: Aggregate size in bytes.
    static func totalSize(for paths: [String]) async -> Int64 {
        await withTaskGroup(of: Int64.self) { group in
            for path in paths {
                group.addTask {
                    sizeOfItem(at: path)
                }
            }

            var total: Int64 = 0
            for await size in group {
                total += size
            }
            return total
        }
    }

    private static func sizeOfItem(at path: String) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }

        if isDir.boolValue {
            // Bundle directory — enumerate all files
            guard let enumerator = fm.enumerator(
                at: URL(fileURLWithPath: path),
                includingPropertiesForKeys: [.fileSizeKey, .totalFileAllocatedSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return 0 }

            var total: Int64 = 0
            for case let fileURL as URL in enumerator {
                guard let attrs = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else {
                    continue
                }
                // Prefer allocated size (disk space), fall back to logical size
                total += Int64(attrs.totalFileAllocatedSize ?? attrs.fileSize ?? 0)
            }
            return total
        } else {
            // Single file
            guard let attrs = try? URL(fileURLWithPath: path)
                .resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]) else {
                return 0
            }
            return Int64(attrs.totalFileAllocatedSize ?? attrs.fileSize ?? 0)
        }
    }
}
