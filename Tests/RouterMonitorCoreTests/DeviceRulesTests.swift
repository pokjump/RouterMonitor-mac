import XCTest
@testable import RouterMonitorCore

final class DeviceRulesTests: XCTestCase {
    private func device(_ name: String, _ ip: String, _ mac: String = "aa:bb:cc:00:00:01", connection: String? = "Wi-Fi") -> NetworkDevice {
        NetworkDevice(name: name, ipAddress: ip, macAddress: mac, connectionType: connection, isConnected: true, hostId: nil, rawFields: FieldMap())
    }

    private var rule: AutoPriorityRule {
        var r = AutoPriorityRule()
        r.enabled = true
        r.deviceName = "Konsola"
        r.ipAddress = "192.168.1.20"
        return r
    }

    private func priority(_ ip: String = "192.168.1.20", mac: String = "aa:bb:cc:00:00:01", down: Int = 15000) -> DevicePriority {
        DevicePriority(mac: mac, ipAddress: ip, othersDownloadKbps: down, othersUploadKbps: 3000)
    }

    func testAutoPriorityNeedsNameAndAddress() {
        XCTAssertTrue(rule.matches(device(" konsola ", "192.168.1.20 (DHCP)")))
        XCTAssertFalse(rule.matches(device("Konsola", "192.168.1.21")))
        XCTAssertFalse(rule.matches(device("Gość", "192.168.1.20")))
    }

    func testAutoPriorityLifecycle() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let console = device("Konsola", "192.168.1.20")
        var t = AutoPriorityTracker(rule: rule, now: t0)

        XCTAssertEqual(t.nextAction(online: [console], priority: nil, now: t0), .set(mac: "aa:bb:cc:00:00:01"))
        XCTAssertEqual(t.nextAction(online: [console], priority: priority(), now: t0 + 30), .none)
        XCTAssertEqual(t.nextAction(online: [console], priority: priority(down: 9000), now: t0 + 40), .set(mac: "aa:bb:cc:00:00:01"))
        // Gone: only after the grace period, counted from the last time it was seen.
        XCTAssertEqual(t.nextAction(online: [], priority: priority(), now: t0 + 90), .none)
        XCTAssertEqual(t.nextAction(online: [], priority: priority(), now: t0 + 100), .remove)
        // A failure is not repeated right away.
        t.actionFailed(now: t0 + 100)
        XCTAssertEqual(t.nextAction(online: [], priority: priority(), now: t0 + 130), .none)
        XCTAssertEqual(t.nextAction(online: [], priority: priority(), now: t0 + 221), .remove)
    }

    func testAutoPriorityLeavesManualOneAlone() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var t = AutoPriorityTracker(rule: rule, now: t0)
        let manual = priority("192.168.1.50", mac: "aa:bb:cc:00:00:99")
        XCTAssertFalse(t.manages(manual))
        XCTAssertEqual(t.nextAction(online: [], priority: manual, now: t0 + 999), .none)

        var off = rule
        off.enabled = false
        var disabled = AutoPriorityTracker(rule: off, now: t0)
        XCTAssertEqual(disabled.nextAction(online: [device("Konsola", "192.168.1.20")], priority: nil, now: t0), .none)
    }

    func testExclusionsMatchAllFilledFields() {
        let tv = device("Telewizor", "192.168.1.30 (Static)", "AA:BB:CC:00:00:02", connection: "Ethernet")
        XCTAssertTrue(InactiveExclusion(name: "telewizor").matches(tv))
        XCTAssertTrue(InactiveExclusion(macAddress: "aa-bb-cc-00-00-02", ipAddress: "192.168.1.30").matches(tv))
        XCTAssertFalse(InactiveExclusion(name: "telewizor", connection: "Wi-Fi").matches(tv))
        XCTAssertFalse(InactiveExclusion(note: "tylko notatka").matches(tv), "an empty entry hides nothing")
        XCTAssertEqual([tv].excluding([InactiveExclusion(), InactiveExclusion(name: "inne")]).count, 1)
    }

    func testRulesDecodePartialJson() throws {
        let r = try JSONDecoder().decode(AutoPriorityRule.self, from: Data(#"{"Enabled":true,"DeviceName":"PS5","OthersUploadKbps":"zle"}"#.utf8))
        XCTAssertTrue(r.enabled)
        XCTAssertEqual(r.deviceName, "PS5")
        XCTAssertEqual(r.othersUploadKbps, 3000)
        let e = try JSONDecoder().decode(InactiveExclusion.self, from: Data(#"{"Name":"NAS","IpAddress":null}"#.utf8))
        XCTAssertEqual(e, InactiveExclusion(name: "NAS"))
    }
}
