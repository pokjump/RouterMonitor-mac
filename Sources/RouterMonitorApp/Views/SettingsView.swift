import AppKit
import RouterMonitorCore
import SwiftUI

/// Editable copy of the settings. Numbers stay text until saved, so half-typed values don't jump around.
@MainActor
final class SettingsDraft: ObservableObject {
    struct Exclusion: Identifiable {
        let id = UUID()
        var value: InactiveExclusion
    }

    @Published var settings: AppSettings
    @Published var tpLinkPassword = ""
    @Published var interval: String
    @Published var port: String
    @Published var pin: String
    @Published var priorityDown: String
    @Published var priorityUp: String
    @Published var priorityGrace: String
    @Published var exclusions: [Exclusion]

    init(_ s: AppSettings) {
        settings = s
        interval = String(s.pollIntervalSeconds)
        port = String(s.webServerPort)
        pin = s.webPin ?? ""
        priorityDown = RateLimitRow.formatMbps(s.autoPriority.othersDownloadKbps, withUnit: false) ?? ""
        priorityUp = RateLimitRow.formatMbps(s.autoPriority.othersUploadKbps, withUnit: false) ?? ""
        priorityGrace = String(s.autoPriority.offlineGraceSeconds)
        exclusions = s.inactiveExclusions.map { Exclusion(value: $0) }
    }

    /// The settings to save, or what has to be corrected first.
    func validated() -> Result<AppSettings, RouterError> {
        func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ text: String, _ range: ClosedRange<Int>) -> Int? {
            Int(trim(text)).flatMap { range.contains($0) ? $0 : nil }
        }
        func fail(_ message: String) -> Result<AppSettings, RouterError> { .failure(RouterError(message)) }

        var s = settings

        if s.routerType != .tplink {
            var address = trim(s.baseAddress)
            if !address.isEmpty, !address.contains("://") { address = "http://" + address }
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme ?? ""), !(url.host ?? "").isEmpty else {
                return fail("Adres routera Netia jest nieprawidłowy (np. http://192.168.1.1).")
            }
            s.baseAddress = address
            s.username = trim(s.username)
            guard !s.username.isEmpty else { return fail("Podaj login do routera Netia.") }
        }

        s.tpLinkAddress = TPLinkOptions.hostOnly(s.tpLinkAddress)
        guard s.tpLinkAddress.isEmpty || URL(string: "http://\(s.tpLinkAddress)/")?.host != nil else {
            return fail("Adres routera TP-Link jest nieprawidłowy (np. 192.168.0.1). Puste pole = szukaj automatycznie.")
        }

        guard let interval = number(interval, 5...3600) else { return fail("Odświeżanie: podaj od 5 do 3600 sekund.") }
        s.pollIntervalSeconds = interval

        guard let port = number(port, 1...65535) else { return fail("Port musi być liczbą od 1 do 65535.") }
        s.webServerPort = port
        let pin = trim(pin)
        guard (4...10).contains(pin.count), pin.allSatisfy({ $0.isASCII && $0.isNumber }) else { return fail("PIN musi mieć od 4 do 10 cyfr.") }
        s.webPin = pin

        s.autoPriority.deviceName = trim(s.autoPriority.deviceName)
        s.autoPriority.ipAddress = trim(s.autoPriority.ipAddress)
        if s.autoPriority.enabled {
            guard !s.autoPriority.deviceName.isEmpty else { return fail("Automatyczny priorytet: podaj nazwę urządzenia.") }
            guard Self.isIPv4(s.autoPriority.ipAddress) else { return fail("Automatyczny priorytet: podaj adres IP urządzenia (np. 192.168.1.20).") }
        }
        func mbps(_ text: String) -> Int? {
            guard let v = Double(trim(text).replacingOccurrences(of: ",", with: ".")), v > 0, v <= 10_000 else { return nil }
            return max(1, Int((v * 1000).rounded()))
        }
        guard let down = mbps(priorityDown), let up = mbps(priorityUp) else {
            return fail("Automatyczny priorytet: prędkości muszą być większe od 0 i nie większe niż 10000 Mb/s.")
        }
        s.autoPriority.othersDownloadKbps = down
        s.autoPriority.othersUploadKbps = up
        guard let grace = number(priorityGrace, 0...3600) else {
            return fail("Automatyczny priorytet: czas po zniknięciu urządzenia to od 0 do 3600 sekund.")
        }
        s.autoPriority.offlineGraceSeconds = grace

        s.inactiveExclusions = exclusions.map(\.value).filter { !$0.isEmpty }
        for e in s.inactiveExclusions where !trim(e.ipAddress).isEmpty && !Self.isIPv4(trim(e.ipAddress)) {
            return fail("Ukryte urządzenia: „\(e.ipAddress)” to nie jest adres IP.")
        }
        return .success(s)
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in p.allSatisfy(\.isNumber) && (Int(p).map { (0...255).contains($0) } ?? false) }
    }
}

