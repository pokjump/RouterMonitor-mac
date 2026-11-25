import Foundation
import SwiftUI
import RouterMonitorCore

@MainActor
final class ManagedDeviceRow: ObservableObject, Identifiable {
    let id: String
    let device: NetworkDevice
    @Published var isSelected: Bool

    init(device: NetworkDevice, isSelected: Bool = true) {
        self.id = device.id
        self.device = device
        self.isSelected = isSelected
    }

    var name: String { device.name }
    var ipAddress: String? { device.ipAddress }
    var macAddress: String? { device.macAddress }
    var connectionType: String? { device.connectionType }
}

@MainActor
final class RateLimitRow: ObservableObject, Identifiable {
    nonisolated let id: String
    nonisolated let mac: String

    @Published var name: String = ""
    @Published var meta: String = ""
    @Published var currentText: String = ""
    @Published var hasLimit: Bool = false
    @Published var isPriority: Bool = false
    @Published var downloadText: String = "" {
        didSet { if !updatingFromRouter { dirty = true } }
    }
    @Published var uploadText: String = "" {
        didSet { if !updatingFromRouter { dirty = true } }
    }
    @Published var isBusy: Bool = false
    @Published var message: String = ""

    private var dirty = false
    private var updatingFromRouter = false

    init(entry: RateLimitEntry) {
        self.mac = entry.mac
        self.id = entry.mac.lowercased()
        update(entry)
    }

    func update(_ entry: RateLimitEntry) {
        name = entry.name
        meta = [entry.ipAddress, entry.mac, entry.isOnline ? nil : "poza siecią"]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        hasLimit = entry.downloadKbps != nil || entry.uploadKbps != nil
        isPriority = entry.isPriority
        let baseText = hasLimit
            ? "Limit: ↓ \(Self.formatMbps(entry.downloadKbps) ?? "bez limitu") · ↑ \(Self.formatMbps(entry.uploadKbps) ?? "bez limitu")"
            : "Bez limitu"
        currentText = isPriority ? "★ Priorytet · " + baseText : baseText

        if dirty { return }
        updatingFromRouter = true
        downloadText = Self.formatMbps(entry.downloadKbps, withUnit: false) ?? ""
        uploadText = Self.formatMbps(entry.uploadKbps, withUnit: false) ?? ""
        updatingFromRouter = false
    }

    func resetEdits() { dirty = false }

    static func parseMbps(_ text: String) -> Result<Int?, RouterError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success(nil) }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let mbps = Double(normalized), mbps.isFinite, mbps > 0, mbps <= 1000 else {
            return .failure(RouterError("„\(trimmed)” to nie jest poprawna prędkość (podaj liczbę Mb/s, np. 5 lub 2,5)."))
        }
        return .success(Int((mbps * 1000.0).rounded()))
    }

    static func formatMbps(_ kbps: Int?, withUnit: Bool = true) -> String? {
        guard let kbps else { return nil }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "pl_PL")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 3
        let text = f.string(from: NSNumber(value: Double(kbps) / 1000.0)) ?? String(Double(kbps) / 1000.0)
        return withUnit ? "\(text) Mb/s" : text
    }
}

@MainActor
final class MainViewModel: ObservableObject {
    static let defaultPriorityDownMbps = "15"
    static let defaultPriorityUpMbps = "3"

    private let provider: RouterProvider
    private let polling: PollingService
    private let notifications: NotificationService
    private let rateLimits: RateLimitService
    private let logger: RouterLogger

    @Published var model = "–"
    @Published var firmware = "–"
    @Published var uptime = "–"
    @Published var wanIp = "–"
    @Published var gateway = "–"
    @Published var dns = "–"
    @Published var downstreamText = "–"
    @Published var upstreamText = "–"
    @Published var statusMessage = "Łączenie z routerem..."
    @Published var lastUpdatedText = "–"
    @Published var isOnline = false
    @Published var isRetrying = false
    @Published var isConnecting = true
    @Published var connectionProgress: Double = 0
    @Published var connectionStageText = "Łączenie z routerem..."

    @Published var devices: [NetworkDevice] = []
    @Published var wifiBands: [WifiBand] = []
    @Published var inactiveDevices: [ManagedDeviceRow] = []
    @Published var manageStatusMessage = ""

    @Published var rateLimitRows: [RateLimitRow] = []
    @Published var rateLimitStatus = "Wczytywanie limitów z routera..."

