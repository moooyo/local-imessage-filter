import Foundation

public struct WebDAVSyncConfig: Equatable, Sendable {
    public var baseURL: String
    public var username: String
    public var password: String
    public var passphrase: String

    public init(
        baseURL: String = "",
        username: String = "",
        password: String = "",
        passphrase: String = ""
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.passphrase = passphrase
    }

    public var isEncrypted: Bool {
        !passphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var normalizedBaseURL: URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              url.host != nil else {
            return nil
        }
        return url
    }
}

/// Abstract WebDAV file operations so sync logic can be tested deterministically in memory
/// while production uses standard HTTP/HTTPS WebDAV (`URLSessionWebDAVTransport`).
public protocol WebDAVTransport: Sendable {
    func ensureDirectory(relativePath: String, config: WebDAVSyncConfig) async throws
    func head(relativePath: String, config: WebDAVSyncConfig) async throws -> Bool
    func get(relativePath: String, config: WebDAVSyncConfig) async throws -> Data?
    func put(relativePath: String, data: Data, contentType: String, config: WebDAVSyncConfig) async throws
    func delete(relativePath: String, config: WebDAVSyncConfig) async throws
}

public final class URLSessionWebDAVTransport: WebDAVTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.makeDefaultSession()
    }

    private static func makeDefaultSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 60
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }

    private func resolveURL(relativePath: String, config: WebDAVSyncConfig, isDirectory: Bool = false) throws -> URL {
        guard let base = config.normalizedBaseURL else {
            throw WebDAVSyncError.invalidBaseURL(config.baseURL)
        }
        let cleaned = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleaned.isEmpty {
            return isDirectory ? URL(string: base.absoluteString + "/") ?? base : base
        }
        var url = base
        for component in cleaned.split(separator: "/") {
            url = url.appendingPathComponent(String(component))
        }
        if isDirectory, !url.absoluteString.hasSuffix("/") {
            return URL(string: url.absoluteString + "/") ?? url
        }
        return url
    }

    private func makeRequest(
        method: String,
        url: URL,
        config: WebDAVSyncConfig,
        contentType: String? = nil,
        body: Data? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty || !config.password.isEmpty {
            let token = Data("\(user):\(config.password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        request.httpBody = body
        return request
    }

    private func checkAuthOrError(statusCode: Int, data: Data) throws {
        if statusCode == 401 {
            throw WebDAVSyncError.authenticationFailed
        }
        if statusCode == 403 {
            throw WebDAVSyncError.permissionDenied
        }
        let msg = String(data: data.prefix(200), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw WebDAVSyncError.httpError(statusCode: statusCode, message: msg.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: statusCode) : msg)
    }

    public func ensureDirectory(relativePath: String, config: WebDAVSyncConfig) async throws {
        let url = try resolveURL(relativePath: relativePath, config: config, isDirectory: true)
        let request = makeRequest(method: "MKCOL", url: url, config: config)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        // 201 Created, 405 Method Not Allowed (already exists), 200/204/301/302 (already exists on some NAS WebDAV servers)
        if [200, 201, 204, 301, 302, 405].contains(http.statusCode) {
            return
        }
        try checkAuthOrError(statusCode: http.statusCode, data: data)
    }

    public func head(relativePath: String, config: WebDAVSyncConfig) async throws -> Bool {
        let url = try resolveURL(relativePath: relativePath, config: config)
        let request = makeRequest(method: "HEAD", url: url, config: config)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return false }
        if (200..<300).contains(http.statusCode) {
            return true
        }
        if http.statusCode == 404 {
            return false
        }
        try checkAuthOrError(statusCode: http.statusCode, data: data)
        return false
    }

    public func get(relativePath: String, config: WebDAVSyncConfig) async throws -> Data? {
        let url = try resolveURL(relativePath: relativePath, config: config)
        let request = makeRequest(method: "GET", url: url, config: config)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        if (200..<300).contains(http.statusCode) {
            return data
        }
        if http.statusCode == 404 {
            return nil
        }
        try checkAuthOrError(statusCode: http.statusCode, data: data)
        return nil
    }

    public func put(relativePath: String, data payload: Data, contentType: String, config: WebDAVSyncConfig) async throws {
        let url = try resolveURL(relativePath: relativePath, config: config)
        let request = makeRequest(method: "PUT", url: url, config: config, contentType: contentType, body: payload)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        if (200..<300).contains(http.statusCode) {
            return
        }
        try checkAuthOrError(statusCode: http.statusCode, data: data)
    }

    public func delete(relativePath: String, config: WebDAVSyncConfig) async throws {
        let url = try resolveURL(relativePath: relativePath, config: config)
        let request = makeRequest(method: "DELETE", url: url, config: config)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return }
        if (200..<300).contains(http.statusCode) || http.statusCode == 404 {
            return
        }
        try checkAuthOrError(statusCode: http.statusCode, data: data)
    }
}
