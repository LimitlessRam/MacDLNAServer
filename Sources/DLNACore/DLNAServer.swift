import Foundation
import Network
import os

private let log = Logger(subsystem: "com.macdlnaserver.app", category: "server")

public struct DLNAServerStatus: Sendable {
    public var isRunning: Bool
    public var port: UInt16
    public var localIP: String?
    public var folderPath: String?
    public var streams: [StreamSession]
}

public enum DLNAServerError: Error, LocalizedError {
    case noFolder
    case noNetwork
    case httpStart(Error)
    case httpPortUnavailable

    public var errorDescription: String? {
        switch self {
        case .noFolder: return "Select a folder to share before starting the server."
        case .noNetwork: return "No local IPv4 address found. Connect to Wi-Fi or Ethernet."
        case .httpStart(let error): return "HTTP server failed to start: \(error.localizedDescription)"
        case .httpPortUnavailable: return "HTTP listener did not bind a TCP port."
        }
    }
}

public final class DLNAServer: @unchecked Sendable {
    public let uuid: String
    public let friendlyName: String
    public let preferredPort: UInt16

    public let library = MediaLibrary()

    private let http = HTTPServer()
    private let ssdp = SSDPEngine()
    private let lock = NSLock()
    private var running = false
    private var port: UInt16
    private var ip: String?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.macdlnaserver.path")

    public var onActivityChange: (@Sendable ([StreamSession]) -> Void)? {
        get { http.onActivityChange }
        set { http.onActivityChange = newValue }
    }

    public var onNetworkChange: (@Sendable (String?) -> Void)?

    public init(
        uuid: String = DLNAServer.loadOrCreateUUID(),
        friendlyName: String = "Mac DLNA Server",
        port: UInt16 = 8080
    ) {
        self.uuid = uuid
        self.friendlyName = friendlyName
        self.preferredPort = port
        self.port = port
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    public var boundPort: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return port
    }

    public var localIP: String? {
        lock.lock(); defer { lock.unlock() }
        return ip
    }

    private func markRunning(port: UInt16, ip: String) {
        lock.lock()
        self.port = port
        self.ip = ip
        running = true
        lock.unlock()
    }

    public var baseURL: String {
        let host = localIP ?? "127.0.0.1"
        return "http://\(host):\(boundPort)"
    }

    public func start(rootFolder: URL) async throws {
        if isRunning { stop() }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootFolder.path, isDirectory: &isDir), isDir.boolValue else {
            throw DLNAServerError.noFolder
        }

        _ = rootFolder.startAccessingSecurityScopedResource()
        library.setRoot(rootFolder)

        guard let currentIP = LocalIPv4.primary() else {
            throw DLNAServerError.noNetwork
        }

        http.onActivityChange = onActivityChange

        let handler: HTTPServer.Handler = { [weak self] request in
            self?.route(request) ?? .complete(.error(503, reason: "Service Unavailable", message: "Stopped"))
        }

        do {
            do {
                try await http.start(port: preferredPort, handler: handler)
            } catch {
                if preferredPort != 0 {
                    log.error("Port \(self.preferredPort, privacy: .public) unavailable, retrying with an ephemeral port")
                    try await http.start(port: 0, handler: handler)
                } else {
                    throw error
                }
            }

            let bound = http.boundPort
            if bound == 0 {
                throw DLNAServerError.httpPortUnavailable
            }
            markRunning(port: bound, ip: currentIP)

            try ssdp.start(
                config: SSDPEngine.Config(
                    uuid: uuid,
                    friendlyServer: "Darwin/23.0 UPnP/1.0 MacDLNA/1.0",
                    locationURL: { [weak self] in
                        (self?.baseURL ?? "http://127.0.0.1:8080") + "/description.xml"
                    }
                ),
                localIP: currentIP
            )

            startPathMonitor()
            log.info("DLNA server started at \(self.baseURL, privacy: .public)")
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        guard wasRunning else {
            ssdp.stop()
            http.stop()
            return
        }
        pathMonitor?.cancel()
        pathMonitor = nil
        ssdp.stop()
        http.stop()
        log.info("DLNA server stopped")
    }

