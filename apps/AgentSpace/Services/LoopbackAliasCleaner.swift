import Darwin
import AgentSpaceCore

/// Read-only inventory of IPv4 addresses currently assigned to lo0.
/// An address in the former feature range does not establish who added it.
enum LoopbackAliasCleaner {
    /// Returns nil when the interface list cannot be read, rather than claiming
    /// that there are no addresses. This never changes the interface.
    static func loopbackIPv4Addresses() -> [IPv4Address]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var addresses = Set<IPv4Address>()
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = pointer {
            defer { pointer = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name) == "lo0",
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let rawValue = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            addresses.insert(IPv4Address(rawValue: rawValue))
        }
        return addresses.sorted()
    }
}
