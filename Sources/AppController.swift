import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
    }
}

final class AppController: NSObject, NSApplicationDelegate {
    private let settings = PetSettings()
    private let store = ConversationStore()
    private lazy var viewModel = PetViewModel(store: store, settings: settings)

    private var petPanel: FloatingPanel!
    private var menuPanel: FloatingPanel!
    private var statusItem: NSStatusItem!

    private var isMenuOpen = false
    private var isManuallyHidden = false
    private var dragStartMouse: CGPoint = .zero
    private var dragStartOrigin: CGPoint = .zero
    private var pollTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    private let antigravityBundleIDs: Set<String> = [
        "com.google.antigravity",
        "com.google.antigravity-ide",
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SpriteEngine.ensureSpritesDirectory()

        setupPetPanel()
        setupMenuPanel()
        setupStatusBar()
        observeSettingsAndStore()
        observeWorkspaceApps()
        syncFrontmostSource(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)

        store.refresh()
        updateVisibility()
        startPolling()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollTimer?.invalidate()
    }

    // MARK: - Window Setup

    private func setupPetPanel() {
        let size = settings.scale.pointSize
        let origin = initialPetOrigin(size: size)
        petPanel = FloatingPanel(contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)))

        let rootView = PetSpriteView(
            viewModel: viewModel,
            store: store,
            settings: settings,
            onToggleMenu: { [weak self] in self?.toggleMenu() },
            onDragBegan: { [weak self] mouse in self?.beginDrag(at: mouse) },
            onDragMoved: { [weak self] mouse in self?.updateDrag(to: mouse) },
            onDragEnded: { [weak self] in self?.persistPetPosition() }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: size, height: size))
        hosting.autoresizingMask = [.width, .height]
        petPanel.contentView = hosting
    }

    private func setupMenuPanel() {
        menuPanel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 340))
        menuPanel.hasShadow = false

        let rootView = RetractableChatMenuView(
            viewModel: viewModel,
            store: store,
            settings: settings,
            onSelectConversation: { [weak self] chat in self?.activateApp(for: chat) },
            onPickSpriteFile: { [weak self] in self?.pickSpriteFile() },
            onPickSpriteFolder: { [weak self] in self?.pickSpriteFolder() },
            onCollapse: { [weak self] in self?.setMenuOpen(false) }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 340)
        hosting.autoresizingMask = [.width, .height]
        menuPanel.contentView = hosting
    }

    private func initialPetOrigin(size: CGFloat) -> CGPoint {
        if let saved = settings.savedOrigin, isPointOnAnyScreen(saved, size: size) {
            return saved
        }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: screen.maxX - size - 28, y: screen.minY + 36)
    }

    private func isPointOnAnyScreen(_ origin: CGPoint, size: CGFloat) -> Bool {
        let rect = NSRect(origin: origin, size: NSSize(width: size, height: size))
        return NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
    }

    private func beginDrag(at mouse: CGPoint) {
        dragStartMouse = mouse
        dragStartOrigin = petPanel.frame.origin
    }

    private func updateDrag(to mouse: CGPoint) {
        let newOrigin = CGPoint(
            x: dragStartOrigin.x + (mouse.x - dragStartMouse.x),
            y: dragStartOrigin.y + (mouse.y - dragStartMouse.y)
        )
        petPanel.setFrameOrigin(newOrigin)
        if isMenuOpen {
            positionMenuPanel()
        }
    }

    private func persistPetPosition() {
        settings.saveOrigin(petPanel.frame.origin)
    }

    private func toggleMenu() {
        setMenuOpen(!isMenuOpen)
    }

    private func setMenuOpen(_ open: Bool) {
        isMenuOpen = open
        if open {
            store.refresh()
            positionMenuPanel()
            menuPanel.orderFrontRegardless()
        } else {
            menuPanel.orderOut(nil)
        }
    }

    private func positionMenuPanel() {
        guard let hosting = menuPanel.contentView else { return }
        let fitting = hosting.fittingSize
        let menuSize = NSSize(width: 300, height: max(180, min(420, fitting.height)))
        menuPanel.setContentSize(menuSize)

        let petFrame = petPanel.frame
        let screenFrame = (petPanel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Prefer right-aligned above the pet, matching Codex Pets popover placement
        var x = petFrame.maxX - menuSize.width
        x = max(screenFrame.minX + 12, min(x, screenFrame.maxX - menuSize.width - 12))

        var y = petFrame.maxY + 8
        if y + menuSize.height > screenFrame.maxY - 12 {
            // Place below pet if not enough space above
            y = petFrame.minY - menuSize.height - 8
        }
        y = max(screenFrame.minY + 12, y)

        menuPanel.setFrameOrigin(CGPoint(x: x, y: y))
    }

    // MARK: - Observers

    private func observeSettingsAndStore() {
        store.$runningConversations
            .combineLatest(store.$recentConversations)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.viewModel.updateAnimationStateFromChats()
                if self?.isMenuOpen == true {
                    self?.positionMenuPanel()
                }
            }
            .store(in: &cancellables)

        store.$lastFinishedEvent
            .compactMap { $0 }
            .removeDuplicates(by: { $0.id == $1.id && $0.at == $1.at })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.viewModel.triggerCelebrate(duration: 4.5)
            }
            .store(in: &cancellables)

        settings.$scale
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newScale in
                guard let self, let panel = self.petPanel else { return }
                let oldFrame = panel.frame
                let newSize = newScale.pointSize
                let newOrigin = CGPoint(x: oldFrame.maxX - newSize, y: oldFrame.minY)
                panel.setFrame(NSRect(origin: newOrigin, size: NSSize(width: newSize, height: newSize)), display: true)
                if self.isMenuOpen {
                    self.positionMenuPanel()
                }
            }
            .store(in: &cancellables)

        settings.$autoHideWhenAntigravityClosed
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateVisibility()
            }
            .store(in: &cancellables)
    }

    private func observeWorkspaceApps() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(workspaceAppChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(workspaceAppChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(workspaceAppActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func workspaceAppActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        syncFrontmostSource(app?.bundleIdentifier)
    }

    private func syncFrontmostSource(_ bundleId: String?) {
        if bundleId == ChatSource.antigravityIDE.bundleIdentifier {
            store.frontmostAntigravitySource = .antigravityIDE
        } else if bundleId == ChatSource.antigravity.bundleIdentifier {
            store.frontmostAntigravitySource = .antigravity
        }
    }

    @objc private func workspaceAppChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didTerminateApplicationNotification,
           settings.autoHideWhenAntigravityClosed,
           !isAntigravityRunning() {
            NSApp.terminate(nil)
            return
        }
        updateVisibility()
    }

    private func isAntigravityRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard let id = app.bundleIdentifier else { return false }
            return antigravityBundleIDs.contains(id)
        }
    }

    private func updateVisibility() {
        let shouldShow = !isManuallyHidden && (!settings.autoHideWhenAntigravityClosed || isAntigravityRunning())
        if shouldShow {
            petPanel.orderFrontRegardless()
            if isMenuOpen {
                positionMenuPanel()
                menuPanel.orderFrontRegardless()
            }
        } else {
            petPanel.orderOut(nil)
            menuPanel.orderOut(nil)
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.isManuallyHidden && (!self.settings.autoHideWhenAntigravityClosed || self.isAntigravityRunning()) {
                DispatchQueue.global(qos: .utility).async {
                    self.store.refresh()
                }
            }
        }
    }

    private func activateApp(for chat: ChatConversation) {
        if chat.status == .done || chat.status == .waiting {
            store.markViewed(chat.id)
        }
        let apps = NSWorkspace.shared.runningApplications
        if let match = apps.first(where: { $0.bundleIdentifier == chat.source.bundleIdentifier }) {
            if #available(macOS 14.0, *) {
                match.activate()
            } else {
                match.activate(options: [.activateIgnoringOtherApps])
            }
        } else if let fallback = apps.first(where: { $0.bundleIdentifier.map(antigravityBundleIDs.contains) == true }) {
            if #available(macOS 14.0, *) {
                fallback.activate()
            } else {
                fallback.activate(options: [.activateIgnoringOtherApps])
            }
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chat.source.bundleIdentifier) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    // MARK: - Sprite Pickers

    @objc private func pickSpriteFile() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Codex Pets Sprite Sheet"
        panel.message = "Select a transparent .webp or .png sprite sheet (8×9 V1 or 8×11 V2)."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, UTType(filenameExtension: "webp")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.loadSprite(from: url.path)
            if isMenuOpen { positionMenuPanel() }
        }
    }

    @objc private func pickSpriteFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose Codex Pets Package Folder"
        panel.message = "Select a folder containing pet.json and spritesheet.webp / spritesheet.png."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.loadSprite(from: url.path)
            if isMenuOpen { positionMenuPanel() }
        }
    }

    // MARK: - Status Bar Menu

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "Antigravity Pets")
            button.image?.isTemplate = true
        }
        statusItem.menu = buildStatusMenu()
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let toggleChatsItem = NSMenuItem(title: "Toggle Chat Menu", action: #selector(menuToggleChats), keyEquivalent: "")
        toggleChatsItem.target = self
        menu.addItem(toggleChatsItem)

        let toggleVisItem = NSMenuItem(title: isManuallyHidden ? "Show Pet" : "Hide Pet", action: #selector(menuToggleVisibility), keyEquivalent: "")
        toggleVisItem.target = self
        menu.addItem(toggleVisItem)

        menu.addItem(.separator())

        let spriteFileItem = NSMenuItem(title: "Choose Sprite Sheet (.webp/.png)…", action: #selector(pickSpriteFile), keyEquivalent: "")
        spriteFileItem.target = self
        menu.addItem(spriteFileItem)

        let spriteFolderItem = NSMenuItem(title: "Choose pet.json Folder…", action: #selector(pickSpriteFolder), keyEquivalent: "")
        spriteFolderItem.target = self
        menu.addItem(spriteFolderItem)

        let resetItem = NSMenuItem(title: "Reset to Built-in Astro Buddy", action: #selector(menuResetSprite), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let openFolderItem = NSMenuItem(title: "Open Sprites Folder", action: #selector(menuOpenSpritesFolder), keyEquivalent: "")
        openFolderItem.target = self
        menu.addItem(openFolderItem)

        menu.addItem(.separator())

        let sizeMenu = NSMenu()
        for scale in PetScale.allCases {
            let item = NSMenuItem(title: scale.displayName, action: #selector(menuSelectScale(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = scale.rawValue
            item.state = (settings.scale == scale) ? .on : .off
            sizeMenu.addItem(item)
        }
        let sizeRoot = NSMenuItem(title: "Pet Size", action: nil, keyEquivalent: "")
        sizeRoot.submenu = sizeMenu
        menu.addItem(sizeRoot)

        let autoHideItem = NSMenuItem(title: "Quit when Antigravity closes", action: #selector(menuToggleAutoHide), keyEquivalent: "")
        autoHideItem.target = self
        autoHideItem.state = settings.autoHideWhenAntigravityClosed ? .on : .off
        menu.addItem(autoHideItem)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh Chats", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let quitItem = NSMenuItem(title: "Quit Antigravity Pets", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func menuToggleChats() {
        isManuallyHidden = false
        updateVisibility()
        toggleMenu()
    }

    @objc private func menuToggleVisibility() {
        isManuallyHidden.toggle()
        updateVisibility()
    }

    @objc private func menuResetSprite() {
        viewModel.resetToBuiltIn()
    }

    @objc private func menuOpenSpritesFolder() {
        SpriteEngine.ensureSpritesDirectory()
        NSWorkspace.shared.open(SpriteEngine.spritesDirectory)
    }

    @objc private func menuSelectScale(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let scale = PetScale(rawValue: raw) else { return }
        settings.scale = scale
    }

    @objc private func menuToggleAutoHide() {
        settings.autoHideWhenAntigravityClosed.toggle()
    }

    @objc private func menuRefresh() {
        store.refresh()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

extension AppController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        statusItem.menu = buildStatusMenu()
    }
}
