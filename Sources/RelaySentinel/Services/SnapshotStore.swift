import Foundation

/// 快照缓存只保存展示所需的余额、用量、价格与订单，不保存任何登录凭证或 API Key。
enum SnapshotStore {
    private static let folderName = "RelaySentinel"

    static var stateDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    private static var cacheDirectory: URL {
        stateDirectory.appendingPathComponent("cache", isDirectory: true)
    }

    private static func fileURL(for siteID: String) -> URL {
        let safe = siteID.map { character -> Character in
            if character.isLetter || character.isNumber || character == "-" || character == "_" {
                return character
            }
            return "_"
        }
        return cacheDirectory.appendingPathComponent(String(safe) + ".json")
    }

    private static func ensureDirectory() {
        try? FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    static func load(siteID: String) -> SiteSnapshot? {
        let url = fileURL(for: siteID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SiteSnapshot.self, from: data)
    }

    static func save(_ snapshot: SiteSnapshot) {
        ensureDirectory()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL(for: snapshot.siteID), options: .atomic)
    }

    static func remove(siteID: String) {
        try? FileManager.default.removeItem(at: fileURL(for: siteID))
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: stateDirectory)
    }
}