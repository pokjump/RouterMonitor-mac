import Foundation

public struct NetworkDevice: Sendable, Equatable, Identifiable {
    public var id: String {
        if let mac = macAddress, !mac.isEmpty { return mac.lowercased() }
        if let hostId { return "host-\(hostId)" }
        return "\(name)-\(ipAddress ?? "")"
    }

    public let name: String
    public let ipAddress: String?
    public let macAddress: String?
    public let connectionType: String?
    public let isConnected: Bool?
    public let hostId: Int?
    public let rawFields: FieldMap

    public init(
        name: String,
        ipAddress: String?,
        macAddress: String?,
        connectionType: String?,
        isConnected: Bool?,
        hostId: Int?,
        rawFields: FieldMap
    ) {
        self.name = name
        self.ipAddress = ipAddress
        self.macAddress = macAddress
        self.connectionType = connectionType
        self.isConnected = isConnected
        self.hostId = hostId
        self.rawFields = rawFields
    }

    public static func fromSection(_ section: InfoSection, hostId: Int? = nil) -> NetworkDevice {
        let name = LabelMatcher.findByAnyContains(section.fields, "nazwa", "name", "hostname", "nom")
            ?? section.title
        let ip = LabelMatcher.findByAnyContains(section.fields, "adres ip", "ip address", "adresse ip", "ip")
        let mac = LabelMatcher.findByAnyContains(section.fields, "mac")
        let connection = LabelMatcher.findByAnyContains(section.fields, "połączenie", "connexion", "connection", "typ", "interfejs")
        let connectedRaw = LabelMatcher.findByAnyContains(section.fields, "połączony", "connected")
        let isConnected = parseConnected(connectedRaw)

        return NetworkDevice(
            name: name,
            ipAddress: ip,
            macAddress: mac,
            connectionType: connection,
            isConnected: isConnected,
            hostId: hostId,
            rawFields: section.fields
        )
    }

    private static func parseConnected(_ raw: String?) -> Bool? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        switch trimmed {
        case "tak", "yes", "connected", "true": return true
        case "nie", "no", "disconnected", "false": return false
        default: return nil
        }
    }
}