    @Published var hasPriority = false
    @Published var priorityTitle = "Brak – żadne urządzenie nie ma priorytetu."
    @Published var priorityDownText = MainViewModel.defaultPriorityDownMbps {
        didSet { if !priorityUpdating { priorityEdited = true } }
    }
    @Published var priorityUpText = MainViewModel.defaultPriorityUpMbps {
        didSet { if !priorityUpdating { priorityEdited = true } }
    }
    @Published var isPriorityBusy = false
    @Published var priorityMessage = ""
    private var priorityEdited = false
    private var priorityUpdating = false

    @Published var webAccessUrl = "–"
    @Published var webAccessPin = "–"
    @Published var webAccessStatus = "Uruchamianie..."

    @Published var launchAtLogin: Bool = LaunchAgentManager.isEnabled

    init(
        provider: RouterProvider,
        polling: PollingService,
        notifications: NotificationService,
        rateLimits: RateLimitService,
        logger: RouterLogger
    ) {
        self.provider = provider
        self.polling = polling
        self.notifications = notifications
        self.rateLimits = rateLimits
        self.logger = logger

        polling.onDataUpdated { [weak self] overview, devices in
            Task { @MainActor in self?.handleDataUpdated(overview: overview, devices: devices) }
        }
        polling.onPollFailed { [weak self] error in
            Task { @MainActor in self?.handlePollFailed(error: error) }
        }
        polling.onConnectionProgressChanged { [weak self] percent, msg in
            Task { @MainActor in self?.handleProgress(percent: percent, message: msg) }
        }
        polling.onDevicesConnected { [weak self] changes in
            Task { @MainActor in self?.handleDevicesConnected(changes) }
        }
        polling.onDevicesDisconnected { [weak self] devices in
            Task { @MainActor in self?.handleDevicesDisconnected(devices) }
        }
        rateLimits.onChanged { [weak self] in
            Task { @MainActor in self?.syncRateLimitRows() }
        }

        Task { await loadInactiveDevices() }
    }

    private func handleDataUpdated(overview: RouterOverview, devices: [NetworkDevice]) {
        model = overview.model ?? "–"
        firmware = overview.firmware ?? "–"
        uptime = overview.uptime ?? "–"
        wanIp = overview.wanIp ?? "–"
        gateway = overview.gateway ?? "–"
        dns = overview.dns ?? "–"
        downstreamText = overview.find("transfer pobiera", "downstream", "download") ?? "–"
        upstreamText = overview.find("transfer wysył", "upstream", "upload") ?? "–"
        statusMessage = "Połączono"
        isOnline = true
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        lastUpdatedText = f.string(from: Date())

        self.devices = devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.wifiBands = overview.sections
            .filter { $0.title.range(of: "wifi", options: .caseInsensitive) != nil }
            .map(WifiBand.fromSection)
    }

    private func handlePollFailed(error: Error) {
        isOnline = false
        statusMessage = "Błąd połączenia: \(error.localizedDescription)"
        isConnecting = false
        connectionProgress = 0
    }

    private func handleProgress(percent: Int, message: String) {
        if isOnline && !isRetrying { return }
        connectionProgress = Double(percent)
        connectionStageText = message
        isConnecting = percent < 100
    }

    private func handleDevicesConnected(_ changes: [DeviceStatusChange]) {
        for change in changes {
            let d = change.device
            let msg = "\(d.name) dołączył do sieci."
            notifications.showAlert(title: change.isNew ? "Nowe urządzenie w sieci" : "Urządzenie połączone", message: msg)
            logger.warning(
                "MainViewModel",
                "Urządzenie połączone\(change.isNew ? " (nowe)" : ""): \(d.name) MAC=\(d.macAddress ?? "?") IP=\(d.ipAddress ?? "?") Połączenie=\(d.connectionType ?? "?")"
            )
        }
    }

    private func handleDevicesDisconnected(_ devices: [NetworkDevice]) {
        for d in devices {
            let msg = "\(d.name) rozłączył się z siecią."
            notifications.showAlert(title: "Urządzenie rozłączone", message: msg)
            logger.warning("MainViewModel", "Urządzenie rozłączone: \(d.name) MAC=\(d.macAddress ?? "?") Połączenie=\(d.connectionType ?? "?")")
        }
    }

    func retryNow() async {
        guard !isRetrying else { return }
        isRetrying = true
        isConnecting = true
        connectionProgress = 0
        statusMessage = "Ponawianie połączenia..."
        defer { isRetrying = false }
        await polling.pollNow()
    }

    func rebootRouter() async -> String? {
        do {
            statusMessage = "Wysyłanie żądania ponownego uruchomienia..."
            try await provider.reboot()
            statusMessage = "Router uruchamia się ponownie - połączenie wróci za chwilę."
            logger.warning("MainViewModel", "Router został zrestartowany na żądanie użytkownika.")
            return nil
        } catch {
            logger.error("MainViewModel", "Nie udało się zrestartować routera.", error: error)
            return error.localizedDescription
        }
    }

