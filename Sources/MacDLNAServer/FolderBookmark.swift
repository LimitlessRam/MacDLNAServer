import Foundation

enum FolderBookmark {
    private static let key = "com.macdlnaserver.folderBookmark"

    static func save(_ url: URL) {
        do {
            let data = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(data, forKey: key)
            UserDefaults.standard.set(url.path, forKey: "com.macdlnaserver.folderPath")
        } catch {
            UserDefaults.standard.set(url.path, forKey: "com.macdlnaserver.folderPath")
        }
    }

    static func restore() -> URL? {
        if let data = UserDefaults.standard.data(forKey: key) {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                _ = url.startAccessingSecurityScopedResource()
                if isStale {
                    save(url)
                }
                return url
            }
        }
        if let path = UserDefaults.standard.string(forKey: "com.macdlnaserver.folderPath") {
            let url = URL(fileURLWithPath: path)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return nil
    }
}
