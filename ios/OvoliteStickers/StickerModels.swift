import Foundation
import Security
import UIKit

// MARK: - Domain Models

struct StickerMemeItem: Codable, Equatable {
    let id: String
    let itemType: String // "gif" | "kaomoji"
    let textContent: String?
    let sha256: String
    let objectPath: String?
    let thumbObjectPath: String?
    let byteSize: Int?
    let width: Int?
    let height: Int?
    let title: String
    let category: String
    let tags: [String]
    let isFavorite: Bool
    let updatedAt: String
    let deletedAt: String?

    var isGif: Bool { itemType.lowercased() == "gif" }
    var isKaomoji: Bool { itemType.lowercased() == "kaomoji" }
    var isDeleted: Bool {
        guard let d = deletedAt, !d.isEmpty, d != "null" else { return false }
        return true
    }

    enum CodingKeys: String, CodingKey {
        case id
        case itemType = "item_type"
        case textContent = "text_content"
        case sha256
        case objectPath = "object_path"
        case thumbObjectPath = "thumb_object_path"
        case byteSize = "byte_size"
        case width
        case height
        case title
        case category
        case tags
        case isFavorite = "is_favorite"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        itemType = (try? c.decode(String.self, forKey: .itemType)) ?? "gif"
        textContent = try? c.decode(String.self, forKey: .textContent)
        sha256 = ((try? c.decode(String.self, forKey: .sha256)) ?? id).lowercased()
        objectPath = try? c.decode(String.self, forKey: .objectPath)
        thumbObjectPath = try? c.decode(String.self, forKey: .thumbObjectPath)
        byteSize = try? c.decode(Int.self, forKey: .byteSize)
        width = try? c.decode(Int.self, forKey: .width)
        height = try? c.decode(Int.self, forKey: .height)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        category = (try? c.decode(String.self, forKey: .category)) ?? ""
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        isFavorite = (try? c.decode(Bool.self, forKey: .isFavorite)) ?? false
        updatedAt = (try? c.decode(String.self, forKey: .updatedAt)) ?? ""
        deletedAt = try? c.decode(String.self, forKey: .deletedAt)
    }
}

struct StickerSupabaseConfig: Codable, Equatable {
    let url: String
    let anonKey: String
    let emailHint: String?
    let defaultMode: String?

    init(
        url: String,
        anonKey: String,
        emailHint: String?,
        defaultMode: String? = nil
    ) {
        self.url = url
        self.anonKey = anonKey
        self.emailHint = emailHint
        self.defaultMode = defaultMode
    }

    enum CodingKeys: String, CodingKey {
        case url
        case anonKey
        case emailHint
        case defaultMode = "default_mode"
    }