    func loadInactiveDevices() async {
        do {
            let all = try await provider.getAllKnownDevices()
            let inactive = all.filter { $0.isConnected == false }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            inactiveDevices = inactive.map { ManagedDeviceRow(device: $0, isSelected: true) }
            manageStatusMessage = inactive.isEmpty
                ? "Brak nieaktywnych urządzeń."
                : "Znaleziono \(inactive.count) nieaktywnych urządzeń."
        } catch {
            logger.error("MainViewModel", "Nie udało się wczytać listy nieaktywnych urządzeń.", error: error)
            manageStatusMessage = "Błąd wczytywania: \(error.localizedDescription)"
        }
    }

    func selectAllInactive() {
        for row in inactiveDevices { row.isSelected = true }
    }

    func deselectAllInactive() {
        for row in inactiveDevices { row.isSelected = false }
    }

    func deleteSelectedInactive() async {
        let selected = inactiveDevices.filter { $0.isSelected && $0.device.hostId != nil }
        guard !selected.isEmpty else {
            manageStatusMessage = "Nie zaznaczono żadnego urządzenia do usunięcia."
            return
        }

        var failures = 0
        for (i, row) in selected.enumerated() {
            manageStatusMessage = failures == 0
                ? "Usuwanie \(i + 1)/\(selected.count): \(row.name)... (router odpowiada wolno, to może potrwać kilka minut)"
                : "Usuwanie \(i + 1)/\(selected.count): \(row.name)... (\(failures) nieudanych, patrz log)"
            do {
                try await provider.deleteDevice(hostId: row.device.hostId!)
            } catch {
                failures += 1
                logger.error("MainViewModel", "Nie udało się usunąć urządzenia \(row.name) (hostid=\(row.device.hostId!)).", error: error)
            }
        }

        let summary = failures == 0
            ? "Usunięto \(selected.count) urządzeń."
            : "Usunięto \(selected.count - failures) z \(selected.count) - \(failures) nie powiodło się (patrz log)."
        manageStatusMessage = "\(summary) Odświeżanie listy..."
        await loadInactiveDevices()
        if !manageStatusMessage.hasPrefix("Błąd") {
            manageStatusMessage = "\(summary) \(manageStatusMessage)"
        }
    }

    func syncRateLimitRows() {
        let entries = rateLimits.getEntries()
        var existingByMac: [String: RateLimitRow] = [:]
        for r in rateLimitRows { existingByMac[r.mac.lowercased()] = r }

        var nextRows: [RateLimitRow] = []
        for entry in entries {
            if let row = existingByMac.removeValue(forKey: entry.mac.lowercased()) {
                row.update(entry)
                nextRows.append(row)
            } else {
                nextRows.append(RateLimitRow(entry: entry))
            }
        }

        for stale in existingByMac.values where stale.isBusy {
            nextRows.append(stale)
        }
        rateLimitRows = nextRows

        syncPriority()

        if rateLimits.isLoaded && !rateLimitStatus.hasPrefix("Błąd") {
            let count = rateLimitRows.filter(\.hasLimit).count
            rateLimitStatus = count == 0 ? "Żadne urządzenie nie ma limitu." : "Limity ustawione dla \(count) urządzeń."
        }
    }

    func refreshRateLimits() async {
        rateLimitStatus = "Wczytywanie limitów z routera..."
        do {
            try await rateLimits.refresh()
            rateLimitStatus = ""
            syncRateLimitRows()
        } catch {
            logger.error("MainViewModel", "Nie udało się wczytać limitów prędkości.", error: error)
            rateLimitStatus = "Błąd wczytywania limitów: \(error.localizedDescription)"
        }
    }

    func saveRateLimit(_ row: RateLimitRow) async {
        guard !row.isBusy else { return }
        let downRes = RateLimitRow.parseMbps(row.downloadText)
        let upRes = RateLimitRow.parseMbps(row.uploadText)
        let down: Int?
        let up: Int?
        switch downRes {
        case .success(let v): down = v
        case .failure(let err): row.message = err.localizedDescription; return
        }
        switch upRes {
        case .success(let v): up = v
        case .failure(let err): row.message = err.localizedDescription; return
        }

        await changeRateLimit(row, down: down, up: up, busyText: (down == nil && up == nil) ? "Usuwanie limitu..." : "Zapisywanie w routerze...")
    }

