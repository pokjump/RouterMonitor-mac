import Foundation
import RouterMonitorCore

/// Guesses what kind of device a router entry is, so the device list can show a fitting SF Symbol.
/// The router only knows the hostname, MAC and connection, so this works in three passes:
/// 1) an explicit device type in the name ("Watch", "TV", "Pad", "Buds", ...) wins,
/// 2) then brand/model names ("Redmi-Note-9-Pro", "Galaxy-A53", "SamsungTV", "HPE88055"),
///    where brands that make several kinds of devices (Samsung, Xiaomi, Huawei, Apple) are split
///    by sub-brand and model code, and a bare brand falls back on the connection
///    (a wired "Samsung" is a TV, a Wi-Fi one a phone),
/// 3) otherwise just the connection: cable or Wi-Fi.
enum DeviceIcons {
    static let phone = "iphone"
    static let tablet = "ipad"
    static let laptop = "laptopcomputer"
    static let desktop = "desktopcomputer"
    static let tv = "tv"
    static let mediaBox = "appletv"
    static let console = "gamecontroller"
    static let watch = "applewatch"
    static let headphones = "headphones"
    static let speaker = "hifispeaker"
    static let printer = "printer"
    static let camera = "video"
    static let bulb = "lightbulb"
    static let smartHome = "house"
    static let ethernet = "cable.connector.horizontal"
    static let wifi = "wifi"

