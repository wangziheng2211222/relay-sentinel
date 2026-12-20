import Foundation

enum SecretStoreError: LocalizedError {
    case storageUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .storageUnavailable(let message):
            return "本机凭证库写入失败：\(message)"
        }
    }
}

/// 本机凭证库：登录刷新令牌与自动发现的 API Key 保存在当前用户的
/// Application Support 目录（目录权限 0700、文件权限 0600，不进入项目目录或 iCloud）。
///
/// 之前使用 macOS 钥匙串时，本地 ad-hoc 签名每次重新构建都会改变应用指纹，
/// macOS 会把它当成新应用并反复弹出“想访问钥匙串”的授权框。改为应用自管的本机文件后，
/// 不再调用 Keychain / SecItem，也就不会触发系统授权弹窗。
enum SecretStore {
    private static let lock = NSLock()
    private static var cached: [String: String]?

    private static var directoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RelaySentinel", isDirectory: true)
    }

    private static var fileURL: URL {
        directoryURL.appendingPathComponent("credentials.json", isDirectory: false)
    }

    private static func loadLocked() -> [String: String] {
        if let cached { return cached }
        let empty: [String: String] = [:]
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            cached = empty
            return empty
        }
        cached = decoded
        return decoded
    }

    private static func writeLocked(_ dict: [String: String]) throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            let data = try JSONEncoder().encode(dict)
            try data.write(to: fileURL, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            cached = dict
        } catch {
            throw SecretStoreError.storageUnavailable(error.localizedDescription)
        }
    }

    static func exists(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()[account] != nil
    }

    static func read(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()[account]
    }

    static func save(_ value: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var dict = loadLocked()
        dict[account] = value
        try writeLocked(dict)
    }

    static func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        var dict = loadLocked()
        guard dict.removeValue(forKey: account) != nil else { return }
        if dict.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            cached = dict
        } else {
            try? writeLocked(dict)
        }
    }
}