    func removeRateLimit(_ row: RateLimitRow) async {
        guard !row.isBusy else { return }
        await changeRateLimit(row, down: nil, up: nil, busyText: "Usuwanie limitu...")
    }

    private func changeRateLimit(_ row: RateLimitRow, down: Int?, up: Int?, busyText: String) async {
        row.isBusy = true
        row.message = busyText + " (router odpowiada wolno, to trwa 1–2 minuty)"
        defer {
            row.isBusy = false
            syncRateLimitRows()
        }
        do {
            try await rateLimits.set(mac: row.mac, downloadKbps: down, uploadKbps: up)
            row.resetEdits()
            row.message = (down == nil && up == nil) ? "Limit usunięty." : "Zapisano."
            logger.warning("MainViewModel", "Limit prędkości dla \(row.name) (\(row.mac)): pobieranie \(down.map(String.init) ?? "brak") kbps, wysyłanie \(up.map(String.init) ?? "brak") kbps.")
        } catch {
            logger.error("MainViewModel", "Nie udało się zmienić limitu prędkości dla \(row.name) (\(row.mac)).", error: error)
            row.message = "Błąd: \(error.localizedDescription)"
        }
    }

    private func syncPriority() {
        let p = rateLimits.getPriority()
        hasPriority = p != nil
        if let p {
            priorityTitle = "★ \(p.name)\(p.isOnline ? "" : " (poza siecią)") – pozostałe urządzenia razem max ↓ \(RateLimitRow.formatMbps(p.othersDownloadKbps) ?? "?") · ↑ \(RateLimitRow.formatMbps(p.othersUploadKbps) ?? "?")"
        } else {
            priorityTitle = "Brak – żadne urządzenie nie ma priorytetu."
        }

        guard let p, !priorityEdited else { return }
        priorityUpdating = true
        priorityDownText = RateLimitRow.formatMbps(p.othersDownloadKbps, withUnit: false) ?? Self.defaultPriorityDownMbps
        priorityUpText = RateLimitRow.formatMbps(p.othersUploadKbps, withUnit: false) ?? Self.defaultPriorityUpMbps
        priorityUpdating = false
    }

    func givePriority(to row: RateLimitRow? = nil) async {
        guard !isPriorityBusy else { return }
        guard let mac = row?.mac ?? rateLimits.getPriority()?.mac else { return }

        let down: Int?
        let up: Int?
        switch RateLimitRow.parseMbps(priorityDownText) {
        case .success(let v): down = v
        case .failure(let err): priorityMessage = err.localizedDescription; return
        }
        switch RateLimitRow.parseMbps(priorityUpText) {
        case .success(let v): up = v
        case .failure(let err): priorityMessage = err.localizedDescription; return
        }
        guard let d = down, let u = up else {
            priorityMessage = "Podaj obie prędkości dla pozostałych urządzeń (np. 15 i 3 Mb/s)."
            return
        }

        await changePriority(busyText: "Zapisywanie priorytetu w routerze...", doneText: "Priorytet zapisany.") {
            try await self.rateLimits.setPriority(mac: mac, othersDownloadKbps: d, othersUploadKbps: u)
        }
    }

    func removePriority() async {
        guard !isPriorityBusy && hasPriority else { return }
        await changePriority(busyText: "Wyłączanie priorytetu...", doneText: "Priorytet wyłączony.") {
            try await self.rateLimits.removePriority()
        }
    }

    private func changePriority(busyText: String, doneText: String, action: () async throws -> Void) async {
        isPriorityBusy = true
        priorityMessage = busyText + " (router odpowiada wolno, to trwa 2–3 minuty)"
        defer {
            isPriorityBusy = false
            syncRateLimitRows()
        }
        do {
            try await action()
            priorityEdited = false
            priorityMessage = doneText
            logger.warning("MainViewModel", "\(doneText) Pozostałe urządzenia: ↓ \(priorityDownText) Mb/s, ↑ \(priorityUpText) Mb/s.")
        } catch {
            logger.error("MainViewModel", "Nie udało się zmienić priorytetu urządzenia.", error: error)
            priorityMessage = "Błąd: \(error.localizedDescription)"
        }
    }

    func setWebAccess(url: String?, pin: String?, status: String) {
        webAccessUrl = url ?? "–"
        webAccessPin = pin ?? "–"
        webAccessStatus = status
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAgentManager.setEnabled(enabled)
            launchAtLogin = LaunchAgentManager.isEnabled
        } catch {
            logger.error("MainViewModel", "Nie udało się zmienić autostartu macOS.", error: error)
            launchAtLogin = LaunchAgentManager.isEnabled
        }
    }
}
