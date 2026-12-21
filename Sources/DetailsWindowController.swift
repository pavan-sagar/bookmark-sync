import AppKit

final class DetailsWindowController: NSWindowController {
    private let statusLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let countsLabel = NSTextField(labelWithString: "")
    private let pendingLabel = NSTextField(labelWithString: "")
    private let lastLabel = NSTextField(labelWithString: "")
    private let warningLabel = NSTextField(labelWithString: "")
    private var chromeSyncButton: NSButton!
    private let activityView = NSTextView()
    private let onSync: () -> Void
    private let onGrant: () -> Void
    private var lastOutcome: SyncOutcome?
    var activityOverride: [String]?

    init(onSync: @escaping () -> Void, onGrant: @escaping () -> Void) {
        self.onSync = onSync
        self.onGrant = onGrant

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 500),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "BookmarkSync"
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        buildInterface()
        refresh(nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildInterface() {
        guard let content = window?.contentView else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -22)
        ])

        statusLabel.font = NSFont.systemFont(ofSize: 21, weight: .semibold)

        detailLabel.font = NSFont.systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 4
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.preferredMaxLayoutWidth = 456

        countsLabel.font = NSFont.systemFont(ofSize: 13)
        pendingLabel.font = NSFont.systemFont(ofSize: 13)
        pendingLabel.textColor = .secondaryLabelColor
        lastLabel.font = NSFont.systemFont(ofSize: 12)
        lastLabel.textColor = .secondaryLabelColor

        for label in [statusLabel, detailLabel, countsLabel, pendingLabel, lastLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(label)
        }
        detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        warningLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        warningLabel.textColor = .systemOrange
        warningLabel.maximumNumberOfLines = 4
        warningLabel.lineBreakMode = .byWordWrapping
        warningLabel.isHidden = true
        warningLabel.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(warningLabel)
        warningLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let separator = NSBox()
        separator.boxType = .separator
        stack.addArrangedSubview(separator)
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let activityTitle = NSTextField(labelWithString: "Recent activity")
        activityTitle.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        activityTitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(activityTitle)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        activityView.frame = NSRect(x: 0, y: 0, width: 440, height: 170)
        activityView.isEditable = false
        activityView.isSelectable = true
        activityView.drawsBackground = true
        activityView.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        activityView.textContainerInset = NSSize(width: 6, height: 6)
        activityView.isVerticallyResizable = true
        activityView.isHorizontallyResizable = false
        activityView.autoresizingMask = [.width]
        activityView.textContainer?.widthTracksTextView = true
        activityView.textContainer?.containerSize = NSSize(width: 440, height: CGFloat.greatestFiniteMagnitude)
        scrollView.documentView = activityView

        stack.addArrangedSubview(scrollView)
        scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 170).isActive = true

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let syncButton = NSButton(title: "Check Again", target: self, action: #selector(syncTapped))
        let grantButton = NSButton(title: "Grant Access…", target: self, action: #selector(grantTapped))
        chromeSyncButton = NSButton(title: "Chrome Sync Settings", target: self, action: #selector(chromeSyncTapped))
        chromeSyncButton.isHidden = true
        let chromeButton = chromeSyncButton!
        let backupsButton = NSButton(title: "Backups", target: self, action: #selector(backupsTapped))
        let logButton = NSButton(title: "Log", target: self, action: #selector(logTapped))
        for button in [syncButton, grantButton, chromeButton, backupsButton, logButton] {
            buttons.addArrangedSubview(button)
        }
        stack.addArrangedSubview(buttons)
    }

    func refresh(_ outcome: SyncOutcome?) {
        lastOutcome = outcome
        warningLabel.isHidden = true
        chromeSyncButton?.isHidden = true

        guard let outcome = outcome else {
            statusLabel.stringValue = "Starting…"
            detailLabel.stringValue = "Checking your browsers for the first time."
            countsLabel.stringValue = ""
            pendingLabel.stringValue = ""
            lastLabel.stringValue = ""
            updateActivity()
            return
        }

        if Preferences.paused {
            statusLabel.stringValue = "Paused"
            detailLabel.stringValue = "Syncing is paused. Choose Resume Syncing from the menu to continue."
        } else if outcome.needsPermission {
            statusLabel.stringValue = "Safari access required"
            detailLabel.stringValue = "macOS blocks apps from reading Safari's bookmarks until you allow it. Click Grant Access, drag BookmarkSync into the Full Disk Access list, switch it on, then click Check Again."
        } else if let error = outcome.error {
            statusLabel.stringValue = "Needs attention"
            detailLabel.stringValue = error
        } else if outcome.hasPending {
            let names = outcome.pendingSides.map(\.displayName).joined(separator: ", ")
            if outcome.pendingSides == [.chrome], outcome.chromeSyncActive {
                statusLabel.stringValue = "Open Chrome to sync"
                detailLabel.stringValue = "Chrome Sync is on. Open Chrome so the BookmarkSync extension can apply the waiting changes through Chrome's bookmarks API."
            } else {
                statusLabel.stringValue = "Waiting for \(names)"
                detailLabel.stringValue = "\(names) \(outcome.pendingSides.count == 1 ? "is" : "are") open, so bookmark files can't be changed safely. Waiting changes are applied as soon as \(outcome.pendingSides.count == 1 ? "it quits" : "they quit")."
            }
        } else {
            statusLabel.stringValue = "In sync"
            detailLabel.stringValue = "Safari, Chrome and Brave have the same bookmarks."
        }

        countsLabel.stringValue = "Safari \(outcome.safariCount)   ·   Chrome \(outcome.chromeCount)   ·   Brave \(outcome.braveCount)"

        if outcome.hasPending {
            pendingLabel.stringValue = outcome.pendingSides.map { side in
                let count = outcome.pending[side] ?? 0
                return "\(count) change\(count == 1 ? "" : "s") waiting for \(side.displayName)"
            }.joined(separator: "   ·   ")
        } else {
            pendingLabel.stringValue = ""
        }

        lastLabel.stringValue = "Last checked \(relativeTime(outcome.at))   ·   "
            + (outcome.extensionConnected ? "Chrome extension connected" : "checks every 30 minutes")

        if outcome.chromeSyncActive && !outcome.extensionConnected {
            warningLabel.stringValue = "Chrome Sync is signed in and syncing bookmarks. Chrome can re-add a bookmark deleted outside it. Turn off Bookmarks in Chrome's sync settings, or install the BookmarkSync extension."
            warningLabel.isHidden = false
            chromeSyncButton.isHidden = false
        }

        updateActivity()
    }

    private func updateActivity() {
        let lines = activityOverride ?? Log.shared.recent(40)
        activityView.string = lines.isEmpty ? "No activity yet." : lines.joined(separator: "\n")
        activityView.scrollToEndOfDocument(nil)
    }

    func snapshotImage(scale: CGFloat = 2) -> NSImage? {
        guard let window = window, let view = window.contentView else { return nil }

        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        view.needsDisplay = true
        view.displayIfNeeded()
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()

        if let scroll = activityView.enclosingScrollView {
            let width = scroll.contentView.bounds.width
            activityView.frame = NSRect(x: 0, y: 0, width: width, height: max(activityView.frame.height, 168))
            activityView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            view.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(bounds.width * scale),
            pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)

        let image = NSImage(size: bounds.size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: bounds.size).fill()
        NSGraphicsContext.current?.imageInterpolation = .high
        rep.draw(in: NSRect(origin: .zero, size: bounds.size))
        image.unlockFocus()
        return image
    }

    @objc private func syncTapped() {
        onSync()
    }

    @objc private func grantTapped() {
        onGrant()
    }

    @objc private func backupsTapped() {
        Paths.ensureDirectories()
        NSWorkspace.shared.open(Paths.backups)
    }

    @objc private func logTapped() {
        Paths.ensureDirectories()
        NSWorkspace.shared.open(Paths.log)
    }

    @objc private func chromeSyncTapped() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Google Chrome", "chrome://settings/syncSetup"]
        try? process.run()
    }
}
