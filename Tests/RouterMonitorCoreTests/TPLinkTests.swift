import XCTest
@testable import RouterMonitorCore

final class TPLinkTests: XCTestCase {
    /// Shortened answer of an Archer C6 v4 working as an access point.
    private let accessPoint = [
        "00000",
        "id 0|1,0,0", "modelName Archer%20C6", "modelVer 4.0", "softVer 1.15.0%20Build%20250729",
        "id 1|1,0,0", "mode 2", "mac 0 cc-ba-bd-00-00-01", "mac 1 ea-b6-4b-00-00-02",
        "id 4|1,0,0", "ip 192.168.1.109", "gateway 192.168.1.1", "dns 0 1.1.1.1", "dns 1 0.0.0.0",
        "id 13|1,0,0",
        "ip 0 192.168.1.15", "mac 0 EE-2C-C2-00-00-03", "type 0 3", "online 0 1", "up 0 445880", "down 0 538185928",
        "upLimit 0 204800", "downLimit 0 1048576", "slEnable 0 0", "name 0 M%C3%B3j%20Mac",
        "ip 1 192.168.1.65", "mac 1 22-86-7b-00-00-04", "type 1 1", "online 1 0", "up 1 0", "down 1 0",
        "upLimit 1 1024000", "downLimit 1 5120000", "slEnable 1 1", "name 1 tablet",
        "ip 2 0.0.0.0", "mac 2 00-00-00-00-00-00", "online 2 0", "name 2 ",
        "ip 3 0.0.0.0", "mac 3 30-59-b7-00-00-05", "online 3 0", "name 3 dawny",
        "ip 4 192.168.1.11", "mac 4 ea-b6-4b-00-00-02", "online 4 0", "name 4 router",
        "id 23|1,0,0", "status 1", "code 0", "upTime 0", "internetDnsDetect 1",
        "id 32|1,0,0", "bEnabled 1", "id 32|2,0,0", "bEnabled 0",
        "id 33|1,1,0", "bEnable 1", "cSsid DOM", "SecurityType 2", "cPskSecret tajne",
        "id 33|2,1,0", "bEnable 1", "cSsid DOM", "SecurityType 5",
        "id 33|1,2,0", "bEnable 0", "cSsid Gosc", "bSecurityEnable 0",
        "id 58|1,0,0", "ctrlEnable 1", "isWhiteList 0",
        "id 73|1,0,0", "devName 0 tablet", "mac 0 22-86-7b-00-00-04", "devName 1 ", "mac 1 00-00-00-00-00-00",
        "id 85|1,0,0", "speedLimit 1",
    ].joined(separator: "\r\n")

    private func snapshot(_ edits: [String: String] = [:]) -> TPLinkSnapshot {
        let text = edits.reduce(accessPoint) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return TPLinkSnapshot(TPLinkBlocks(text), host: "192.168.1.109")
    }

    func testAccessPointSnapshot() {
        let s = snapshot()
        XCTAssertEqual(s.overview.model, "Archer C6 4.0")
        XCTAssertEqual(s.overview.workMode, "Punkt dostępu")
        XCTAssertFalse(s.overview.isGateway)
        XCTAssertEqual(s.overview.wanIp, "192.168.1.109")
        XCTAssertEqual(s.overview.dns, "1.1.1.1")
        XCTAssertEqual(s.overview.internetOnline, true)
        XCTAssertFalse(s.speedLimitSupported, "an access point offers no speed limits")
        XCTAssertTrue(s.blockingSupported)
        XCTAssertEqual(s.routerMac, "cc:ba:bd:00:00:01")
    }

    func testStations() {
        let s = snapshot()
        XCTAssertEqual(s.stationList.map(\.name), ["Mój Mac", "tablet"], "empty rows, devices without an address and the router itself are left out")
        let mac = s.stationList[0]
        XCTAssertEqual(mac.mac, "ee:2c:c2:00:00:03")
        XCTAssertTrue(mac.online)
        XCTAssertEqual(mac.connection, "Wi-Fi 5 GHz")
        XCTAssertEqual(mac.downBps, 538_185_928)
        XCTAssertNil(mac.downLimitKbps, "default limits don't count while switched off")
        XCTAssertEqual(s.stationList[1].downLimitKbps, 5000)
        XCTAssertEqual(s.stationList[1].upLimitKbps, 1000)
        XCTAssertEqual(s.blocked, [DeviceBlock(mac: "22:86:7b:00:00:04", ipAddress: "192.168.1.65")])
    }

