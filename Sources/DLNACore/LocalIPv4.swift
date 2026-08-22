import Darwin
import Foundation
import Network

/// Resolves the Mac's primary LAN IPv4 address (prefers `en0`, skips loopback/link-local).
public enum LocalIPv4 {
    public static func primary() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }

        var candidates: [(name: String, ip: String)] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }

            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0
            else { continue }

            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                sa,
                socklen_t(sa.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }

            let ip = String(cString: host)
            if ip.hasPrefix("127.") || ip.hasPrefix("169.254.") { continue }

            let name = String(cString: ptr.pointee.ifa_name)
            candidates.append((name, ip))
        }

        if let en0 = candidates.first(where: { $0.name == "en0" }) { return en0.ip }
        if let wiredOrWiFi = candidates.first(where: { $0.name.hasPrefix("en") }) { return wiredOrWiFi.ip }
        return candidates.first?.ip
    }

    public static func inAddr(from dotted: String) -> in_addr? {
        var addr = in_addr()
        guard dotted.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        return addr
    }
}
