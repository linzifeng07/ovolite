import Foundation

enum StickerClientError: LocalizedError {
    case notConfigured
    case notSignedIn
    case invalidCredentials(String)
    case sessionRevoked
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "请先从 ovolite 主 App 复制配置，或填写 Supabase 项目信息。"
        case .notSignedIn:
            return "请先登录你的 Supabase 云同步账户。"
        case .invalidCredentials(let msg):
            return msg
        case .sessionRevoked:
            return "登录凭证已失效，请重新登录。"
        case .httpError(let code, let msg):
            return "请求失败（HTTP \(code)）：\(msg)"
        }
    }
}

/// Lightweight zero-dependency Supabase REST & Storage client dedicated to the
/// iMessage extension (creates an independent session so it NEVER collides with
/// the main Flutter app's refresh token rotation).
actor SupabaseStickerClient {
    static let shared = SupabaseStickerClient()

    private let urlSession: URLSession
    private let bucketName = "memes"

    private var inFlightDownloads: [String: Task<URL, Error>] = [:]

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 45
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: cfg)
    }

    // MARK: - Auth

    func signIn(
        config: StickerSupabaseConfig,
        email: String,
        password: String
    ) async throws -> StickerAuthSession {
        guard config.isValid else { throw StickerClientError.notConfigured }
        guard let endpoint = URL(string: "\(config.normalizedUrl)/auth/v1/token?grant_type=password") else {
            throw StickerClientError.notConfigured
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": email.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password,
        ])

        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = Self.extractErrorMessage(data) ?? "账号或密码不正确"
            throw StickerClientError.invalidCredentials(msg)
        }

        let session = try Self.parseSession(data)
        ExtensionVault.shared.saveConfig(config)
        ExtensionVault.shared.saveSession(session)
        return session
    }

    func validAccessToken(forceRefresh: Bool = false) async throws -> (config: StickerSupabaseConfig, token: String) {
        guard let config = ExtensionVault.shared.loadConfig() else {
            throw StickerClientError.notConfigured
        }
        guard var session = ExtensionVault.shared.loadSession() else {
            throw StickerClientError.notSignedIn
        }

        if forceRefresh || session.isExpiringSoon {
            session = try await refreshSession(config: config, refreshToken: session.refreshToken)
        }
        return (config, session.accessToken)
    }

    private func refreshSession(
        config: StickerSupabaseConfig,
        refreshToken: String
    ) async throws -> StickerAuthSession {
        guard let endpoint = URL(string: "\(config.normalizedUrl)/auth/v1/token?grant_type=refresh_token") else {
            throw StickerClientError.notConfigured
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "refresh_token": refreshToken,
        ])

        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let msg = (Self.extractErrorMessage(data) ?? "").lowercased()
            if status == 400 || status == 401,
               msg.contains("invalid_grant") || msg.contains("refresh_token") || msg.contains("invalid") {
                ExtensionVault.shared.clearSession()
                throw StickerClientError.sessionRevoked
            }
            throw StickerClientError.httpError(status, msg.isEmpty ? "刷新登录失败" : msg)
        }

        let refreshed = try Self.parseSession(data)
        ExtensionVault.shared.saveSession(refreshed)
        return refreshed
    }

    // MARK: - Fetch Snapshot (`rpc_fetch_snapshot`)

    func fetchActiveMemes() async throws -> [StickerMemeItem] {
        do {
            return try await fetchActiveMemesOnce(forceRefresh: false)
        } catch StickerClientError.httpError(let code, _) where code == 401 {
            return try await fetchActiveMemesOnce(forceRefresh: true)
        }
    }

    private func fetchActiveMemesOnce(forceRefresh: Bool) async throws -> [StickerMemeItem] {
        let (config, token) = try await validAccessToken(forceRefresh: forceRefresh)
        guard let endpoint = URL(string: "\(config.normalizedUrl)/rest/v1/rpc/rpc_fetch_snapshot") else {
            throw StickerClientError.notConfigured
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)

        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw StickerClientError.httpError(status, Self.extractErrorMessage(data) ?? "无法拉取云端表情库")
        }

        struct SnapshotEnvelope: Decodable {
            let items: [StickerMemeItem]?
        }

        let decoded = try JSONDecoder().decode(SnapshotEnvelope.self, from: data)
        let active = (decoded.items ?? [])
            .filter { !$0.isDeleted }
            .sorted { $0.updatedAt > $1.updatedAt }

        ExtensionVault.shared.saveCachedItems(active)
        return active
    }

    // MARK: - Storage Cache (Thumbs & Original GIFs)

    private func dirURL(_ sub: String) -> URL {
        let dir = ExtensionVault.shared.cacheRootURL.appendingPathComponent(sub, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func localThumbURL(for item: StickerMemeItem) -> URL {
        dirURL("thumbs").appendingPathComponent("\(item.sha256).png")
    }

    func localOriginalURL(for item: StickerMemeItem) -> URL {
        dirURL("originals").appendingPathComponent("\(item.sha256).gif")
    }

    func ensureThumbnail(for item: StickerMemeItem) async throws -> URL {
        let dst = localThumbURL(for: item)
        if FileManager.default.fileExists(atPath: dst.path) {
            return dst
        }
        guard let path = item.thumbObjectPath, !path.isEmpty else {
            // Fall back to original GIF if thumbnail wasn't uploaded yet.
            return try await ensureOriginalGif(for: item)
        }
        return try await downloadDedup(key: "thumb_\(item.sha256)", objectPath: path, destination: dst)
    }

    func ensureOriginalGif(for item: StickerMemeItem) async throws -> URL {
        let dst = localOriginalURL(for: item)
        if FileManager.default.fileExists(atPath: dst.path) {
            return dst
        }
        guard let path = item.objectPath, !path.isEmpty else {
            throw StickerClientError.httpError(404, "缺少云端 GIF 路径")
        }
        return try await downloadDedup(key: "orig_\(item.sha256)", objectPath: path, destination: dst)
    }

    private func downloadDedup(
        key: String,
        objectPath: String,
        destination: URL
    ) async throws -> URL {
        if let existing = inFlightDownloads[key] {
            return try await existing.value
        }

        let task = Task<URL, Error> {
            do {
                return try await self.downloadOnce(objectPath: objectPath, destination: destination, forceRefresh: false)
            } catch StickerClientError.httpError(let code, _) where code == 401 {
                return try await self.downloadOnce(objectPath: objectPath, destination: destination, forceRefresh: true)
            }
        }
        inFlightDownloads[key] = task
        defer { inFlightDownloads.removeValue(forKey: key) }
        return try await task.value
    }

    private func downloadOnce(
        objectPath: String,
        destination: URL,
        forceRefresh: Bool
    ) async throws -> URL {
        let (config, token) = try await validAccessToken(forceRefresh: forceRefresh)
        let encodedPath = objectPath
            .split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")

        guard let endpoint = URL(string: "\(config.normalizedUrl)/storage/v1/object/authenticated/\(bucketName)/\(encodedPath)") else {
            throw StickerClientError.notConfigured
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "GET"
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, resp) = try await urlSession.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), !data.isEmpty else {
            throw StickerClientError.httpError(status, Self.extractErrorMessage(data) ?? "下载图片失败")
        }

        try data.write(to: destination, options: .atomic)
        return destination
    }

    // MARK: - JSON Helpers

    private static func parseSession(_ data: Data) throws -> StickerAuthSession {
        guard let map = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = map["access_token"] as? String,
              let refresh = map["refresh_token"] as? String else {
            throw StickerClientError.invalidCredentials("服务器返回会话格式异常")
        }
        let expiresIn = (map["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        let expiresAt = (map["expires_at"] as? NSNumber)?.doubleValue
            ?? (Date().timeIntervalSince1970 + expiresIn)
        let user = map["user"] as? [String: Any]
        let uid = (user?["id"] as? String) ?? ""
        let email = user?["email"] as? String
        return StickerAuthSession(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: expiresAt,
            userId: uid,
            email: email
        )
    }

    private static func extractErrorMessage(_ data: Data) -> String? {
        guard let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        for key in ["error_description", "msg", "message", "error"] {
            if let s = map[key] as? String, !s.isEmpty {
                return s
            }
        }
        return nil
    }
}