    func testRouterModeAndInternet() {
        let s = snapshot(["mode 2": "mode 1", "internetDnsDetect 1": "internetDnsDetect 0", "upTime 0": "upTime 9036000"])
        XCTAssertTrue(s.speedLimitSupported)
        XCTAssertTrue(s.overview.isGateway)
        XCTAssertEqual(s.overview.internetOnline, false)
        XCTAssertEqual(s.overview.uptime, "1 d 1 h 6 min")
    }

    func testWifiFollowsRadioAndNetwork() {
        let s = snapshot()
        XCTAssertEqual(s.radios.map(\.id), [11, 21, 12])
        XCTAssertEqual(s.radios.map(\.isOpen), [false, false, true], "the guest network has no password")
        XCTAssertEqual(s.radios.map(\.enabled), [true, false, false], "the 5 GHz radio itself is off")
        let bands = s.overview.sections.filter { $0.title.hasPrefix("WiFi") }.map(WifiBand.fromSection)
        XCTAssertEqual(bands.map(\.ssid), ["DOM", "DOM"], "a guest network that is off is not listed")
        XCTAssertEqual(bands.map(\.encryption), ["WPA2", "WPA2/WPA3"])
        XCTAssertEqual(bands.map(\.enabled), ["Włączona", "Wyłączona"])
    }

    func testWhitelistIsNotShownAsBlocks() {
        XCTAssertEqual(snapshot(["isWhiteList 0": "isWhiteList 1"]).blocked, [])
        XCTAssertEqual(snapshot(["ctrlEnable 1": "ctrlEnable 0"]).blocked, [])
    }

    func testDiagnosticsHideSecrets() {
        let text = TPLinkBlocks(accessPoint).redactedDescription()
        XCTAssertFalse(text.contains("tajne"))
        XCTAssertTrue(text.contains("cPskSecret ***"))
    }

    func testLoginChallenge() {
        let ok = TPLinkClient.Challenge.parse("00007\r\n4\r\n0\r\nKLUCZ\r\nSLOWNIK\r\n")
        XCTAssertEqual(ok, .init(state: 4, failedAttempts: 0, key: "KLUCZ", dictionary: "SLOWNIK"))
        XCTAssertNil(TPLinkClient.Challenge.parse("<html></html>"))
        XCTAssertNil(TPLinkClient.parseRsaKey("<html></html>"))
        XCTAssertNil(TPLinkClient.parseRsaKey("00000\r\n010001\r\nABCD\r\n5"), "a key this short is not a router")
    }

    func testCrypto() throws {
        let sealed = try XCTUnwrap(TPCrypto.aesEncryptBase64("zażółć", key: "0123456789abcdef", iv: "fedcba9876543210"))
        XCTAssertEqual(TPCrypto.aesDecryptBase64(sealed, key: "0123456789abcdef", iv: "fedcba9876543210"), "zażółć")
        XCTAssertEqual(TPCrypto.encodeURIComponent("a b&ł"), "a%20b%26%C5%82")
    }

    func testAddresses() {
        XCTAssertEqual(MacAddress.normalize("AA-BB-CC-DD-EE-FF"), "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(MacAddress.dashed("aa:bb:cc:dd:ee:ff"), "AA-BB-CC-DD-EE-FF")
        XCTAssertEqual(TPLinkOptions.hostOnly(" http://192.168.0.1/webpages "), "192.168.0.1")
        XCTAssertEqual(TPLinkOptions.hostOnly(""), "")
    }

    func testWrongPasswordIsNotRetried() async {
        // No router is contacted: an empty password already stops the login.
        let provider = TPLinkProvider(options: TPLinkOptions(address: "127.0.0.1:9"), password: { "" })
        for _ in 0..<2 {
            do {
                _ = try await provider.getOverview()
                XCTFail("must not succeed")
            } catch {
                XCTAssertTrue(error is RouterAuthError, "\(error)")
            }
        }
    }

    func testPauseEndsOnRequest() async {
        let provider = TPLinkProvider(options: TPLinkOptions(address: "127.0.0.1:9"), password: { "" })
        await provider.pause(for: 600, reason: "test")
        do { try await provider.login(); XCTFail("paused") } catch { XCTAssertTrue(error is RouterPausedError) }
        await provider.resume()
        do { try await provider.login(); XCTFail("no password") } catch { XCTAssertTrue(error is RouterAuthError) }
    }
}
