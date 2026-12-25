import Foundation
import AppKit
import SwiftUI
import RouterMonitorCore

@main
struct RouterMonitorMacMain {
    static func main() {
        if CommandLine.arguments.contains("--diagnose-tplink") {
            Task.detached { exit(await Diagnostics.runTPLink(arguments: CommandLine.arguments)) }
            dispatchMain()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Starts hidden in the macOS menu bar
        app.run()
    }
}

/// Everything that talks to one router; replaced as a whole when the router or the settings change.
@MainActor
private struct Services {
    let provider: RouterProvider
    let database: HistoryDatabase
    let polling: PollingService
    let rateLimits: RateLimitService
    let usage: TrafficUsageService
    let viewModel: MainViewModel
    var webServer: WebServer?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let devicesLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    private var settings: AppSettings = AppSettings.loadOrCreateDefault()
    private let logger = FileLogger(directory: AppSettings.logsDirectoryURL)
    private let notifications = NotificationService()
    private let tpLinkPassword = TPLinkPasswordStore()
    private let networkWatcher = NetworkWatcher()
    private var services: Services!
    private var model: AppModel!

    /// Starting and stopping services takes turns: settings can be saved while a router switch runs.
    private let servicesLock = AsyncLock()
    private var detecting = false
    private var lastFullScan = Date.distantPast

