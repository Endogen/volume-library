import AppKit
import SwiftUI
import ServiceManagement
import VolumeCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var libraryWindow: NSWindow?
    private var unlockWindow: NSWindow?
    private var creationWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var polling: Task<Void, Never>?
    private var terminationApproved = false
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let appearance = UserDefaults.standard.string(forKey: "appearance") ?? "system"
        applyAppearance(appearance)
        configureMenu()
        installStatusItem()
        popover.behavior = .transient
        let panel = NSHostingController(rootView: MenuPanel(model: model, controller: self))
        panel.sizingOptions = .preferredContentSize
        popover.contentViewController = panel
        Task {
            if CommandLine.arguments.contains("--demo") { await model.setDemo(true) }
            else { await model.refresh() }
            if CommandLine.arguments.contains("--show-library") { showLibrary() }
            else if !UserDefaults.standard.bool(forKey: "hasLaunched") || CommandLine.arguments.contains("--show-menu") { showMenu() }
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            updateStatusIcon()
        }
        polling = Task {
            while !Task.isCancelled {
                // Each check verifies VeraCrypt's signature and launches it. Poll less while nothing is on screen.
                try? await Task.sleep(for: .seconds(isShowingInterface ? 10 : 30))
                guard !Task.isCancelled else { return }
                await model.refresh()
                updateStatusIcon()
            }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshState), name: name, object: nil)
        }
    }

    private var windows: [NSWindow] { [libraryWindow, unlockWindow, creationWindow, settingsWindow].compactMap { $0 } }
    private var isShowingInterface: Bool { popover.isShown || windows.contains(where: \.isVisible) }
    /// Keep the Dock icon only while it leads somewhere. Minimized windows live in the Dock too.
    private func updateActivationPolicy() {
        let needed = windows.contains { $0.isVisible || $0.isMiniaturized }
        NSApp.setActivationPolicy(needed ? .regular : .accessory)
    }

    func applyAppearance(_ preference: String) {
        let appearance: NSAppearance? = preference == "system" ? nil : NSAppearance(named: preference == "dark" ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        popover.appearance = appearance
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(toggleMenu)
        updateStatusIcon()
    }

    func updateStatusIcon() {
        let unknown = !model.state.isFresh && model.setupMessage != nil
        let symbol = unknown ? "exclamationmark.triangle" : model.mountedCount > 0 ? "externaldrive.fill" : "lock"
        let description = "Volume Library, \(model.statusSummary)"
        guard let button = statusItem?.button, button.toolTip != description else { return }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        button.image?.isTemplate = true
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    @objc private func toggleMenu() {
        if popover.isShown { popover.performClose(nil) } else { showMenu() }
    }
    func showMenu() {
        guard let button = statusItem?.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Task { await model.refresh(); updateStatusIcon() }
    }
    func closeMenu() { popover.performClose(nil) }

    @objc func showLibrary() {
        closeMenu()
        if libraryWindow == nil {
            libraryWindow = makeWindow(title: "Volume Library", root: LibraryView(model: model, controller: self),
                                       resizableFrom: NSSize(width: 720, height: 520))
            libraryWindow?.minSize = NSSize(width: 620, height: 420)
        }
        present(libraryWindow)
    }
    @objc func moveToMenuBar() {
        guard model.busyPath == nil else { return }
        libraryWindow?.orderOut(nil)
        settingsWindow?.orderOut(nil)
        creationWindow?.close()
        unlockWindow?.close()
        closeMenu()
        NSApp.setActivationPolicy(.accessory)
    }
    func showUnlock(_ volume: SavedVolume) {
        guard model.busyPath == nil else { return }
        closeMenu()
        model.unlockError = nil
        unlockWindow?.close()
        unlockWindow = makeWindow(title: "Unlock \(volume.name)",
                                  root: UnlockView(model: model, controller: self, volume: volume))
        unlockWindow?.identifier = NSUserInterfaceItemIdentifier("unlock")
        present(unlockWindow)
    }
    func finishUnlock() {
        unlockWindow?.close()
        updateStatusIcon()
    }
    @objc func showSettings() {
        closeMenu()
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "Settings", root: SettingsView(model: model, controller: self))
        }
        present(settingsWindow)
    }

    @objc func newVolume() {
        guard model.canCreate else { return }
        closeMenu()
        if creationWindow == nil {
            creationWindow = makeWindow(title: "New Volume", root: NewVolumeView(model: model, controller: self))
        }
        present(creationWindow)
    }

    func destinationForNewVolume() -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save New Volume"
        panel.nameFieldStringValue = "Untitled.hc"
        panel.canCreateDirectories = true
        panel.prompt = "Create"
        return panel.runModal() == .OK ? panel.url : nil
    }

    func closeCreation() { creationWindow?.close() }

    @objc func addVolume() { chooseVolume(replacing: nil) }
    func chooseVolume(replacing id: UUID?) {
        closeMenu()
        let picker = NSOpenPanel()
        picker.title = id == nil ? "Add an existing VeraCrypt container" : "Locate your container"
        picker.prompt = id == nil ? "Add Volume" : "Locate"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        guard picker.runModal() == .OK, let url = picker.url else {
            updateActivationPolicy()
            return
        }
        model.add(url, replacing: id)
        showLibrary()
    }
    func locateVeraCrypt() {
        guard model.busyPath == nil else { return }
        let picker = NSOpenPanel()
        picker.title = "Locate VeraCrypt.app"
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseDirectories = false
        picker.prompt = "Use VeraCrypt"
        if picker.runModal() == .OK, let url = picker.url {
            model.appPath = url.path
            Task { await model.reconnect(); updateStatusIcon() }
        }
    }
    func revealContainer(_ volume: SavedVolume) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: volume.path)])
    }
    func openVeraCrypt() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: model.appPath), configuration: .init())
    }
    func openDownloads() {
        if let url = URL(string: "https://veracrypt.io/en/Downloads.html") { NSWorkspace.shared.open(url) }
    }

    func confirmEjectAll() {
        closeMenu()
        let alert = NSAlert()
        let count = model.managedMounts.count
        alert.messageText = "Eject all managed volumes?"
        alert.informativeText = "\(volumeCount(count)) will be ejected. Volumes mounted outside this app are left alone."
        alert.addButton(withTitle: "Eject All")
        alert.addButton(withTitle: "Cancel")
        guard run(alert) == .alertFirstButtonReturn else { return }
        Task { _ = await model.ejectAll(); updateStatusIcon(); showMenu() }
    }
    func adopt(_ mount: Mount) {
        closeMenu()
        let alert = NSAlert()
        alert.messageText = "Manage this mounted volume?"
        alert.informativeText = "It will be included in Eject All and Eject and Quit for this session."
        alert.addButton(withTitle: "Manage Volume")
        alert.addButton(withTitle: "Cancel")
        if run(alert) == .alertFirstButtonReturn { model.adopt(mount) }
    }
    /// Menu bar apps are usually inactive, which would leave the alert behind other windows.
    private func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
    private func volumeCount(_ count: Int) -> String { count == 1 ? "1 volume" : "\(count) volumes" }

    func rename(_ volume: SavedVolume) {
        closeMenu()
        let alert = NSAlert()
        alert.messageText = "Rename volume"
        alert.informativeText = "Only the name in your library changes."
        let field = NSTextField(string: volume.name)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard run(alert) == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { model.update(volume.id) { $0.name = name } }
    }

    func remove(_ volume: SavedVolume) {
        closeMenu()
        let alert = NSAlert()
        alert.messageText = "Remove \(volume.name) from the library?"
        alert.informativeText = "The container and its files will stay exactly where they are."
        alert.addButton(withTitle: "Remove Reference")
        alert.addButton(withTitle: "Cancel")
        if run(alert) == .alertFirstButtonReturn { model.remove(volume.id) }
    }

    @objc private func refreshState() { Task { await model.refresh(); updateStatusIcon() } }
    @objc func requestQuit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationApproved { return .terminateNow }
        guard !quitting else { return .terminateCancel }
        guard model.busyPath == nil else {
            model.notice = "Wait for the current operation to finish before quitting."
            showLibrary()
            return .terminateCancel
        }
        if model.state.isFresh && model.mountedCount == 0 { return .terminateNow }
        closeMenu()
        // Status checks keep running behind the alert. Interpret its buttons by what was shown.
        let targets = model.managedMounts.count
        let mounted = model.mountedCount
        let alert = NSAlert()
        alert.messageText = model.state.isFresh ? "\(volumeCount(mounted)) \(mounted == 1 ? "is" : "are") still mounted" : "Mount status is unknown"
        alert.informativeText = "Quitting alone leaves mounted files accessible."
        if targets > 0 {
            alert.informativeText += targets == mounted ? " Eject and Quit locks them first."
                : " Eject and Quit applies only to the \(volumeCount(targets)) managed by this app."
            alert.addButton(withTitle: "Eject and Quit")
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Ejecting")
        let response = run(alert)
        let hasTargets = targets > 0
        if response == (hasTargets ? .alertThirdButtonReturn : .alertSecondButtonReturn) { return .terminateNow }
        if hasTargets && response == .alertFirstButtonReturn {
            quitting = true
            Task {
                if await model.ejectAll() { terminationApproved = true; NSApp.terminate(nil) }
                else { showLibrary() }
                quitting = false
            }
        }
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { polling?.cancel() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if popover.isShown { return false }
        showLibrary(); return false
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if (sender === unlockWindow || sender === creationWindow) && model.busyPath != nil { return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === creationWindow {
            window.contentViewController = nil
            creationWindow = nil
        } else if window === unlockWindow {
            window.contentViewController = nil
            unlockWindow = nil
        }
        // The window still counts as visible until this notification returns.
        DispatchQueue.main.async { self.updateActivationPolicy() }
    }

    /// Fixed windows follow their content's height. Pass a size for a window the user can resize.
    private func makeWindow<Content: View>(title: String, root: Content, resizableFrom size: NSSize? = nil) -> NSWindow {
        let host = NSHostingController(rootView: root)
        host.sizingOptions = size == nil ? .preferredContentSize : []
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable]
        if size != nil { window.styleMask.insert(.resizable) }
        // Size the window before centering it. SwiftUI would otherwise resize it after it appears.
        host.view.layoutSubtreeIfNeeded()
        window.setContentSize(size ?? host.view.fittingSize)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }
    private func present(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(newVolume): model.canCreate
        case #selector(moveToMenuBar), #selector(refreshState): model.busyPath == nil
        default: true
        }
    }
    private func configureMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Volume Library", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Volume Library", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Volume Library", action: #selector(requestQuit), keyEquivalent: "q")
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Volume…", action: #selector(newVolume), keyEquivalent: "n")
        file.addItem(withTitle: "Add Volume…", action: #selector(addVolume), keyEquivalent: "o")
        file.addItem(withTitle: "Open Volume Library", action: #selector(showLibrary), keyEquivalent: "1")
        file.addItem(withTitle: "Refresh Status", action: #selector(refreshState), keyEquivalent: "r")
        file.addItem(withTitle: "Move to Menu Bar", action: #selector(moveToMenuBar), keyEquivalent: "")
        let fileItem = NSMenuItem(); fileItem.submenu = file; main.addItem(fileItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem(); editItem.submenu = edit; main.addItem(editItem)
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowItem = NSMenuItem(); windowItem.submenu = window; main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }
}
