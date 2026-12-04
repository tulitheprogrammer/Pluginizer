import Foundation

// MARK: - CatalogEntry

/// One product in a vendor catalog.
public struct VendorProduct: Codable, Sendable, Identifiable, Hashable {
    public let vendor: VendorID
    /// Vendor SKU or product slug.
    public let sku: String
    public let productName: String
    public let version: String?
    /// Direct download URL, when the vendor publishes one without authentication.
    public let installerURL: URL?
    /// Formats the vendor ships as separate sub-packages.
    public let availableFormats: Set<PluginFormat>

    public var id: String { "\(vendor.rawValue)|\(sku)" }

    public init(
        vendor: VendorID,
        sku: String,
        productName: String,
        version: String? = nil,
        installerURL: URL?,
        availableFormats: Set<PluginFormat>
    ) {
        self.vendor = vendor
        self.sku = sku
        self.productName = productName
        self.version = version
        self.installerURL = installerURL
        self.availableFormats = availableFormats
    }
}

// MARK: - CatalogError

public enum CatalogError: Error, LocalizedError {
    case noResolver(VendorID)
    case notCatalogDriven(VendorID)
    case unresolved(String)
    case downloadFailed(status: Int, url: URL)
    case emptyDownload

    public var errorDescription: String? {
        switch self {
        case .noResolver(let vendor):
            return "No catalog resolver for \(vendor.displayName)."
        case .notCatalogDriven(let vendor):
            return "\(vendor.displayName) installers are not catalog-driven — supply the installer file instead."
        case .unresolved(let sku):
            return "Could not resolve a download URL for \(sku)."
        case .downloadFailed(let status, let url):
            return "Download failed (HTTP \(status)) from \(url.host ?? url.absoluteString)."
        case .emptyDownload:
            return "The downloaded installer was empty."
        }
    }
}

// MARK: - DownloadResult

public struct DownloadResult: Sendable {
    public let fileURL: URL
    public let byteCount: Int64
    public let sha256: String?

    public init(fileURL: URL, byteCount: Int64, sha256: String?) {
        self.fileURL = fileURL
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

// MARK: - InstallerDownloader

/// Resolves catalog download links and fetches installers into a cache directory.
///
/// Pluginizer never holds vendor credentials: only vendors that publish
/// unauthenticated direct links are resolved here. Everything else routes to the
/// user-supplied-file path. See [[vendor#Manual Installation Support]].
public struct InstallerDownloader: Sendable {
    private let session: URLSession
    private let cacheDirectory: URL

    public init(session: URLSession = .shared, cacheDirectory: URL? = nil) {
        self.session = session
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.cacheDirectory = base.appending(path: "Pluginizer/Downloads", directoryHint: .isDirectory)
        }
    }

    // MARK: Resolve

    /// Resolve a product's installer URL from its vendor's public API.
    ///
    /// Only UJAM and Arturia publish unauthenticated direct links; both redirect
    /// to a storage host, so the final URL is followed here.
    public func resolveInstaller(for product: VendorProduct) async throws -> URL {
        switch product.vendor {
        case .ujam:
            return try await resolveUJAM(sku: product.sku)
        case .arturia:
            return try await resolveArturia(slug: product.sku)
        case .softube, .izotope, .nativeInstruments, .uvi:
            throw CatalogError.notCatalogDriven(product.vendor)
        case .waves, .crowHill, .spitfire, .eightDio:
            throw CatalogError.noResolver(product.vendor)
        }
    }

    /// UJAM publishes an unauthenticated delivery endpoint that redirects to storage.
    private func resolveUJAM(sku: String) async throws -> URL {
        var components = URLComponents(string: "https://www.ujam.com/api/delivery/product")
        components?.queryItems = [
            URLQueryItem(name: "sku", value: sku),
            URLQueryItem(name: "os", value: "osx"),
        ]
        guard let url = components?.url else { throw CatalogError.unresolved(sku) }

        let (_, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogError.unresolved(sku)
        }
        // A 3xx with no body means the real URL is in Location.
        if (300..<400).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location"),
           let resolved = URL(string: location) {
            return resolved
        }
        if http.statusCode == 200 { return url }
        throw CatalogError.downloadFailed(status: http.statusCode, url: url)
    }

    /// Arturia publishes versioned package paths on each product's download page.
    ///
    /// There is no stable "latest" URL: the filename embeds the version, e.g.
    /// `/api/download/products/mini-v/soft/Mini_V4__4_0_4_6366.pkg`. The page is
    /// scraped for the current macOS `.pkg` and that path is then resolved.
    ///
    /// Note: `www.arturia.com` answers **405/404 to HEAD** but 302 to GET, so the
    /// redirect must be read from a GET. The JSON content-type on some responses is
    /// a generic error body, not an installer — the status code is what matters.
    private func resolveArturia(slug: String) async throws -> URL {
        guard let page = URL(string: "https://www.arturia.com/support/downloads-manuals/product/\(slug)") else {
            throw CatalogError.unresolved(slug)
        }

        var pageRequest = URLRequest(url: page)
        pageRequest.httpMethod = "GET"
        pageRequest.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )

        let (html, response) = try await session.data(for: pageRequest)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CatalogError.unresolved(slug)
        }

