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

struct MainWindowView: View {
    @ObservedObject var vm: MainViewModel
    let onOpenSettings: () -> Void

    @State private var selection: SidebarSection? = .dashboard
    @State private var deviceSearch = ""
    @State private var showRebootConfirm = false
    @State private var showDeleteConfirm = false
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
        .alert("Router Monitor", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(SidebarSection.allCases, selection: $selection) { section in
            NavigationLink(value: section) {
                HStack {
                    Label(section.rawValue, systemImage: section.symbol)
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
                        .fill(vm.isOnline ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                        .shadow(color: (vm.isOnline ? Color.green : Color.red).opacity(0.6), radius: 4)
                    Text(vm.isOnline ? "Połączono" : "Brak połączenia")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                Text(vm.model == "–" ? "ADB VV5822" : vm.model)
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

    private func sidebarBadge(for section: SidebarSection) -> String? {
        switch section {
        case .dashboard:
            return vm.devices.isEmpty ? nil : "\(vm.devices.count)"
        case .limits:
            let active = vm.rateLimitRows.filter(\.hasLimit).count + (vm.hasPriority ? 1 : 0)
            return active > 0 ? "\(active)" : nil
        case .manage:
            return vm.inactiveDevices.isEmpty ? nil : "\(vm.inactiveDevices.count)"
        }
    }

    // MARK: - Toolbar Status Pill & Connecting Banner

    private var statusPill: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(vm.isOnline ? Color.green : Color.red)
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
        .liquidGlassCapsule(tint: vm.isOnline ? .green.opacity(0.10) : .red.opacity(0.12))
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

    private var filteredDevices: [NetworkDevice] {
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
                        MetricGlassCard(
                            title: "Czas pracy",
                            value: vm.uptime,
                            subtitle: nil,
                            symbol: "clock",
                            accent: .teal
                        )
                        MetricGlassCard(
                            title: "WAN IP / Brama",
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

                    VStack(spacing: 0) {
                        if filteredDevices.isEmpty {
                            ContentUnavailableView(
                                vm.devices.isEmpty ? "Brak danych" : "Brak wyników",
                                systemImage: vm.devices.isEmpty ? "wifi.slash" : "magnifyingglass",
                                description: Text(vm.devices.isEmpty ? "Oczekiwanie na pierwszą odpowiedź routera." : "Żadne urządzenie nie pasuje do filtra.")
                            )
                            .padding(.vertical, 28)
                        } else {
                            ForEach(Array(filteredDevices.enumerated()), id: \.element.id) { index, device in
                                if index > 0 {
                                    Divider().opacity(0.35).padding(.leading, 52)
                                }
                                DeviceGlassRow(device: device)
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

    // MARK: - 2. Limity (QoS & Priority)

    private var limitsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Limity prędkości")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Text("Reguły QoS działają bezpośrednio w routerze — także gdy Mac jest wyłączony (zapis trwa 1–2 min).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await vm.refreshRateLimits() }
                    } label: {
                        Label("Odśwież limity", systemImage: "arrow.clockwise")
                    }
                    .liquidGlassButton()
                }

                if !vm.rateLimitStatus.isEmpty {
                    Text(vm.rateLimitStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Priority card
                VStack(alignment: .leading, spacing: 12) {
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
                .liquidGlassCard(cornerRadius: 20, tint: vm.hasPriority ? .orange.opacity(0.14) : nil)

                // Per-device rows
                VStack(spacing: 10) {
                    if vm.rateLimitRows.isEmpty {
                        ContentUnavailableView(
                            "Brak urządzeń",
                            systemImage: "speedometer",
                            description: Text("Po pobraniu urządzeń z routera pojawią się tutaj opcje limitów.")
                        )
                        .padding(32)
                        .frame(maxWidth: .infinity)
                        .liquidGlassCard(cornerRadius: 18)
                    } else {
                        ForEach(vm.rateLimitRows) { row in
                            RateLimitGlassRow(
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
                    Text("Dostęp mobilny, autostart macOS, restart routera oraz czyszczenie nieaktywnych urządzeń")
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

                // Inactive devices cleanup
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Nieaktywne urządzenia", systemImage: "trash")
                            .font(.headline)
                        Spacer()
                        HStack(spacing: 8) {
                            Button("Odśwież") { Task { await vm.loadInactiveDevices() } }
                                .liquidGlassButton()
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
                                InactiveGlassRow(row: row)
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

    private func copyButton(value: String, id: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copiedField = id
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if copiedField == id { copiedField = nil }
            }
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
                            .background(.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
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
    let device: NetworkDevice

    private var iconName: String {
        let conn = (device.connectionType ?? "").lowercased()
        if conn.contains("eth") || conn.contains("lan") || conn.contains("kab") {
            return "cable.connector.horizontal"
        }
        let name = device.name.lowercased()
        if name.contains("iphone") || name.contains("pixel") || name.contains("galaxy") || name.contains("android") {
            return "iphone"
        }
        if name.contains("ipad") { return "ipad" }
        if name.contains("mac") || name.contains("laptop") { return "laptopcomputer" }
        if name.contains("tv") || name.contains("playstation") || name.contains("xbox") { return "tv" }
        return "wifi"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.body)
                .foregroundStyle(.blue)
                .frame(width: 30, height: 30)
                .background(.blue.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let conn = device.connectionType, !conn.isEmpty {
                    Text(conn)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if let ip = device.ipAddress, !ip.isEmpty {
                Text(ip)
                    .font(.caption.monospaced())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                    .textSelection(.enabled)
            }

            if let mac = device.macAddress, !mac.isEmpty {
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
    let isPriorityBusy: Bool
    let onSave: () -> Void
    let onRemove: () -> Void
    let onPriority: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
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
                Text(row.currentText)
                    .font(.caption.weight(row.hasLimit || row.isPriority ? .semibold : .regular))
                    .foregroundStyle(row.isPriority ? .orange : (row.hasLimit ? .blue : .secondary))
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

                if !row.isPriority {
                    Button {
                        onPriority()
                    } label: {
                        Label("Priorytet", systemImage: "star")
                    }
                    .liquidGlassButton()
                    .disabled(isPriorityBusy)
                }
            }
            .disabled(row.isBusy)
        }
        .padding(14)
        .liquidGlassCard(
            cornerRadius: 16,
            tint: row.isPriority ? .orange.opacity(0.10) : (row.hasLimit ? .blue.opacity(0.08) : nil)
        )
    }
}

private struct InactiveGlassRow: View {
    @ObservedObject var row: ManagedDeviceRow

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $row.isSelected)
                .toggleStyle(.checkbox)
                .labelsHidden()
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

struct SettingsSheetView: View {
    @State var settings: AppSettings
    let onSave: (AppSettings) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "gearshape.2.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ustawienia Router Monitor")
                        .font(.title3.bold())
                    Text("Połączenie z panelem routera i serwer WWW dla telefonu")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Form {
                Section("Router") {
                    TextField("Adres routera", text: $settings.baseAddress)
                    TextField("Login", text: $settings.username)
                    SecureField("Hasło", text: $settings.password)
                    TextField("Interwał odpytywania (s, min 5)", value: $settings.pollIntervalSeconds, format: .number)
                }
                Section("Dostęp z telefonu (LAN)") {
                    Toggle("Włącz serwer WWW", isOn: $settings.webServerEnabled)
                    TextField("Port serwera WWW", value: $settings.webServerPort, format: .number)
                    TextField("PIN (6 cyfr)", text: Binding(
                        get: { settings.webPin ?? "" },
                        set: { settings.webPin = $0.isEmpty ? nil : $0 }
                    ))
                }
            }
            .formStyle(.grouped)

            Text(AppSettings.settingsURL.path)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            HStack {
                Spacer()
                Button("Anuluj", action: onCancel)
                    .liquidGlassButton()
                Button("Zapisz i zastosuj") {
                    onSave(settings)
                }
                .liquidGlassButton(prominent: true)
            }
        }
        .padding(20)
        .frame(width: 490)
    }
}
