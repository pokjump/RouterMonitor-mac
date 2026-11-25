import Foundation

extension AdbVV5822Provider {
    public func getPriority() async throws -> DevicePriority? {
        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            return try await self.readPriority()
        }
    }

    public func setPriority(mac: String, ipAddress: String, othersDownloadKbps: Int, othersUploadKbps: Int) async throws {
        let macHex = try Self.normalizeMac(mac)
        let ip = try Self.cleanIp(ipAddress)
        guard othersDownloadKbps > 0, othersUploadKbps > 0 else {
            throw RouterError("Limit dla pozostałych urządzeń musi być większy od zera.")
        }

        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.info(
                "AdbVV5822Provider",
                "Priorytet dla \(mac) (\(ip)): pozostałe urządzenia razem max ↓ \(othersDownloadKbps) kbps, ↑ \(othersUploadKbps) kbps."
            )

            try await self.removePriorityEntries(keepMacHex: macHex)

            let lan = Self.lanSubnet(ip)
            let dlName = Self.priorityName(macHex: macHex, direction: .download)
            let dlPolicer = try await self.ensurePolicer(name: dlName, kbps: othersDownloadKbps)
            _ = try await self.ensureClass(
                name: dlName,
                ipCriteria: [
                    IpCriterion(field: "dest_ipv4addr", address: ip, mask: "255.255.255.255", exclude: true),
                    IpCriterion(field: "source_ipv4addr", address: lan, mask: "255.255.255.0", exclude: true),
                ],
                interfaceType: "Egress",
                interfaceName: Self.lanBridgeInterface,
                policerInstance: dlPolicer
            )

            let ulName = Self.priorityName(macHex: macHex, direction: .upload)
            let ulPolicer = try await self.ensurePolicer(name: ulName, kbps: othersUploadKbps)
            _ = try await self.ensureClass(
                name: ulName,
                ipCriteria: [
                    IpCriterion(field: "source_ipv4addr", address: ip, mask: "255.255.255.255", exclude: true),
                    IpCriterion(field: "dest_ipv4addr", address: lan, mask: "255.255.255.0", exclude: true),
                ],
                interfaceType: "Ingress",
                interfaceName: Self.lanBridgeInterface,
                policerInstance: ulPolicer
            )

            try await self.keepPriorityClassesLast()

            let actual = try await self.readPriority()
            if actual == nil
                || (try? Self.normalizeMac(actual!.mac)) != macHex
                || actual?.ipAddress != ip
                || actual?.othersDownloadKbps != othersDownloadKbps
                || actual?.othersUploadKbps != othersUploadKbps
            {
                throw RouterError(
                    "Router nie zapisał priorytetu zgodnie z żądaniem (odczytano: IP \(actual?.ipAddress ?? "brak"), " +
                    "pobieranie \(actual?.othersDownloadKbps.map(String.init) ?? "brak"), wysyłanie \(actual?.othersUploadKbps.map(String.init) ?? "brak"))."
                )
            }
        }
    }

    public func removePriority() async throws {
        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.info("AdbVV5822Provider", "Wyłączanie priorytetu urządzenia.")
            try await self.removePriorityEntries(keepMacHex: nil)
        }
    }

    func readPriority() async throws -> DevicePriority? {
        let policers = QosPageParser.parsePolicers(html: try await getQosHtml("\(Self.qosBase)/policers"))
        let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))

        var macHex: String?
        var down: Int?
        var up: Int?

        for policer in policers {
            guard let (m, dir) = Self.parsePriorityName(policer.name) else { continue }
            macHex = m
            let cir = QosPageParser.readIntInput(
                html: try await getQosHtml("\(Self.qosBase)/policers/policersedit?instance=\(policer.instance)"),
                name: "cir"
            )
            if dir == "dl" { down = cir } else { up = cir }
        }

        var ip: String?
        for cls in classes {
            guard let (m, _) = Self.parsePriorityName(cls.name) else { continue }
            macHex = macHex ?? m
            if ip == nil {
                for val in cls.criteria.values {
                    let parts = val.split(whereSeparator: { $0 == "/" || $0 == " " }).map { String($0).trimmingCharacters(in: .whitespaces) }
                    if parts.count >= 2 && parts[1] == "255.255.255.255" {
                        ip = parts[0]
                        break
                    }
                }
            }
        }

        guard let macHex else { return nil }
        return DevicePriority(mac: Self.formatMac(macHex), ipAddress: ip, othersDownloadKbps: down, othersUploadKbps: up)
    }

    private func removePriorityEntries(keepMacHex: String?) async throws {
        func isStale(_ name: String) -> Bool {
            guard let (m, _) = Self.parsePriorityName(name) else { return false }
            return m != keepMacHex
        }

        let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))
        for cls in classes.filter({ isStale($0.name) }).sorted(by: { $0.instance > $1.instance }) {
            _ = try await getQosHtml("\(Self.qosBase)/classes?action=delcls&instance=\(cls.instance)")
        }

        let policers = QosPageParser.parsePolicers(html: try await getQosHtml("\(Self.qosBase)/policers"))
        for policer in policers.filter({ isStale($0.name) }).sorted(by: { $0.instance > $1.instance }) {
            _ = try await getQosHtml("\(Self.qosBase)/policers?action=delqospolicer&instance=\(policer.instance)")
        }
    }

    func keepPriorityClassesLast() async throws {
        for _ in 0..<100 {
            let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))
            guard let lastOtherIndex = classes.lastIndex(where: { Self.parsePriorityName($0.name) == nil }) else {
                return
            }
            guard let misplaced = classes[0..<lastOtherIndex].first(where: { Self.parsePriorityName($0.name) != nil }) else {
                return
            }
            _ = try await getQosHtml("\(Self.qosBase)/classes?action=movedown&instance=\(misplaced.instance)")
        }
        logger.warning("AdbVV5822Provider", "Nie udało się przesunąć reguł priorytetu na koniec listy klasyfikacji.")
    }

    static func priorityName(macHex: String, direction: QosDirection) -> String {
        "RM-prio-\(macHex)-\(direction == .download ? "dl" : "ul")"
    }

    static func parsePriorityName(_ name: String) -> (macHex: String, dir: String)? {
        guard let regex = try? NSRegularExpression(pattern: #"^RM-prio-([0-9a-f]{12})-(dl|ul)$"#) else { return nil }
        let ns = name as NSString
        guard let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    static func lanSubnet(_ ip: String) -> String {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return "192.168.1.0" }
        return "\(parts[0]).\(parts[1]).\(parts[2]).0"
    }
}
