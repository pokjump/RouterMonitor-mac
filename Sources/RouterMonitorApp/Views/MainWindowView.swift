import SwiftUI
import AppKit
import RouterMonitorCore

enum SidebarSection: String, CaseIterable, Identifiable {
    case dashboard = "Pulpit"
    case limits = "Limity"
    case manage = "Zarządzanie"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .limits: return "speedometer"
        case .manage: return "slider.horizontal.3"
        }
    }
}

/// Holds the current view model: switching routers or saving settings replaces it, while the window
/// (and the selected sidebar section) stays.
@MainActor
final class AppModel: ObservableObject {
    @Published var vm: MainViewModel

    init(vm: MainViewModel) { self.vm = vm }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    let onOpenSettings: () -> Void

    var body: some View {
        MainWindowView(vm: model.vm, onOpenSettings: onOpenSettings)
    }
}

struct MainWindowView: View {
    @ObservedObject var vm: MainViewModel
    let onOpenSettings: () -> Void

    @State private var selection: SidebarSection? = .dashboard
    @State private var deviceSearch = ""
    @State private var showRebootConfirm = false
    @State private var showDeleteConfirm = false
    @State private var blockConfirmRow: RateLimitRow?
    @State private var wifiConfirmRow: WifiRadioRow?
    @State private var renameDevice: NetworkDevice?
    @State private var renameText = ""
    @State private var alertMessage: String?
    @State private var copiedField: String?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack(alignment: .bottom) {
                AmbientGlassBackdrop()

                Group {
                    switch selection ?? .dashboard {
                    case .dashboard:
                        dashboardView
                    case .limits:
                        limitsView
                    case .manage:
                        manageView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if vm.isConnecting {
                    connectingBanner
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3), value: vm.isConnecting)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                statusPill
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await vm.retryNow() }
                } label: {
                    Label("Odśwież", systemImage: "arrow.clockwise")
                }
                .help("Ponów połączenie z routerem")
                .disabled(vm.isRetrying)

                Button {
                    Task { await vm.openPanel() }
                } label: {
                    Label("Panel routera", systemImage: "safari")
                }
                .help(vm.routerKind == .tplink
                    ? "Otwórz panel routera w przeglądarce (aplikacja wyloguje się na 10 minut)"
                    : "Otwórz panel routera w przeglądarce")