struct SettingsView: View {
    @StateObject private var draft: SettingsDraft
    @State private var error: String?
    @State private var showNetiaPassword = false
    @State private var showTPLinkPassword = false

    let devices: [NetworkDevice]
    /// Settings and, when changed, the new TP-Link password. Returns an error to show, if any.
    let onSave: (AppSettings, String?) -> String?
    let onCancel: () -> Void

    init(settings: AppSettings, devices: [NetworkDevice], onSave: @escaping (AppSettings, String?) -> String?, onCancel: @escaping () -> Void) {
        _draft = StateObject(wrappedValue: SettingsDraft(settings))
        self.devices = devices
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape.2.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ustawienia Router Monitor")
                        .font(.title3.bold())
                    Text("Zmiany działają od razu po zapisaniu")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Divider()

            Form {
                routerSection
                if draft.settings.routerType != .tplink { netiaSection }
                if draft.settings.routerType != .adb { tpLinkSection }
                phoneSection
                notificationsSection
                if draft.settings.routerType != .tplink { autoPrioritySection }
                exclusionsSection
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider()
                .padding(.bottom, 12)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }

            HStack {
                Button("Otwórz settings.json") { NSWorkspace.shared.open(AppSettings.settingsURL) }
                    .buttonStyle(.link)
                Spacer()
                Button("Anuluj", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .liquidGlassButton()
                Button("Zapisz i zastosuj", action: save)
                    .keyboardShortcut(.defaultAction)
                    .liquidGlassButton(prominent: true)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 560, height: 680)
    }

    private func save() {
        switch draft.validated() {
        case .failure(let problem):
            error = problem.localizedDescription
        case .success(let settings):
            error = onSave(settings, draft.tpLinkPassword.isEmpty ? nil : draft.tpLinkPassword)
        }
    }

    private var routerSection: some View {
        Section("Router") {
            Picker("Rodzaj routera", selection: $draft.settings.routerType) {
                ForEach(RouterChoice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Odświeżanie co (s)", text: $draft.interval)
        }
    }

    private var netiaSection: some View {
        Section("Netia ADB VV5822") {
            TextField("Adres", text: $draft.settings.baseAddress)
            TextField("Login", text: $draft.settings.username)
            passwordField("Hasło", text: $draft.settings.password, visible: $showNetiaPassword, prompt: "hasło do panelu")
        }
    }

    private var tpLinkSection: some View {
        Section {
            TextField("Adres", text: $draft.settings.tpLinkAddress, prompt: Text(
                draft.settings.tpLinkLastHost.isEmpty ? "znajdź automatycznie" : "automatycznie (ostatnio \(draft.settings.tpLinkLastHost))"
            ))
            passwordField("Hasło", text: $draft.tpLinkPassword, visible: $showTPLinkPassword, prompt: "bez zmian")
        } header: {
            Text("TP-Link Archer")
        } footer: {
            Text("Hasło do panelu jest w Pęku kluczy macOS. Panel wpuszcza jedną osobę naraz: gdy ktoś zaloguje się w przeglądarce, aplikacja ustąpi mu miejsca na kilka minut.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var phoneSection: some View {
        Section("Dostęp z telefonu") {
            Toggle("Włącz stronę dla telefonu", isOn: $draft.settings.webServerEnabled)
            TextField("Port", text: $draft.port)
            LabeledContent("PIN (4–10 cyfr)") {
                HStack {
                    TextField("PIN", text: $draft.pin)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                    Button("Nowy") { draft.pin = AppSettings.generatePin() }
                }
            }
        }
    }

    private var notificationsSection: some View {
        Section("Powiadomienia") {
            Toggle("Urządzenia w sieci", isOn: $draft.settings.notifyDevices)
            Toggle("Tylko nowe, nieznane urządzenia", isOn: $draft.settings.notifyOnlyNewDevices)
                .disabled(!draft.settings.notifyDevices)
            Toggle("Brak i powrót internetu", isOn: $draft.settings.notifyInternet)
        }
    }

    private var autoPrioritySection: some View {
        Section {
            Toggle("Włączaj priorytet automatycznie", isOn: $draft.settings.autoPriority.enabled)
            Group {
                LabeledContent("Urządzenie") {
                    HStack {
                        TextField("Nazwa", text: $draft.settings.autoPriority.deviceName, prompt: Text("nazwa"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                        devicePicker { d in
                            draft.settings.autoPriority.deviceName = d.name
                            draft.settings.autoPriority.ipAddress = plainIpAddress(d.ipAddress) ?? ""
                        }
                    }
                }
                TextField("Adres IP", text: $draft.settings.autoPriority.ipAddress)
                TextField("Pozostałe razem: pobieranie (Mb/s)", text: $draft.priorityDown)
                TextField("Pozostałe razem: wysyłanie (Mb/s)", text: $draft.priorityUp)
                TextField("Wyłącz po zniknięciu urządzenia (s)", text: $draft.priorityGrace)
            }
            .disabled(!draft.settings.autoPriority.enabled)
        } header: {
            Text("Automatyczny priorytet")
        } footer: {
            Text("Gdy urządzenie o tej nazwie i adresie IP pojawi się w sieci, dostanie priorytet; gdy zniknie, priorytet się wyłączy. Działa z routerem Netia ADB.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var exclusionsSection: some View {
        Section {
            ForEach($draft.exclusions) { $item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("Nazwa", text: $item.value.name, prompt: Text("nazwa urządzenia"))
                        devicePicker { d in
                            item.value.name = d.name
                            item.value.macAddress = d.macAddress ?? ""
                            item.value.ipAddress = ""
                            item.value.connection = ""
                        }
                        Button(role: .destructive) {
                            draft.exclusions.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .help("Usuń z listy ukrytych")
                    }
                    HStack {
                        TextField("MAC", text: $item.value.macAddress, prompt: Text("MAC"))
                        TextField("IP", text: $item.value.ipAddress, prompt: Text("adres IP"))
                    }
                    HStack {
                        TextField("Połączenie", text: $item.value.connection, prompt: Text("rodzaj połączenia"))
                        TextField("Notatka", text: $item.value.note, prompt: Text("notatka"))
                    }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .padding(.vertical, 2)
            }
            Button {
                draft.exclusions.append(.init(value: InactiveExclusion()))
            } label: {
                Label("Dodaj urządzenie", systemImage: "plus")
            }
        } header: {
            Text("Ukryte z listy nieaktywnych")
        } footer: {
            Text("Urządzenie znika z listy, gdy pasują wszystkie wypełnione pola.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func devicePicker(_ onPick: @escaping (NetworkDevice) -> Void) -> some View {
        Menu("Wybierz") {
            ForEach(devices) { d in
                Button([d.name, plainIpAddress(d.ipAddress)].compactMap { $0 }.joined(separator: " · ")) { onPick(d) }
            }
        }
        .fixedSize()
        .disabled(devices.isEmpty)
        .help("Wybierz z sieci")
    }

    private func passwordField(_ title: String, text: Binding<String>, visible: Binding<Bool>, prompt: String) -> some View {
        LabeledContent(title) {
            HStack {
                Group {
                    if visible.wrappedValue {
                        TextField(title, text: text, prompt: Text(prompt))
                    } else {
                        SecureField(title, text: text, prompt: Text(prompt))
                    }
                }
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                Button {
                    visible.wrappedValue.toggle()
                } label: {
                    Image(systemName: visible.wrappedValue ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(visible.wrappedValue ? "Ukryj hasło" : "Pokaż hasło")
            }
        }
    }
}
