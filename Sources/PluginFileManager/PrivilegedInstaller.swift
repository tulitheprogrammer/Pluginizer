import Foundation
import Security

// MARK: - PrivilegeError

public enum PrivilegeError: Error, LocalizedError {
    case authorizationDenied
    case authorizationCancelled
    case executionFailed(status: Int32, message: String)
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .authorizationDenied:
            return "Administrator authorisation was denied."
        case .authorizationCancelled:
            return "Administrator authorisation was cancelled."
        case .executionFailed(let status, let message):
            return "Privileged command failed (exit \(status)): \(message)"
        case .unsupported:
            return "This operation requires a newer macOS authorisation mechanism."
        }
    }
}

// MARK: - PrivilegedInstaller

/// Runs `installer` with administrator privileges.
///
/// Installing into `/Library/Audio/Plug-Ins` requires root. Pluginizer never asks
/// for a password itself — macOS owns the credentials prompt, and the password is
/// never seen by this process. See [[vendor#Privilege Handling]].
///
/// This uses the single-shot `AuthorizationExecuteWithPrivileges` flow. It is
/// deprecated but functional, and it keeps Pluginizer free of a privileged helper
/// daemon until notarisation is set up. The plan tracks replacing it with
/// `SMAppService.daemon` before public release.
public struct PrivilegedInstaller: Sendable {

    public init() {}

    /// Install a package as root.
    ///
    /// - Parameter arguments: Arguments after the `installer` binary, e.g.
    ///   `["-pkg", path, "-target", "/"]`.
    /// - Returns: Captured stdout from the installer.
    @discardableResult
    public func runInstaller(arguments: [String]) throws -> String {
        var authorizationRef: AuthorizationRef?
        let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]

        var status = AuthorizationCreate(nil, nil, flags, &authorizationRef)
        guard status == errAuthorizationSuccess, let authRef = authorizationRef else {
            throw PrivilegeError.authorizationDenied
        }
        defer { AuthorizationFree(authRef, [.destroyRights]) }

        var item = AuthorizationItem(
            name: kAuthorizationRightExecute,
            valueLength: 0,
            value: nil,
            flags: 0
        )

        status = withUnsafeMutablePointer(to: &item) { itemPtr in
            var rights = AuthorizationRights(count: 1, items: itemPtr)
            return AuthorizationCopyRights(authRef, &rights, nil, flags, nil)
        }

        guard status == errAuthorizationSuccess else {
            throw status == errAuthorizationCanceled
                ? PrivilegeError.authorizationCancelled
                : PrivilegeError.authorizationDenied
        }

        return try execute(installerPath: "/usr/sbin/installer", arguments: arguments, authRef: authRef)
    }

    /// Invoke `installer` through the authorization reference and capture its output.
    ///
    /// `AuthorizationExecuteWithPrivileges` takes a NULL-terminated C array of
    /// arguments, and only returns a pipe for stdout — stderr is not captured, so
    /// failures are reported by exit status.
    private func execute(installerPath: String, arguments: [String], authRef: AuthorizationRef) throws -> String {
        typealias ExecuteFn = @convention(c) (
            AuthorizationRef,
            UnsafePointer<CChar>,
            AuthorizationFlags,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
            UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?
        ) -> OSStatus

        guard let handle = dlopen(nil, RTLD_NOW),
              let symbol = dlsym(handle, "AuthorizationExecuteWithPrivileges")
        else {
            throw PrivilegeError.unsupported
        }
        defer { dlclose(handle) }

        let executeFn = unsafeBitCast(symbol, to: ExecuteFn.self)

        // Build the C array: [path, arg0, arg1, ..., NULL]
        let cStrings: [UnsafeMutablePointer<CChar>?] = ([installerPath] + arguments).map { strdup($0) }
        defer { cStrings.forEach { free($0) } }

        var argv = cStrings
        argv.append(nil)

        var pipe: UnsafeMutablePointer<FILE>?
        let status: OSStatus = argv.withUnsafeMutableBufferPointer { buffer in
            executeFn(
                authRef,
                installerPath,
                [],
                buffer.baseAddress,
                &pipe
            )
        }

        if status != errAuthorizationSuccess {
            throw PrivilegeError.executionFailed(status: status, message: "authorisation failed")
        }

        var output = ""
        if let pipe {
            defer { fclose(pipe) }
            var buffer = [CChar](repeating: 0, count: 4096)
            while fgets(&buffer, Int32(buffer.count), pipe) != nil {
                output.append(String(cString: buffer))
            }
        }

        return output
    }
}
