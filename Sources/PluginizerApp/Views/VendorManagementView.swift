import SwiftUI
import PluginFileManager
import PluginRegistry

// MARK: - VendorManagementView

/// Vendor adoption and integrity screen.
///
/// Adoption is bookkeeping only — it records which vendor owns which plugin and
/// never moves files, so vendor managers keep working. See
/// [[vendor#Adoption Moves Zero Files]].
struct VendorManagementView: View {
    @EnvironmentObject private var library: PluginLibraryViewModel

    /// Vendor whose install sheet is open, if any.
    @State private var installingVendor: VendorID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if !library.detectedManagers.isEmpty {
                    managersSection
                }

                vendorsSection

                if !integrityFindings.isEmpty {
                    integritySection
                }
            }
            .padding(20)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Vendors")
                .font(.largeTitle.bold())
            Text("Adopting a vendor records its plugins for management. Files are never moved, so vendor managers keep working.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if library.managedPlugins.isEmpty {
                Label("No plugins adopted yet", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            } else {
                Label(
                    "\(library.managedPlugins.count) plugins adopted across \(adoptedVendorCount) vendors",
                    systemImage: "checkmark.seal"
                )
                .font(.caption)
                .foregroundStyle(.green)
                .padding(.top, 2)
            }
        }
    }

    // MARK: Managers

    private var managersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Detected Manager Apps")
                .font(.headline)

            ForEach(library.detectedManagers, id: \.path) { manager in
                HStack(spacing: 10) {
                    Image(systemName: "app.badge.checkmark")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(manager.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(manager.path)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Text(manager.version ?? "—")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.vertical, 3)
            }
        }
    }

    // MARK: Vendors

    private var vendorsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Installed Vendors")
                .font(.headline)

            ForEach(attributedVendors, id: \.vendor) { entry in
                VendorRow(
                    vendor: entry.vendor,
                    pluginCount: entry.count,
                    adoptedCount: adoptedCount(for: entry.vendor),
                    managerInstalled: library.detectedManagers.contains { $0.vendor == entry.vendor },
                    fullyAdopted: isFullyAdopted(entry.vendor),
                    onAdopt: { library.adoptPlugins(from: entry.vendor) },
                    onRelease: { library.releaseAdoption(for: entry.vendor) },
                    onInstall: entry.vendor.installSupport == .catalogDriven
                        ? { installingVendor = entry.vendor }
                        : nil
                )
            }

            if attributedVendors.isEmpty {
                Text("No vendor plugins found in the current scan.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $installingVendor) { vendor in
            InstallSheet(vendor: vendor)
                .environmentObject(library)
        }
    }

    // MARK: Integrity

    private var integritySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Integrity Check")
                .font(.headline)

            Text("These adopted plugins differ from what was recorded. A vendor app update or reinstall usually causes this — and silently re-enables a disabled plugin.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(integrityFindings) { finding in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: finding.issues.contains(where: \.isBlocking)
                          ? "exclamationmark.octagon.fill"
                          : "arrow.triangle.2.circlepath")
                        .foregroundStyle(finding.issues.contains(where: \.isBlocking) ? .red : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(finding.record.identifierRoot)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        ForEach(finding.issues, id: \.self) { issue in
                            Text(issue.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 3)
            }
        }
    }

    // MARK: Derived state

    private var attributedVendors: [(vendor: VendorID, count: Int)] {
        library.vendorCounts
            .filter { $0.value > 0 }
            .map { (vendor: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    private var adoptedVendorCount: Int {
        Set(library.managedPlugins.map(\.vendor)).count
    }

    private func adoptedCount(for vendor: VendorID) -> Int {
        library.managedPlugins.filter { $0.vendor == vendor }.count
    }

    /// `true` when every scanned plugin of this vendor has an adoption record.
    private func isFullyAdopted(_ vendor: VendorID) -> Bool {
        library.isVendorFullyAdopted(vendor)
    }

    /// Adoption records that no longer match the current scan.
    private var integrityFindings: [IntegrityFinding] {
        guard !library.managedPlugins.isEmpty else { return [] }
        let plugins = library.families.flatMap(\.variants)
        return ManagedPluginStore()
            .integrityFindings(in: library.managedPlugins, currentPlugins: plugins)
    }
}

// MARK: - VendorRow

private struct VendorRow: View {
    let vendor: VendorID
    let pluginCount: Int
    let adoptedCount: Int
    let managerInstalled: Bool
    /// Owned by the view model so the rule lives in one place.
    let fullyAdopted: Bool
    let onAdopt: () -> Void
    let onRelease: () -> Void
    /// Non-nil only for vendors Pluginizer can install end-to-end.
    var onInstall: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(vendor.displayName)
                        .font(.subheadline.weight(.semibold))

                    if managerInstalled {
                        Text("app installed")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }

                    // Only Softube and UVI can drop their manager entirely.
                    if managerInstalled && !vendor.requiresManagerAfterInstall {
                        Text("manager removable")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.18), in: Capsule())
                    }
                }

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if adoptedCount > 0 {
                Text("\(adoptedCount)/\(pluginCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button("Release", action: onRelease)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Remove adoption records. Plugin files are left untouched.")
            }

            if let onInstall {
                Button("Install…", action: onInstall)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Download and install only the formats you choose.")
            }

            Button(fullyAdopted ? "Re-adopt" : "Adopt", action: onAdopt)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(pluginCount == 0)
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        var parts = ["\(pluginCount) plugin\(pluginCount == 1 ? "" : "s")"]

        // Content vendors keep most of their data outside the bundle.
        if vendor.hasExternalContent {
            parts.append("content libraries not managed")
        }

        switch vendor.installSupport {
        case .catalogDriven:
            parts.append("installs available")
        case .userSuppliedFile:
            parts.append("installer needed")
        case .adoptOnly:
            parts.append("adopt only — install via vendor app")
        case .notSupported:
            parts.append("adopt only")
        }

        return parts.joined(separator: " · ")
    }
}
