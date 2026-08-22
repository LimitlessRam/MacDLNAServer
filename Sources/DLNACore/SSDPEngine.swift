import Darwin
import Foundation
import os

private let log = Logger(subsystem: "com.macdlnaserver.app", category: "ssdp")

final class SSDPEngine: @unchecked Sendable {
    static let multicastGroup = "239.255.255.250"
    static let multicastPort: UInt16 = 1900

    struct Config {
        var uuid: String
        var friendlyServer: String
        var locationURL: () -> String
    }

    private let lock = NSLock()
    private var sock: Int32 = -1
    private var running = false
    private var config: Config?
    private var localIP: String = "127.0.0.1"
    private var notifyTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "com.macdlnaserver.ssdp.timer")
    private var receiveThread: Thread?
    private var bootID: UInt = 1

    private var advertisementNTs: [(nt: String, usnSuffix: String)] {
        guard let uuid = config?.uuid else { return [] }
        return [
            ("upnp:rootdevice", "::upnp:rootdevice"),
            ("uuid:\(uuid)", ""),
            ("urn:schemas-upnp-org:device:MediaServer:1", "::urn:schemas-upnp-org:device:MediaServer:1"),
            ("urn:schemas-upnp-org:service:ContentDirectory:1", "::urn:schemas-upnp-org:service:ContentDirectory:1"),
            ("urn:schemas-upnp-org:service:ConnectionManager:1", "::urn:schemas-upnp-org:service:ConnectionManager:1")
        ]
    }

    func start(config: Config, localIP: String) throws {
        stop()
        self.config = config
        self.localIP = localIP
        bootID &+= 1
        if bootID == 0 { bootID = 1 }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            throw SSDPError.socket(errno)
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = Self.multicastPort.bigEndian
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindResult = withSockaddr(bindAddr) { sa, len in
            bind(fd, sa, len)
        }
        if bindResult < 0 {
            close(fd)
            throw SSDPError.bind(errno)
        }

        if let group = LocalIPv4.inAddr(from: Self.multicastGroup),
           let iface = LocalIPv4.inAddr(from: localIP) {
            var mreq = ip_mreq(imr_multiaddr: group, imr_interface: iface)
            if setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size)) < 0 {
                log.error("IP_ADD_MEMBERSHIP failed: \(errno, privacy: .public)")
            }
            var ifaddr = iface
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifaddr, socklen_t(MemoryLayout<in_addr>.size))
        }

        var ttl: UInt8 = 2
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, 1)
        var loop: UInt8 = 0
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_LOOP, &loop, 1)

        lock.lock()
        sock = fd
        running = true
        lock.unlock()

        let thread = Thread { [weak self] in
            self?.receiveLoop()
        }
        thread.name = "SSDP-Receive"
        thread.qualityOfService = .userInitiated
        thread.start()
        receiveThread = thread

        sendAliveBurst()
        startNotifyTimer()
        log.info("SSDP engine started on \(localIP, privacy: .public)")
    }

    /// Rejoins multicast on a new interface. A LOCATION/IP change is not enough —
    /// `IP_ADD_MEMBERSHIP` is bound to the previous interface address.
    func rebind(to ip: String) {
        lock.lock()
        let previous = localIP
        let currentConfig = config
        lock.unlock()
        guard ip != previous, let currentConfig else {
            lock.lock()
            localIP = ip
            lock.unlock()
            return
        }
        try? start(config: currentConfig, localIP: ip)
    }

    func stop() {
        sendByeBye()

        lock.lock()
        running = false
        let fd = sock
        sock = -1
        lock.unlock()

        notifyTimer?.cancel()
        notifyTimer = nil

        if fd >= 0 {
            close(fd)
        }
        receiveThread = nil
    }

    // MARK: - Advertise

    private func startNotifyTimer() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + .seconds(30), repeating: .seconds(110))
        timer.setEventHandler { [weak self] in
            self?.sendNotifications(nts: "ssdp:alive")
        }
        timer.resume()
        notifyTimer = timer
    }

    private func sendAliveBurst() {
        sendNotifications(nts: "ssdp:alive")
        timerQueue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
            self?.sendNotifications(nts: "ssdp:alive")
        }
    }

    private func sendByeBye() {
        sendNotifications(nts: "ssdp:byebye")
    }

    private func sendNotifications(nts: String) {
        guard let config else { return }
        let location = config.locationURL()
        let uuid = config.uuid
        for ad in advertisementNTs {
            let usn = "uuid:\(uuid)\(ad.usnSuffix)"
            let packet: String
            if nts == "ssdp:byebye" {
                packet = """
                NOTIFY * HTTP/1.1\r\n\
                HOST: 239.255.255.250:1900\r\n\
                NT: \(ad.nt)\r\n\
                NTS: ssdp:byebye\r\n\
                USN: \(usn)\r\n\
                BOOTID.UPNP.ORG: \(bootID)\r\n\
                \r\n
                """
            } else {
                packet = """
                NOTIFY * HTTP/1.1\r\n\
                HOST: 239.255.255.250:1900\r\n\
                CACHE-CONTROL: max-age=1800\r\n\
                LOCATION: \(location)\r\n\
                NT: \(ad.nt)\r\n\
                NTS: ssdp:alive\r\n\
                SERVER: \(config.friendlyServer)\r\n\
                USN: \(usn)\r\n\
                BOOTID.UPNP.ORG: \(bootID)\r\n\
                CONFIGID.UPNP.ORG: 1\r\n\
                \r\n
                """
            }
            send(packet, to: Self.multicastGroup, port: Self.multicastPort)
        }
    }

    // MARK: - Receive M-SEARCH

    private func receiveLoop() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            lock.lock()
            let fd = sock
            let isRunning = running
            lock.unlock()
            guard isRunning, fd >= 0 else { break }

            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &src) { srcPtr -> Int in
                srcPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &buffer, buffer.count, 0, sa, &srcLen)
                }
            }
            if n <= 0 { continue }

            let data = Data(buffer[0..<n])
            guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
            else { continue }

            handleDatagram(text, from: src)
        }
    }

    private func handleDatagram(_ text: String, from src: sockaddr_in) {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let firstLine = normalized.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard firstLine.uppercased().hasPrefix("M-SEARCH") else { return }

        let headers = parseHeaders(normalized)
        let man = headers["man"]?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) ?? ""
        guard man.lowercased() == "ssdp:discover" else { return }

        let st = (headers["st"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let mx = min(Int(headers["mx"] ?? "1") ?? 1, 5)

        guard let config else { return }
        let uuid = config.uuid
        let matching: [(st: String, usn: String)]
        switch st.lowercased() {
        case "ssdp:all":
            matching = advertisementNTs.map { ($0.nt, "uuid:\(uuid)\($0.usnSuffix)") }
        case "upnp:rootdevice":
            matching = [("upnp:rootdevice", "uuid:\(uuid)::upnp:rootdevice")]
        case "uuid:\(uuid)":
            matching = [("uuid:\(uuid)", "uuid:\(uuid)")]
        case "urn:schemas-upnp-org:device:mediaserver:1":
            matching = [("urn:schemas-upnp-org:device:MediaServer:1",
                         "uuid:\(uuid)::urn:schemas-upnp-org:device:MediaServer:1")]
        case "urn:schemas-upnp-org:service:contentdirectory:1":
            matching = [("urn:schemas-upnp-org:service:ContentDirectory:1",
                         "uuid:\(uuid)::urn:schemas-upnp-org:service:ContentDirectory:1")]
        case "urn:schemas-upnp-org:service:connectionmanager:1":
            matching = [("urn:schemas-upnp-org:service:ConnectionManager:1",
                         "uuid:\(uuid)::urn:schemas-upnp-org:service:ConnectionManager:1")]
        default:
            return
        }

        let delayMs = UInt64.random(in: 0...UInt64(max(mx, 1) * 200))
        timerQueue.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs))) { [weak self] in
            guard let self, let config = self.config else { return }
            let location = config.locationURL()
            let dest = src
            let destIP = inetNtoa(src.sin_addr)
            let destPort = UInt16(bigEndian: src.sin_port)
            for item in matching {
                let packet = """
                HTTP/1.1 200 OK\r\n\
                CACHE-CONTROL: max-age=1800\r\n\
                DATE: \(HTTPDate.now())\r\n\
                EXT:\r\n\
                LOCATION: \(location)\r\n\
                SERVER: \(config.friendlyServer)\r\n\
                ST: \(item.st)\r\n\
                USN: \(item.usn)\r\n\
                BOOTID.UPNP.ORG: \(self.bootID)\r\n\
                CONFIGID.UPNP.ORG: 1\r\n\
                \r\n
                """
                self.send(packet, sockaddr: dest)
                log.debug("SSDP 200 OK ST=\(item.st, privacy: .public) -> \(destIP, privacy: .public):\(destPort, privacy: .public)")
            }
        }
    }

    // MARK: - Send helpers

    private func send(_ packet: String, to ip: String, port: UInt16) {
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        guard let addr = LocalIPv4.inAddr(from: ip) else { return }
        dest.sin_addr = addr
        send(packet, sockaddr: dest)
    }

    private func send(_ packet: String, sockaddr dest: sockaddr_in) {
        lock.lock()
        let fd = sock
        lock.unlock()
        guard fd >= 0 else { return }

        var packetData = Array(packet.utf8)
        _ = withSockaddr(dest) { sa, len in
            sendto(fd, &packetData, packetData.count, 0, sa, len)
        }
    }

    private func parseHeaders(_ text: String) -> [String: String] {
        var headers: [String: String] = [:]
        let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for line in lines.dropFirst() {
            guard let sep = line.firstIndex(of: ":") else { continue }
            let name = line[..<sep].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[name] = value
        }
        return headers
    }
}

enum SSDPError: Error, LocalizedError {
    case socket(Int32)
    case bind(Int32)

    var errorDescription: String? {
        switch self {
        case .socket(let e): return "Failed to create SSDP socket (errno \(e))"
        case .bind(let e): return "Failed to bind SSDP port 1900 (errno \(e)). Another UPnP stack may be using it."
        }
    }
}

private func withSockaddr<T>(_ addr: sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var copy = addr
    return withUnsafePointer(to: &copy) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            body(sa, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
}

private func inetNtoa(_ addr: in_addr) -> String {
    var addr = addr
    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN))
    return String(cString: buffer)
}
