import Foundation

public struct MediaObject: Sendable {
    public enum Kind: Sendable {
        case container
        case video
        case audio
        case image
    }

    public let id: String
    public let parentID: String
    public let title: String
    public let url: URL
    public let kind: Kind
    public let mimeType: String?
    public let fileSize: UInt64
    public let modified: Date?
    public let childCount: Int

    public var upnpClass: String {
        switch kind {
        case .container: return "object.container.storageFolder"
        case .video: return "object.item.videoItem"
        case .audio: return "object.item.audioItem.musicTrack"
        case .image: return "object.item.imageItem.photo"
        }
    }

    public var isContainer: Bool { kind == .container }
}

public final class MediaLibrary: @unchecked Sendable {
    private let lock = NSLock()
    private var rootURL: URL?
    public private(set) var updateID: UInt = 1

    public init() {}

    public var root: URL? {
        lock.lock(); defer { lock.unlock() }
        return rootURL
    }

    public func setRoot(_ url: URL?) {
        lock.lock()
        rootURL = url
        updateID &+= 1
        if updateID == 0 { updateID = 1 }
        lock.unlock()
    }

    public func object(id: String) -> MediaObject? {
        lock.lock()
        let root = rootURL
        let update = updateID
        lock.unlock()
        _ = update
        guard let root else { return nil }
        return resolve(id: id, root: root)
    }

    public func children(of id: String) -> [MediaObject]? {
        guard let parent = object(id: id), parent.isContainer else { return nil }
        return listDirectory(parent.url, parentID: parent.id)
    }

    public func mediaURL(for id: String) -> URL? {
        guard let obj = object(id: id), !obj.isContainer else { return nil }
        return obj.url
    }

    // MARK: - Object IDs

    /// Root is always `"0"`. Other IDs are `c-` / `i-` plus hex(relative UTF-8 path).
    public static func encodeID(relativePath: String, isDirectory: Bool) -> String {
        if relativePath.isEmpty { return "0" }
        let hex = relativePath.utf8.map { String(format: "%02x", $0) }.joined()
        return (isDirectory ? "c-" : "i-") + hex
    }

    public static func decodeID(_ id: String) -> (relativePath: String, isDirectory: Bool)? {
        if id == "0" { return ("", true) }
        let isDirectory: Bool
        let hex: String
        if id.hasPrefix("c-") {
            isDirectory = true
            hex = String(id.dropFirst(2))
        } else if id.hasPrefix("i-") {
            isDirectory = false
            hex = String(id.dropFirst(2))
        } else {
            return nil
        }
        guard hex.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        guard let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        return (path, isDirectory)
    }

    // MARK: - Internals

    private func resolve(id: String, root: URL) -> MediaObject? {
        guard let decoded = Self.decodeID(id) else { return nil }
        let url: URL
        if decoded.relativePath.isEmpty {
            url = root
        } else {
            url = root.appending(
                path: decoded.relativePath,
                directoryHint: decoded.isDirectory ? .isDirectory : .notDirectory
            )
        }
        guard isContained(url, in: root) else { return nil }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }

        let parentID: String
        if decoded.relativePath.isEmpty {
            parentID = "-1"
        } else {
            let parentRel = (decoded.relativePath as NSString).deletingLastPathComponent
            parentID = parentRel.isEmpty ? "0" : Self.encodeID(relativePath: parentRel, isDirectory: true)
        }

        return makeObject(url: url, id: id, parentID: parentID, isDirectory: isDir.boolValue, root: root)
    }

    private func listDirectory(_ url: URL, parentID: String) -> [MediaObject] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [
                .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
                .contentModificationDateKey, .isHiddenKey
            ],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        lock.lock()
        let root = rootURL
        lock.unlock()
        guard let root else { return [] }

        var objects: [MediaObject] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey])
            if values?.isHidden == true { continue }
            let isDirectory = values?.isDirectory == true
            let isRegular = values?.isRegularFile == true
            if !isDirectory && !isRegular { continue }
            if !isDirectory && mimeType(for: entry) == nil { continue }

            let rel = relativePath(of: entry, root: root)
            let id = Self.encodeID(relativePath: rel, isDirectory: isDirectory)
            if let obj = makeObject(url: entry, id: id, parentID: parentID, isDirectory: isDirectory, root: root) {
                objects.append(obj)
            }
        }

        objects.sort { lhs, rhs in
            if lhs.isContainer != rhs.isContainer { return lhs.isContainer && !rhs.isContainer }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return objects
    }

    private func makeObject(url: URL, id: String, parentID: String, isDirectory: Bool, root: URL) -> MediaObject? {
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey, .contentModificationDateKey, .localizedNameKey
        ])
        let title = url.lastPathComponent
        if isDirectory {
            let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? 0
            return MediaObject(
                id: id,
                parentID: parentID,
                title: title,
                url: url,
                kind: .container,
                mimeType: nil,
                fileSize: 0,
                modified: values?.contentModificationDate,
                childCount: count
            )
        }

        guard let mime = mimeType(for: url), let kind = kind(forMime: mime) else { return nil }
        let size = UInt64(values?.fileSize ?? 0)
        return MediaObject(
            id: id,
            parentID: parentID,
            title: title,
            url: url,
            kind: kind,
            mimeType: mime,
            fileSize: size,
            modified: values?.contentModificationDate,
            childCount: 0
        )
    }

    public static func mimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "mov": return "video/quicktime"
        case "avi": return "video/x-msvideo"
        case "wmv": return "video/x-ms-wmv"
        case "ts", "m2ts", "mts": return "video/mp2t"
        case "mpeg", "mpg": return "video/mpeg"
        case "webm": return "video/webm"
        case "3gp": return "video/3gpp"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "ogg", "oga": return "audio/ogg"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return nil
        }
    }

    private func mimeType(for url: URL) -> String? { Self.mimeType(for: url) }

    private func kind(forMime mime: String) -> MediaObject.Kind? {
        if mime.hasPrefix("video/") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        if mime.hasPrefix("image/") { return .image }
        return nil
    }

    private func relativePath(of url: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == rootPath { return "" }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return url.lastPathComponent
    }

    func isContained(_ url: URL, in root: URL) -> Bool {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        if path == rootPath { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.hasPrefix(prefix)
    }
}