    public func updateRootFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource()
        library.setRoot(url)
    }

    public static func loadOrCreateUUID() -> String {
        let key = "com.macdlnaserver.uuid"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing.lowercased()
        }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    // MARK: - Path monitor

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self, self.isRunning else { return }
            let newIP = LocalIPv4.primary()
            self.lock.lock()
            let old = self.ip
            self.ip = newIP
            self.lock.unlock()
            if let newIP, newIP != old {
                self.ssdp.rebind(to: newIP)
            }
            self.onNetworkChange?(newIP)
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    // MARK: - Routing

    private func route(_ request: HTTPRequest) -> HTTPBody {
        let path = request.path
        let method = request.method

        switch (method, path) {
        case ("GET", "/"), ("HEAD", "/"):
            return .complete(statusPage(headOnly: method == "HEAD"))
        case ("GET", "/description.xml"), ("HEAD", "/description.xml"):
            return .complete(xml(deviceDescription(), headOnly: method == "HEAD"))
        case ("GET", "/ContentDirectory/scpd.xml"), ("HEAD", "/ContentDirectory/scpd.xml"):
            return .complete(xml(UPnPDocuments.contentDirectorySCPD, headOnly: method == "HEAD"))
        case ("GET", "/ConnectionManager/scpd.xml"), ("HEAD", "/ConnectionManager/scpd.xml"):
            return .complete(xml(UPnPDocuments.connectionManagerSCPD, headOnly: method == "HEAD"))
        case ("POST", "/ContentDirectory/control"):
            return .complete(handleContentDirectory(request))
        case ("POST", "/ConnectionManager/control"):
            return .complete(handleConnectionManager(request))
        case ("SUBSCRIBE", "/ContentDirectory/event"), ("SUBSCRIBE", "/ConnectionManager/event"):
            return .complete(handleSubscribe())
        case ("UNSUBSCRIBE", "/ContentDirectory/event"), ("UNSUBSCRIBE", "/ConnectionManager/event"):
            return .complete(HTTPResponse(status: 200, reason: "OK", headers: ["Connection": "close"], body: Data()))
        default:
            if path.hasPrefix("/media/") {
                if method == "GET" || method == "HEAD" {
                    return handleMedia(request)
                }
                return .complete(.error(405, reason: "Method Not Allowed", message: "Method Not Allowed"))
            }
            return .complete(.error(404, reason: "Not Found", message: "Not Found"))
        }
    }

    private func deviceDescription() -> String {
        UPnPDocuments.deviceDescription(
            friendlyName: friendlyName,
            uuid: uuid,
            baseURL: baseURL
        )
    }

    private func xml(_ body: String, headOnly: Bool) -> HTTPResponse {
        var response = HTTPResponse.xml(body)
        if headOnly { response.body = Data() }
        return response
    }

    private func statusPage(headOnly: Bool) -> HTTPResponse {
        let folder = library.root?.path ?? "(none)"
        let html = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>Mac DLNA Server</title></head>
        <body>
        <h1>Mac DLNA Server</h1>
        <p>Status: running</p>
        <p>UUID: \(uuid)</p>
        <p>Location: <a href="\(baseURL)/description.xml">\(baseURL)/description.xml</a></p>
        <p>Shared folder: \(XMLUtil.escape(folder))</p>
        </body></html>
        """
        var response = HTTPResponse.text(200, reason: "OK", body: html, contentType: "text/html; charset=utf-8")
        if headOnly { response.body = Data() }
        return response
    }

    // MARK: - ContentDirectory

    private func handleContentDirectory(_ request: HTTPRequest) -> HTTPResponse {
        let xmlBody = String(data: request.body, encoding: .utf8) ?? ""
        let action = request.soapAction ?? inferAction(xmlBody) ?? ""
        let service = "urn:schemas-upnp-org:service:ContentDirectory:1"

        switch action {
        case "Browse":
            return browse(xmlBody, service: service)
        case "GetSearchCapabilities":
            return .soap(SOAP.envelope(serviceType: service, action: action, body: SOAP.arg("SearchCaps", "")))
        case "GetSortCapabilities":
            return .soap(SOAP.envelope(serviceType: service, action: action, body: SOAP.arg("SortCaps", "dc:title")))
        case "GetSystemUpdateID":
            return .soap(SOAP.envelope(
                serviceType: service,
                action: action,
                body: SOAP.arg("Id", String(library.updateID))
            ))
        default:
            return .soapFault(SOAP.fault(.invalidAction))
        }
    }

    private func browse(_ xmlBody: String, service: String) -> HTTPResponse {
        let extractedID = XMLUtil.extract(tag: "ObjectID", from: xmlBody) ?? "0"
        let objectID = extractedID.isEmpty ? "0" : extractedID
        let flag = XMLUtil.extract(tag: "BrowseFlag", from: xmlBody) ?? "BrowseDirectChildren"
        let startingIndex = max(0, XMLUtil.extractInt(tag: "StartingIndex", from: xmlBody, default: 0))
        var requestedCount = XMLUtil.extractInt(tag: "RequestedCount", from: xmlBody, default: 0)

        let didl: String
        let total: Int
        let returned: Int

        if flag == "BrowseMetadata" {
            guard let obj = library.object(id: objectID) else {
                return .soapFault(SOAP.fault(.noSuchObject))
            }
            didl = DIDLLite.wrap(render(obj))
            total = 1
            returned = 1
        } else {
            guard let children = library.children(of: objectID) else {
                return .soapFault(SOAP.fault(.noSuchObject))
            }
            total = children.count
            if requestedCount <= 0 { requestedCount = children.count }
            let slice = Array(children.dropFirst(min(startingIndex, children.count)).prefix(requestedCount))
            returned = slice.count
            didl = DIDLLite.wrap(slice.map { render($0) }.joined(separator: "\n"))
        }

        let body = [
            SOAP.arg("Result", didl, escape: true),
            SOAP.arg("NumberReturned", String(returned)),
            SOAP.arg("TotalMatches", String(total)),
            SOAP.arg("UpdateID", String(library.updateID))
        ].joined(separator: "\n")

        return .soap(SOAP.envelope(serviceType: service, action: "Browse", body: body))
    }

    private func render(_ object: MediaObject) -> String {
        if object.isContainer {
            return DIDLLite.container(object)
        }
        let uri = "\(baseURL)/media/\(object.id)"
        return DIDLLite.item(object, mediaURI: uri)
    }

    // MARK: - ConnectionManager

    private func handleConnectionManager(_ request: HTTPRequest) -> HTTPResponse {
        let xmlBody = String(data: request.body, encoding: .utf8) ?? ""
        let action = request.soapAction ?? inferAction(xmlBody) ?? ""
        let service = "urn:schemas-upnp-org:service:ConnectionManager:1"

        switch action {
        case "GetProtocolInfo":
            let body = [
                SOAP.arg("Source", UPnPDocuments.sourceProtocolInfo),
                SOAP.arg("Sink", "")
            ].joined(separator: "\n")
            return .soap(SOAP.envelope(serviceType: service, action: action, body: body))
        case "GetCurrentConnectionIDs":
            return .soap(SOAP.envelope(serviceType: service, action: action, body: SOAP.arg("ConnectionIDs", "0")))
        case "GetCurrentConnectionInfo":
            let body = [
                SOAP.arg("RcsID", "-1"),
                SOAP.arg("AVTransportID", "-1"),
                SOAP.arg("ProtocolInfo", ""),
                SOAP.arg("PeerConnectionManager", "/"),
                SOAP.arg("PeerConnectionID", "-1"),
                SOAP.arg("Direction", "Output"),
                SOAP.arg("Status", "OK")
            ].joined(separator: "\n")
            return .soap(SOAP.envelope(serviceType: service, action: action, body: body))
        default:
            return .soapFault(SOAP.fault(.invalidAction))
        }
    }

    private func inferAction(_ xml: String) -> String? {
        for name in ["Browse", "GetSearchCapabilities", "GetSortCapabilities", "GetSystemUpdateID",
                     "GetProtocolInfo", "GetCurrentConnectionIDs", "GetCurrentConnectionInfo"] {
            if xml.contains(name) { return name }
        }
        return nil
    }

    private func handleSubscribe() -> HTTPResponse {
        let sid = "uuid:\(UUID().uuidString.lowercased())"
        return HTTPResponse(
            status: 200,
            reason: "OK",
            headers: [
                "SID": sid,
                "TIMEOUT": "Second-1800",
                "Server": "Darwin/23.0 UPnP/1.0 MacDLNA/1.0",
                "Content-Length": "0",
                "Connection": "close"
            ],
            body: Data()
        )
    }

    // MARK: - Media

    private func handleMedia(_ request: HTTPRequest) -> HTTPBody {
        let id = String(request.path.dropFirst("/media/".count))
        guard !id.isEmpty, let url = library.mediaURL(for: id) else {
            return .complete(.error(404, reason: "Not Found", message: "Unknown media id"))
        }

        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = UInt64(values?.fileSize ?? 0)
        let mime = MediaLibrary.mimeType(for: url) ?? "application/octet-stream"
        let parsed = ByteRange.parse(header: request.header("range"), fileSize: fileSize)

        let extraDLNA: [String: String] = [
            "Accept-Ranges": "bytes",
            "contentFeatures.dlna.org": UPnPDocuments.dlnaFeatures,
            "transferMode.dlna.org": "Streaming",
            "Content-Type": mime,
            "Connection": "close"
        ]

        switch parsed {
        case .unsatisfiable:
            var headers = extraDLNA
            headers["Content-Range"] = "bytes */\(fileSize)"
            headers["Content-Length"] = "0"
            return .complete(HTTPResponse(status: 416, reason: "Range Not Satisfiable", headers: headers, body: Data()))

        case .entireFile:
            var headers = extraDLNA
            headers["Content-Length"] = String(fileSize)
            let response = HTTPResponse(status: 200, reason: "OK", headers: headers, body: Data())
            if request.method == "HEAD" {
                return .complete(response)
            }
            let range = ByteRange(start: 0, end: fileSize == 0 ? 0 : fileSize - 1, total: fileSize)
            if fileSize == 0 {
                return .complete(response)
            }
            return .stream(headers: response, fileURL: url, range: range)

        case .partial(let range):
            var headers = extraDLNA
            headers["Content-Range"] = range.contentRangeHeader
            headers["Content-Length"] = String(range.length)
            let response = HTTPResponse(status: 206, reason: "Partial Content", headers: headers, body: Data())
            if request.method == "HEAD" {
                return .complete(response)
            }
            return .stream(headers: response, fileURL: url, range: range)
        }
    }
}
