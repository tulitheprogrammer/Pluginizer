import PluginFileManager
import PluginRegistry
import SwiftUI

// MARK: - Management Tab

/// Top-level filter for the management window.
enum ManagementTab: String, CaseIterable, Identifiable {
    case all = "All Plugins"
    case orphaned = "Orphaned"
    case broken = "Broken Links"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all:      "square.grid.3x2"
        case .orphaned: "tray.full"
        case .broken:   "link.badge.plus"
        }
    }
}

// MARK: - Orphaned Plugin

/// A plugin bundle that exists on disk but is in an invalid, inaccessible,
/// or disconnected state.
struct OrphanedPlugin: Identifiable, Sendable {
    let id: String
    let path: String
    let format: PluginFormat?
    let name: String
    let reason: Reason

    enum Reason: Sendable, CustomStringConvertible {
        /// Bundle sits in an `(Unused)` directory whose original sibling no longer exists.
        case inUnusedDirectory(originalPath: String)
        /// Bundle lacks a valid Info.plist or required keys.
        case invalidBundle(missingKey: String)
        /// The file is not a recognised plugin bundle extension.
        case unknownFormat

        var description: String {
            switch self {
            case .inUnusedDirectory(let orig):
                "Original location missing: \(orig)"
            case .invalidBundle(let key):
                "Missing Info.plist key: \(key)"
            case .unknownFormat:
                "Unrecognised bundle extension"
            }
        }
    }
}

// MARK: - Broken Symlink

/// A symlink under a plugin directory whose target does not exist.
struct BrokenSymlink: Identifiable, Sendable {
    let id: String
    let path: String
    let target: String
}

// MARK: - Management Row

/// Unified row model for the management table — wraps a regular plugin family,
/// an orphaned entry, or a broken symlink.
enum ManagementRow: Identifiable, Sendable {
    case family(PluginFamily)
    case orphaned(OrphanedPlugin)
    case broken(BrokenSymlink)

    var id: String {
        switch self {
        case .family(let f):        "family:\(f.id)"
        case .orphaned(let o):      "orphan:\(o.id)"
        case .broken(let b):        "broken:\(b.id)"
        }
    }

    var displayName: String {
        switch self {
        case .family(let f):        f.name
        case .orphaned(let o):      o.name
        case .broken(let b):        URL(fileURLWithPath: b.path).lastPathComponent
        }
    }

    var displayPath: String {
        switch self {
        case .family(let f):        f.variants.first?.info.path ?? ""
        case .orphaned(let o):      o.path
        case .broken(let b):        b.path
        }
    }

    var statusIcon: (name: String, color: Color) {
        switch self {
        case .family(let f):
            f.isFullyEnabled
                ? ("circle.fill", .green)
                : ("circle.fill", .orange)
        case .orphaned:
            ("exclamationmark.triangle.fill", .yellow)
        case .broken:
            ("xmark.circle.fill", .red)
        }
    }

    var statusLabel: String {
        switch self {
        case .family(let f):
            f.isFullyEnabled ? "Enabled" : "Partially Disabled"
        case .orphaned:
            "Orphaned"
        case .broken:
            "Broken Link"
        }
    }

    /// Format badges for display (orphans and broken links may lack format info).
    var formats: [PluginFormat] {
        switch self {
        case .family(let f):
            Array(f.availableFormats).sorted { $0.rawValue < $1.rawValue }
        case .orphaned(let o):
            o.format.map { [$0] } ?? []
        case .broken:
            []
        }
    }
}

// MARK: - MainManagementWindow

/// A management window that shows all detected system plugins in a sortable
/// table, with search, skeleton loading, visual format badges, and detection
/// of orphaned plugins and broken symlinks.
struct MainManagementWindow: View {
    @EnvironmentObject private var library: PluginLibraryViewModel

    @State private var searchText = ""
    @State private var selectedTab: ManagementTab = .all
    @State private var isAnalyzing = false
    @State private var orphanedPlugins: [OrphanedPlugin] = []
    @State private var brokenSymlinks: [BrokenSymlink] = []
    @State private var sortOrder: [KeyPathComparator<ManagementRow>] = [
        .init(\.displayName, comparator: .localizedStandard)
    ]
    @State private var selection = Set<ManagementRow.ID>()

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            // ── Toolbar ──
            managementToolbar

