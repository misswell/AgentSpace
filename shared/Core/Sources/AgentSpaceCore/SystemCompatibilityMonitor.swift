import Darwin
import Foundation
import SystemConfiguration

/// Read-only snapshots taken at sign-in boundaries. Configuration details are
/// compared in memory. Reports carry only changes and affected VPN providers.
public enum SystemCompatibilityMonitor {
    public enum Change: Sendable {
        case unchanged, changed, unavailable

        init<Value: Equatable>(_ before: Value?, _ after: Value?) {
            guard let before, let after else {
                self = .unavailable
                return
            }
            self = before == after ? .unchanged : .changed
        }
    }

    public struct VPNService: Equatable, Sendable {
        let provider: String
        let status: Status

        enum Status: String, Sendable {
            case connected = "Connected"
            case connecting = "Connecting"
            case disconnecting = "Disconnecting"
            case disconnected = "Disconnected"
        }
    }

    public struct Snapshot: Sendable {
        let consoleUID: uid_t?
        let interfaces: Set<String>?
        let defaultRoutes: Set<String>?
        let dns: Data?
        let vpns: [UUID: VPNService]?
    }

    public struct Report: Sendable {
        public let consoleUser: Change
        public let interfaces: Change
        public let defaultRoutes: Change
        public let dns: Change
        public let vpn: Change
        public let stoppedVPNProviders: [String]

        public init(before: Snapshot, after: Snapshot) {
            consoleUser = Change(before.consoleUID, after.consoleUID)
            interfaces = Change(before.interfaces, after.interfaces)
            defaultRoutes = Change(before.defaultRoutes, after.defaultRoutes)
            dns = Change(before.dns, after.dns)
            vpn = Change(before.vpns, after.vpns)
            let stopped = before.vpns?.compactMap { id, service -> String? in
                guard service.status == .connected,
                      after.vpns?[id]?.status == .disconnected else { return nil }
                return service.provider
            } ?? []
            stoppedVPNProviders = Set(stopped).sorted()
        }
    }

    public static func capture() -> Snapshot {
        var uid: uid_t = 0
        let consoleUser = SCDynamicStoreCopyConsoleUser(nil, &uid, nil)
        return Snapshot(
            consoleUID: consoleUser == nil ? nil : uid,
            interfaces: interfaceAddresses(),
            defaultRoutes: read("/usr/sbin/netstat", ["-rn"]).map(defaultRoutes),
            dns: dnsConfiguration(),
            vpns: read("/usr/sbin/scutil", ["--nc", "list"]).flatMap(parseVPNList))
    }

    private static func interfaceAddresses() -> Set<String>? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }

        var interfaces: Set<String> = []
        var next: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard let address = entry.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(address, socklen_t(address.pointee.sa_len),
                                     &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard result == 0 else { return nil }
            let name = String(cString: entry.ifa_name)
            let numeric = String(decoding: host.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
            interfaces.insert(name + " " + numeric)
        }
        return interfaces
    }

    private static func dnsConfiguration() -> Data? {
        let keys = ["State:/Network/Global/DNS"] as CFArray
        let patterns = ["State:/Network/Service/[^/]+/DNS"] as CFArray
        guard let values = SCDynamicStoreCopyMultiple(nil, keys, patterns) else { return nil }
        return try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    }

    private static func read(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "C"]) { _, locale in locale }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func defaultRoutes(_ output: String) -> Set<String> {
        Set(output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 4, fields[0] == "default" else { return nil }
            return String(fields[1]) + " " + String(fields[3])
        })
    }

    static func parseVPNList(_ output: String) -> [UUID: VPNService]? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.first?.hasPrefix("Available network connection services") == true else { return nil }
        var services: [UUID: VPNService] = [:]
        for line in lines.dropFirst() {
            guard let category = line.range(of: "[VPN:", options: .backwards) else { continue }
            guard let providerEnd = line[category.upperBound...].firstIndex(of: "]"),
                  let start = line.firstIndex(of: "("), let end = line.firstIndex(of: ")"),
                  start < end,
                  let status = VPNService.Status(rawValue: String(line[line.index(after: start)..<end])),
                  let idText = line[line.index(after: end)...].split(whereSeparator: \.isWhitespace).first,
                  let id = UUID(uuidString: String(idText)) else { return nil }
            services[id] = VPNService(provider: String(line[category.upperBound..<providerEnd]), status: status)
        }
        return services
    }
}
