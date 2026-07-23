import PluginRegistry
import SwiftUI

// MARK: - Menu Bar Content View

/// Lightweight menu bar popover for quick profile switching, DAW status, rescan,
/// and delta previews.
struct MenuBarContentView: View {
    @ObservedObject var library: PluginLibraryViewModel
    @State private var statusMessage: String?
    @State private var showSaveAlert = false
    @State private var newProfileName = ""
    /// Profile names that currently have a delta preview visible.
    @State private var expandedDelta: String? = nil
    /// Cached change counts (profile name → total delta changes).
    @State private var deltaCounts: [String: Int] = [:]
    /// Cached full delta descriptions for the expanded profile.
    @State private var deltaDetails: [String: String] = [:]

    /// The profile manager from the library, cached for delta queries.
    private var profileManager: PluginSetManager {
        library.profileManager
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // ── Header: DAW State + quick stats ──
            dawStatusRow

            HStack(spacing: 4) {
                Text("\(library.families.count) families")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if library.disabledCount > 0 {
                    Text("· \(library.disabledCount) disabled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if library.isLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                        .frame(width: 12, height: 12)
                }
            }

            Divider()

            // ── Profile switching with delta preview ──
            Text("Profiles")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            let profiles = library.profileNames
            if profiles.isEmpty {
                Text("No profiles saved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            } else {
                ForEach(profiles, id: \.self) { name in
                    profileRow(name: name)
                }
            }

            Divider()

            // ── Actions ──
            Button("Save Current State…") {
                showSaveAlert = true
            }

            Button("Rescan Library") {
                Task { await library.scan() }
                statusMessage = "Scanning…"
            }

            if library.isDAWActive, let alert = library.dawAlertMessage {
                Divider()
                Label(alert, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            Divider()

            // Status feedback
            if let msg = statusMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(10)
        .frame(width: 260)
        .alert("Save Current State", isPresented: $showSaveAlert) {
            TextField("Profile name", text: $newProfileName)
            Button("Save") {
                let name = newProfileName.trimmingCharacters(in: CharacterSet.whitespaces)
                guard !name.isEmpty else { return }
                library.saveCurrentStateAsProfile(named: name)
                statusMessage = "Profile saved"
                newProfileName = ""
            }
            Button("Cancel", role: .cancel) {
                newProfileName = ""
            }
        } message: {
            Text("Enter a name for the new profile to capture the current plugin state.")
        }
        .onAppear {
            refreshDeltas()
        }
        .onChange(of: library.profileNames) {
            refreshDeltas()
        }
        .onChange(of: library.families.count) {
            refreshDeltas()
        }
    }

    // MARK: Profile Row

    /// A single profile row showing name, change badge, and an optional delta
    /// detail expansion.
    private func profileRow(name: String) -> some View {
        let changeCount = deltaCounts[name] ?? 0
        let isExpanded = expandedDelta == name

        return VStack(spacing: 4) {
            HStack {
                // Main tap target
                Button(name) {
                    if library.isDAWActive {
                        statusMessage = "DAW is running — cannot apply profiles"
                        return
                    }
                    guard changeCount > 0 else {
                        statusMessage = "\"\(name)\" — already up to date"
                        return
                    }
                    library.applyProfile(named: name)
                    statusMessage = "Applied \"\(name)\" (\(changeCount) change(s))"
                    withAnimation(.easeInOut(duration: 0.15)) {
                        expandedDelta = nil
                    }
                    refreshDeltas()
                }
                .buttonStyle(.plain)

                Spacer()

                // Profile state indicator
                if library.currentActiveProfile == name {
                    Image(systemName: "checkmark")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }

                // Delta badge
                if changeCount > 0 {
                    Text("\(changeCount)")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(changeCount > 0 ? Color.orange : Color.clear)
                        )
                } else {
                    Image(systemName: "checkmark.circle")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                // Expand / collapse chevron
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isExpanded {
                        expandedDelta = nil
                    } else {
                        expandedDelta = name
                        // Compute details on demand
                        loadDeltaDetails(for: name)
                    }
                }
            }

            // Expanded delta breakdown
            if isExpanded, let details = deltaDetails[name] {
                Text(details)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
                    .padding(.trailing, 4)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: DAW status row

    private var dawStatusRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(library.isDAWActive ? Color.red : Color.green)
                .frame(width: 8, height: 8)
            Text(library.isDAWActive ? "DAW Active" : "Idle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "rectangle.3.group.bubble.left")
                .foregroundStyle(.tertiary)
                .font(.caption)
        }
    }

    // MARK: Delta helpers

    /// Refresh cached delta counts for all profiles by probing disk state
    /// in a background task.
    private func refreshDeltas() {
        Task(priority: .utility) {
            var counts: [String: Int] = [:]
            for name in library.profileNames {
                do {
                    if let delta = try profileManager.computeDelta(named: name) {
                        counts[name] = delta.totalChanges
                    }
                } catch {
                    // Profile file may have been deleted concurrently — skip.
                }
            }
            await MainActor.run {
                deltaCounts = counts
            }
        }
    }

    /// Compute and cache the detailed breakdown for a single profile's delta.
    private func loadDeltaDetails(for name: String) {
        Task(priority: .userInitiated) {
            do {
                guard let delta = try profileManager.computeDelta(named: name) else {
                    await MainActor.run { deltaDetails[name] = nil }
                    return
                }
                let lines: [String] = delta.changes.map { change in
                    let action = change.targetEnabled ? "Enable" : "Disable"
                    return "  \(action) \(change.entry.identifier) (\(change.entry.format.rawValue))"
                }
                let summary = "\(delta.enableCount) to enable · \(delta.disableCount) to disable"
                let detail = lines.joined(separator: "\n")
                let result = lines.isEmpty
                    ? "No changes needed — already up to date."
                    : "\(summary)\n\(detail)"
                await MainActor.run {
                    deltaDetails[name] = result
                }
            } catch {
                await MainActor.run { deltaDetails[name] = nil }
            }
        }
    }
}
