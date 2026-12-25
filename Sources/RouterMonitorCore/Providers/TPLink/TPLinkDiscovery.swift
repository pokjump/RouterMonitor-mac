import Foundation
import Darwin

/// MAC addresses in the one form the app uses everywhere: `aa:bb:cc:dd:ee:ff`.
public enum MacAddress {
    public static func normalize(_ raw: String) -> String {
        let hex = Array(raw.lowercased().filter(\.isHexDigit))
        guard hex.count == 12 else { return raw.lowercased() }
        return stride(from: 0, to: 12, by: 2).map { String(hex[$0...$0 + 1]) }.joined(separator: ":")
    }

    /// The form TP-Link's panel expects: `AA-BB-CC-DD-EE-FF`.
    static func dashed(_ raw: String) -> String {
        normalize(raw).uppercased().replacingOccurrences(of: ":", with: "-")
    }
}

/// Finds a TP-Link panel whose IP address changes (it gets one from another router's DHCP):
/// last working address, then the address ARP knows for the router's MAC, then the whole subnet.
public enum TPLinkDiscovery {
    public struct Found: Sendable, Equatable {
        public let host: String
        public let mac: String?
    }

    /// The cheap part: known addresses only, no subnet scan.
    public static func quick(preferred: [String], knownMacs: [String]) async -> Found? {
        let macs = Set(knownMacs.map(MacAddress.normalize))
        let arp = arpTable()
        var hosts = preferred.filter { !$0.isEmpty }
        hosts += arp.filter { macs.contains($0.value) }.map(\.key).filter { !hosts.contains($0) }
        for host in hosts where await TPLinkClient.probe(host: host) {
            let mac = arpTable()[host]
            // Someone else's TP-Link may sit at the remembered address in another network.
            if let mac, !macs.isEmpty, !macs.contains(mac) { continue }
            return Found(host: host, mac: mac)
        }
        return nil
    }

    /// Known addresses first, then every host of the local subnets. With remembered MACs only that
    /// router is accepted, so the password is never sent to a stranger's panel.
    public static func find(preferred: [String], knownMacs: [String], logger: RouterLogger = NullRouterLogger()) async -> Found? {
        if let found = await quick(preferred: preferred, knownMacs: knownMacs) { return found }

        let candidates = localSubnetHosts()
        logger.info("TPLinkDiscovery", "Szukam panelu TP-Link wśród \(candidates.count) adresów w sieci lokalnej.")
        let hosts = await withTaskGroup(of: String?.self) { group in
            var queue = candidates.makeIterator()
            func addNext() {
                if let ip = queue.next() {
                    group.addTask { await TPLinkClient.probe(host: ip, timeout: 1.5) ? ip : nil }
                }
            }
            for _ in 0..<64 { addNext() }
            var found: [String] = []
            for await hit in group {
                if let hit { found.append(hit) }
                addNext()
            }
            return found
        }

        let macs = Set(knownMacs.map(MacAddress.normalize))
        let arp = arpTable()
        let results = hosts.map { Found(host: $0, mac: arp[$0]) }
            .sorted { $0.host.compare($1.host, options: .numeric) == .orderedAscending }
        logger.info("TPLinkDiscovery", "Znalezione panele TP-Link: \(results.map(\.host).joined(separator: ", ")).")
        if macs.isEmpty { return results.first }
        return results.first { r in r.mac.map(macs.contains) ?? false }
    }

    /// Default gateway of the current network, e.g. "192.168.1.1".
    public static func defaultGateway() -> String? {
        run("/sbin/route", ["-n", "get", "default"]).split(separator: "\n")
            .first { $0.contains("gateway:") }?
            .split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func run(_ path: String, _ arguments: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// IP -> normalized MAC, from `arp -an`.
    public static func arpTable() -> [String: String] {
        var out: [String: String] = [:]
        for line in run("/usr/sbin/arp", ["-an"]).split(separator: "\n") {
            // ? (192.168.1.10) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]
            guard let o = line.firstIndex(of: "("), let c = line.firstIndex(of: ")") else { continue }
            let ip = String(line[line.index(after: o)..<c])
            let parts = line.split(separator: " ")
            guard let atIdx = parts.firstIndex(of: "at"), atIdx + 1 < parts.count else { continue }
            let raw = parts[atIdx + 1]
            guard raw.contains(":") else { continue }
            let mac = raw.split(separator: ":").map { $0.count == 1 ? "0" + $0 : String($0) }.joined(separator: ":")
            out[ip] = MacAddress.normalize(mac)
        }
        return out
    }

    /// Every host address in the private IPv4 subnets of active interfaces (at most a /22 each).
    static func localSubnetHosts() -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let mask = p.pointee.ifa_netmask else { continue }
            let name = String(cString: p.pointee.ifa_name)
            if name.hasPrefix("utun") || name.hasPrefix("bridge") || name.hasPrefix("awdl") || name.hasPrefix("llw") { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            // private networks only
            let isPrivate = (ip >> 24) == 10 || (ip >> 20) == 0xAC1 || (ip >> 16) == 0xC0A8
            guard isPrivate else { continue }
            let effMask = max(m, 0xFFFF_FC00) // at most a /22
            let network = ip & effMask
            let broadcast = network | ~effMask
            guard broadcast > network + 1 else { continue }
            for h in (network + 1)..<broadcast where h != ip {
                let s = "\(h >> 24).\((h >> 16) & 0xff).\((h >> 8) & 0xff).\(h & 0xff)"
                if seen.insert(s).inserted { result.append(s) }
            }
        }
        return result
    }
}
