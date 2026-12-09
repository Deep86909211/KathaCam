import Darwin
import Foundation

struct LocalIPv4: Sendable, Identifiable {
    let name: String
    let address: UInt32
    let mask: UInt32

    var id: String { "\(name)-\(ip)" }
    var ip: String { Self.string(address) }
    var subnet: String { "\(Self.string(address & mask))/\(mask.nonzeroBitCount)" }
    var isLAN: Bool {
        (name.hasPrefix("en") || name.hasPrefix("ap") || name.hasPrefix("bridge")
         || name.hasPrefix("eth") || name.hasPrefix("ipheth"))
        && Self.isPrivate(address) && mask.nonzeroBitCount >= 8 && mask != UInt32.max
    }

    func contains(_ peer: UInt32) -> Bool {
        isLAN && Self.isPrivate(peer) && (peer & mask) == (address & mask)
            && (peer & ~mask) != 0 && (peer & ~mask) != ~mask
    }

    static func parse(_ text: String) -> UInt32? {
        var value = in_addr()
        guard inet_pton(AF_INET, text, &value) == 1 else { return nil }
        return UInt32(bigEndian: value.s_addr)
    }

    static func isPrivate(_ ip: UInt32) -> Bool {
        ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8 || ip >> 16 == 0xA9FE
    }

    private static func string(_ ip: UInt32) -> String {
        [24, 16, 8, 0].map { String((ip >> $0) & 255) }.joined(separator: ".")
    }

    static func current() -> [Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var result: [Self] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cursor {
            let item = entry.pointee
            cursor = item.ifa_next
            guard (item.ifa_flags & UInt32(IFF_UP)) != 0,
                  (item.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  let address = item.ifa_addr, let mask = item.ifa_netmask,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            result.append(Self(name: String(cString: item.ifa_name),
                               address: ipv4(address), mask: ipv4(mask)))
        }
        return result.sorted { $0.id < $1.id }
    }

    private static func ipv4(_ pointer: UnsafePointer<sockaddr>) -> UInt32 {
        pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }
}
