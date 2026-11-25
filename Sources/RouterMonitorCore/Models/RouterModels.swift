import Foundation

public struct RouterOverview: Sendable, Equatable {
    public let sections: [InfoSection]

    public init(sections: [InfoSection]) {
        self.sections = sections
    }

    public func find(_ labelCandidates: String...) -> String? {
        find(labelCandidates)
    }

    public func find(_ labelCandidates: [String]) -> String? {
        for section in sections {
            if let value = LabelMatcher.findByAnyContains(section.fields, labelCandidates) {
                return value
            }
        }
        return nil
    }

    public func findSection(_ titleCandidates: String...) -> InfoSection? {
        for section in sections {
            for candidate in titleCandidates {
                if section.title.range(of: candidate, options: .caseInsensitive) != nil {
                    return section
                }
            }
        }
        return nil
    }

    public var model: String? { find("model") }
    public var firmware: String? { find("firmware", "wersja oprogramowania", "software version") }
    public var mac: String? { find("mac", "adres mac") }
    public var uptime: String? { find("uptime", "czas pracy", "czas działania", "czas od włączenia") }
    public var wanIp: String? { find("wan ip", "adres ip wan", "public ip", "adres ip publiczny", "adres ip") }
    public var gateway: String? { find("brama", "gateway") }
    public var dns: String? { find("dns", "nazwa serwera", "serwer dns", "serwery dns") }
}

public struct WanStatus: Sendable, Equatable {
    public let sections: [InfoSection]

    public init(sections: [InfoSection]) {
        self.sections = sections
    }

    public func find(_ labelCandidates: String...) -> String? {
        for section in sections {
            if let value = LabelMatcher.findByAnyContains(section.fields, labelCandidates) {
                return value
            }
        }
        return nil
    }

    public var ipAddress: String? { find("adres ip", "ip address") }
    public var gateway: String? { find("brama", "gateway") }
    public var connectionStatus: String? { find("połączenie internetowe", "stan", "status", "état") }
    public var downstreamKbps: String? { find("download", "pobiera", "downstream") }
    public var upstreamKbps: String? { find("upload", "wysył", "upstream") }
}

public struct WifiBand: Sendable, Equatable, Identifiable {
    public var id: String { title }
    public let title: String
    public let ssid: String?
    public let encryption: String?
    public let enabled: String?
    public let rawFields: FieldMap

    public init(title: String, ssid: String?, encryption: String?, enabled: String?, rawFields: FieldMap) {
        self.title = title
        self.ssid = ssid
        self.encryption = encryption
        self.enabled = enabled
        self.rawFields = rawFields
    }

    public static func fromSection(_ section: InfoSection) -> WifiBand {
        let ssid = LabelMatcher.findByAnyContains(section.fields, "ssid", "nazwa sieci")
        let encryption = LabelMatcher.findByAnyContains(section.fields, "ochrona", "szyfrowanie", "encryption", "security", "zabezpiecz")
        let enabled = section.fields[section.title]
            ?? LabelMatcher.findByAnyContains(section.fields, "stan", "status", "enabled", "aktywn")

        return WifiBand(title: section.title, ssid: ssid, encryption: encryption, enabled: enabled, rawFields: section.fields)
    }
}

public struct WifiStatus: Sendable, Equatable {
    public let bands: [WifiBand]
    public init(bands: [WifiBand]) { self.bands = bands }
}

public struct DeviceRateLimit: Sendable, Equatable {
    public let mac: String
    public let ipAddress: String?
    public let downloadKbps: Int?
    public let uploadKbps: Int?

    public init(mac: String, ipAddress: String?, downloadKbps: Int?, uploadKbps: Int?) {
        self.mac = mac
        self.ipAddress = ipAddress
        self.downloadKbps = downloadKbps
        self.uploadKbps = uploadKbps
    }
}

public struct DevicePriority: Sendable, Equatable {
    public let mac: String
    public let ipAddress: String?
    public let othersDownloadKbps: Int?
    public let othersUploadKbps: Int?

    public init(mac: String, ipAddress: String?, othersDownloadKbps: Int?, othersUploadKbps: Int?) {
        self.mac = mac
        self.ipAddress = ipAddress
        self.othersDownloadKbps = othersDownloadKbps
        self.othersUploadKbps = othersUploadKbps
    }
}
