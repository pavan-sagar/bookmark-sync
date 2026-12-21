import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let service = SyncService()
    private var outcome: SyncOutcome?
    private var timer: Timer?
    private var permissionTimer: Timer?
    private var syncing = false
    private var details: DetailsWindowController?
    private var controlServer: ControlServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        controlServer = ControlServer(service: service)
        controlServer?.onOutcome = { [weak self] result in
            guard let self = self else { return }
            self.outcome = result
            self.updateIcon()
            self.details?.refresh(result)
        }
        controlServer?.start()
        observeWorkspace()
        scheduleTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.sync(reason: "launch")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Setup

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
        updateIcon()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1800, repeats: true) { [weak self] _ in
            self?.sync(reason: "timer")
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter

        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                           object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Side.allCases.contains(where: { $0.bundleID == app.bundleIdentifier }) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self?.sync(reason: "\(app.localizedName ?? "Browser") quit")
            }
        }

        center.addObserver(forName: NSWorkspace.didWakeNotification,
                           object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                self?.sync(reason: "wake")
            }
        }
    }

    // MARK: - Syncing

    func sync(reason: String) {
        guard !syncing, !Preferences.paused else {
            updateIcon()
            return
        }
        syncing = true
        updateIcon()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let result = self.service.run(reason: reason)
            DispatchQueue.main.async {
                self.outcome = result
                self.syncing = false
                self.updateIcon()
                self.updatePermissionRetry()
                self.details?.refresh(result)
            }
        }
    }

    private func updatePermissionRetry() {
        let needed = outcome?.needsPermission == true && !Preferences.paused
        if needed {
            guard permissionTimer == nil else { return }
            let retry = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
                self?.sync(reason: "permission-check")
            }
            retry.tolerance = 5
            RunLoop.main.add(retry, forMode: .common)
            permissionTimer = retry
        } else {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }

        let symbol: String
        if Preferences.paused {
            symbol = "pause.circle"
        } else if syncing {
            symbol = "arrow.triangle.2.circlepath"
        } else if outcome?.needsPermission == true {
            symbol = "lock.slash"
        } else if outcome?.error != nil {
            symbol = "exclamationmark.triangle"
        } else if outcome?.hasPending == true {
            symbol = "clock"
        } else {
            symbol = "checkmark.circle"
        }

        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "BookmarkSync")
        if let image = image {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "⇄"
        }
        button.toolTip = tooltip()
    }

    private func tooltip() -> String {
        if Preferences.paused { return "BookmarkSync — paused" }
        guard let outcome = outcome else { return "BookmarkSync" }
        if outcome.needsPermission { return "BookmarkSync — Safari access needed" }
        if let error = outcome.error { return "BookmarkSync — \(error)" }
        if outcome.hasPending {
            if outcome.pendingSides == [.chrome], outcome.chromeSyncActive {
                return "BookmarkSync — open Chrome to apply pending changes"
            }
            return "BookmarkSync — waiting for \(pendingNames(outcome)) to close"
        }
        return "BookmarkSync — in sync \(relativeTime(outcome.at))"
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: statusTitle(), action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.attributedTitle = NSAttributedString(
            string: statusTitle(),
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        )
        menu.addItem(header)

        if let outcome = outcome {
            menu.addItem(info("Last sync: \(relativeTime(outcome.at))"))
            menu.addItem(info("Safari \(outcome.safariCount)  ·  Chrome \(outcome.chromeCount)  ·  Brave \(outcome.braveCount)"))

            for side in outcome.pendingSides {
                let count = outcome.pending[side] ?? 0
                let changes = "\(count) change\(count == 1 ? "" : "s")"
                if side == .chrome && outcome.chromeSyncActive {
                    menu.addItem(info("Open Chrome to apply \(changes) through the extension"))
                } else {
                    menu.addItem(info("Waiting for \(side.displayName) to close — \(changes)"))
                }
            }
            if outcome.needsPermission {
                menu.addItem(info("Safari bookmarks need Full Disk Access"))
            } else if let error = outcome.error {
                menu.addItem(info(error))
            }
            if outcome.extensionConnected {
                menu.addItem(info("Chrome extension connected"))
            }
            if outcome.chromeSyncActive && !outcome.extensionConnected {
                menu.addItem(info("Chrome Sync can restore deleted bookmarks"))
                menu.addItem(action("Open Chrome Sync Settings", #selector(openChromeSyncSettings)))
            }
        } else {
            menu.addItem(info("Starting…"))
        }

        menu.addItem(.separator())
        menu.addItem(action("Sync Now", #selector(syncNow), key: "s"))
        menu.addItem(action("Details…", #selector(showDetails), key: "d"))

        if outcome?.needsPermission == true {
            menu.addItem(.separator())
            menu.addItem(action("Grant Full Disk Access…", #selector(grantAccess)))
        }

        menu.addItem(.separator())
        menu.addItem(action("Open Backups", #selector(openBackups)))
        menu.addItem(action("Open Log", #selector(openLog)))
        menu.addItem(.separator())

        let login = action("Launch at Login", #selector(toggleLogin))
        login.state = LaunchAgentManager.isEnabled ? .on : .off
        menu.addItem(login)

        let pause = action(Preferences.paused ? "Resume Syncing" : "Pause Syncing", #selector(togglePause))
        pause.state = Preferences.paused ? .on : .off
        menu.addItem(pause)

        menu.addItem(.separator())
        menu.addItem(action("Quit BookmarkSync", #selector(quit), key: "q"))
    }

    private func statusTitle() -> String {
        if Preferences.paused { return "Paused" }
        if syncing { return "Syncing…" }
        guard let outcome = outcome else { return "Starting…" }
        if outcome.needsPermission { return "Safari access needed" }
        if outcome.error != nil { return "Sync problem" }
        if outcome.hasPending {
            if outcome.pendingSides == [.chrome], outcome.chromeSyncActive {
                return "Open Chrome to sync"
            }
            return "Waiting for \(pendingNames(outcome))"
        }
        return "Bookmarks in sync"
    }

    private func pendingNames(_ outcome: SyncOutcome) -> String {
        outcome.pendingSides.map(\.displayName).joined(separator: ", ")
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - Actions

    @objc private func syncNow() {
        sync(reason: "manual")
    }

    @objc private func showDetails() {
        if details == nil {
            details = DetailsWindowController(
                onSync: { [weak self] in self?.sync(reason: "manual") },
                onGrant: { [weak self] in self?.grantAccess() }
            )
        }
        details?.refresh(outcome)
        details?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        details?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openBackups() {
        Paths.ensureDirectories()
        NSWorkspace.shared.open(Paths.backups)
    }

    @objc private func openLog() {
        Paths.ensureDirectories()
        NSWorkspace.shared.open(Paths.log)
    }

    @objc private func toggleLogin() {
        if LaunchAgentManager.isEnabled {
            LaunchAgentManager.disable()
        } else {
            LaunchAgentManager.enable()
        }
    }

    @objc private func togglePause() {
        Preferences.paused.toggle()
        updateIcon()
        updatePermissionRetry()
        if !Preferences.paused { sync(reason: "resumed") }
    }

    @objc private func openChromeSyncSettings() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Google Chrome", "chrome://settings/syncSetup"]
        try? process.run()
    }

    @objc private func grantAccess() {        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])

        let alert = NSAlert()
        alert.messageText = "Grant Full Disk Access"
        alert.informativeText = """
        macOS protects Safari's bookmark file. BookmarkSync needs Full Disk Access to read and update it.

        1. In System Settings, open Privacy & Security → Full Disk Access.
        2. Drag BookmarkSync from the Finder window into the list.
        3. Switch it on, then click Check Again in the Details window.
        """
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