    private static let camelBoundary = try! NSRegularExpression(pattern: #"(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])"#)
    private static let separators = try! NSRegularExpression(pattern: #"[^a-z0-9+]+"#)
    private static let miModel = try! NSRegularExpression(pattern: #"^mi\d{1,2}[a-z]*$"#)
    private static let huaweiP = try! NSRegularExpression(pattern: #"^p[1-7]0[a-z]*$"#)
    private static let samsungModel = try! NSRegularExpression(pattern: #"(?:^|[^a-z])sm-?([a-z])\d{3}"#)
    private static let samsungTvModel = try! NSRegularExpression(pattern: #"(?:^|[^a-z])(?:ue|qe|gq|gu)\d{2}[a-z]"#)
    private static let hpPrinterName = try! NSRegularExpression(pattern: #"^hp[0-9a-f]{6}$|^hp-?(?:deskjet|laserjet|officejet|envy|smart-tank|ink-tank)"#)

    static func symbol(for device: NetworkDevice) -> String {
        symbol(name: device.name, mac: device.macAddress, connectionType: device.connectionType)
    }

    static func symbol(name: String?, mac: String?, connectionType: String?) -> String {
        let wired = isWired(connectionType)
        let n = normalize(name)
        let t = tokens(name)

        return byDeviceType(n, t)
            ?? byBrand(n, t, wired: wired)
            ?? byMac(mac)
            ?? (wired ? ethernet : wifi)
    }

    private static func isWired(_ connectionType: String?) -> Bool {
        let c = (connectionType ?? "").lowercased()
        return c.contains("eth") || c.contains("lan") || c.contains("kab") || c.contains("wired")
    }

    /// Pass 1: the name says what the device is, whatever the brand.
    private static func byDeviceType(_ n: String, _ t: Set<String>) -> String? {
        if has(n, "watch", "zegarek", "miband", "mi-band", "smartband", "amazfit", "fitbit", "garmin", "fenix", "forerunner", "gear-s", "gt2", "gt3", "gt4")
            || t.contains("band") {
            return watch
        }
        if has(n, "airpods", "buds", "headphone", "headset", "sluchawki", "słuchawki", "wh-1000", "wf-1000", "beats") {
            return headphones
        }
        if has(n, "ipad", "matepad", "mediapad", "galaxy-tab", "galaxytab", "redmipad", "redmi-pad", "xiaomipad", "xiaomi-pad", "mi-pad", "mipad", "lenovo-tab", "tablet", "kindle", "fire-hd")
            || t.contains("tab") || t.contains("pad") {
            return tablet
        }
        if has(n, "xbox", "playstation", "nintendo", "switch-", "steamdeck", "steam-deck")
            || n.hasPrefix("ps4") || n.hasPrefix("ps5") || t.contains("ps4") || t.contains("ps5") {
            return console
        }
        if has(n, "dekoder", "decoder", "settop", "set-top", "chromecast", "firetv", "fire-tv", "appletv", "apple-tv", "mibox", "mi-box", "shield", "roku", "androidtv", "android-tv", "tvbox", "tv-box", "nc+", "ncplus", "canal", "polsat", "netia-player")
            || t.contains("box") || t.contains("stb") {
            return mediaBox
        }
        if has(n, "television", "telewizor", "bravia", "webos", "lgwebos", "tizen", "philips-tv", "hisense", "tcl", "vidaa", "qled", "oled")
            || t.contains("tv") || n.hasSuffix("tv") {
            return tv
        }
        if has(n, "printer", "drukarka", "deskjet", "laserjet", "officejet", "epson", "canon", "brother", "kyocera", "xerox")
            || matches(hpPrinterName, n) {
            return printer
        }
        if has(n, "homepod", "echo", "alexa", "sonos", "nest-audio", "nest-mini", "google-home", "googlehome", "speaker", "glosnik", "głośnik", "jbl", "bose", "marshall") {
            return speaker
        }
        if has(n, "camera", "kamera", "ipcam", "ip-cam", "cam-", "ezviz", "hikvision", "dahua", "reolink", "tapo-c", "imou", "doorbell", "dzwonek", "blink", "arlo", "wyze")
            || t.contains("cam") {
            return camera
        }
        if has(n, "bulb", "lamp", "light", "zarowka", "żarówka", "yeelight", "lifx", "nanoleaf", "govee")
            || t.contains("hue") || t.contains("wiz") || t.contains("led") {
            return bulb
        }
        if has(n, "shelly", "sonoff", "tuya", "smartlife", "esp-", "esp32", "esp8266", "espressif", "tasmota", "tapo", "meross", "broadlink", "roborock", "roomba", "dreame", "deebot", "vacuum", "odkurzacz", "xiaomi-vacuum", "rockrobo", "plug", "gniazdko", "thermostat", "netatmo", "homey", "home-assistant", "homeassistant", "zigbee", "bridge") {
            return smartHome
        }
        if has(n, "macbook", "laptop", "notebook", "thinkpad", "ideapad", "zenbook", "vivobook", "matebook", "galaxy-book", "galaxybook", "surface", "chromebook", "xps", "elitebook", "probook", "inspiron", "latitude", "pavilion", "aspire", "legion", "rog-", "tuf-", "yoga")
            || t.contains("omen") {
            return laptop
        }
        if has(n, "imac", "mac-mini", "macmini", "mac-studio", "macstudio", "mac-pro", "desktop", "komputer", "computer", "workstation", "-pc", "pc-", "server", "serwer", "synology", "qnap", "raspberry", "ubuntu", "debian", "kali", "linux", "fedora")
            || t.contains("pc") || t.contains("nas") || t.contains("arch") {
            return desktop
        }
        if t.contains("mac") || n == "mac" {
            return laptop
        }
        if has(n, "iphone", "android", "smartphone", "telefon", "phone") {
            return phone
        }
        return nil
    }

    /// Pass 2: brand or model line.
    private static func byBrand(_ n: String, _ t: Set<String>, wired: Bool) -> String? {
        let ns = n as NSString
        if let sm = samsungModel.firstMatch(in: n, range: NSRange(location: 0, length: ns.length)),
           sm.numberOfRanges > 1 {
            switch ns.substring(with: sm.range(at: 1)) {
            case "t", "x", "p": return tablet
            case "r": return watch
            default: return phone
            }
        }

        if matches(samsungTvModel, n) {
            return tv
        }

        if has(n, "galaxy") {
            return phone
        }
        if has(n, "samsung") {
            return wired ? tv : phone
        }

        if has(n, "redmi", "xiaomi", "poco", "blackshark") || t.contains("mi") || t.contains(where: { matches(miModel, $0) }) {
            return wired ? ethernet : phone
        }
        if has(n, "huawei", "honor") || t.contains("nova") || t.contains(where: { $0.hasPrefix("mate") || matches(huaweiP, $0) }) {
            return wired ? ethernet : phone
        }

        if has(n, "pixel", "oneplus", "oppo", "realme", "vivo", "iqoo", "motorola", "moto-", "moto_", "nokia", "hmd", "xperia", "sony-", "asus-zenfone", "zenfone", "rog-phone", "nothing", "cmf", "fairphone", "zte", "nubia", "tecno", "infinix", "ulefone", "doogee", "oukitel", "blackview", "cat-s", "lg-", "htc", "meizu", "alcatel", "tcl-", "myphone", "hammer", "kruger", "maxcom", "iphone") {
            return phone
        }

        if n.hasPrefix("apple") || has(n, "-iphone") {
            return wired ? ethernet : phone
        }

        return nil
    }

    /// Pass 3: unambiguous MAC prefixes.
    private static func byMac(_ mac: String?) -> String? {
        guard let mac, !mac.isEmpty else { return nil }
        let normalized = mac.replacingOccurrences(of: "-", with: ":").lowercased()
        guard normalized.count >= 8 else { return nil }
        let oui = String(normalized.prefix(8))

        switch oui {
        case "00:15:5d", // Hyper-V
             "08:00:27", // VirtualBox
             "00:0c:29", "00:50:56", // VMware
             "b8:27:eb", "dc:a6:32", "e4:5f:01", "d8:3a:dd", "2c:cf:67": // Raspberry Pi
            return desktop
        default:
            return nil
        }
    }

    private static func has(_ n: String, _ needles: String...) -> Bool {
        needles.contains { n.contains($0) }
    }

    private static func normalize(_ name: String?) -> String {
        (name ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
    }

    private static func tokens(_ name: String?) -> Set<String> {
        let raw = name ?? ""
        let spaced = camelBoundary.stringByReplacingMatches(
            in: raw,
            range: NSRange(location: 0, length: (raw as NSString).length),
            withTemplate: " "
        ).lowercased()
        let separated = separators.stringByReplacingMatches(
            in: spaced,
            range: NSRange(location: 0, length: (spaced as NSString).length),
            withTemplate: " "
        )
        return Set(separated.split(separator: " ").map(String.init))
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}
