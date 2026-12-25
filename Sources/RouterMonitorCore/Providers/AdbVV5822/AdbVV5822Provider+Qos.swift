import Foundation

extension AdbVV5822Provider {
    static let qosBase = "/ui/dboard/settings/routing"
    static let lanBridgeInterface = "Device.Bridging.Bridge.1.Port.1"

    enum QosDirection {
        case download
        case upload
    }

    struct IpCriterion: Sendable {
        let field: String
        let address: String
        let mask: String
        let exclude: Bool
    }

    public func getRateLimits() async throws -> [DeviceRateLimit] {
        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            return try await self.readRateLimits()
        }
    }

    public func setRateLimit(mac: String, ipAddress: String, downloadKbps: Int?, uploadKbps: Int?) async throws {
        let macHex = try Self.normalizeMac(mac)
        let ip = try Self.cleanIp(ipAddress)

        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.info(
                "AdbVV5822Provider",
                "Ustawianie limitu dla \(mac) (\(ip)): pobieranie \(downloadKbps.map(String.init) ?? "brak") kbps, wysyłanie \(uploadKbps.map(String.init) ?? "brak") kbps."
            )

            try await self.applyDirection(macHex: macHex, ip: ip, direction: .download, kbps: downloadKbps)
            try await self.applyDirection(macHex: macHex, ip: ip, direction: .upload, kbps: uploadKbps)

            let actual = try await self.readRateLimits().first(where: { (try? Self.normalizeMac($0.mac)) == macHex })
            if actual?.downloadKbps != downloadKbps
                || actual?.uploadKbps != uploadKbps
                || ((downloadKbps ?? uploadKbps) != nil && actual?.ipAddress != ip)
            {
                throw RouterError(
                    "Router nie zapisał limitu zgodnie z żądaniem (odczytano: pobieranie \(actual?.downloadKbps.map(String.init) ?? "brak"), " +
                    "wysyłanie \(actual?.uploadKbps.map(String.init) ?? "brak"), IP \(actual?.ipAddress ?? "brak"))."
                )
            }
        }
    }

    public func removeRateLimit(mac: String) async throws {
        let macHex = try Self.normalizeMac(mac)
        try await qosLock.withLock {
            try await self.enterAdvancedMode()
            self.logger.info("AdbVV5822Provider", "Usuwanie limitu dla \(mac).")
            try await self.removeDirection(macHex: macHex, direction: .download)
            try await self.removeDirection(macHex: macHex, direction: .upload)
        }
    }

    func readRateLimits() async throws -> [DeviceRateLimit] {
        let policers = QosPageParser.parsePolicers(html: try await getQosHtml("\(Self.qosBase)/policers"))
        let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))

        var byMac: [String: (ip: String?, down: Int?, up: Int?)] = [:]

        for policer in policers {
            guard let (macHex, dir) = Self.parseOwnQosName(policer.name) else { continue }
            let editHtml = try await getQosHtml("\(Self.qosBase)/policers/policersedit?instance=\(policer.instance)")
            let cir = QosPageParser.readIntInput(html: editHtml, name: "cir")
            var entry = byMac[macHex] ?? (nil, nil, nil)
            if dir == "dl" { entry.down = cir } else { entry.up = cir }
            byMac[macHex] = entry
        }

        for cls in classes {
            guard let (macHex, _) = Self.parseOwnQosName(cls.name) else { continue }
            let ipValue = cls.criteria.first(where: { $0.key.lowercased().hasPrefix("adres ip") })?.value
            let ip = ipValue?.split(separator: "/").first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            var entry = byMac[macHex] ?? (nil, nil, nil)
            entry.ip = entry.ip ?? ip
            byMac[macHex] = entry
        }

        return byMac.map { macHex, val in
            DeviceRateLimit(mac: Self.formatMac(macHex), ipAddress: val.ip, downloadKbps: val.down, uploadKbps: val.up)
        }
    }

    private func applyDirection(macHex: String, ip: String, direction: QosDirection, kbps: Int?) async throws {
        guard let kbps else {
            try await removeDirection(macHex: macHex, direction: direction)
            return
        }
        guard kbps > 0 else {
            throw RouterError("Limit musi być większy od zera.")
        }

        let name = Self.entryName(macHex: macHex, direction: direction)
        let policerInstance = try await ensurePolicer(name: name, kbps: kbps)
        _ = try await ensureClass(
            name: name,
            ipCriteria: [
                IpCriterion(
                    field: direction == .download ? "dest_ipv4addr" : "source_ipv4addr",
                    address: ip,
                    mask: "255.255.255.255",
                    exclude: false
                )
            ],
            interfaceType: direction == .download ? "Egress" : "Ingress",
            interfaceName: direction == .download ? Self.lanBridgeInterface : "ALL_INTERFACES",
            policerInstance: policerInstance
        )
        try await keepPriorityClassesLast()
    }

    func ensurePolicer(name: String, kbps: Int, dropAll: Bool = false) async throws -> Int {
        let listHtml = try await getQosHtml("\(Self.qosBase)/policers")
        let before = QosPageParser.parsePolicers(html: listHtml)
        var instance = before.first(where: { $0.name == name })?.instance
        var created = false

        if instance == nil {
            let afterHtml = try await getQosHtml("\(Self.qosBase)/policers?action=addqospolicer")
            let after = QosPageParser.parsePolicers(html: afterHtml)
            guard let added = Self.newInstance(before: before.map(\.instance), after: after.map(\.instance)) else {
                throw RouterError("Router nie utworzył nowego ogranicznika (QoS Policer).")
            }
            instance = added
            created = true
        }

        let inst = instance!
        do {
            let editPath = "\(Self.qosBase)/policers/policersedit?instance=\(inst)"
            var fields = try QosPageParser.readFormDefaults(html: try await getQosHtml(editPath))
            fields["name"] = name
            fields["enablepolicer"] = "true"
            fields["meter"] = "stb"
            fields["cir"] = String(kbps)
            fields["cbs"] = String(max(30_000, kbps * 125 / 10))
            fields["act_green"] = dropAll ? "drop" : "null"
            fields["act_yellow"] = "drop"
            fields["act_red"] = "drop"
            fields["apply"] = "Zastosuj"
            try await postQosForm(editPath, fields: fields)
            return inst
        } catch {
            if created {
                await tryDelete("\(Self.qosBase)/policers?action=delqospolicer&instance=\(inst)")
            }
            throw error
        }
    }

    @discardableResult
    func ensureClass(
        name: String,
        ipCriteria: [IpCriterion],
        interfaceType: String,
        interfaceName: String,
        policerInstance: Int
    ) async throws -> (instance: Int, created: Bool) {
        let listHtml = try await getQosHtml("\(Self.qosBase)/classes")
        let before = QosPageParser.parseClasses(html: listHtml)
        var instance = before.first(where: { $0.name == name })?.instance
        var created = false

        if instance == nil {
            let afterHtml = try await getQosHtml("\(Self.qosBase)/classes?action=addcls")
            let after = QosPageParser.parseClasses(html: afterHtml)
            guard let added = Self.newInstance(before: before.map(\.instance), after: after.map(\.instance)) else {
                throw RouterError("Router nie utworzył nowej reguły klasyfikacji ruchu.")
            }
            instance = added
            created = true
        }

        let inst = instance!
        do {
            let criteriaPath = "\(Self.qosBase)/classes/criteria?instance=\(inst)"
            var criteria = try QosPageParser.readFormDefaults(html: try await getQosHtml(criteriaPath))
            for field in ["dest_ipv4addr", "source_ipv4addr"] {
                criteria.removeValue(forKey: field + "Enabled")
                criteria.removeValue(forKey: field + "Exclude")
            }
            for c in ipCriteria {
                criteria[c.field + "Enabled"] = "true"
                if c.exclude {
                    criteria[c.field + "Exclude"] = "true"
                }
                criteria[c.field + "_addr"] = c.address
                criteria[c.field + "_mask"] = c.mask
            }
            criteria["apply"] = "Zastosuj"
            try await postQosForm(criteriaPath, fields: criteria)

            let classPath = "\(Self.qosBase)/classes/classification?instance=\(inst)"
            let classHtml = try await getQosHtml(classPath)
            let policerName = QosPageParser.parsePolicers(html: try await getQosHtml("\(Self.qosBase)/policers"))
                .first(where: { $0.instance == policerInstance })?.name
            let policerValue = policerName.flatMap { QosPageParser.findOptionValue(html: classHtml, selectName: "policer", text: $0) }
                ?? "Device.QoS.Policer.\(policerInstance)"

            var fields = try QosPageParser.readFormDefaults(html: classHtml)
            fields["alias"] = name
            fields["enableQosClass"] = "true"
            fields["interface_type"] = interfaceType
            fields["interface"] = interfaceName
            fields["forwarding"] = "0"
            fields["skipfc"] = "Both"
            fields["result"] = "queue"
            fields["queue"] = "NONE"
            fields["policer"] = policerValue
            fields["apply"] = "Zastosuj"
            try await postQosForm(classPath, fields: fields)
            return (inst, created)
        } catch {
            if created {
                await tryDelete("\(Self.qosBase)/classes?action=delcls&instance=\(inst)")
            }
            throw error
        }
    }

    private func removeDirection(macHex: String, direction: QosDirection) async throws {
        let name = Self.entryName(macHex: macHex, direction: direction)

        let classes = QosPageParser.parseClasses(html: try await getQosHtml("\(Self.qosBase)/classes"))
        for cls in classes.filter({ $0.name == name }).sorted(by: { $0.instance > $1.instance }) {
            _ = try await getQosHtml("\(Self.qosBase)/classes?action=delcls&instance=\(cls.instance)")
        }

        let policers = QosPageParser.parsePolicers(html: try await getQosHtml("\(Self.qosBase)/policers"))
        for policer in policers.filter({ $0.name == name }).sorted(by: { $0.instance > $1.instance }) {
            _ = try await getQosHtml("\(Self.qosBase)/policers?action=delqospolicer&instance=\(policer.instance)")
        }
    }

    func postQosForm(_ path: String, fields: [String: String]) async throws {
        guard fields["action__key"] != nil else {
            throw RouterError("Formularz \(path) nie zawiera klucza action__key - sesja mogła wygasnąć.")
        }
        let html = try await http.postForm(path, fields: fields, timeout: options.qosTimeout)
        dumpIfEnabled(html, name: "qos-post")
        if html.range(of: QosPageParser.savedMarker, options: .caseInsensitive) == nil {
            throw RouterError("Router nie potwierdził zapisu ustawień QoS (\(path)).")
        }
    }

    private func tryDelete(_ path: String) async {
        do {
            _ = try await getQosHtml(path)
        } catch {
            logger.warning("AdbVV5822Provider", "Nie udało się posprzątać częściowo utworzonego wpisu QoS (\(path)).", error: error)
        }
    }

    func enterAdvancedMode() async throws {
        _ = try await getHtmlEnsureSession("/ui/dboard?level=2")
    }

    func getQosHtml(_ path: String) async throws -> String {
        let html = try await getHtmlEnsureSession(path, timeout: options.qosTimeout)
        if html.range(of: "Dostęp zabroniony", options: .caseInsensitive) == nil {
            return html
        }
        try await enterAdvancedMode()
        return try await getHtmlEnsureSession(path, timeout: options.qosTimeout)
    }

    static func newInstance(before: [Int], after: [Int]) -> Int? {
        let known = Set(before)
        return after.filter { !known.contains($0) }.max()
    }

    static func entryName(macHex: String, direction: QosDirection) -> String {
        "RM-\(macHex)-\(direction == .download ? "dl" : "ul")"
    }

    static func parseOwnQosName(_ name: String) -> (macHex: String, dir: String)? {
        guard let regex = try? NSRegularExpression(pattern: #"^RM-([0-9a-f]{12})-(dl|ul)$"#) else { return nil }
        let ns = name as NSString
        guard let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        return (ns.substring(with: match.range(at: 1)), ns.substring(with: match.range(at: 2)))
    }

    static func normalizeMac(_ mac: String) throws -> String {
        let hex = mac.lowercased().filter { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
        guard hex.count == 12 else {
            throw RouterError("Nieprawidłowy adres MAC: \(mac)")
        }
        return hex
    }

    static func formatMac(_ hex: String) -> String {
        stride(from: 0, to: 12, by: 2).map { i in
            let start = hex.index(hex.startIndex, offsetBy: i)
            let end = hex.index(start, offsetBy: 2)
            return String(hex[start..<end])
        }.joined(separator: ":")
    }

    static func cleanIp(_ ipAddress: String) throws -> String {
        let ip = ipAddress.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        var addr = in_addr()
        guard ip.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else {
            throw RouterError("Nieprawidłowy adres IPv4 urządzenia: \(ipAddress)")
        }
        return ip
    }
}
