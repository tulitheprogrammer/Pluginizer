import SwiftUI
import PluginFileManager
import PluginRegistry

// MARK: - NSSearchField Wrapper (avoids .searchable() responder-chain bug on macOS)

struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.bezelStyle = .roundedBezel
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        nsView.stringValue = text
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    class Coordinator: NSObject, NSSearchFieldDelegate {
        @Binding var text: String

        init(text: Binding<String>) {
            self._text = text
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSearchField else { return }
            text = field.stringValue
        }
    }
}

// MARK: - Display Mode

/// Toggle between grid (card) and list (full-width row) layouts.
private enum PluginDisplayMode: String, CaseIterable, Identifiable {
    case grid
    case list
    var id: String { rawValue }
}

enum SidebarItem: Hashable, Identifiable {
    case allPlugins
    case needsUpgrade
    case duplicates
    case management
    /// Dedicated list of official vendor manager apps and their download links.
    case managers
    case vendorApps
    case category(PluginCategory)
    case vendor(String)

    var id: String {
        switch self {
        case .allPlugins:              "all"
        case .needsUpgrade:            "needsUpgrade"
        case .duplicates:              "duplicates"
        case .management:              "management"
        case .managers:                "managers"
        case .vendorApps:              "vendorApps"
        case .category(let cat):       "cat:\(cat.rawValue)"
        case .vendor(let name):        "vendor:\(name)"
        }
    }

    var label: String {
        switch self {
        case .allPlugins:              "All Plugins"
        case .needsUpgrade:            "Needs Upgrade"
        case .duplicates:              "Duplicates"
        case .management:              "Management"
        case .managers:                "Managers"
        case .vendorApps:              "Vendors"
        case .category(let cat):       cat.displayName
        case .vendor(let name):        name
        }
    }

    var icon: String {
        switch self {
        case .allPlugins:              "square.grid.3x2"
        case .needsUpgrade:            "arrow.up.circle.badge.clock"
        case .duplicates:              "square.on.square"
        case .management:              "tray.full"
        case .managers:                "shippingbox"
        case .vendorApps:              "building.2.crop.circle"
        case .category(let cat):       cat.sfSymbol
        case .vendor:                  "building.2"
        }
    }
}

// MARK: - Main Content View

struct MainContentView: View {
    @EnvironmentObject private var library: PluginLibraryViewModel
    @State private var selectedItem: SidebarItem? = .allPlugins
    @State private var searchText = ""
    @State private var sortOrder = PluginSortOrder()
    @State private var showSaveProfileAlert = false
    @State private var newProfileName = ""
    @State private var profileToDelete: String? = nil

