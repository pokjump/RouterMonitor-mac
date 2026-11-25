import SwiftUI
import AppKit
import RouterMonitorCore

private enum Theme {
    static let windowBg = Color(red: 0.059, green: 0.090, blue: 0.165)    // #0F172A
    static let panelBg = Color(red: 0.118, green: 0.161, blue: 0.231)     // #1E293B
    static let statusBarBg = Color(red: 0.043, green: 0.071, blue: 0.125) // #0B1220
    static let border = Color(red: 0.200, green: 0.255, blue: 0.333)      // #334155
    static let textPrimary = Color(red: 0.898, green: 0.906, blue: 0.922) // #E5E7EB
    static let textMuted = Color(red: 0.580, green: 0.639, blue: 0.722)   // #94A3B8
    static let accent = Color(red: 0.231, green: 0.510, blue: 0.965)      // #3B82F6
    static let accentAlt = Color(red: 0.925, green: 0.282, blue: 0.600)   // #EC4899
    static let danger = Color(red: 0.863, green: 0.149, blue: 0.149)      // #DC2626
    static let success = Color(red: 0.133, green: 0.773, blue: 0.369)     // #22C55E
}

struct MainWindowView: View {
    @ObservedObject var vm: MainViewModel
    let onOpenSettings: () -> Void

    @State private var selectedTab = 0
    @State private var showRebootConfirm = false
    @State private var showDeleteConfirm = false
    @State private var alertMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                dashboardTab
                    .tabItem { Label("Pulpit", systemImage: "square.grid.2x2") }
                    .tag(0)

                limitsTab
                    .tabItem { Label("Limity", systemImage: "speedometer") }
                    .tag(1)