            Divider()

            if isAnalyzing {
                managementSkeleton
            } else {
                managementTable
            }
        }
        .frame(minWidth: 800, minHeight: 400)
        .task {
            await runAnalysis()
        }
        .onChange(of: library.families.count) { _, _ in
            Task { await runAnalysis() }
        }
    }

    // MARK: Toolbar

    private var managementToolbar: some View {
        HStack(spacing: 12) {
            // Segmented tab picker
            Picker("Filter", selection: $selectedTab) {
                ForEach(ManagementTab.allCases) { tab in
                    Label(tab.rawValue, systemImage: tab.icon)
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 340)

            // Search
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.tertiary)
                    .font(.caption)
                TextField("Search by name or path\u{2026}", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
                    )
            )

            Spacer()

            // Summary label
            Text(summaryString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            // Refresh
            Button { Task { await runAnalysis() } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Re-scan and re-analyse")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Skeleton

    /// Pulsing placeholder rows shown while orphan/broken-symlink analysis runs.
    private var managementSkeleton: some View {
        VStack(spacing: 0) {
            // Fake table header
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .separatorColor).opacity(0.3))
                    .frame(width: 180, height: 12)
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .separatorColor).opacity(0.3))
                    .frame(width: 100, height: 12)
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .separatorColor).opacity(0.3))
                    .frame(width: 160, height: 12)
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(nsColor: .separatorColor).opacity(0.3))
                    .frame(width: 80, height: 12)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .redacted(reason: .placeholder)

            Divider()

            List(0..<8, id: \.self) { _ in
                ManagementSkeletonRow()
                    .redacted(reason: .placeholder)
            }
            .listStyle(.plain)
        }
    }

    // MARK: Table

    @ViewBuilder
    private var managementTable: some View {
        let rows = filteredRows

        if rows.isEmpty {
            emptyState
        } else {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.displayName) { row in
                    HStack(spacing: 8) {
                        Image(systemName: row.statusIcon.name)
                            .foregroundStyle(row.statusIcon.color)
                            .font(.caption)
                            .help(row.statusLabel)

                        Text(row.displayName)
                            .font(.body)
                            .lineLimit(1)

                        // Format badges
                        if !row.formats.isEmpty {
                            HStack(spacing: 3) {
                                ForEach(row.formats, id: \.rawValue) { format in
                                    FormatBadge(format: format)
                                }
                            }
                        }
                    }
                }
                .width(min: 200)

                TableColumn("Path", value: \.displayPath) { row in
                    Text(row.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .width(min: 180)

                TableColumn("Status", value: \.statusLabel) { row in
                    HStack(spacing: 4) {
                        switch row {
                        case .family(let f):
                            Text(f.isFullyEnabled ? "Enabled" : "\(f.disabledVariants.count) disabled")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .orphaned(let o):
                            Text(o.reason.description)
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .lineLimit(2)
                        case .broken(let b):
                            Text("\u{2192} \(b.target)")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                .width(min: 180)
            }
            .tableStyle(.inset)
            .alternatingRowBackgrounds()
        }
    }

    // MARK: Empty State

    private var emptyState: some View {
        let message: String
        let icon: String
        switch selectedTab {
        case .all:
            message = "No plugins detected."
            icon = "square.grid.3x2"
        case .orphaned:
            message = "No orphaned plugins found."
            icon = "tray.full"
        case .broken:
            message = "No broken symlinks found."
            icon = "link.badge.plus"
        }

        return ContentUnavailableView(
            message,
            systemImage: icon,
            description: searchText.isEmpty
                ? Text("")
                : Text("No results match \"\(searchText)\".")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Filtered rows

    private var filteredRows: [ManagementRow] {
        var rows = buildRows()

        // Apply tab filter
        switch selectedTab {
        case .all:
            break // include everything
        case .orphaned:
            rows = rows.filter {
                if case .orphaned = $0 { return true }
                return false
            }
        case .broken:
            rows = rows.filter {
                if case .broken = $0 { return true }
                return false
            }
        }

        // Apply search text
        guard !searchText.isEmpty else { return rows }
        return rows.filter { row in
            row.displayName.localizedCaseInsensitiveContains(searchText)
            || row.displayPath.localizedCaseInsensitiveContains(searchText)
        }
    }

    /// Combine families + orphans + broken into a single sorted array.
    private func buildRows() -> [ManagementRow] {
        var rows: [ManagementRow] = []

        // Regular plugin families
        for family in library.families {
            rows.append(.family(family))
        }

        // Orphaned plugins
        for orphan in orphanedPlugins {
            rows.append(.orphaned(orphan))
        }

        // Broken symlinks
        for link in brokenSymlinks {
            rows.append(.broken(link))
        }

        // Sort by the active sort order
        let comparator = sortOrder.first ?? KeyPathComparator(\.displayName, comparator: .localizedStandard)
        return rows.sorted(using: comparator)
    }

    // MARK: Summary

    private var summaryString: String {
        let total = library.families.count
        let orphanCount = orphanedPlugins.count
        let brokenCount = brokenSymlinks.count

        var parts: [String] = ["\(total) plugin(s)"]
        if orphanCount > 0 { parts.append("\(orphanCount) orphaned") }
        if brokenCount > 0 { parts.append("\(brokenCount) broken") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

// MARK: - Analysis Logic

extension MainManagementWindow {

    /// Run the full analysis: collect orphaned bundles and broken symlinks
    /// across all standard plugin directories.
    func runAnalysis() async {
        isAnalyzing = true
        orphanedPlugins = []
        brokenSymlinks = []

        // Run both scans concurrently
        async let orphans = scanOrphanedPlugins()
        async let symlinks = scanBrokenSymlinks()

        let (orphanResults, symlinkResults) = await (orphans, symlinks)

        orphanedPlugins = orphanResults
        brokenSymlinks = symlinkResults
        isAnalyzing = false
    }

    /// Find orphaned plugin bundles: items in `(Unused)` directories whose
    /// original location no longer exists, plus bundles in standard plugin
    /// directories that are invalid or unreadable.
    private func scanOrphanedPlugins() async -> [OrphanedPlugin] {
        let dirs = PluginPath.discoverDirectories().map { $0.resolvingSymlinksInPath() }
        // Defer file enumeration to a non-MainActor context to avoid Swift 6
        // warnings about DirectoryEnumerator in async code.
        let result = await Task.detached(priority: .utility) {
            scanOrphanedPluginsSync(dirs: dirs)
        }.value
        return result
    }

    /// Find symlinks under standard plugin directories whose targets do not exist.
    private func scanBrokenSymlinks() async -> [BrokenSymlink] {
        let dirs = PluginPath.discoverDirectories().map { $0.resolvingSymlinksInPath() }
        let result = await Task.detached(priority: .utility) {
            scanBrokenSymlinksSync(dirs: dirs)
        }.value
        return result
    }
}

// MARK: - Free helpers (non-MainActor, safe for sync file I/O)

/// Synchronous orphan scan — runs off the main actor.
private func scanOrphanedPluginsSync(dirs: [URL]) -> [OrphanedPlugin] {
    let fm = FileManager.default
    var results: [OrphanedPlugin] = []
    results.reserveCapacity(16)

    for root in dirs {
        guard fm.fileExists(atPath: root.path) else { continue }

        // 1. Check (Unused) subdirectories for truly orphaned items
        let unusedDir = root.appendingPathComponent("(Unused)")
        if fm.fileExists(atPath: unusedDir.path),
           let unusedItems = try? fm.contentsOfDirectory(
               at: unusedDir, includingPropertiesForKeys: [.isSymbolicLinkKey],
               options: [.skipsHiddenFiles]
           ) {
            for url in unusedItems {
                let originalPath = root.appendingPathComponent(url.lastPathComponent)
                // If the original doesn't exist, this item is orphaned
                if !fm.fileExists(atPath: originalPath.path) {
                    let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
                    let isLink = info?.isSymbolicLink ?? false

                    // Skip broken symlinks — handled by the symlink scanner
                    if isLink {
                        let target = (try? fm.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                        if !fm.fileExists(atPath: target) { continue }
                    }

                    let (name, format) = extractBundleMeta(at: url)
                    results.append(OrphanedPlugin(
                        id: url.path,
                        path: url.path,
                        format: format,
                        name: name,
                        reason: .inUnusedDirectory(originalPath: originalPath.path)
                    ))
                }
            }
        }

        // 2. Check root directory for bundles that failed to parse
        guard let items = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { continue }

        for url in items where url.pathExtension == "vst3"
                               || url.pathExtension == "component"
                               || url.pathExtension == "clap"
        {
            // Skip symlinks — handled separately
            let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if info?.isSymbolicLink ?? false { continue }

            let plistURL = url.appendingPathComponent("Contents/Info.plist")
            guard let dict = NSDictionary(contentsOf: plistURL) else {
                results.append(OrphanedPlugin(
                    id: url.path,
                    path: url.path,
                    format: formatFromExtension(url.pathExtension),
                    name: url.deletingPathExtension().lastPathComponent,
                    reason: .invalidBundle(missingKey: "Info.plist")
                ))
                continue
            }

            if dict["CFBundleIdentifier"] as? String == nil {
                results.append(OrphanedPlugin(
                    id: url.path,
                    path: url.path,
                    format: formatFromExtension(url.pathExtension),
                    name: url.deletingPathExtension().lastPathComponent,
                    reason: .invalidBundle(missingKey: "CFBundleIdentifier")
                ))
            } else if dict["CFBundleName"] as? String == nil {
                results.append(OrphanedPlugin(
                    id: url.path,
                    path: url.path,
                    format: formatFromExtension(url.pathExtension),
                    name: url.deletingPathExtension().lastPathComponent,
                    reason: .invalidBundle(missingKey: "CFBundleName")
                ))
            }
        }
    }

    return results
}

/// Synchronous symlink scan — runs off the main actor.
private func scanBrokenSymlinksSync(dirs: [URL]) -> [BrokenSymlink] {
    let fm = FileManager.default
    var results: [BrokenSymlink] = []
    results.reserveCapacity(8)

    for root in dirs {
        guard fm.fileExists(atPath: root.path) else { continue }

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { continue }

        for case let url as URL in enumerator {
            let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard info?.isSymbolicLink ?? false else {
                continue
            }

            let target: String
            do {
                target = try fm.destinationOfSymbolicLink(atPath: url.path)
            } catch {
                results.append(BrokenSymlink(
                    id: url.path,
                    path: url.path,
                    target: "<unreadable>"
                ))
                enumerator.skipDescendants()
                continue
            }

            let targetExists: Bool
            if target.hasPrefix("/") {
                targetExists = fm.fileExists(atPath: target)
            } else {
                let parent = url.deletingLastPathComponent()
                let resolved = parent.appendingPathComponent(target).standardized
                targetExists = fm.fileExists(atPath: resolved.path)
            }

            if !targetExists {
                results.append(BrokenSymlink(
                    id: url.path,
                    path: url.path,
                    target: target
                ))
            }

            enumerator.skipDescendants()
        }
    }

    return results
}

/// Best-effort extraction of display name and format from a bundle URL.
private func extractBundleMeta(at url: URL) -> (name: String, format: PluginFormat?) {
    let plistURL = url.appendingPathComponent("Contents/Info.plist")
    if let dict = NSDictionary(contentsOf: plistURL),
       let name = dict["CFBundleName"] as? String {
        let fmt = formatFromExtension(url.pathExtension)
        return (name, fmt)
    }
    return (url.deletingPathExtension().lastPathComponent, formatFromExtension(url.pathExtension))
}

private func formatFromExtension(_ ext: String) -> PluginFormat? {
    switch ext {
    case "vst3":       .vst3
    case "component":  .au
    case "clap":       .clap
    default:           nil
    }
}

// MARK: - Management Skeleton Row

/// A single pulsing placeholder row used during the analysis phase.
private struct ManagementSkeletonRow: View {
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(nsColor: .separatorColor).opacity(0.3))
                .frame(width: 8, height: 8)

            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: .separatorColor).opacity(0.3))
                .frame(width: CGFloat.random(in: 100...200), height: 14)

            Spacer()

            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: .separatorColor).opacity(0.3))
                .frame(width: CGFloat.random(in: 120...240), height: 12)

            Spacer()

            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: .separatorColor).opacity(0.3))
                .frame(width: CGFloat.random(in: 80...160), height: 12)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 16)
        .opacity(pulse ? 0.4 : 0.8)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse.toggle()
            }
        }
    }
}

// MARK: - Preview

#Preview {
    MainManagementWindow()
        .environmentObject(PluginLibraryViewModel())
        .frame(width: 900, height: 500)
}
