import XCTest
@testable import RouterMonitorCore

final class RouterMonitorCoreTests: XCTestCase {
    func testMd5CryptStandardVectors() {
        // Verified against `openssl passwd -1`
        XCTAssertEqual(
            Md5Crypt.crypt(key: "password", salt: "12345678"),
            "$1$12345678$o2n/JiO/h5VviOInWJ4OQ/"
        )
        XCTAssertEqual(
            Md5Crypt.crypt(key: "password", salt: "$1$12345678$"),
            "$1$12345678$o2n/JiO/h5VviOInWJ4OQ/"
        )
        // Empty salt (used by ADB VV5822 login_onsubmit for code998/code999)
        XCTAssertEqual(
            Md5Crypt.crypt(key: "password", salt: ""),
            "$1$$I2o9Z7NcvQAKp7wyCTlia0"
        )
    }

    func testLoginHashHmacAndFields() {
        // RFC 4231 test vector #2: key="Jefe", data="what do ya want for nothing?"
        let mac = LoginHash.hmacSha256Hex(message: "what do ya want for nothing?", key: "Jefe")
        XCTAssertEqual(mac, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")

        let fields = LoginHash.computeLoginFields(password: "secret", nonce: "abc123")
        XCTAssertEqual(fields.userPwd.count, 64)
        XCTAssertEqual(fields.code998, fields.code999)
        XCTAssertEqual(fields.code998.count, 64)
        XCTAssertNotEqual(fields.userPwd, fields.code998)
    }

    func testInfoFieldParserSections() {
        let html = """
        <html><body>
        <label class="panel">Urządzenie</label>
        <div class="infoField"><label>Model:</label><span class="text">VV5822</span></div>
        <div class="infoField"><label>Wersja oprogramowania:</label><span class="text">VV5822_NETIA_7.6.0.0010</span></div>
        <div class="infoField"><label class="title">Połączenie DSL:</label><span class="text">Połączony</span></div>
        <div class="infoField"><label>Transfer pobierania:</label><span class="text">38400 kbps</span></div>
        <div class="infoField"><label class="title">WiFi-1.1 (2.4GHz):</label><span class="text">Aktywne</span></div>
        <div class="infoField"><label>SSID:</label><span class="text">DomNet</span></div>
        <div class="infoField"><label>Ochrona:</label><span class="text">WPA2-PSK</span></div>
        </body></html>
        """

        let sections = InfoFieldParser.parseSections(html: html)
        XCTAssertEqual(sections.count, 3)
        XCTAssertEqual(sections[0].title, "Urządzenie")
        XCTAssertEqual(sections[0].fields["Model"], "VV5822")
        XCTAssertEqual(sections[1].title, "Połączenie DSL")
        XCTAssertEqual(sections[1].fields["Transfer pobierania"], "38400 kbps")
        XCTAssertEqual(sections[2].title, "WiFi-1.1 (2.4GHz)")

        let overview = RouterOverview(sections: sections)
        XCTAssertEqual(overview.model, "VV5822")
        XCTAssertEqual(overview.firmware, "VV5822_NETIA_7.6.0.0010")

        let band = WifiBand.fromSection(sections[2])
        XCTAssertEqual(band.ssid, "DomNet")
        XCTAssertEqual(band.encryption, "WPA2-PSK")
        XCTAssertEqual(band.enabled, "Aktywne")
    }

    func testLoginPageParser() throws {
        let html = """
        <form name="form" action="/ui/login" method="post">
          <input type="hidden" name="nonce" value="n12345">
          <input type="hidden" name="code1" value="c1">
          <input type="hidden" name="code2" value="c2">
          <input type="hidden" name="code3" value="c3">
          <select name="language">
            <option value="EN">EN</option>
            <option value="PL" selected="selected">PL</option>
          </select>
        </form>
        """
        let page = try AdbLoginPageParser.parse(html: html, baseAddress: URL(string: "http://192.168.1.1")!)
        XCTAssertEqual(page.action.absoluteString, "http://192.168.1.1/ui/login")
        XCTAssertEqual(page.nonce, "n12345")
        XCTAssertEqual(page.code1, "c1")
        XCTAssertEqual(page.code2, "c2")
        XCTAssertEqual(page.code3, "c3")
        XCTAssertEqual(page.language, "PL")
    }

    func testHomenetPageParser() {
        let html = """
        <div class="homenetInfo" id="tipHost42">
          <label class="panel">Informacje o urządzeniu</label>
          <div class="formField"><label>Nazwa:</label><span class="text">MacBook-Air</span></div>
          <div class="formField"><label>Adres IP:</label><span class="text">192.168.1.38 (DHCP)</span></div>
          <div class="formField"><label>Adres MAC:</label><span class="text">aa:bb:cc:dd:ee:ff</span></div>
          <div class="formField"><label>Połączenie:</label><span class="text">WiFi 5GHz</span></div>
          <div class="formField"><label>Połączony:</label><span class="text">Tak</span></div>
        </div>
        """
        let blocks = HomenetPageParser.parseDeviceBlocks(html: html)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0].hostId, 42)
        let device = NetworkDevice.fromSection(blocks[0].section, hostId: blocks[0].hostId)
        XCTAssertEqual(device.name, "MacBook-Air")
        XCTAssertEqual(device.ipAddress, "192.168.1.38 (DHCP)")
        XCTAssertEqual(device.macAddress, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(device.isConnected, true)
    }