                Button {
                    onOpenSettings()
                } label: {
                    Label("Ustawienia", systemImage: "gearshape")
                }
                .help("Ustawienia Router Monitor")
            }
        }
        .frame(minWidth: 920, minHeight: 620)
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
            Text("Na pewno zrestartować router? Internet i Wi-Fi w domu będą chwilowo niedostępne.")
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
        .alert("Zmień nazwę urządzenia", isPresented: Binding(get: { renameDevice != nil }, set: { if !$0 { renameDevice = nil } }), presenting: renameDevice) { device in
            TextField("Nazwa", text: $renameText)
            Button("Anuluj", role: .cancel) { renameDevice = nil }
            Button("Zapisz") {
                let name = renameText
                renameDevice = nil
                Task {
                    if let err = await vm.rename(device, to: name) {
                        alertMessage = "Nie udało się zmienić nazwy: \(err)"
                    }
                }
            }
        } message: { device in
            Text("Nowa nazwa dla „\(device.name)” zostanie zapisana w routerze.")
        }
        .alert("Router Monitor", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .alert(
            blockConfirmRow?.isBlocked == true ? "Odblokuj urządzenie" : "Zablokuj urządzenie",
            isPresented: Binding(get: { blockConfirmRow != nil }, set: { if !$0 { blockConfirmRow = nil } }),
            presenting: blockConfirmRow
        ) { row in
            Button("Anuluj", role: .cancel) { blockConfirmRow = nil }
            Button(row.isBlocked ? "Odblokuj" : "Zablokuj", role: row.isBlocked ? nil : .destructive) {
                blockConfirmRow = nil
                Task { await vm.toggleBlock(row) }
            }
        } message: { row in
            if row.isBlocked {
                Text("Odblokować urządzenie „\(row.name)”?")
            } else if vm.capabilities.blockDisconnects {
                Text("Zablokować urządzenie „\(row.name)”?\n\nRouter odłączy je od sieci i nie wpuści, dopóki go nie odblokujesz. Blokada działa w routerze, także przy wyłączonym komputerze. Nie blokuj w ten sposób tego Maca.")
            } else {
                Text("Zablokować internet dla urządzenia „\(row.name)”?\n\nUrządzenie zostanie w sieci domowej, ale straci dostęp do internetu, dopóki go nie odblokujesz. Blokada działa w routerze, także przy wyłączonym komputerze.")
            }
        }
        .alert(
            wifiConfirmRow?.enabled == true ? "Wyłącz Wi-Fi" : "Włącz Wi-Fi",
            isPresented: Binding(get: { wifiConfirmRow != nil }, set: { if !$0 { wifiConfirmRow = nil } }),
            presenting: wifiConfirmRow
        ) { row in
            Button("Anuluj", role: .cancel) { wifiConfirmRow = nil }
            Button(row.enabled ? "Wyłącz" : "Włącz", role: row.enabled ? .destructive : nil) {
                wifiConfirmRow = nil
                Task { await vm.toggleWifi(row) }
            }
        } message: { row in
            if row.enabled {
                Text("Wyłączyć sieć Wi-Fi \(row.band) (\(row.ssid))?\n\nWszystkie urządzenia połączone z tą siecią stracą połączenie. Jeśli ten Mac albo telefon jest na tej sieci, włączysz ją z powrotem tylko z urządzenia podłączonego inaczej (kabel albo druga sieć Wi-Fi).")
            } else {
                Text("Włączyć sieć Wi-Fi \(row.band) (\(row.ssid))?" + (row.isOpen
                    ? "\n\nUwaga: ta sieć nie ma hasła – połączy się z nią każdy w zasięgu. Hasło ustawisz w panelu routera." : ""))
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(SidebarSection.allCases, selection: $selection) { section in
            NavigationLink(value: section) {
                HStack {
                    Label(title(of: section), systemImage: symbol(of: section))
                    Spacer()
                    if let badge = sidebarBadge(for: section) {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 250)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                        .shadow(color: statusColor.opacity(0.6), radius: 4)
                    Text(vm.isOnline ? "Połączono" : (vm.isPaused ? "Przerwa" : "Brak połączenia"))
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                Text(vm.routerName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if vm.lastUpdatedText != "–" {
                    Text("Aktualizacja: \(vm.lastUpdatedText)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .liquidGlassCard(cornerRadius: 14)
            .padding(10)
        }
    }

    private func title(of section: SidebarSection) -> String {
        section == .limits && !vm.capabilities.rateLimits ? "Blokady" : section.rawValue
    }

    private func symbol(of section: SidebarSection) -> String {
        section == .limits && !vm.capabilities.rateLimits ? "hand.raised" : section.symbol
    }

    private var statusColor: Color {
        vm.isOnline ? .green : (vm.isPaused ? .orange : .red)
    }

    private func sidebarBadge(for section: SidebarSection) -> String? {
        switch section {
        case .dashboard:
            return vm.devices.isEmpty ? nil : "\(vm.devices.count)"
        case .limits:
            let active = vm.rateLimitRows.filter { $0.hasLimit || $0.isBlocked }.count + (vm.hasPriority ? 1 : 0)
            return active > 0 ? "\(active)" : nil
        case .manage:
            return vm.inactiveDevices.isEmpty ? nil : "\(vm.inactiveDevices.count)"
        }
    }

    // MARK: - Toolbar Status Pill & Connecting Banner

    private var statusPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            Text(vm.statusMessage)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: 260, alignment: .leading)
            if vm.lastUpdatedText != "–" {
                Text("· \(vm.lastUpdatedText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .liquidGlassCapsule(tint: statusColor.opacity(0.11))
        .help(vm.statusMessage)
    }

    private var connectingBanner: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.connectionStageText)
                    .font(.caption.weight(.semibold))
                ProgressView(value: vm.connectionProgress, total: 100)
                    .progressViewStyle(.linear)
                    .frame(width: 220)
            }
            Spacer()
            Text("\(Int(vm.connectionProgress))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 420)
        .liquidGlassCard(cornerRadius: 16, tint: .blue.opacity(0.12))
    }

    // MARK: - 1. Pulpit (Dashboard)

    private var filteredDevices: [DeviceRow] {
        let q = deviceSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vm.devices }
        return vm.devices.filter { d in
            d.name.lowercased().contains(q)
                || (d.ipAddress?.lowercased().contains(q) ?? false)
                || (d.macAddress?.lowercased().contains(q) ?? false)
                || (d.connectionType?.lowercased().contains(q) ?? false)
        }
    }

    private var dashboardView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pulpit")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Text("Podgląd połączenia, pasm Wi-Fi oraz urządzeń w sieci domowej")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Speed hero cards
                LiquidGlassGroup(spacing: 14) {
                    HStack(spacing: 14) {
                        SpeedHeroCard(
                            title: "Pobieranie",
                            value: vm.downstreamText,
                            symbol: "arrow.down.circle.fill",
                            accent: .blue
                        )
                        SpeedHeroCard(
                            title: "Wysyłanie",
                            value: vm.upstreamText,
                            symbol: "arrow.up.circle.fill",
                            accent: .pink
                        )
                    }
                }

                // Router info grid
                LiquidGlassGroup(spacing: 12) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 12)], spacing: 12) {
                        MetricGlassCard(
                            title: "Model / Firmware",
                            value: vm.model,
                            subtitle: vm.firmware,
                            symbol: "wifi.router",
                            accent: .indigo
                        )
                        if vm.uptime == "–", let mode = vm.workMode {
                            MetricGlassCard(
                                title: "Tryb pracy",
                                value: mode,
                                subtitle: nil,
                                symbol: "point.3.connected.trianglepath.dotted",
                                accent: .teal
                            )
                        } else {
                            MetricGlassCard(
                                title: "Czas pracy",
                                value: vm.uptime,
                                subtitle: vm.workMode,
                                symbol: "clock",
                                accent: .teal
                            )
                        }
                        MetricGlassCard(
                            title: vm.isGateway ? "WAN IP / Brama" : "IP routera / Brama",
                            value: vm.wanIp,
                            subtitle: vm.gateway,
                            symbol: "globe",
                            accent: .blue
                        )
                        MetricGlassCard(
                            title: "Serwery DNS",
                            value: vm.dns,
                            subtitle: nil,
                            symbol: "server.rack",
                            accent: .purple
                        )
                    }
                }

                // Wi-Fi bands
                if !vm.wifiBands.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Sieci Wi-Fi")
                            .font(.headline)
                        LiquidGlassGroup(spacing: 12) {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                                ForEach(vm.wifiBands) { band in
                                    WifiBandGlassCard(band: band)
                                }
                            }
                        }
                    }
                }

                // Connected devices
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Urządzenia w sieci")
                            .font(.headline)
                        Text("\(vm.devices.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .liquidGlassCapsule()
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            TextField("Filtruj urządzenia...", text: $deviceSearch)
                                .textFieldStyle(.plain)
                                .frame(width: 180)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule()
                    }

                    Text(vm.usageStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(spacing: 0) {
                        if filteredDevices.isEmpty {
                            ContentUnavailableView(
                                vm.devices.isEmpty ? "Brak danych" : "Brak wyników",
                                systemImage: vm.devices.isEmpty ? "wifi.slash" : "magnifyingglass",
                                description: Text(vm.devices.isEmpty ? "Oczekiwanie na pierwszą odpowiedź routera." : "Żadne urządzenie nie pasuje do filtra.")
                            )
                            .padding(.vertical, 28)
                        } else {
                            ForEach(Array(filteredDevices.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Divider().opacity(0.35).padding(.leading, 52)
                                }
                                DeviceGlassRow(row: row)
                                    .contextMenu { deviceMenu(row.device) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .liquidGlassCard(cornerRadius: 18)
                }
            }
            .padding(24)
        }
    }

    @ViewBuilder
    private func deviceMenu(_ device: NetworkDevice) -> some View {
        if vm.capabilities.rename, device.macAddress != nil {
            Button("Zmień nazwę...") {
                renameText = device.name
                renameDevice = device
            }
            Divider()
        }
        if let ip = device.ipAddress, !ip.isEmpty {
            Button("Kopiuj adres IP") { copy(ip, id: "") }
        }
        if let mac = device.macAddress {
            Button("Kopiuj adres MAC") { copy(mac, id: "") }
        }
    }

    // MARK: - 2. Limity (QoS & Priority)

    private var limitsSubtitle: String {
        if !vm.capabilities.rateLimits { return "Blokady działają bezpośrednio w routerze — także gdy Mac jest wyłączony." }
        return "Reguły działają bezpośrednio w routerze — także gdy Mac jest wyłączony"
            + (vm.capabilities.slowChanges ? " (zapis trwa 1–2 min)." : ".")
    }

    private var limitsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.capabilities.rateLimits ? "Limity prędkości" : "Blokady urządzeń")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Text(limitsSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vm.refreshRateLimits() }
                    } label: {
                        Label("Odśwież", systemImage: "arrow.clockwise")
                    }
                    .liquidGlassButton()
                }

                if !vm.capabilities.rateLimits, let mode = vm.workMode {
                    Label("Router pracuje w trybie „\(mode)”, w którym nie oferuje limitów prędkości. Blokowanie urządzeń działa normalnie.", systemImage: "info.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 16)
                }

                if !vm.rateLimitStatus.isEmpty, vm.capabilities.rateLimits || !vm.isOnline {
                    Text(vm.rateLimitStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Priority card
                if vm.capabilities.priority { VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: vm.hasPriority ? "star.circle.fill" : "star.circle")
                            .font(.title2)
                            .foregroundStyle(vm.hasPriority ? .orange : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PRIORYTET URZĄDZENIA (GRA W CHMURZE)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(vm.priorityTitle)
                                .font(.headline)
                        }
                        Spacer()
                    }

                    Text("Router przytrzymuje wszystkie pozostałe urządzenia razem poniżej podanych limitów, dzięki czemu reszta pasma pozostaje wolna dla urządzenia z priorytetem.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Text("Pozostałe razem max:")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        RateInputField(symbol: "arrow.down", color: .blue, placeholder: "15", text: $vm.priorityDownText)
                        RateInputField(symbol: "arrow.up", color: .pink, placeholder: "3", text: $vm.priorityUpText)

                        Text("Mb/s")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        if vm.hasPriority {
                            Button("Zapisz") {
                                Task { await vm.givePriority(to: nil) }
                            }
                            .liquidGlassButton(prominent: true)

                            Button("Wyłącz priorytet") {
                                Task { await vm.removePriority() }
                            }
                            .liquidGlassButton()
                        }
                    }
                    .disabled(vm.isPriorityBusy)

                    if !vm.priorityMessage.isEmpty {
                        HStack(spacing: 6) {
                            if vm.isPriorityBusy {
                                ProgressView().controlSize(.small)
                            }
                            Text(vm.priorityMessage)
                                .font(.caption)
                                .foregroundStyle(vm.priorityMessage.hasPrefix("Błąd") ? .red : .secondary)
                        }
                    }
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 20, tint: vm.hasPriority ? .orange.opacity(0.14) : nil) }

                // Per-device rows
                VStack(spacing: 10) {
                    if vm.rateLimitRows.isEmpty {
                        ContentUnavailableView(
                            "Brak urządzeń",
                            systemImage: "speedometer",
                            description: Text("Urządzenia pojawią się tutaj po pobraniu ich z routera.")
                        )
                        .padding(32)
                        .frame(maxWidth: .infinity)
                        .liquidGlassCard(cornerRadius: 18)
                    } else {
                        ForEach(vm.rateLimitRows) { row in
                            RateLimitGlassRow(
                                row: row,
                                capabilities: vm.capabilities,
                                isPriorityBusy: vm.isPriorityBusy,
                                onSave: { Task { await vm.saveRateLimit(row) } },
                                onRemove: { Task { await vm.removeRateLimit(row) } },
                                onPriority: { Task { await vm.givePriority(to: row) } },
                                onToggleBlock: { blockConfirmRow = row }
                            )
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    // MARK: - 3. Zarządzanie (Management)

    private var manageView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Zarządzanie")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("Dostęp mobilny, autostart macOS, restart routera, Wi-Fi oraz nieaktywne urządzenia")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                // Mobile web access card
                VStack(alignment: .leading, spacing: 12) {
                    Label("Dostęp z telefonu (LAN)", systemImage: "iphone.radiowaves.left.and.right")
                        .font(.headline)

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("ADRES")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(vm.webAccessUrl)
                                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                                    .textSelection(.enabled)
                                if vm.webAccessUrl != "–" {
                                    copyButton(value: vm.webAccessUrl.components(separatedBy: "   ").first ?? vm.webAccessUrl, id: "url")
                                }
                            }
                        }

                        Divider().frame(height: 36)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("PIN")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(vm.webAccessPin)
                                    .font(.system(.title3, design: .monospaced).weight(.bold))
                                    .textSelection(.enabled)
                                if vm.webAccessPin != "–" {
                                    copyButton(value: vm.webAccessPin, id: "pin")
                                }
                            }
                        }

                        Spacer()

                        if let firstUrl = vm.webAccessUrl.components(separatedBy: "   ").first,
                           let url = URL(string: firstUrl)
                        {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label("Otwórz", systemImage: "safari")
                            }
                            .liquidGlassButton()
                        }
                    }

                    Text(vm.webAccessStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .liquidGlassCard(cornerRadius: 18, tint: .blue.opacity(0.08))

                // macOS + Router side by side
                LiquidGlassGroup(spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        // macOS card
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Integracja z macOS", systemImage: "laptopcomputer")
                                .font(.headline)
                            Toggle("Uruchamiaj przy logowaniu (LaunchAgent)", isOn: Binding(
                                get: { vm.launchAtLogin },
                                set: { vm.toggleLaunchAtLogin($0) }
                            ))
                            HStack(spacing: 8) {
                                Button {
                                    NSWorkspace.shared.open(AppSettings.appSupportDirectory)
                                } label: {
                                    Label("Folder danych", systemImage: "folder")
                                }
                                .liquidGlassButton()

                                Button {
                                    NSWorkspace.shared.open(AppSettings.logsDirectoryURL)
                                } label: {
                                    Label("Logi", systemImage: "doc.text")
                                }
                                .liquidGlassButton()
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 18)

                        // Router reboot card
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Restart routera", systemImage: "power.circle")
                                .font(.headline)
                            Text("Router zrestartuje się natychmiast — internet i Wi-Fi będą chwilowo niedostępne.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button(role: .destructive) {
                                showRebootConfirm = true
                            } label: {
                                Label("Uruchom ponownie router", systemImage: "arrow.counterclockwise.circle.fill")
                            }
                            .tint(.red)
                            .liquidGlassButton(prominent: true)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 18, tint: .red.opacity(0.08))
                    }
                }

                // Wi-Fi bands on/off
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Sygnał Wi-Fi", systemImage: "wifi")
                            .font(.headline)
                        Spacer()
                        Button {
                            Task { await vm.loadWifiRadios() }
                        } label: {
                            Label("Odśwież", systemImage: "arrow.clockwise")
                        }
                        .liquidGlassButton()
                    }

                    Text("Włączanie lub wyłączanie pasm Wi-Fi w routerze (każda zmiana wymaga potwierdzenia).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if !vm.wifiStatusMessage.isEmpty {
                        Text(vm.wifiStatusMessage)
                            .font(.caption)
                            .foregroundStyle(vm.wifiStatusMessage.hasPrefix("Błąd") ? .red : .secondary)
                    }

                    if !vm.wifiRadios.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(vm.wifiRadios.enumerated()), id: \.element.id) { index, radio in
                                if index > 0 {
                                    Divider().opacity(0.35).padding(.leading, 44)
                                }
                                WifiRadioGlassRow(row: radio, onToggle: { wifiConfirmRow = radio })
                            }
                        }
                        .padding(.vertical, 4)
                        .liquidGlassCard(cornerRadius: 18)
                    }
                }

                // Inactive devices cleanup
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Nieaktywne urządzenia", systemImage: vm.capabilities.deviceRemoval ? "trash" : "moon.zzz")
                            .font(.headline)
                        Spacer()
                        HStack(spacing: 8) {
                            Button("Odśwież") { Task { await vm.loadInactiveDevices() } }
                                .liquidGlassButton()
                            if vm.capabilities.deviceRemoval {
                            Button("Zaznacz wszystkie") { vm.selectAllInactive() }
                                .liquidGlassButton()
                            Button("Odznacz") { vm.deselectAllInactive() }
                                .liquidGlassButton()
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Text("Usuń zaznaczone")
                            }
                            .tint(.red)
                            .liquidGlassButton(prominent: true)
                            }
                        }
                    }

                    if !vm.manageStatusMessage.isEmpty {
                        Text(vm.manageStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        if vm.inactiveDevices.isEmpty {
                            ContentUnavailableView(
                                "Brak nieaktywnych urządzeń",
                                systemImage: "checkmark.circle",
                                description: Text("Lista zapamiętanych urządzeń w routerze jest czysta.")
                            )
                            .padding(.vertical, 24)
                        } else {
                            ForEach(Array(vm.inactiveDevices.enumerated()), id: \.element.id) { index, row in
                                if index > 0 {
                                    Divider().opacity(0.35).padding(.leading, 44)
                                }
                                InactiveGlassRow(row: row, selectable: vm.capabilities.deviceRemoval)
                                    .contextMenu { deviceMenu(row.device) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .liquidGlassCard(cornerRadius: 18)
                }
            }
            .padding(24)
        }
    }

    private func copy(_ value: String, id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedField = id
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedField == id { copiedField = nil }
        }
    }

    private func copyButton(value: String, id: String) -> some View {
        Button {
            copy(value, id: id)
        } label: {
            Image(systemName: copiedField == id ? "checkmark" : "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .help("Kopiuj do schowka")
    }
}

// MARK: - Subviews

private struct SpeedHeroCard: View {
    let title: String
    let value: String
    let symbol: String
    let accent: Color

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 32))
                .foregroundStyle(accent)
                .symbolRenderingMode(.hierarchical)
            VStack(alignment: .leading, spacing: 2) {
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
                    .textSelection(.enabled)
            }
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .liquidGlassCard(cornerRadius: 20, tint: accent.opacity(0.10))
    }
}

