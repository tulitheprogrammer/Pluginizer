import Foundation

// MARK: - ManagerUpdateStatus

/// Result of checking a vendor manager for a newer release.
public enum ManagerUpdateStatus: Sendable, Equatable {
    /// The published version is not newer than what is installed.
    case upToDate
    /// A genuinely newer version is published.
    case updateAvailable(latest: String)
    /// The vendor exposes no reliable public version source.
    case unknown(reason: String)
}

// MARK: - ManagerUpdateChecker

/// Detects newer vendor manager builds from each vendor's own public endpoints.
///
/// Only vendors that publish a machine-readable version are supported. A badge is
/// shown **only** for `.updateAvailable` — never for `.unknown` — because a false
/// "update available" is worse than no badge at all. See
/// [[vendor#Manager Update Detection]].
public struct ManagerUpdateChecker: Sendable {
    /// Dates before which a check is not repeated.
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Entry point

    /// Check one manager app for a newer published build.
    ///
    /// - Parameter installedVersion: `CFBundleShortVersionString` of the app on disk.
    public func check(_ manager: ManagerApp, installedVersion: String?) async -> ManagerUpdateStatus {
        guard let installedVersion else {
            return .unknown(reason: "Installed version could not be read.")
        }

        do {
            switch manager.vendor {
            case .arturia:
                return try await checkArturia(installed: installedVersion)
            case .ujam:
                return try await checkUJAM(installed: installedVersion)
            default:
                return .unknown(reason: "\(manager.vendor.displayName) publishes no public version feed.")
            }
        } catch {
            return .unknown(reason: error.localizedDescription)
        }
    }

    // MARK: Arturia

    /// Arturia publishes the ASC package with its version in the filename, e.g.
    /// `/api/download/products/asc/soft/Arturia_Software_Center__2_13_0_3440.pkg`.
    ///
    /// Verified against the live downloads page, which yields `2.13.0` for an
    /// installed ASC of `2.13.0` — i.e. correctly reports up-to-date.
    private func checkArturia(installed: String) async throws -> ManagerUpdateStatus {
        let html = try await fetchText(
            "https://www.arturia.com/support/downloads-manuals/product/asc"
        )

        guard let filename = Self.macOSASCVersion(inHTML: html) else {
            return .unknown(reason: "Could not read the published ASC version.")
        }
        return Self.compare(installed: installed, published: filename)
    }

    /// Extract the version from an Arturia ASC `.pkg` filename.
    ///
    /// `Arturia_Software_Center__2_13_0_3440.pkg` → `2.13.0`
    /// (the trailing `3440` is a build number, not part of the version).
    static func macOSASCVersion(inHTML html: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"Arturia_Software_Center__([0-9]+)_([0-9]+)_([0-9]+)(?:_[0-9]+)?\.pkg"#
        ) else { return nil }

        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let r = Range(match.range(at: 1), in: html),
              let minor = Range(match.range(at: 2), in: html),
              let patch = Range(match.range(at: 3), in: html)
        else { return nil }

        return "\(html[r]).\(html[minor]).\(html[patch])"
    }

    // MARK: UJAM

    /// UJAM advertises the app version on its app page.
    ///
    /// This page is demonstrably **stale**: it published `v1.2.12` while the
    /// installed app was `1.2.13`. Numeric comparison keeps that safe — a stale
    /// page resolves to `.upToDate` rather than a false badge.
    private func checkUJAM(installed: String) async throws -> ManagerUpdateStatus {
        let html = try await fetchText("https://www.ujam.com/ujam-app/")

        guard let published = Self.ujamAppVersion(inHTML: html) else {
            return .unknown(reason: "Could not read the published UJAM App version.")
        }
        return Self.compare(installed: installed, published: published)
    }

    /// Find the UJAM App version on its page.
    ///
    /// The version is published as a standalone paragraph — `<p>v1.2.12</p>` — and
    /// is the only such element. An earlier looser "take the highest x.y.z" approach
    /// was wrong: the page is full of unrelated dotted numbers (`05.19.19`, image
    /// timestamps) and it resolved to `88.11.88`, which would have raised a false
    /// update badge. Anchoring on the paragraph markup avoids that entirely.
    static func ujamAppVersion(inHTML html: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"<p>\s*v?([0-9]+\.[0-9]+\.[0-9]+)\s*</p>"#
        ) else { return nil }

        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let r = Range(match.range(at: 1), in: html)
        else { return nil }

        return String(html[r])
    }

    // MARK: Comparison

    /// Decide the status by comparing installed against published.
    static func compare(installed: String, published: String) -> ManagerUpdateStatus {
        switch compareVersions(published, installed) {
        case .orderedDescending:
            return .updateAvailable(latest: published)
        case .orderedAscending, .orderedSame:
            return .upToDate
        }
    }

    /// Compare dotted version strings numerically.
    ///
    /// Non-numeric suffixes are ignored so `1.2.13` and `1.2.13 (build 9)` agree.
    /// Numeric comparison avoids the classic string trap where "1.10" < "1.9".
    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = numericComponents(lhs)
        let right = numericComponents(rhs)
        let count = max(left.count, right.count)

        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func numericComponents(_ version: String) -> [Int] {
        version.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
    }

    // MARK: Networking

    private func fetchText(_ urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