        guard let packagePath = Self.macOSPackagePath(inHTML: String(decoding: html, as: UTF8.self)) else {
            throw CatalogError.unresolved(slug)
        }

        guard let downloadURL = URL(string: "https://www.arturia.com\(packagePath)") else {
            throw CatalogError.unresolved(slug)
        }

        // The API redirects to object storage. Follow it with a GET so the caller
        // gets a directly usable URL. A GET is required: the host answers HEAD
        // requests with 404 even for valid installers.
        var downloadRequest = URLRequest(url: downloadURL)
        downloadRequest.httpMethod = "GET"

        let (_, redirect) = try await session.data(for: downloadRequest)
        guard let redirectHTTP = redirect as? HTTPURLResponse else {
            throw CatalogError.unresolved(slug)
        }
        if (300..<400).contains(redirectHTTP.statusCode),
           let location = redirectHTTP.value(forHTTPHeaderField: "Location"),
           let resolved = URL(string: location) {
            return resolved
        }
        return downloadURL
    }

    /// Extract the newest macOS `.pkg` path from an Arturia product page.
    ///
    /// Prefers `.pkg` over `.exe`; ignores manuals and other assets.
    static func macOSPackagePath(inHTML html: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"/api/download/products/[^"'\s]+/soft/[^"'\s]+\.pkg"#
        ) else { return nil }

        let range = NSRange(html.startIndex..., in: html)
        let matches = regex.matches(in: html, range: range).compactMap { result -> String? in
            guard let r = Range(result.range, in: html) else { return nil }
            return String(html[r])
        }

        // Deduplicate; the page repeats the link in several locale variants.
        return matches.first
    }

    // MARK: Download

    /// Download an installer into the cache directory.
    public func download(from url: URL) async throws -> DownloadResult {
        let (temporaryURL, response) = try await session.download(from: url)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CatalogError.downloadFailed(status: http.statusCode, url: url)
        }

        let byteCount = (try? temporaryURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if byteCount == 0 { throw CatalogError.emptyDownload }

        let filename = response.suggestedFilename
            ?? (url.lastPathComponent.isEmpty ? "installer.pkg" : url.lastPathComponent)

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let destination = cacheDirectory.appending(path: filename)

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)

        return DownloadResult(
            fileURL: destination,
            byteCount: Int64(byteCount),
            sha256: nil
        )
    }

    /// Remove a downloaded installer from the cache.
    public func cleanUp(_ result: DownloadResult) {
        try? FileManager.default.removeItem(at: result.fileURL)
    }
}
