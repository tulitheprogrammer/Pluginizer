import SwiftUI
import PluginFileManager

// MARK: - ManagersView

/// Sidebar destination listing official vendor manager apps.
///
/// Each row links to the vendor's own download page and, when the vendor publishes
/// a machine-readable version, badges a genuine update. See
/// [[vendor#Manager Update Detection]].
struct ManagersView: View {
    @EnvironmentObject private var library: PluginLibraryViewModel

    @State private var isChecking = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                installedSection
                missingSection
            }
            .padding(20)
        }
        .task {
            // Only re-check when we have nothing cached for this session.
            guard library.managerUpdates.isEmpty else { return }
            await runCheck()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Vendor Managers")
                .font(.largeTitle.bold())
            Text("Official apps that install, authorise and update each vendor's plugins. Open a vendor's page to download or repair its manager.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if library.managersWithUpdates > 0 {
                    Label(
                        "\(library.managersWithUpdates) manager update\(library.managersWithUpdates == 1 ? "" : "s") available",
                        systemImage: "arrow.down.circle.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                }

                if isChecking {
                    HStack(spacing: 4) {
                        ProgressView().scaleEffect(0.5).frame(width: 12, height: 12)
                        Text("Checking for updates…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: Installed

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Installed")
                .font(.headline)

            ForEach(library.detectedManagers) { manager in
                ManagerRow(
                    vendor: manager.vendor,
                    installedVersion: manager.version,
                    status: library.managerUpdates[manager.vendor]
                )
            }

            if library.detectedManagers.isEmpty {
                Text("No vendor managers detected. Run a scan, then refresh.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Missing

    /// Vendors whose plugins are installed but whose manager app is not.
    private var missingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !missingVendors.isEmpty {
                Text("Manager Not Installed")
                    .font(.headline)

                Text("These vendors have plugins on this Mac but no manager app. The vendor's own app is the supported way to authorise and update them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(missingVendors, id: \.self) { vendor in
                    ManagerRow(vendor: vendor, installedVersion: nil, status: nil)
                }
            }
        }
    }

    private var missingVendors: [VendorID] {
        let present = Set(library.detectedManagers.map(\.vendor))
        return library.vendorCounts
            .filter { $0.value > 0 && !present.contains($0.key) }
            .map(\.key)
            .sorted { $0.displayName < $1.displayName }
    }

    // MARK: Actions

    private func runCheck() async {
        isChecking = true
        await library.checkManagerUpdates()
        isChecking = false
    }
}

// MARK: - ManagerRow

private struct ManagerRow: View {
    let vendor: VendorID
    let installedVersion: String?
    let status: ManagerUpdateStatus?

    private var updateBadge: String? {
        guard case .updateAvailable(let latest) = status else { return nil }
        return latest
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .foregroundStyle(installedVersion == nil ? Color.secondary : Color.accentColor)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(vendor.displayName)
                        .font(.subheadline.weight(.semibold))

                    if let latest = updateBadge {
                        // Only a verified newer version badges, never `.unknown`.
                        Text("update \(latest)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.20), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let page = vendor.managerDownloadPage {
                Button(installedVersion == nil ? "Get Manager" : "Vendor Page") {
                    NSWorkspace.shared.open(page)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Open \(page.absoluteString)")
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        if let installedVersion {
            return "Installed · version \(installedVersion)"
        }
        return "Not installed"
    }
}