private struct MetricGlassCard: View {
    let title: String
    let value: String
    let subtitle: String?
    let symbol: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(accent)
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .textSelection(.enabled)
            if let subtitle, !subtitle.isEmpty, subtitle != "–" {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .liquidGlassCard(cornerRadius: 16)
    }
}

private struct WifiBandGlassCard: View {
    let band: WifiBand

    private var stateColor: Color {
        let state = band.enabled?.lowercased() ?? ""
        return state.hasPrefix("wył") || state.hasPrefix("nie") || state.hasPrefix("off") ? .red : .green
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi")
                .font(.title2)
                .foregroundStyle(.blue)
                .frame(width: 34, height: 34)
                .background(.blue.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(band.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let enabled = band.enabled, !enabled.isEmpty {
                        Text(enabled)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(stateColor.opacity(0.18), in: Capsule())
                            .foregroundStyle(stateColor)
                    }
                }
                Text(band.ssid ?? "–")
                    .font(.headline)
                    .textSelection(.enabled)
                if let enc = band.encryption, !enc.isEmpty {
                    Text(enc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassCard(cornerRadius: 16)
    }
}

private struct DeviceGlassRow: View {
    @ObservedObject var row: DeviceRow

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: DeviceIcons.symbol(for: row.device))
                .font(.body)
                .foregroundStyle(.blue)
                .frame(width: 30, height: 30)
                .background(.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let conn = row.connectionType, !conn.isEmpty {
                    Text(conn)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 1) {
                Text("↓ \(row.downloadText)")
                    .font(.caption.monospacedDigit().weight(row.isActive ? .semibold : .regular))
                    .foregroundStyle(row.isActive ? .blue : .secondary)
                Text("↑ \(row.uploadText)")
                    .font(.caption.monospacedDigit().weight(row.isActive ? .semibold : .regular))
                    .foregroundStyle(row.isActive ? .pink : .secondary)
            }
            .frame(minWidth: 84, alignment: .trailing)

            if let ip = row.ipAddress, !ip.isEmpty {
                Text(ip)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .textSelection(.enabled)
            }

            if let mac = row.macAddress, !mac.isEmpty {
                Text(mac)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(width: 128, alignment: .trailing)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct WifiRadioGlassRow: View {
    @ObservedObject var row: WifiRadioRow
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: row.enabled ? "wifi" : "wifi.slash")
                .font(.body)
                .foregroundStyle(row.enabled ? .blue : .red)
                .frame(width: 30, height: 30)
                .background((row.enabled ? Color.blue : Color.red).opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("\(row.band) · \(row.ssid)")
                        .font(.body.weight(.medium))
                    Text(row.stateText)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((row.enabled ? Color.green : Color.red).opacity(0.16), in: Capsule())
                        .foregroundStyle(row.enabled ? .green : .red)
                }
                if !row.message.isEmpty {
                    HStack(spacing: 6) {
                        if row.isBusy { ProgressView().controlSize(.small) }
                        Text(row.message)
                            .font(.caption)
                            .foregroundStyle(row.message.hasPrefix("Błąd") ? .red : .secondary)
                    }
                }
            }

            Spacer()

            Button(row.toggleText, action: onToggle)
                .tint(row.enabled ? .red : .blue)
                .liquidGlassButton(prominent: !row.enabled)
                .disabled(row.isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct RateInputField: View {
    let symbol: String
    let color: Color
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.caption.bold())
                .foregroundStyle(color)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .frame(width: 52)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .liquidGlassCapsule()
    }
}

private struct RateLimitGlassRow: View {
    @ObservedObject var row: RateLimitRow
    let capabilities: RouterCapabilities
    let isPriorityBusy: Bool
    let onSave: () -> Void
    let onRemove: () -> Void
    let onPriority: () -> Void
    let onToggleBlock: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if row.isBlocked {
                        Image(systemName: "hand.raised.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    if row.isPriority {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(row.name)
                        .font(.headline)
                }
                Text(row.meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(capabilities.rateLimits ? row.currentText : row.blockText)
                    .font(.caption.weight(row.isBlocked || row.hasLimit || row.isPriority ? .semibold : .regular))
                    .foregroundStyle(row.isBlocked ? .red : (row.isPriority ? .orange : (row.hasLimit ? .blue : .secondary)))
                if !row.message.isEmpty {
                    HStack(spacing: 6) {
                        if row.isBusy { ProgressView().controlSize(.small) }
                        Text(row.message)
                            .font(.caption)
                            .foregroundStyle(row.message.hasPrefix("Błąd") ? .red : .secondary)
                    }
                    .padding(.top, 2)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if capabilities.rateLimits {
                RateInputField(symbol: "arrow.down", color: .blue, placeholder: "–", text: $row.downloadText)
                RateInputField(symbol: "arrow.up", color: .pink, placeholder: "–", text: $row.uploadText)
                Text("Mb/s")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button("Zapisz", action: onSave)
                    .liquidGlassButton(prominent: true)

                if row.hasLimit {
                    Button("Usuń", action: onRemove)
                        .liquidGlassButton()
                }
                }

                if capabilities.priority && !row.isPriority {
                    Button {
                        onPriority()
                    } label: {
                        Label("Priorytet", systemImage: "star")
                    }
                    .liquidGlassButton()
                    .disabled(isPriorityBusy)
                }

                if capabilities.blocking {
                Button(role: row.isBlocked ? nil : .destructive) {
                    onToggleBlock()
                } label: {
                    Label(row.isBlocked ? "Odblokuj" : "Zablokuj", systemImage: row.isBlocked ? "checkmark.shield" : "hand.raised")
                }
                .tint(row.isBlocked ? .green : .red)
                .liquidGlassButton(prominent: !row.isBlocked && capabilities.rateLimits)
                }
            }
            .disabled(row.isBusy)
        }
        .padding(14)
        .liquidGlassCard(
            cornerRadius: 16,
            tint: row.isBlocked ? .red.opacity(0.12) : (row.isPriority ? .orange.opacity(0.10) : (row.hasLimit ? .blue.opacity(0.08) : nil))
        )
    }
}

private struct InactiveGlassRow: View {
    @ObservedObject var row: ManagedDeviceRow
    let selectable: Bool

    var body: some View {
        HStack(spacing: 12) {
            if selectable {
                Toggle("", isOn: $row.isSelected)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
            } else {
                Image(systemName: DeviceIcons.symbol(for: row.device))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .font(.body.weight(.medium))
                if let conn = row.connectionType, !conn.isEmpty {
                    Text(conn)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(row.ipAddress ?? "–")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Text(row.macAddress ?? "–")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .frame(width: 128, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
