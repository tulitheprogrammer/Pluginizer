import SwiftUI
import PluginFileManager
import PluginRegistry

// MARK: - InstallSheet

/// Presents an assisted install: pick a product, download, inspect, choose formats,
/// approve, install, verify. The user approves before anything is written.
///
/// See [[vendor#Assisted Install Pipeline]].
struct InstallSheet: View {
    let vendor: VendorID
    @EnvironmentObject private var library: PluginLibraryViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var catalog = CatalogStore().load()
    @State private var search = ""
    @State private var selectedProduct: VendorProduct?
    @State private var job: InstallJob?
    @State private var isWorking = false
    @State private var installerURL: URL?
    @State private var failure: String?
    @State private var downloadedInstaller: DownloadResult?
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if let job {
                jobView(job)
            } else if vendor.installSupport == .catalogDriven {
                VStack(spacing: 0) {
                    productList
                    Divider()
                    dropZone(compact: true)
                }
            } else {
                // No catalog: the vendor's installers are login-gated, so the user
                // supplies the file. See [[vendor#Manual Installation Support]].
                dropZone(compact: false)
            }

            Divider()
            footer
        }
        .frame(minWidth: 560, minHeight: 460)
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Install from \(vendor.displayName)")
                .font(.title3.bold())
            Text("Pluginizer downloads the vendor's own installer, shows you exactly what it will write, then installs only the formats you pick.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    // MARK: Product list

    private var productList: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchField(text: $search, placeholder: "Search \(vendor.displayName) products…")
                .padding(.horizontal, 16)
                .padding(.top, 8)

            List(filteredProducts, selection: Binding(
                get: { selectedProduct?.id },
                set: { id in selectedProduct = products.first { $0.id == id } }
            )) { product in
                VStack(alignment: .leading, spacing: 2) {
                    Text(product.productName)
                        .font(.subheadline.weight(.medium))
                    Text(product.sku)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .tag(product.id)
            }
            .listStyle(.inset)
        }
    }

    private var products: [VendorProduct] {
        catalog.products(for: vendor)
    }

    private var filteredProducts: [VendorProduct] {
        guard !search.isEmpty else { return products }
        return products.filter {
            $0.productName.localizedCaseInsensitiveContains(search)
                || $0.sku.localizedCaseInsensitiveContains(search)
        }
    }

    // MARK: Drop zone

    /// Large rectangular target for a user-supplied installer.
    ///
    /// Vendors whose installers are login-gated (iZotope, Native Instruments, UVI,
    /// Softube) publish no unauthenticated download, so the user downloads the file
    /// themselves and drops it here. Pluginizer still verifies, inspects, and
    /// installs it through the same pipeline.
    private func dropZone(compact: Bool) -> some View {
        VStack(spacing: 12) {
            if !compact {
                VStack(spacing: 4) {
                    Text("\(vendor.displayName) installers require a login")
                        .font(.subheadline.weight(.semibold))
                    Text("Download the installer from your \(vendor.displayName) account, then drop it here. Pluginizer verifies and installs it — it never asks for your password.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }

            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: [8, 6])
                )
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(isTargeted ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.04))
                )
                .frame(maxWidth: .infinity, minHeight: compact ? 92 : 220, maxHeight: compact ? 92 : 260)
                .overlay {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: compact ? 22 : 34))
                            .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                        Text("Drop installer here")
                            .font(compact ? .callout : .headline)
                        Text("or click to choose a .pkg / .dmg / .zip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                    handleDrop(providers)
                }
                .onTapGesture { chooseInstallerFile() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Drop installer here, or click to choose a file")

            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(compact ? 12 : 20)
    }

    // MARK: Job

    private func jobView(_ job: InstallJob) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if job.step.isTerminal {
                    Image(systemName: job.step == .completed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(job.step == .completed ? .green : .red)
                } else {
                    ProgressView().scaleEffect(0.7)
                }
                Text(job.step.displayName)
                    .font(.headline)
                Spacer()
                if !job.detail.isEmpty {
                    Text(job.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if let signature = job.signature {
                Label(signature.source ?? "Signed", systemImage: "checkmark.seal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }

            if job.step == .awaitingConfirmation {
                payloadPicker(job)
            }

            if let message = job.errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }

    /// Format selection — the core of a per-format install.
    private func payloadPicker(_ job: InstallJob) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choose what to install")
                .font(.subheadline.weight(.semibold))

            ForEach(job.payloads) { payload in
                Toggle(isOn: Binding(
                    get: { job.isPayloadSelected(payload.packageID) },
                    set: { job.setPayload(payload.packageID, selected: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(payload.formatLabel)
                            .font(.callout)
                        if let bundle = payload.pluginBundles.first {
                            Text((bundle as NSString).lastPathComponent)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }

            let count = job.pendingBundles.count
            Text("\(count) plugin\(count == 1 ? "" : "s") will be installed")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(.horizontal, 16)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }

            Spacer()

            Button("Cancel") {
                job?.cancel()
                dismiss()
            }

            if let job, job.step == .awaitingConfirmation {
                Button("Install") { runInstall(job) }
                    .buttonStyle(.borderedProminent)
                    .disabled(job.pendingBundles.isEmpty)
            } else if job == nil {
                Button(isWorking ? "Downloading…" : "Download & Inspect") {
                    beginInstall()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedProduct == nil || isWorking)
            }
        }
        .padding(16)
    }

    // MARK: File intake

    /// Handle a dropped file. Providers must be loaded asynchronously, so the
    /// security scope is opened inside the callback and closed after copying.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil)
            else { return }

            Task { @MainActor in
                acceptInstaller(at: url)
            }
        }
        return true
    }

    /// Open a file picker for a user-supplied installer.
    private func chooseInstallerFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.init(filenameExtension: "pkg")!,
                                     .init(filenameExtension: "dmg")!,
                                     .init(filenameExtension: "zip")!]
        panel.message = "Choose the installer you downloaded from \(vendor.displayName)."

        guard panel.runModal() == .OK, let url = panel.url else { return }
        acceptInstaller(at: url)
    }

    /// Copy a user-supplied installer into our cache, then begin inspection.
    ///
    /// Copying (rather than using the original path) sidesteps sandbox scope
    /// lifetime: the dropped URL's access may expire before the install finishes.
    private func acceptInstaller(at url: URL) {
        failure = nil

        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let destination = cache
                .appending(path: "Pluginizer/Downloads", directoryHint: .isDirectory)
                .appending(path: url.lastPathComponent)

            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)

            downloadedInstaller = DownloadResult(
                fileURL: destination,
                byteCount: Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0),
                sha256: nil
            )
            installerURL = destination

            let job = InstallJob(productName: url.lastPathComponent, vendor: vendor)
            self.job = job
            isWorking = true

            Task {
                do {
                    try await job.prepare(installerURL: destination)
                } catch {
                    failure = error.localizedDescription
                }
                isWorking = false
            }
        } catch {
            failure = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    // MARK: Actions

    private func beginInstall() {
        guard let product = selectedProduct else { return }
        isWorking = true
        failure = nil

        let job = InstallJob(productName: product.productName, vendor: vendor)
        self.job = job

        Task {
            do {
                let downloader = InstallerDownloader()
                let url = try await downloader.resolveInstaller(for: product)
                let download = try await downloader.download(from: url)
                downloadedInstaller = download
                installerURL = download.fileURL

                try await job.prepare(installerURL: download.fileURL)
            } catch {
                failure = error.localizedDescription
            }
            isWorking = false
        }
    }

    private func runInstall(_ job: InstallJob) {
        guard let installerURL else { return }
        isWorking = true

        Task {
            do {
                try job.install(installerURL: installerURL) { created in
                    // Verification: the expected bundles must have appeared on disk.
                    created.allSatisfy { FileManager.default.fileExists(atPath: $0) }
                }

                if let download = downloadedInstaller {
                    InstallerDownloader().cleanUp(download)
                }

                await library.scan()
                library.adoptPlugins(from: vendor)
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            isWorking = false
        }
    }
}