    var normalizedUrl: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }

    var isValid: Bool {
        let u = normalizedUrl
        let k = anonKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard u.hasPrefix("https://"), !k.isEmpty else { return false }
        // Hard guardrail: never allow service_role or secret keys in extension.
        if k.hasPrefix("sb_secret_") { return false }
        return true
    }

    /// Parses JSON copied from main ovolite app's Settings card
    /// `{"ovolite_imessage_config":1,"url":"...","anon_key":"...","email":"...","default_mode":"sticker"}`.
    static func parseFromClipboard(_ raw: String) -> StickerSupabaseConfig? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let url = (obj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let anon = ((obj["anon_key"] as? String) ?? (obj["anonKey"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let email = (obj["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawMode = (obj["default_mode"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let normalizedMode: String?
            if rawMode == "lossless" || rawMode == "sticker" {
                normalizedMode = rawMode
            } else {
                normalizedMode = nil
            }
            let cfg = StickerSupabaseConfig(
                url: url,
                anonKey: anon,
                emailHint: email,
                defaultMode: normalizedMode
            )
            return cfg.isValid ? cfg : nil
        }
        return nil
    }
}

struct StickerAuthSession: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Double // Unix epoch seconds
    let userId: String
    let email: String?

    var isExpiringSoon: Bool {
        Date().timeIntervalSince1970 >= (expiresAt - 90)
    }
}

// MARK: - Independent Extension Credential & Config Vault (Zero App Group!)

final class ExtensionVault {
    static let shared = ExtensionVault()

    private let service = "com.memesync.memesync.MessagesExtension.vault"
    private let configAccount = "supabase_public_config_v1"
    private let sessionAccount = "supabase_session_v1"
    private let sendModeDefaultsKey = "ovolite_imessage_send_mode_v1"

    private init() {}

    // MARK: Preferred Send Mode

    func loadPreferredSendMode() -> String {
        if let saved = UserDefaults.standard.string(forKey: sendModeDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           saved == "lossless" || saved == "sticker" {
            return saved
        }
        if let fromConfig = loadConfig()?.defaultMode?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
           fromConfig == "lossless" || fromConfig == "sticker" {
            return fromConfig
        }
        return "sticker"
    }

    func savePreferredSendMode(_ mode: String) {
        let normalized = mode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "lossless"
            ? "lossless"
            : "sticker"
        UserDefaults.standard.set(normalized, forKey: sendModeDefaultsKey)
    }

    var cacheRootURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("ovolite_stickers_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var supportRootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? cacheRootURL
        let dir = base.appendingPathComponent("ovolite_stickers_vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Config

    func loadConfig() -> StickerSupabaseConfig? {
        if let data = readSecret(account: configAccount),
           let cfg = try? JSONDecoder().decode(StickerSupabaseConfig.self, from: data),
           cfg.isValid {
            return cfg
        }
        return nil
    }

    func saveConfig(_ config: StickerSupabaseConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        writeSecret(account: configAccount, data: data)
    }

    // MARK: Session

    func loadSession() -> StickerAuthSession? {
        if let data = readSecret(account: sessionAccount),
           let session = try? JSONDecoder().decode(StickerAuthSession.self, from: data) {
            return session
        }
        return nil
    }

    func saveSession(_ session: StickerAuthSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        writeSecret(account: sessionAccount, data: data)
    }

    func clearSession() {
        deleteSecret(account: sessionAccount)
    }

    // MARK: Cached Metadata Snapshot

    private var snapshotFileURL: URL {
        cacheRootURL.appendingPathComponent("snapshot_v1.json")
    }

    func loadCachedItems() -> [StickerMemeItem] {
        guard let data = try? Data(contentsOf: snapshotFileURL),
              let items = try? JSONDecoder().decode([StickerMemeItem].self, from: data) else {
            return []
        }
        return items
    }

    func saveCachedItems(_ items: [StickerMemeItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: snapshotFileURL, options: .atomic)
    }

    func clearAllMediaCache() {
        let fm = FileManager.default
        if let contents = try? fm.contentsOfDirectory(at: cacheRootURL, includingPropertiesForKeys: nil) {
            for item in contents where item.lastPathComponent != snapshotFileURL.lastPathComponent {
                try? fm.removeItem(at: item)
            }
        }
    }

    // MARK: Keychain + Sandbox Fallback

    private func writeSecret(account: String, data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)

        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)

        // Sandbox container mirror so re-signing updates preserve login effortlessly.
        let fileURL = supportRootURL.appendingPathComponent(".\(account).bin")
        try? data.write(to: fileURL, options: .atomic)
    }

    private func readSecret(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data {
            return data
        }
        let fileURL = supportRootURL.appendingPathComponent(".\(account).bin")
        return try? Data(contentsOf: fileURL)
    }

    private func deleteSecret(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        let fileURL = supportRootURL.appendingPathComponent(".\(account).bin")
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - ovolite Adaptive Cream White / Obsidian Black Palette

enum OvoliteTheme {
    static func canvas(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.043, blue: 0.051, alpha: 1.0) // #0B0B0D
            : UIColor(red: 0.980, green: 0.969, blue: 0.949, alpha: 1.0) // #FAF7F2
    }

    static func cardSurface(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.086, green: 0.086, blue: 0.106, alpha: 1.0) // #16161B
            : UIColor.white
    }

    static func pillFill(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.114, green: 0.114, blue: 0.145, alpha: 1.0) // #1D1D25
            : UIColor(red: 0.937, green: 0.918, blue: 0.878, alpha: 1.0) // #EFEAE0
    }

    static func border(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.176, green: 0.176, blue: 0.220, alpha: 1.0) // #2D2D38
            : UIColor(red: 0.906, green: 0.878, blue: 0.831, alpha: 1.0) // #E7E0D4
    }

    static func ink(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.961, green: 0.961, blue: 0.969, alpha: 1.0) // #F5F5F7
            : UIColor(red: 0.114, green: 0.102, blue: 0.090, alpha: 1.0) // #1D1A17
    }

    static func inkSecondary(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.545, green: 0.545, blue: 0.592, alpha: 1.0) // #8B8B97
            : UIColor(red: 0.490, green: 0.459, blue: 0.420, alpha: 1.0) // #7D756B
    }

    static func accentBg(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.949, green: 0.925, blue: 0.875, alpha: 1.0) // #F2ECDF
            : UIColor(red: 0.102, green: 0.094, blue: 0.086, alpha: 1.0) // #1A1816
    }

    static func accentFg(_ traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.071, green: 0.071, blue: 0.086, alpha: 1.0) // #121216
            : UIColor(red: 0.980, green: 0.969, blue: 0.949, alpha: 1.0) // #FAF7F2
    }

    static let syncGreen = UIColor(red: 0.133, green: 0.773, blue: 0.369, alpha: 1.0)

    static func kaomojiFont(size: CGFloat) -> UIFont {
        if let custom = UIFont(name: "OvoliteKaomoji", size: size) {
            return custom
        }
        return UIFont.systemFont(ofSize: size, weight: .semibold)
    }
}