    private var currentKind: RouterKind {
        switch settings.routerType {
        case .adb: .adb
        case .tplink: .tplink
        case .auto: settings.lastRouter ?? .adb
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        services = makeServices()
        model = AppModel(vm: services.viewModel)
        setupMainMenu()
        setupMenuBar()
        Task {
            await servicesLock.lock()
            await startServices()
            await servicesLock.unlock()
            await detectRouter()
        }
        networkWatcher.start { [weak self] in
            Task { @MainActor in await self?.networkChanged() }
        }
        if CommandLine.arguments.contains("--show") { showMainWindow() }
    }

    /// Shown while a window is open; without the Edit menu ⌘C/⌘V would not work in text fields.
    private func setupMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [(String, Selector, String)?]) {
            let menu = NSMenu(title: title)
            for item in items {
                guard let (name, action, key) = item else {
                    menu.addItem(.separator())
                    continue
                }
                let entry = NSMenuItem(title: name, action: action, keyEquivalent: key)
                if responds(to: action) { entry.target = self }
                menu.addItem(entry)
            }
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        submenu("Router Monitor", [
            ("O aplikacji Router Monitor", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            nil,
            ("Ustawienia...", #selector(openSettings), ","),
            nil,
            ("Ukryj Router Monitor", #selector(NSApplication.hide(_:)), "h"),
            ("Zakończ Router Monitor", #selector(quitApp), "q"),
        ])
        submenu("Edycja", [
            ("Cofnij", Selector(("undo:")), "z"),
            ("Ponów", Selector(("redo:")), "Z"),
            nil,
            ("Wytnij", #selector(NSText.cut(_:)), "x"),
            ("Kopiuj", #selector(NSText.copy(_:)), "c"),
            ("Wklej", #selector(NSText.paste(_:)), "v"),
            ("Zaznacz wszystko", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Okno", [
            ("Odśwież teraz", #selector(refreshNow), "r"),
            ("Pokaż Router Monitor", #selector(showMainWindow), "o"),
            nil,
            ("Minimalizuj", #selector(NSWindow.performMiniaturize(_:)), "m"),
            ("Zamknij okno", #selector(NSWindow.performClose(_:)), "w"),
        ])
        NSApp.mainMenu = main
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "wifi.router", accessibilityDescription: "Router Monitor")
                ?? NSImage(systemSymbolName: "network", accessibilityDescription: "Router Monitor")
            button.toolTip = "Router Monitor"
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        for line in [statusLine, devicesLine] {
            line.isEnabled = false
            menu.addItem(line)
        }
        menu.addItem(.separator())
        addItem("Pokaż", #selector(showMainWindow), "o", to: menu)
        addItem("Odśwież teraz", #selector(refreshNow), "r", to: menu)
        addItem("Otwórz panel routera", #selector(openPanel), "", to: menu)
        addItem("Ustawienia...", #selector(openSettings), ",", to: menu)
        menu.addItem(.separator())
        addItem("Zakończ", #selector(quitApp), "q", to: menu)

        item.menu = menu
        statusItem = item
    }

    private func addItem(_ title: String, _ action: Selector, _ key: String, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let vm = services.viewModel
        statusLine.title = "\(vm.routerName): \(vm.statusMessage)"
        devicesLine.title = "Urządzenia w sieci: \(vm.devices.count)"
        devicesLine.isHidden = !vm.isOnline
    }

    // MARK: - Services

    private func makeProvider() -> RouterProvider {
        switch currentKind {
        case .adb:
            return AdbVV5822Provider(options: AdbVV5822Options(
                baseAddress: URL(string: settings.baseAddress) ?? URL(string: "http://192.168.1.1")!,
                username: settings.username,
                password: settings.password,
                rawDumpDirectory: settings.rawDumpDirectory
            ), logger: logger)
        case .tplink:
            return TPLinkProvider(
                options: TPLinkOptions(
                    address: settings.tpLinkAddress,
                    lastHost: settings.tpLinkLastHost,
                    knownMacs: settings.tpLinkMacs,
                    kickedPause: TimeInterval(max(30, settings.tpLinkPauseSeconds)),
                    rawDumpDirectory: settings.rawDumpDirectory
                ),
                logger: logger,
                password: { [tpLinkPassword] in try await tpLinkPassword.password() },
                onRouterFound: { [weak self] host, mac in
                    Task { @MainActor in self?.rememberTPLink(host: host, mac: mac) }
                }
            )
        }
    }

    private func makeServices() -> Services {
        let provider = makeProvider()
        let db = HistoryDatabase(databaseURL: AppSettings.databaseURL, logger: logger)
        let polling = PollingService(provider: provider, db: db, logger: logger, interval: TimeInterval(max(5, settings.pollIntervalSeconds)))
        let rateLimits = RateLimitService(provider: provider, polling: polling, autoPriority: settings.autoPriority, logger: logger)
        let usage = TrafficUsageService(provider: provider, logger: logger)
        usage.windowVisible = mainWindow?.isVisible ?? false
        let vm = MainViewModel(
            provider: provider, polling: polling, notifications: notifications,
            rateLimits: rateLimits, usage: usage, settings: settings, logger: logger
        )
        polling.onPollFailed { [weak self] error in
            // A pause or a wrong password doesn't mean a different router.
            if error is RouterPausedError || error is RouterAuthError { return }
            Task { @MainActor in await self?.detectRouter() }
        }
        return Services(provider: provider, database: db, polling: polling, rateLimits: rateLimits, usage: usage, viewModel: vm, webServer: nil)
    }

    private func startServices() async {
        do {
            try await services.database.initialize()
        } catch {
            logger.error("AppDelegate", "Nie udało się zainicjalizować bazy SQLite.", error: error)
        }
        logger.info("AppDelegate", "Start: \(currentKind.displayName) (wybór: \(settings.routerType.rawValue)).")
        services.polling.start()
        services.usage.start()
        await startWebServer()
    }

    private func stopServices() async {
        services.webServer?.stop()
        services.webServer = nil
        await Self.shutDown(services)
    }

    /// Both loops are cancelled together: one may be queued behind the other's request to the router.
    private static func shutDown(_ old: Services) async {
        async let usage: Void = old.usage.stop()
        async let polling: Void = old.polling.stop()
        _ = await (usage, polling)
        try? await old.provider.logout()
    }

    private func restartServices() async {
        await servicesLock.lock()
        let old: Services = services
        old.webServer?.stop()
        services = makeServices()
        if services.provider.kind == old.provider.kind {
            await Self.shutDown(old) // the panel lets in one session at a time, so log out first
        } else {
            Task { await Self.shutDown(old) } // the previous router may not even be here; do not wait for it
        }
        model.vm = services.viewModel
        await startServices()
        await servicesLock.unlock()
    }

    private func startWebServer() async {
        let vm = services.viewModel
        guard settings.webServerEnabled else {
            vm.setWebAccess(url: nil, pin: nil, status: "Wyłączony w Ustawieniach.")
            return
        }

        let pin = settings.webPin ?? AppSettings.generatePin()
        let port = settings.webServerPort
        var lastError: Error?
        // After a restart the old listener needs a moment to let go of the port.
        for attempt in 0..<5 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
            let server = WebServer(
                provider: services.provider, polling: services.polling, rateLimits: services.rateLimits, usage: services.usage,
                exclusions: settings.inactiveExclusions, port: port, pin: pin, logger: logger
            )
            do {
                try await server.start()
                services.webServer = server
                let urls = server.urls
                vm.setWebAccess(
                    url: urls.isEmpty ? "http://<adres tego Maca>:\(port)" : urls.joined(separator: "   "),
                    pin: pin,
                    status: "Działa – otwórz adres w przeglądarce telefonu podłączonego do tej samej sieci."
                )
                return
            } catch {
                server.stop()
                lastError = error
            }
        }
        logger.error("AppDelegate", "Nie udało się uruchomić serwera WWW na porcie \(port).", error: lastError)
        vm.setWebAccess(
            url: nil,
            pin: nil,
            status: "Nie udało się uruchomić na porcie \(port) (port zajęty?). Zmień port w Ustawieniach. Błąd: \(lastError?.localizedDescription ?? "?")"
        )
    }

    // MARK: - Which router

    /// In automatic mode: finds out which router is here and switches to it.
    private func detectRouter() async {
        guard settings.routerType == .auto, !detecting else { return }
        detecting = true
        defer { detecting = false }

        let current = currentKind
        let fullScan = Date().timeIntervalSince(lastFullScan) > 300
        if fullScan { lastFullScan = Date() }
        let snapshot = settings, logger = logger
        let found = await Task.detached(priority: .utility) {
            await RouterDetector.detect(settings: snapshot, current: current, fullScan: fullScan, logger: logger)
        }.value

        guard let found, settings.routerType == .auto, current == currentKind else { return }
        if settings.lastRouter != found {
            settings.lastRouter = found
            AppSettings.trySave(settings)
        }
        if found != current {
            logger.info("AppDelegate", "Wykryto router \(found.displayName) - przełączanie.")
            await restartServices()
        }
    }

    private func networkChanged() async {
        logger.info("AppDelegate", "Zmiana sieci - ponowne sprawdzanie routera.")
        lastFullScan = .distantPast
        await detectRouter()
        await services.polling.pollNow()
    }

    private func rememberTPLink(host: String, mac: String?) {
        var updated = settings
        updated.tpLinkLastHost = host
        updated.lastRouter = .tplink
        if let mac, !updated.tpLinkMacs.contains(mac) { updated.tpLinkMacs.append(mac) }
        guard updated != settings else { return }
        settings = updated
        AppSettings.trySave(updated)
    }

    // MARK: - Windows

    @objc private func showMainWindow() {
        if mainWindow == nil {
            let hosting = NSHostingView(rootView: RootView(model: model, onOpenSettings: { [weak self] in
                self?.openSettings()
            }))
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Router Monitor"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unified
            window.isMovableByWindowBackground = true
            window.contentView = hosting
            window.center()
            window.delegate = self
            window.isReleasedWhenClosed = false
            mainWindow = window
        }

        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        services.viewModel.setWindowVisible(true)
    }

    @objc private func refreshNow() {
        Task { await services.viewModel.retryNow() }
    }

    @objc private func openPanel() {
        Task { await services.viewModel.openPanel() }
    }

    @objc private func openSettings() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(
            settings: settings,
            devices: services.viewModel.knownDevices,
            onSave: { [weak self] in self?.applySettings($0, tpLinkPassword: $1) },
            onCancel: { [weak self] in self?.settingsWindow?.close() }
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Ustawienia"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.contentView = NSHostingView(rootView: view)
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        settingsWindow = win
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Saves and applies; returns a message when something couldn't be stored.
    private func applySettings(_ edited: AppSettings, tpLinkPassword newPassword: String?) -> String? {
        var updated = edited
        // Learned while the window was open.
        updated.lastRouter = settings.lastRouter
        updated.tpLinkLastHost = settings.tpLinkLastHost
        updated.tpLinkMacs = settings.tpLinkMacs

        if let error = AppSettings.trySave(updated) {
            return "Nie udało się zapisać ustawień: \(error.localizedDescription)"
        }
        settings = updated
        var problem: String?
        if let newPassword {
            do { try tpLinkPassword.save(newPassword) } catch { problem = error.localizedDescription }
        }
        if problem == nil { settingsWindow?.close() }
        lastFullScan = .distantPast
        Task {
            await restartServices()
            await detectRouter()
        }
        return problem
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    /// Logs out first, otherwise the TP-Link panel stays occupied until the session expires.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await self.stopServices() }
                group.addTask { try? await Task.sleep(nanoseconds: 4_000_000_000) }
                await group.next()
                group.cancelAll()
                // An unfinished request must not hold up quitting.
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == mainWindow {
            sender.orderOut(nil)
            services.viewModel.setWindowVisible(false)
            if settingsWindow == nil { NSApp.setActivationPolicy(.accessory) } // Back to menu-bar only
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed == settingsWindow else { return }
        settingsWindow = nil
        if !(mainWindow?.isVisible ?? false) { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }
}