                manageTab
                    .tabItem { Label("Zarządzanie", systemImage: "gearshape") }
                    .tag(2)
            }
            .padding(12)

            statusBar
        }
        .frame(minWidth: 860, minHeight: 600)
        .background(Theme.windowBg)
        .preferredColorScheme(.dark)
        .alert("Uruchom ponownie router", isPresented: $showRebootConfirm) {
            Button("Anuluj", role: .cancel) {}
            Button("Uruchom ponownie", role: .destructive) {
                Task {
                    if let err = await vm.rebootRouter() {
                        alertMessage = "Nie udało się zrestartować routera: \(err)"
                    }
                }
            }
        } message: {
            Text("Na pewno zrestartować router? Internet i WiFi w domu będą chwilowo niedostępne.")
        }
        .alert("Usuń urządzenia", isPresented: $showDeleteConfirm) {
            Button("Anuluj", role: .cancel) {}
            Button("Usuń zaznaczone", role: .destructive) {
                Task { await vm.deleteSelectedInactive() }
            }
        } message: {
            let count = vm.inactiveDevices.filter { $0.isSelected && $0.device.hostId != nil }.count
            Text("Usunąć \(count) zaznaczonych nieaktywnych urządzeń z listy znanych urządzeń routera?")
        }
        .alert("Router Monitor", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Status bar

    private var statusBar: some View {
        VStack(spacing: 0) {
            if vm.isConnecting {
                ProgressView(value: vm.connectionProgress, total: 100)
                    .progressViewStyle(.linear)
                    .tint(Theme.accent)
            }
            HStack(spacing: 8) {
                Circle()
                    .fill(vm.isOnline ? Theme.success : Theme.danger)
                    .frame(width: 10, height: 10)
                Text(vm.statusMessage)
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                if vm.isConnecting {
                    Text("- \(vm.connectionStageText)")
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                }
                Text("· ostatnia aktualizacja: \(vm.lastUpdatedText)")
                    .foregroundColor(Theme.textMuted)
                Spacer()
                Button("Ustawienia") { onOpenSettings() }
                Button("Ponów teraz") {
                    Task { await vm.retryNow() }
                }
                .disabled(vm.isRetrying)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.statusBarBg)
        }
    }

    // MARK: - Tab 1: Pulpit

    private var dashboardTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                    tileView(label: "MODEL / FIRMWARE", value: vm.model, sub: vm.firmware)
                    tileView(label: "CZAS PRACY", value: vm.uptime)
                    tileView(label: "WAN IP / BRAMA", value: vm.wanIp, sub: vm.gateway)
                    tileView(label: "DNS", value: vm.dns)
                    tileView(label: "POBIERANIE", value: vm.downstreamText, valueColor: Theme.accent)
                    tileView(label: "WYSYŁANIE", value: vm.upstreamText, valueColor: Theme.accentAlt)
                }

                if !vm.wifiBands.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                        ForEach(vm.wifiBands) { band in
                            tileView(label: band.title.uppercased(), value: band.ssid ?? "–", sub: band.encryption)
                        }
                    }
                }

                Text("Urządzenia w sieci (\(vm.devices.count))")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)

                VStack(spacing: 0) {
                    HStack {
                        Text("Nazwa").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Adres IP").frame(width: 150, alignment: .leading)
                        Text("Adres MAC").frame(width: 150, alignment: .leading)
                        Text("Połączenie").frame(width: 180, alignment: .leading)
                    }
                    .font(.caption.bold())
                    .foregroundColor(Theme.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.statusBarBg)

                    if vm.devices.isEmpty {
                        Text("Brak danych.")
                            .foregroundColor(Theme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else {
                        ForEach(vm.devices) { device in
                            Divider().background(Theme.border)
                            HStack {
                                Text(device.name).frame(maxWidth: .infinity, alignment: .leading)
                                Text(device.ipAddress ?? "–").frame(width: 150, alignment: .leading)
                                Text(device.macAddress ?? "–").font(.system(.body, design: .monospaced)).frame(width: 150, alignment: .leading)
                                Text(device.connectionType ?? "–").frame(width: 180, alignment: .leading)
                            }
                            .font(.system(size: 13))
                            .foregroundColor(Theme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                        }
                    }
                }
                .background(Theme.panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
            }
            .padding(6)
        }
    }

    // MARK: - Tab 2: Limity

    private var limitsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Limity prędkości urządzeń")
                .font(.headline)
                .foregroundColor(Theme.textPrimary)
            Text("Wpisz maksymalną prędkość w Mb/s (puste pole = bez limitu w tym kierunku) i kliknij Zapisz. Limit działa w routerze, także gdy ten Mac jest wyłączony. Zapis trwa 1–2 minuty, bo router odpowiada wolno.")
                .font(.caption)
                .foregroundColor(Theme.textMuted)

            HStack(spacing: 12) {
                Button("Odśwież") {
                    Task { await vm.refreshRateLimits() }
                }
                Text(vm.rateLimitStatus)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }

            // Priority card
            VStack(alignment: .leading, spacing: 6) {
                Text("PRIORYTET (NP. KONSOLA DO GRY W CHMURZE)")
                    .font(.caption2.bold())
                    .foregroundColor(Theme.textMuted)
                Text(vm.priorityTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Text("Router nie przyspieszy jednego urządzenia, ale może przytrzymać wszystkie pozostałe razem poniżej tych wartości – reszta łącza zostaje wolna dla urządzenia z priorytetem. Kliknij „★ Priorytet” przy urządzeniu poniżej.")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)

                HStack(spacing: 8) {
                    Text("Pozostałe razem max:")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                    Text("↓").foregroundColor(Theme.accent).bold()
                    TextField("15", text: $vm.priorityDownText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                    Text("↑").foregroundColor(Theme.accentAlt).bold()
                    TextField("3", text: $vm.priorityUpText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                    Text("Mb/s").font(.caption).foregroundColor(Theme.textMuted)

                    if vm.hasPriority {
                        Button("Zapisz") {
                            Task { await vm.givePriority(to: nil) }
                        }
                        Button("Wyłącz priorytet") {
                            Task { await vm.removePriority() }
                        }
                    }
                }
                .disabled(vm.isPriorityBusy)

                if !vm.priorityMessage.isEmpty {
                    Text(vm.priorityMessage)
                        .font(.caption)
                        .foregroundColor(vm.priorityMessage.hasPrefix("Błąd") ? Theme.danger : Theme.textMuted)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panelBg)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(vm.rateLimitRows) { row in
                        RateLimitRowView(
                            row: row,
                            isPriorityBusy: vm.isPriorityBusy,
                            onSave: { Task { await vm.saveRateLimit(row) } },
                            onRemove: { Task { await vm.removeRateLimit(row) } },
                            onPriority: { Task { await vm.givePriority(to: row) } }
                        )
                    }
                }
            }
        }
        .padding(6)
    }

    // MARK: - Tab 3: Zarządzanie

    private var manageTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Dostęp z telefonu")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("ADRES").font(.caption2.bold()).foregroundColor(Theme.textMuted)
                    Text(vm.webAccessUrl)
                        .font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundColor(Theme.textPrimary)
                    Text("PIN").font(.caption2.bold()).foregroundColor(Theme.textMuted).padding(.top, 4)
                    Text(vm.webAccessPin)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundColor(Theme.textPrimary)
                    Text(vm.webAccessStatus)
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .padding(.top, 2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))

                Text("macOS")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)

                HStack {
                    Toggle("Uruchamiaj automatycznie po zalogowaniu do macOS (LaunchAgent)", isOn: Binding(
                        get: { vm.launchAtLogin },
                        set: { vm.toggleLaunchAtLogin($0) }
                    ))
                    Spacer()
                    Button("Otwórz folder danych") {
                        NSWorkspace.shared.open(AppSettings.appSupportDirectory)
                    }
                }
                .padding(12)
                .background(Theme.panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))

                Text("Router")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)

                HStack(spacing: 12) {
                    Button("Uruchom ponownie router") {
                        showRebootConfirm = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.danger)
                    Text("Router zrestartuje się natychmiast - internet i WiFi będą niedostępne przez chwilę.")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))

                Text("Nieaktywne urządzenia")
                    .font(.headline)
                    .foregroundColor(Theme.textPrimary)

                HStack(spacing: 8) {
                    Button("Odśwież") { Task { await vm.loadInactiveDevices() } }
                    Button("Zaznacz wszystkie") { vm.selectAllInactive() }
                    Button("Odznacz wszystkie") { vm.deselectAllInactive() }
                    Button("Usuń zaznaczone") { showDeleteConfirm = true }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.danger)
                }

                if !vm.manageStatusMessage.isEmpty {
                    Text(vm.manageStatusMessage)
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                }

                VStack(spacing: 0) {
                    if vm.inactiveDevices.isEmpty {
                        Text("Brak nieaktywnych urządzeń.")
                            .foregroundColor(Theme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    } else {
                        ForEach(vm.inactiveDevices) { row in
                            InactiveDeviceRowView(row: row)
                            Divider().background(Theme.border)
                        }
                    }
                }
                .background(Theme.panelBg)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
            }
            .padding(6)
        }
    }

    private func tileView(label: String, value: String, sub: String? = nil, valueColor: Color = Theme.textPrimary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2.bold())
                .foregroundColor(Theme.textMuted)
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(valueColor)
                .textSelection(.enabled)
            if let sub, !sub.isEmpty, sub != "–" {
                Text(sub)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panelBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
    }
}