    func testQosPageParser() throws {
        let policersHtml = """
        <table class="formTable"><tbody>
          <tr class="formRow">
            <td>RM-aabbccddeeff-dl</td>
            <td><a href="/ui/dboard/settings/routing/policers/policersedit?instance=7">Edytuj</a></td>
          </tr>
        </tbody></table>
        """
        let policers = QosPageParser.parsePolicers(html: policersHtml)
        XCTAssertEqual(policers.count, 1)
        XCTAssertEqual(policers[0].instance, 7)
        XCTAssertEqual(policers[0].name, "RM-aabbccddeeff-dl")

        let formHtml = """
        <form method="post">
          <input type="hidden" name="action__key" value="tok99">
          <input type="text" name="cir" value="5000">
          <input type="checkbox" name="enablepolicer" value="true" checked>
          <input type="checkbox" name="unused" value="true">
          <select name="policer">
            <option value="Device.QoS.Policer.7">RM-aabbccddeeff-dl</option>
          </select>
        </form>
        """
        let defaults = try QosPageParser.readFormDefaults(html: formHtml)
        XCTAssertEqual(defaults["action__key"], "tok99")
        XCTAssertEqual(defaults["cir"], "5000")
        XCTAssertEqual(defaults["enablepolicer"], "true")
        XCTAssertNil(defaults["unused"])
        XCTAssertEqual(defaults["policer"], "Device.QoS.Policer.7")
        XCTAssertEqual(QosPageParser.readIntInput(html: formHtml, name: "cir"), 5000)
        XCTAssertEqual(QosPageParser.findOptionValue(html: formHtml, selectName: "policer", text: "RM-aabbccddeeff-dl"), "Device.QoS.Policer.7")
    }

    func testRebootPageParser() throws {
        let html = """
        <form method="post"><input type="hidden" name="action__key" value="rbt-42"></form>
        """
        XCTAssertEqual(try RebootPageParser.parseActionKey(html: html), "rbt-42")
    }

    func testConnectionSummaryParser() {
        let html = """
        <div id='totallines'>2</div>
        <a href='?p=1'>1</a><a href='?p=3'>3</a>
        <table>
          <tr class='formRow'>
            <td>1</td><td>TCP</td><td>192.168.1.38:51234</td><td>1.2.3.4:51234</td><td>93.184.216.34:443</td>
            <td>ESTABLISHED</td><td>3600</td><td>12000/450000</td><td>10/20</td>
          </tr>
        </table>
        """
        XCTAssertTrue(ConnectionSummaryParser.isConnectionPage(html))
        XCTAssertEqual(ConnectionSummaryParser.parsePageCount(html), 3)
        let rows = ConnectionSummaryParser.parseRows(html)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].protocolName, "TCP")
        XCTAssertEqual(rows[0].lanIp, "192.168.1.38")
        XCTAssertEqual(rows[0].txBytes, 12000)
        XCTAssertEqual(rows[0].rxBytes, 450000)
    }

    func testWifiPageParserAndFormFields() throws {
        let html = """
        <label class="panel">Wi-Fi - Sieć główna (5 GHz)</label>
        <form method="post">
          <input type="hidden" name="action__key" value="k1">
          <input type="radio" name="enable" value="true" checked>
          <input type="radio" name="enable" value="false">
          <input type="text" name="ssid" value="Dom5G">
          <input type="checkbox" name="wpsMode" value="pbc" checked>
          <input type="checkbox" name="wpsMode" value="pin" checked>
        </form>
        """
        let radio = try AdbVV5822Provider.parseWifiPage(id: 3, html: html)
        XCTAssertEqual(radio.id, 3)
        XCTAssertEqual(radio.band, "5GHz")
        XCTAssertEqual(radio.ssid, "Dom5G")
        XCTAssertTrue(radio.enabled)

        let fields = try QosPageParser.readFormFields(html: html)
        let wpsValues = fields.filter { $0.0 == "wpsMode" }.map(\.1)
        XCTAssertEqual(wpsValues, ["pbc", "pin"])
    }
}
