import Foundation
import AppKit
import SwiftUI
import RouterMonitorCore

@main
struct RouterMonitorMacMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // Starts hidden in the macOS menu bar
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    private var settings: AppSettings = AppSettings.loadOrCreateDefault()
    private var logger: FileLogger!
    private var provider: AdbVV5822Provider?
    private var polling: PollingService?
    private var rateLimits: RateLimitService?
    private var webServer: WebServer?
    private var notifications: NotificationService!
    private var viewModel: MainViewModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger = FileLogger(directory: AppSettings.logsDirectoryURL)
        notifications = NotificationService()

        setupMenuBar()
        Task {
            await startServices()
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "wifi.router", accessibilityDescription: "Router Monitor")
                ?? NSImage(systemSymbolName: "network", accessibilityDescription: "Router Monitor")
            button.toolTip = "Router Monitor"
        }

        let menu = NSMenu()
        let showItem = NSMenuItem(title: "Pokaż", action: #selector(showMainWindow), keyEquivalent: "o")
        showItem.target = self
        menu.addItem(showItem)

        let refreshItem = NSMenuItem(title: "Odśwież teraz", action: #selector(refreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let settingsItem = NSMenuItem(title: "Ustawienia...", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Zakończ", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    private func startServices() async {
        settings = AppSettings.loadOrCreateDefault()

        let baseURL = URL(string: settings.baseAddress) ?? URL(string: "http://192.168.1.1")!
        let options = AdbVV5822Options(
            baseAddress: baseURL,
            username: settings.username,
            password: settings.password,
            rawDumpDirectory: settings.rawDumpDirectory
        )
        let prov = AdbVV5822Provider(options: options, logger: logger)
        provider = prov

        let db = HistoryDatabase(databaseURL: AppSettings.databaseURL, logger: logger)
        do {
            try await db.initialize()
        } catch {
            logger.error("AppDelegate", "Nie udało się zainicjalizować bazy SQLite.", error: error)
        }

        let poll = PollingService(
            provider: prov,
            db: db,
            logger: logger,
            interval: TimeInterval(max(5, settings.pollIntervalSeconds))
        )
        polling = poll

        let rl = RateLimitService(provider: prov, polling: poll, logger: logger)
        rateLimits = rl

        let vm = MainViewModel(
            provider: prov,
            polling: poll,
            notifications: notifications,
            rateLimits: rl,
            logger: logger
        )
        viewModel = vm

        if let window = mainWindow {
            window.contentView = NSHostingView(rootView: MainWindowView(vm: vm, onOpenSettings: { [weak self] in
                self?.openSettings()
            }))
        }

        poll.start()
        await startWebServer(settings: settings, vm: vm, prov: prov, poll: poll, rl: rl)
    }

    private func startWebServer(
        settings: AppSettings,
        vm: MainViewModel,
        prov: RouterProvider,
        poll: PollingService,
        rl: RateLimitService
    ) async {
        if !settings.webServerEnabled {
            vm.setWebAccess(url: nil, pin: nil, status: "Wyłączony w settings.json (WebServerEnabled).")
            return
        }

        let pin = settings.webPin ?? AppSettings.generatePin()
        let server = WebServer(
            provider: prov,
            polling: poll,
            rateLimits: rl,
            port: settings.webServerPort,
            pin: pin,
            logger: logger
        )
        do {
            try await server.start()
            webServer = server
            let urls = server.urls
            vm.setWebAccess(
                url: urls.isEmpty ? "http://<adres tego Maca>:\(settings.webServerPort)" : urls.joined(separator: "   "),
                pin: pin,
                status: "Działa - otwórz adres w przeglądarce telefonu podłączonego do tej samej sieci."
            )
        } catch {
            logger.error("AppDelegate", "Nie udało się uruchomić serwera WWW na porcie \(settings.webServerPort).", error: error)
            server.stop()
            vm.setWebAccess(
                url: nil,
                pin: nil,
                status: "Nie udało się uruchomić na porcie \(settings.webServerPort) (port zajęty?). Zmień WebServerPort w ustawieniach. Błąd: \(error.localizedDescription)"
            )
        }
    }

    private func stopServices() async {
        webServer?.stop()
        webServer = nil
        if let poll = polling {
            await poll.stop()
        }
        polling = nil
        if let prov = provider {
            try? await prov.logout()
        }
        provider = nil
    }

    @objc private func showMainWindow() {
        if mainWindow == nil, let vm = viewModel {
            let hosting = NSHostingView(rootView: MainWindowView(vm: vm, onOpenSettings: { [weak self] in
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
    }

    @objc private func refreshNow() {
        Task { await viewModel?.retryNow() }
    }

    @objc private func openSettings() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsSheetView(
            settings: settings,
            onSave: { [weak self] updated in
                guard let self else { return }
                var fixed = updated
                if fixed.webPin?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    fixed.webPin = AppSettings.generatePin()
                }
                AppSettings.trySave(fixed)
                self.settingsWindow?.close()
                self.settingsWindow = nil
                Task {
                    await self.stopServices()
                    await self.startServices()
                }
            },
            onCancel: { [weak self] in
                self?.settingsWindow?.close()
                self?.settingsWindow = nil
            }
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 490, height: 420),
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
        win.isReleasedWhenClosed = false
        settingsWindow = win
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        Task {
            await stopServices()
            NSApp.terminate(nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == mainWindow {
            sender.orderOut(nil)
            NSApp.setActivationPolicy(.accessory) // Back to menu-bar only
            return false
        }
        if sender == settingsWindow {
            settingsWindow = nil
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }
}
