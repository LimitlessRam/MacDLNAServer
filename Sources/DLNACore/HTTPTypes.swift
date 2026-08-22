import Foundation

public struct HTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let query: String?
    public let version: String
    public let headers: [String: String]
    public let body: Data
    public let remoteIP: String

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public var soapAction: String? {
        guard let raw = header("soapaction") else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        if let hash = trimmed.split(separator: "#").last {
            return String(hash)
        }
        return trimmed
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var reason: String
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, reason: String, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.reason = reason
        self.headers = headers
        self.body = body
    }

    public static func text(
        _ status: Int,
        reason: String,
        body: String,
        contentType: String,
        extra: [String: String] = [:]
    ) -> HTTPResponse {
        let data = Data(body.utf8)
        var headers = [
            "Content-Type": contentType,
            "Content-Length": String(data.count),
            "Connection": "close"
        ]
        extra.forEach { headers[$0.key] = $0.value }
        return HTTPResponse(status: status, reason: reason, headers: headers, body: data)
    }

    public static func xml(_ xml: String, extra: [String: String] = [:]) -> HTTPResponse {
        text(200, reason: "OK", body: xml, contentType: "text/xml; charset=\"utf-8\"", extra: extra)
    }

    public static func soap(_ xml: String) -> HTTPResponse {
        text(200, reason: "OK", body: xml, contentType: "text/xml; charset=\"utf-8\"")
    }

    /// UPnP Device Architecture: SOAP faults are carried as HTTP 500.
    public static func soapFault(_ xml: String) -> HTTPResponse {
        text(500, reason: "Internal Server Error", body: xml, contentType: "text/xml; charset=\"utf-8\"")
    }

    public static func error(_ status: Int, reason: String, message: String) -> HTTPResponse {
        text(status, reason: reason, body: message, contentType: "text/plain; charset=utf-8")
    }

    public func headerData() -> Data {
        var lines = "HTTP/1.1 \(status) \(reason)\r\n"
        var merged = headers
        if merged["Date"] == nil {
            merged["Date"] = HTTPDate.now()
        }
        if merged["Server"] == nil {
            merged["Server"] = "Darwin/UPnP/1.0 MacDLNA/1.0"
        }
        for (key, value) in merged {
            lines += "\(key): \(value)\r\n"
        }
        lines += "\r\n"
        return Data(lines.utf8)
    }

    public func serialized() -> Data {
        headerData() + body
    }
}

public enum HTTPBody: Sendable {
    case complete(HTTPResponse)
    case stream(headers: HTTPResponse, fileURL: URL, range: ByteRange)
}

public struct ByteRange: Equatable, Sendable {
    public let start: UInt64
    public let end: UInt64
    public let total: UInt64

    public init(start: UInt64, end: UInt64, total: UInt64) {
        self.start = start
        self.end = end
        self.total = total
    }

    public var length: UInt64 { end - start + 1 }

    public var contentRangeHeader: String {
        "bytes \(start)-\(end)/\(total)"
    }

    public enum ParseResult: Equatable, Sendable {
        case entireFile
        case partial(ByteRange)
        case unsatisfiable
    }

    /// Parses a single HTTP `Range: bytes=` header against `fileSize`.
    public static func parse(header: String?, fileSize: UInt64) -> ParseResult {
        guard fileSize > 0 else { return .entireFile }
        guard let header, !header.isEmpty else { return .entireFile }

        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .entireFile }

        let spec = String(trimmed.dropFirst(6)).split(separator: ",")[0]
            .trimmingCharacters(in: .whitespaces)
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)

        guard parts.count == 2 else { return .unsatisfiable }

        let startPart = parts[0].trimmingCharacters(in: .whitespaces)
        let endPart = parts[1].trimmingCharacters(in: .whitespaces)

        if startPart.isEmpty {
            guard let suffix = UInt64(endPart), suffix > 0 else { return .unsatisfiable }
            if suffix >= fileSize {
                return .partial(ByteRange(start: 0, end: fileSize - 1, total: fileSize))
            }
            return .partial(ByteRange(start: fileSize - suffix, end: fileSize - 1, total: fileSize))
        }

        guard let start = UInt64(startPart) else { return .unsatisfiable }
        if start >= fileSize { return .unsatisfiable }

        if endPart.isEmpty {
            return .partial(ByteRange(start: start, end: fileSize - 1, total: fileSize))
        }

        guard let requestedEnd = UInt64(endPart) else { return .unsatisfiable }
        let end = min(requestedEnd, fileSize - 1)
        if end < start { return .unsatisfiable }
        return .partial(ByteRange(start: start, end: end, total: fileSize))
    }
}

enum HTTPDate {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return df
    }()

    static func now() -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: Date())
    }
}

enum HTTPParser {
    static let headerTerminator = Data([13, 10, 13, 10]) // \r\n\r\n

    static func parse(buffer: Data, remoteIP: String) -> (HTTPRequest, Int)? {
        let lfTerminator = Data([10, 10]) // \n\n
        let headerEnd = buffer.range(of: headerTerminator) ?? buffer.range(of: lfTerminator)
        guard let headerEnd else { return nil }
        let headerData = buffer.subdata(in: 0..<headerEnd.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8)
                ?? String(data: headerData, encoding: .isoLatin1)
        else { return nil }

        let normalized = headerText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return nil }
        let tokens = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard tokens.count >= 3 else { return nil }

        let method = String(tokens[0]).uppercased()
        let rawTarget = String(tokens[1])
        let version = String(tokens[2])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let sep = line.firstIndex(of: ":") else { continue }
            let name = line[..<sep].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if headers[name] == nil {
                headers[name] = value
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerEnd.upperBound
        let totalNeeded = bodyStart + max(contentLength, 0)
        guard buffer.count >= totalNeeded else { return nil }

        let body = contentLength > 0
            ? buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
            : Data()

        let (path, query) = splitTarget(rawTarget)
        let request = HTTPRequest(
            method: method,
            path: path,
            query: query,
            version: version,
            headers: headers,
            body: body,
            remoteIP: remoteIP
        )
        return (request, totalNeeded)
    }

    private static func splitTarget(_ target: String) -> (String, String?) {
        var raw = target
        if raw.hasPrefix("http://") || raw.hasPrefix("https://"),
           let url = URL(string: raw), !url.path.isEmpty {
            raw = url.path
            if let q = url.query { return (normalize(decode(raw)), q) }
        }
        let parts = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = normalize(decode(String(parts[0])))
        let query = parts.count > 1 ? String(parts[1]) : nil
        return (path, query)
    }

    private static func decode(_ path: String) -> String {
        path.removingPercentEncoding ?? path
    }

    private static func normalize(_ path: String) -> String {
        if path.isEmpty { return "/" }
        if path.first != "/" { return "/" + path }
        return path
    }
}