private struct RateLimitRowView: View {
    @ObservedObject var row: RateLimitRow
    let isPriorityBusy: Bool
    let onSave: () -> Void
    let onRemove: () -> Void
    let onPriority: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.textPrimary)
                Text(row.meta)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                Text(row.currentText)
                    .font(.caption.weight(row.hasLimit || row.isPriority ? .semibold : .regular))
                    .foregroundColor(row.hasLimit || row.isPriority ? Theme.accent : Theme.textMuted)
                if !row.message.isEmpty {
                    Text(row.message)
                        .font(.caption)
                        .foregroundColor(row.message.hasPrefix("Błąd") ? Theme.danger : Theme.textMuted)
                }
            }
            Spacer()
            HStack(spacing: 6) {
                Text("↓").foregroundColor(Theme.accent).bold()
                TextField("bez limitu", text: $row.downloadText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 68)
                Text("↑").foregroundColor(Theme.accentAlt).bold()
                TextField("bez limitu", text: $row.uploadText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 68)
                Text("Mb/s").font(.caption).foregroundColor(Theme.textMuted)
                Button("Zapisz", action: onSave)
                if row.hasLimit {
                    Button("Usuń limit", action: onRemove)
                }
                if !row.isPriority {
                    Button("★ Priorytet", action: onPriority)
                        .disabled(isPriorityBusy)
                }
            }
            .disabled(row.isBusy)
        }
        .padding(12)
        .background(Theme.panelBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
    }
}

private struct InactiveDeviceRowView: View {
    @ObservedObject var row: ManagedDeviceRow

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $row.isSelected)
                .labelsHidden()
            Text(row.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundColor(Theme.textPrimary)
            Text(row.ipAddress ?? "–")
                .frame(width: 140, alignment: .leading)
                .foregroundColor(Theme.textMuted)
            Text(row.macAddress ?? "–")
                .font(.system(.caption, design: .monospaced))
                .frame(width: 140, alignment: .leading)
                .foregroundColor(Theme.textMuted)
            Text(row.connectionType ?? "–")
                .frame(width: 160, alignment: .leading)
                .foregroundColor(Theme.textMuted)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

struct SettingsSheetView: View {
    @State var settings: AppSettings
    let onSave: (AppSettings) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ustawienia Router Monitor")
                .font(.title3.bold())

            Form {
                TextField("Adres routera:", text: $settings.baseAddress)
                TextField("Login:", text: $settings.username)
                SecureField("Hasło:", text: $settings.password)
                TextField("Interwał odpytywania (s, min 5):", value: $settings.pollIntervalSeconds, format: .number)
                Toggle("Serwer WWW dla telefonu:", isOn: $settings.webServerEnabled)
                TextField("Port serwera WWW:", value: $settings.webServerPort, format: .number)
                TextField("PIN do serwera WWW:", text: Binding(
                    get: { settings.webPin ?? "" },
                    set: { settings.webPin = $0.isEmpty ? nil : $0 }
                ))
            }
            .formStyle(.grouped)

            Text("Plik konfiguracyjny: \(AppSettings.settingsURL.path)")
                .font(.caption)
                .foregroundColor(.secondary)
                .textSelection(.enabled)

            HStack {
                Spacer()
                Button("Anuluj", action: onCancel)
                Button("Zapisz i zastosuj") {
                    onSave(settings)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 480)
        .preferredColorScheme(.dark)
    }
}