    // Sidebar section disclosure, persisted with @AppStorage so the layout survives
    // relaunches. macOS 14's `Section(isExpanded:)` supplies the disclosure chevron.
    @AppStorage("sidebar.updatesExpanded") private var updatesExpanded = true
    @AppStorage("sidebar.libraryExpanded") private var libraryExpanded = true
    @AppStorage("sidebar.categoriesExpanded") private var categoriesExpanded = true
    @AppStorage("sidebar.vendorsExpanded") private var vendorsExpanded = true
    @AppStorage("sidebar.profilesExpanded") private var profilesExpanded = true
    @State private var displayMode: PluginDisplayMode = .grid

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            VStack(spacing: 0) {
                // Search bar — placed directly in the view hierarchy, NOT in toolbar
                SearchField(text: $searchText, placeholder: "Search plugins by name or identifier…")
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                detailView
            }
            .navigationTitle(detailTitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    sortMenu

                    Picker("Display", selection: $displayMode) {
                        Image(systemName: "square.grid.2x2")
                            .tag(PluginDisplayMode.grid)
                        Image(systemName: "list.bullet")
                            .tag(PluginDisplayMode.list)
                    }
                    .pickerStyle(.segmented)
                    .help("Switch between grid and list view")
                }
            }
        }
        .onChange(of: sortOrder.field) { library.setSortOrder(sortOrder) }
        .onChange(of: sortOrder.direction) { library.setSortOrder(sortOrder) }
        // `families` is published already sorted by the view model; re-sorting here
        // would write `families` a second time on every scan update and double
        // every re-render. The disk-size map only affects the `.size` sort, which
        // `sortFamilies` re-applies once sizes arrive.
        .onChange(of: library.familyDiskSizes.count) {
            guard sortOrder.field == .size else { return }
            library.sortFamilies(by: sortOrder)
        }
    }

    private var searchToolbarField: some View {
        SearchField(text: $searchText, placeholder: "Search plugins by name or identifier…")
            .frame(width: 200)
    }

    private var detailTitle: String {
        let count = selectedItem == .management ? 0 : filteredFamilies.count
        return count == 1 ? "1 Plugin" : "\(count) Plugins"
    }

    private var sortMenu: some View {
        Menu {
            ForEach(PluginSortField.allCases) { field in
                Button {
                    if sortOrder.field == field {
                        sortOrder.direction = sortOrder.direction == .ascending ? .descending : .ascending
                    } else {
                        sortOrder.field = field
                        sortOrder.direction = .ascending
                    }
                } label: {
                    HStack {
                        Text(field.rawValue)
                        Spacer()
                        if sortOrder.field == field {
                            Image(systemName: sortOrder.direction.symbol)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption)
                Text(sortOrder.field.rawValue)
                    .font(.caption)
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selectedItem) {
            if library.outdatedCount > 0 {
                Section(isExpanded: $updatesExpanded) {
                    SidebarRow(
                        item: .needsUpgrade,
                        count: library.outdatedCount,
                        tint: .orange
                    )
                } header: {
                    Text("Updates")
                }
            }

            Section(isExpanded: $libraryExpanded) {
                SidebarRow(item: .allPlugins, count: library.families.count)
                SidebarRow(item: .duplicates, count: library.families.filter(\.isDuplicate).count)
                SidebarRow(item: .management, count: 0)
                SidebarRow(
                    item: .managers,
                    count: library.detectedManagers.count,
                    badge: library.managersWithUpdates
                )
                SidebarRow(item: .vendorApps, count: library.detectedManagers.count)
            } header: {
                Text("Library")
            }

            Section(isExpanded: $categoriesExpanded) {
                ForEach(library.categories, id: \.0) { cat, families in
                    SidebarRow(item: .category(cat), count: families.count)
                }
            } header: {
                Text("Categories")
            }

            Section(isExpanded: $vendorsExpanded) {
                ForEach(library.vendors, id: \.0) { vendor, families in
                    SidebarRow(item: .vendor(vendor), count: families.count)
                }
            } header: {
                Text("Vendors")
            }

            // Profiles section
            Section(isExpanded: $profilesExpanded) {
                if library.profileNames.isEmpty {
                    Text("No saved profiles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                } else {
                    ForEach(library.profileNames, id: \.self) { name in
                        HStack {
                            Label(name, systemImage: "rectangle.stack")
                                .lineLimit(1)

                            Spacer()

                            if library.currentActiveProfile == name {
                                Image(systemName: "checkmark")
                                    .font(.caption)
                                    .foregroundStyle(.blue)
                            }
                        }
                        .contextMenu {
                            Button("Apply") {
                                library.applyProfile(named: name)
                            }
                            Button("Delete…") {
                                profileToDelete = name
                            }
                        }
                    }
                }

                Button {
                    showSaveProfileAlert = true
                } label: {
                    Label("Save Current State…", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            } header: {
                Text("Profiles")
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #endif
        .alert("Save Profile", isPresented: $showSaveProfileAlert) {
            TextField("Profile name", text: $newProfileName)
            Button("Save") {
                let name = newProfileName.trimmingCharacters(in: CharacterSet.whitespaces)
                guard !name.isEmpty else { return }
                library.saveCurrentStateAsProfile(named: name)
                newProfileName = ""
            }
            Button("Cancel", role: .cancel) {
                newProfileName = ""
            }
        } message: {
            Text("Capture the current plugin enable/disable state as a named profile.")
        }
        .alert("Delete Profile?", isPresented: .init(
            get: { profileToDelete != nil },
            set: { if !$0 { profileToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let name = profileToDelete {
                    library.deleteProfile(named: name)
                }
                profileToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                profileToDelete = nil
            }
        } message: {
            Text("This will permanently delete the profile \"\(profileToDelete ?? "")\". This does not affect your plugins.")
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detailView: some View {
        VStack(spacing: 0) {
            // DAW warning banner
            if library.isDAWActive {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("A DAW is running — toggling and profile changes are disabled.")
                        .font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
            }

            if library.isLoading {
                LoadingGridView()
            } else if !library.errorMessage.isEmpty {
                ContentUnavailableView(
                    "Scan Error",
                    systemImage: "exclamationmark.triangle",
                    description: Text(library.errorMessage)
                )
            } else if selectedItem == .management {
                MainManagementWindow()
            } else if selectedItem == .managers {
                ManagersView()
            } else if selectedItem == .vendorApps {
                VendorManagementView()
            } else {
                switch displayMode {
                case .grid:
                    GridInspectorView(
                        searchText: $searchText,
                        families: filteredFamilies,
                        diskSizes: library.familyDiskSizes
                    )
                case .list:
                    ListInspectorView(
                        searchText: $searchText,
                        families: filteredFamilies,
                        diskSizes: library.familyDiskSizes
                    )
                }
            }
        }
    }

    private var filteredFamilies: [PluginFamily] {
        let source: [PluginFamily]
        switch selectedItem {
        case .none, .allPlugins, .management, .managers, .vendorApps:
            source = library.families
        case .needsUpgrade:
            source = library.families.filter { library.outdatedFamilyIDs.contains($0.id) }
        case .duplicates:
            source = library.families.filter(\.isDuplicate)
        case .category(let cat):
            source = library.familiesByCategory[cat] ?? []
        case .vendor(let name):
            source = library.familiesByVendor[name] ?? []
        }

        guard !searchText.isEmpty else { return source }
        return source.filter { f in
            f.name.localizedCaseInsensitiveContains(searchText)
            || f.identifierRoot.localizedCaseInsensitiveContains(searchText)
        }
    }
}

// MARK: - Loading Skeleton Grid

/// Placeholder cards shown during the async scan process.
private struct LoadingGridView: View {
    private let columns = [
        GridItem(.adaptive(minimum: 300, maximum: 380), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Scanning plugins…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(0..<6, id: \.self) { _ in
                        SkeletonCard()
                    }
                }
                .padding()
                .redacted(reason: .placeholder)
            }
        }
    }
}

private struct SkeletonCard: View {
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 4)
                        .frame(width: 140, height: 14)
                    RoundedRectangle(cornerRadius: 4)
                        .frame(width: 100, height: 10)
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach(0..<2, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8)
                            .frame(width: 36, height: 16)
                    }
                }
            }

            Divider()

            ForEach(0..<2, id: \.self) { _ in
                HStack(spacing: 6) {
                    Circle().frame(width: 6, height: 6)
                    RoundedRectangle(cornerRadius: 4).frame(width: 50, height: 10)
                    Spacer()
                    RoundedRectangle(cornerRadius: 4).frame(width: 40, height: 10)
                }
            }

            Divider()

            HStack {
                RoundedRectangle(cornerRadius: 4).frame(width: 80, height: 12)
                Spacer()
                RoundedRectangle(cornerRadius: 10).frame(width: 36, height: 20)
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .opacity(pulse ? 0.5 : 1.0)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulse.toggle()
            }
        }
    }
}

// MARK: - Sidebar Row

private struct SidebarRow: View {
    let item: SidebarItem
    let count: Int
    /// Trailing badge for actionable rows (e.g. pending manager updates).
    var badge: Int = 0
    /// Row tint. Kept as a parameter so no modifier wraps this view and steals the tag.
    var tint: Color?

    var body: some View {
        Label {
            HStack {
                Text(item.label)
                Spacer()
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } icon: {
            Image(systemName: item.icon)
        }
        // The badge must be applied here, before `.tag`. Applying it outside this
        // view wraps the row and the List loses the selection tag, so clicking the
        // row does nothing.
        .badge(badge)
        .foregroundStyle(tint ?? Color.primary)
        .tag(item)
        .listRowSeparator(.hidden)
        .listRowBackground(
            item == .needsUpgrade
                ? Color.orange.opacity(0.12)
                : nil
        )
    }
}

// MARK: - Grid Inspector View

struct GridInspectorView: View {
    @Binding var searchText: String
    let families: [PluginFamily]
    let diskSizes: [String: Int64]

    private let columns = [
        GridItem(.adaptive(minimum: 300, maximum: 380), spacing: 12)
    ]

    var body: some View {
        ScrollView {
            if families.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "No Plugins" : "No Results",
                    systemImage: searchText.isEmpty ? "square.grid.3x2" : "magnifyingglass",
                    description: Text(searchText.isEmpty
                        ? "Run a scan to discover installed plugins."
                        : "No plugins match \"\(searchText)\"")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(families) { family in
                        PluginCardView(family: family, diskBytes: diskSizes[family.id] ?? 0)
                    }
                }
                .padding()
                .id(families.map(\.id).joined())
            }
        }
    }
}

// MARK: - List Inspector View

/// Full-width list layout.
struct ListInspectorView: View {
    @Binding var searchText: String
    let families: [PluginFamily]
    let diskSizes: [String: Int64]

    var body: some View {
        ScrollView {
            if families.isEmpty {
                ContentUnavailableView(
                    searchText.isEmpty ? "No Plugins" : "No Results",
                    systemImage: searchText.isEmpty ? "list.bullet" : "magnifyingglass",
                    description: Text(searchText.isEmpty
                        ? "Run a scan to discover installed plugins."
                        : "No plugins match \"\(searchText)\"")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(families) { family in
                        PluginListRowView(family: family, diskBytes: diskSizes[family.id] ?? 0)
                    }
                }
                .padding()
                .id(families.map(\.id).joined())
            }
        }
    }
}

// MARK: - Plugin List Row View

private struct PluginListRowView: View {
    let family: PluginFamily
    let diskBytes: Int64

    @EnvironmentObject private var library: PluginLibraryViewModel

    private var isOutdated: Bool {
        library.outdatedFamilyIDs.contains(family.id)
    }

    var body: some View {
        HStack(spacing: 12) {
            PluginThumbnail(family: family, size: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(family.name)
                    .font(.headline)
                    .lineLimit(1)

                Text(family.identifierRoot)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isOutdated {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.caption2)
                        Text("Update available")
                            .font(.caption2)
                    }
                    .foregroundStyle(.orange)
                }

                if family.isDuplicate {
                    HStack(spacing: 4) {
                        Image(systemName: "square.on.square")
                            .font(.caption2)
                        Text("\(family.variants.count) formats")
                            .font(.caption2)
                    }
                    .foregroundStyle(.purple)
                }
            }
            .frame(minWidth: 140, alignment: .leading)

            HStack(spacing: 4) {
                ForEach(Array(family.availableFormats).sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { format in
                    FormatBadge(format: format)
                }
            }

            Spacer()

            // Variants: status dot + format + version
            HStack(spacing: 12) {
                ForEach(Array(family.variants.enumerated()), id: \.offset) { _, variant in
                    let variantLatest = isOutdated ? library.latestVersion(for: family.id) : nil
                    HStack(spacing: 4) {
                        Circle()
                            .fill(variant.unusedPath == nil ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(formatDisplayNameHelper(variant.info.format))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let latest = variantLatest {
                            Text("v\(variant.info.version)  →  v\(latest)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .monospacedDigit()
                        } else {
                            Text("v\(variant.info.version)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }
            }

            Label {
                Text(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file))
                    .font(.caption)
                    .monospacedDigit()
            } icon: {
                Image(systemName: "internaldrive")
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 60, alignment: .trailing)

            ToggleButton(
                isOn: family.isFullyEnabled,
                disabled: library.isDAWActive
            ) {
                Task { await library.toggleFamily(family, enable: !family.isFullyEnabled) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.04), radius: 1, y: 0.5)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    isOutdated ? Color.orange : family.isDuplicate ? Color.purple.opacity(0.6) : Color(nsColor: .separatorColor),
                    lineWidth: isOutdated || family.isDuplicate ? 1.5 : 0.5
                )
        )
    }
}

private func formatDisplayNameHelper(_ format: PluginFormat) -> String {
    switch format {
    case .vst3: return "VST3"
    case .au:   return "AU"
    case .clap: return "CLAP"
    case .waves: return "Waves"
    }
}

// MARK: - Plugin Card View

struct PluginCardView: View {
    let family: PluginFamily
    let diskBytes: Int64

    @EnvironmentObject private var library: PluginLibraryViewModel

    private var isOutdated: Bool {
        library.outdatedFamilyIDs.contains(family.id)
    }

    /// The cached latest version for this family.
    private var latestCachedVersion: String? {
        library.latestVersion(for: family.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row
            HStack(alignment: .top, spacing: 10) {
                // Thumbnail or fallback category icon
                PluginThumbnail(family: family, size: 64)

                VStack(alignment: .leading, spacing: 2) {
                    Text(family.name)
                        .font(.headline)
                        .lineLimit(1)

                    Text(family.identifierRoot)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                // Format badges
                HStack(spacing: 4) {
                    ForEach(Array(family.availableFormats).sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { format in
                        FormatBadge(format: format)
                    }
                }
            }

            // Outdated badge
            if isOutdated, let latest = latestCachedVersion {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.circle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text("Update v\(latest) available")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            // Duplicate indicator
            if family.isDuplicate {
                HStack(spacing: 4) {
                    Image(systemName: "square.on.square")
                        .foregroundStyle(.purple)
                        .font(.caption)
                    Text("Installed in \(family.variants.count) formats")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                }
            }

            Divider()

            // Variant list (version + disk per variant)
            ForEach(Array(family.variants.enumerated()), id: \.offset) { _, variant in
                let latest = isOutdated ? library.latestVersion(for: family.id) : nil
                VariantRow(variant: variant, diskBytes: diskBytes / Int64(max(family.variants.count, 1)), latestVersion: latest)
            }

            // Footer: aggregated disk footprint + toggle
            HStack {
                Label {
                    Text(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file))
                        .font(.caption)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(.secondary)
                }

                Spacer()

                ToggleButton(
                    isOn: family.isFullyEnabled,
                    disabled: library.isDAWActive
                ) {
                    Task { await library.toggleFamily(family, enable: !family.isFullyEnabled) }
                }
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    isOutdated ? Color.orange : family.isDuplicate ? Color.purple.opacity(0.6) : Color(nsColor: .separatorColor),
                    lineWidth: isOutdated || family.isDuplicate ? 1.5 : 0.5
                )
        )
    }
}

// MARK: - Plugin Thumbnail

/// Displays a plugin's thumbnail image, falling back to the category SF Symbol.
private struct PluginThumbnail: View {
    let family: PluginFamily
    let size: CGFloat

    var body: some View {
        // Grab the first variant's thumbnail path (all variants of a family
        // share the same bundle structure; any enabled variant will do).
        if let thumbPath = family.variants.first(where: { $0.unusedPath == nil })?.thumbnailPath
            ?? family.variants.first?.thumbnailPath,
           !thumbPath.isEmpty,
           let nsImage = NSImage(contentsOfFile: thumbPath) {
            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .cornerRadius(6)
        } else {
            // Fallback: category SF Symbol
            Image(systemName: family.category.sfSymbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundColor(.accentColor)
                .frame(width: size, height: size)
                .background(Color.accentColor.opacity(0.12))
                .cornerRadius(6)
        }
    }
}

// MARK: - Variant Row

private struct VariantRow: View {
    let variant: ScannedPlugin
    let diskBytes: Int64
    /// If non-nil, this variant has an update available to this version.
    let latestVersion: String?

    private var isOutdated: Bool { latestVersion != nil }

    var body: some View {
        HStack(spacing: 6) {
            // Status indicator
            Circle()
                .fill(variant.unusedPath == nil ? Color.green : Color.orange)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 1) {
                Text(formatDisplayName(variant.info.format))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if isOutdated, let latest = latestVersion {
                    Text("v\(variant.info.version)  →  v\(latest)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .monospacedDigit()
                } else {
                    Text("v\(variant.info.version)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }

            Spacer()

            if diskBytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: diskBytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
    }

    private func formatDisplayName(_ format: PluginFormat) -> String {
        switch format {
        case .vst3: return "VST3"
        case .au:   return "Audio Unit"
        case .clap: return "CLAP"
        case .waves: return "Waves"
        }
    }
}

// MARK: - Format Badge (polished)

struct FormatBadge: View {
    let format: PluginFormat

    var body: some View {
        Label {
            Text(format.rawValue.uppercased())
                .font(.caption2)
                .fontWeight(.semibold)
        } icon: {
            Image(systemName: iconName)
                .font(.caption2)
        }
        .foregroundStyle(badgeColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(badgeColor.opacity(0.12))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(badgeColor.opacity(0.25), lineWidth: 0.5)
        )
    }

    private var iconName: String {
        switch format {
        case .vst3: return "cube"
        case .au:   return "waveform"
        case .clap: return "sparkle"
        case .waves: return "wave.3.left"
        }
    }

    private var badgeColor: Color {
        switch format {
        case .vst3: return .blue
        case .au:   return .purple
        case .clap: return .orange
        case .waves: return .mint
        }
    }
}

// MARK: - Custom Toggle Button (pointing-hand cursor)

/// A custom toggle that reliably shows a pointing-hand cursor.
/// Uses drawn shapes instead of `ToggleStyle(.switch)` to avoid NSSwitch event capture.
private struct ToggleButton: View {
    let isOn: Bool
    let disabled: Bool
    let action: @MainActor () -> Void

    var body: some View {
        ZStack {
            // Track
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(disabled
                    ? Color(nsColor: .disabledControlTextColor).opacity(0.15)
                    : (isOn ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(disabled ? 0.3 : 0.5), lineWidth: 0.5)
                )
                .frame(width: 30, height: 18)

            // Thumb
            Circle()
                .fill(disabled
                    ? Color(nsColor: .disabledControlTextColor).opacity(0.4)
                    : Color(nsColor: .controlTextColor)
                )
                .frame(width: 12, height: 12)
                .shadow(color: .black.opacity(disabled ? 0 : 0.1), radius: 1, y: 0.5)
                .offset(x: isOn ? 7 : -7)
        }
        .animation(.interpolatingSpring(stiffness: 300, damping: 20), value: isOn)
        .padding(4)
        .contentShape(Rectangle())
        .onTapGesture { action() }
        #if os(macOS)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                NSCursor.pointingHand.push()
            case .ended:
                NSCursor.pop()
            }
        }
        #endif
        .opacity(disabled ? 0.5 : 1)
        .allowsHitTesting(!disabled)
    }
}
