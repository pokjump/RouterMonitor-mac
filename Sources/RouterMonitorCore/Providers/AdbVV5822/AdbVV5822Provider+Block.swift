import Foundation

/// Blocking a device's internet access, built from the same QoS pieces as the speed limits:
/// one policer per direction that drops everything (green, yellow and red traffic), plus a
/// classification rule that sends the device's internet traffic through it while excluding LAN.
extension AdbVV5822Provider {
    /// The rate is irrelevant (everything is dropped), but the policer form requires one.
    private static let blockPolicerKbps = 64

    public func getBlockedDevices() async throws -> [DeviceBlock] {
        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            return try await self.readBlocks()
        }
    }

    public func blockDevice(mac: String, ipAddress: String) async throws {
        let macHex = try Self.normalizeMac(mac)
        let ip = try Self.cleanIp(ipAddress)

        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.warning("AdbVV5822Provider", "Blokowanie internetu dla \(mac) (\(ip)).")

            let lan = Self.lanSubnet(ip)
            let dlName = Self.blockName(macHex: macHex, direction: .download)
            let dlPolicer = try await self.ensurePolicer(name: dlName, kbps: Self.blockPolicerKbps, dropAll: true)
            _ = try await self.ensureClass(
                name: dlName,
                ipCriteria: [
                    IpCriterion(field: "dest_ipv4addr", address: ip, mask: "255.255.255.255", exclude: false),
                    IpCriterion(field: "source_ipv4addr", address: lan, mask: "255.255.255.0", exclude: true),
                ],
                interfaceType: "Egress",
                interfaceName: Self.lanBridgeInterface,
                policerInstance: dlPolicer
            )

            let ulName = Self.blockName(macHex: macHex, direction: .upload)
            let ulPolicer = try await self.ensurePolicer(name: ulName, kbps: Self.blockPolicerKbps, dropAll: true)
            _ = try await self.ensureClass(
                name: ulName,
                ipCriteria: [
                    IpCriterion(field: "source_ipv4addr", address: ip, mask: "255.255.255.255", exclude: false),
                    IpCriterion(field: "dest_ipv4addr", address: lan, mask: "255.255.255.0", exclude: true),
                ],
                interfaceType: "Ingress",
                interfaceName: Self.lanBridgeInterface,
                policerInstance: ulPolicer
            )

            try await self.keepBlockClassesFirst()

            let actual = try await self.readBlocks().first(where: { (try? Self.normalizeMac($0.mac)) == macHex })
            if actual?.ipAddress != ip {
                throw RouterError("Router nie zapisał blokady zgodnie z żądaniem (odczytano IP \(actual?.ipAddress ?? "brak")).")
            }
        }
    }

    public func unblockDevice(mac: String) async throws {
        let macHex = try Self.normalizeMac(mac)

        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.warning("AdbVV5822Provider", "Odblokowywanie internetu dla \(mac).")

            func isOwn(_ name: String) -> Bool {
                guard let (m, _) = Self.parseBlockName(name) else { return false }
                return m == macHex
            }

            // The class references the policer, so it goes first.
            let classes = QosPageParser.parseClasses(html: try await self.getQosHtml("\(Self.qosBase)/classes"))
            for cls in classes.filter({ isOwn($0.name) }).sorted(by: { $0.instance > $1.instance }) {
                _ = try await self.getQosHtml("\(Self.qosBase)/classes?action=delcls&instance=\(cls.instance)")
            }

            let policers = QosPageParser.parsePolicers(html: try await self.getQosHtml("\(Self.qosBase)/policers"))
            for policer in policers.filter({ isOwn($0.name) }).sorted(by: { $0.instance > $1.instance }) {
                _ = try await self.getQosHtml("\(Self.qosBase)/policers?action=delqospolicer&instance=\(policer.instance)")
            }

            if try await self.readBlocks().contains(where: { (try? Self.normalizeMac($0.mac)) == macHex }) {
                throw RouterError("Router nadal ma regułę blokady tego urządzenia.")
            }
        }
    }

    private func readBlocks() async throws -> [DeviceBlock] {
        let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))
        var byMac: [String: String?] = [:]

        for cls in classes {
            guard let (macHex, _) = Self.parseBlockName(cls.name) else { continue }
            var ip: String?
            for val in cls.criteria.values {
                let parts = val.split(whereSeparator: { $0 == "/" || $0 == " " }).map { String($0).trimmingCharacters(in: .whitespaces) }
                if parts.count >= 2 && parts[1] == "255.255.255.255" {
                    ip = parts[0]
                    break
                }
            }
            if let existing = byMac[macHex], existing != nil {
                continue
            }
            byMac[macHex] = ip
        }

        return byMac.map { macHex, ip in
            DeviceBlock(mac: Self.formatMac(macHex), ipAddress: ip)
        }
    }

    /// Moves the block rules above every other rule (first match wins).
    private func keepBlockClassesFirst() async throws {
        for _ in 0..<200 {
            let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))
            guard let firstOtherIndex = classes.firstIndex(where: { Self.parseBlockName($0.name) == nil }) else {
                return
            }
            guard let misplaced = classes[(firstOtherIndex + 1)...].first(where: { Self.parseBlockName($0.name) != nil }) else {
                return
            }
            _ = try await getQosHtml("\(Self.qosBase)/classes?action=moveup&instance=\(misplaced.instance)")
        }
        logger.warning("AdbVV5822Provider", "Nie udało się przesunąć reguł blokady na początek listy klasyfikacji.")
    }

    static func blockName(macHex: String, direction: QosDirection) -> String {
        "RM-block-\(macHex)-\(direction == .download ? "dl" : "ul")"
    }

    static func parseBlockName(_ name: String) -> (macHex: String, dir: String)? {
        guard let regex = try? NSRegularExpression(pattern: #"^RM-block-([0-9a-f]{12})-(dl|ul)$"#) else { return nil }
        let ns = name as NSString
        guard let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }
}
