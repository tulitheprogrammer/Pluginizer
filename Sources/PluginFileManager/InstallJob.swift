import Foundation

// MARK: - InstallStep

/// The ordered stages of an assisted install.
///
/// Each stage is observable so the UI can show progress and offer cancellation
/// between steps. See [[vendor#Assisted Install Pipeline]].
public enum InstallStep: String, Codable, Sendable, CaseIterable {
    case resolve
    case download
    case verify
    case inspect
    case awaitingConfirmation = "awaiting-confirmation"
    case install
    case rescan
    case verifyInstalled = "verify-installed"
    case record
    case completed
    case failed
    case cancelled

    public var displayName: String {
        switch self {
        case .resolve: return "Resolving download"
        case .download: return "Downloading"
        case .verify: return "Verifying signature"
        case .inspect: return "Inspecting package"
        case .awaitingConfirmation: return "Waiting for approval"
        case .install: return "Installing"
        case .rescan: return "Rescanning plugins"
        case .verifyInstalled: return "Verifying installation"
        case .record: return "Recording provenance"
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    /// Steps that begin executing work, in order.
    public static let executionOrder: [InstallStep] = [
        .resolve, .download, .verify, .inspect,
        .awaitingConfirmation, .install, .rescan, .verifyInstalled, .record,
    ]

    public var isTerminal: Bool {
        self == .completed || self == .failed || self == .cancelled
    }
}

// MARK: - InstallJobError

public enum InstallJobError: Error, LocalizedError {
    case cancelled
    case noInstallerResolved
    case verificationFailed(expected: [String], found: [String])
    case userDeclined

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Installation cancelled."
        case .noInstallerResolved:
            return "Could not resolve a download for this product."
        case .verificationFailed(let expected, let found):
            return "Install did not produce the expected plugins. Expected: \(expected.joined(separator: ", ")). Found: \(found.isEmpty ? "none" : found.joined(separator: ", "))."
        case .userDeclined:
            return "Installation was not approved."
        }
    }
}

// MARK: - InstallJob

/// A single assisted-install run, observable by the UI.
///
/// The job owns the ordering and cancellation policy; `InstallerRunner` owns the
/// mechanics. Keeping them separate means the risky filesystem work is testable
/// without the state machine and vice versa.
@MainActor
public final class InstallJob: ObservableObject {
    public let productName: String
    public let vendor: VendorID

    @Published public private(set) var step: InstallStep = .resolve
    @Published public private(set) var detail: String = ""
    @Published public private(set) var errorMessage: String?
    /// Payloads discovered during inspection, awaiting user approval.
    @Published public private(set) var payloads: [PackagePayload] = []
    /// Signature identity shown to the user before they approve.
    @Published public private(set) var signature: PackageSignature?
    /// Sub-packages the user deselected (e.g. AU when they only want VST3).
    @Published public private(set) var deselectedPayloadIDs: Set<String> = []

    private let runner: InstallerRunner
    private var result: InstallResult?
    private var isCancelled = false

    public init(productName: String, vendor: VendorID, runner: InstallerRunner = InstallerRunner()) {
        self.productName = productName
        self.vendor = vendor
        self.runner = runner
    }

    // MARK: Cancellation

    public func cancel() {
        isCancelled = true
        if !step.isTerminal {
            step = .cancelled
        }
    }

    private func checkCancellation() throws {
        if isCancelled { throw InstallJobError.cancelled }
    }

    // MARK: Payload selection

    /// Toggle a sub-package (e.g. the AU component) on or off.
    public func setPayload(_ packageID: String, selected: Bool) {
        if selected {
            deselectedPayloadIDs.remove(packageID)
        } else {
            deselectedPayloadIDs.insert(packageID)
        }
    }

    public func isPayloadSelected(_ packageID: String) -> Bool {
        !deselectedPayloadIDs.contains(packageID)
    }

    /// Payloads that will actually be installed.
    public var selectedPayloadIDs: Set<String> {
        Set(payloads.map(\.packageID)).subtracting(deselectedPayloadIDs)
    }

    /// Plugin bundles that will be created, for the confirmation sheet.
    public var pendingBundles: [String] {
        payloads
            .filter { isPayloadSelected($0.packageID) }
            .flatMap(\.pluginBundles)
    }

    // MARK: Execution

    /// Run the pipeline up to the confirmation gate, then stop.
    ///
    /// Returns the payloads so the caller can present them for approval before
    /// calling `install()`.
    @discardableResult
    public func prepare(installerURL: URL, expectedIdentifiers: [String] = []) async throws -> [PackagePayload] {
        step = .resolve
        detail = installerURL.lastPathComponent

        do {
            try checkCancellation()

            step = .verify
            let verified = try runner.verifySignature(at: installerURL)
            try checkCancellation()
            signature = verified
            detail = verified.source ?? "verified"

            step = .inspect
            let inspected = try runner.inspect(at: installerURL)
            try checkCancellation()
            payloads = inspected
            detail = "\(inspected.count) package\(inspected.count == 1 ? "" : "s"), \(inspected.flatMap(\.pluginBundles).count) plugins"

            step = .awaitingConfirmation
            _ = expectedIdentifiers
            return inspected
        } catch {
            fail(with: error)
            throw error
        }
    }

    /// Execute the install after the user approves.
    ///
    /// - Parameter validate: Called after the install with the newly created bundle
    ///   paths; returns `false` when the expected plugins did not appear, which
    ///   triggers a rollback.
    @discardableResult
    public func install(
        installerURL: URL,
        requiresPrivilege: Bool = true,
        validate: (([String]) -> Bool)? = nil
    ) throws -> InstallResult {
        do {
            try checkCancellation()

            step = .install
            detail = "\(selectedPayloadIDs.count) package(s)"
            let outcome = try runner.install(
                at: installerURL,
                payloads: payloads,
                selectedPayloadIDs: selectedPayloadIDs,
                requiresPrivilege: requiresPrivilege
            )
            result = outcome

            try checkCancellation()

            step = .verifyInstalled
            let looksCorrect = validate?(outcome.pluginBundles) ?? true
            if !looksCorrect {
                // Roll back rather than leaving a half-installed product behind.
                step = .failed
                detail = "Rolling back"
                runner.rollback(outcome)
                throw InstallJobError.verificationFailed(
                    expected: payloads.filter { isPayloadSelected($0.packageID) }.flatMap(\.pluginBundles),
                    found: outcome.pluginBundles
                )
            }

            step = .record
            detail = outcome.installedPackageIDs.joined(separator: ", ")

            step = .completed
            return outcome
        } catch {
            fail(with: error)
            throw error
        }
    }

    /// Undo a completed install, removing only what it created.
    @discardableResult
    public func rollback() -> [String] {
        guard let result else { return [] }
        return runner.rollback(result)
    }

    private func fail(with error: Error) {
        if error is InstallJobError, case InstallJobError.cancelled = error {
            step = .cancelled
        } else {
            step = .failed
        }
        errorMessage = error.localizedDescription
        detail = error.localizedDescription
    }
}
