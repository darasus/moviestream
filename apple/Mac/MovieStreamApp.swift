import SwiftUI

@main
@MainActor
final class MovieStreamApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let host = LibraryHost()
    private var window: NSWindow!
    private var status: NSStatusItem!
    private var quitting = false
    private var finished = false

    static func main() {
        let app = NSApplication.shared
        let delegate = MovieStreamApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        let root = MacRoot().environmentObject(host).environmentObject(host.model)
            .environmentObject(host.updater).preferredColorScheme(.dark)
        window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = "MovieStream"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.formUnion([.fullSizeContentView, .resizable, .miniaturizable])
        window.setContentSize(NSSize(width: 1120, height: 760))
        window.minSize = NSSize(width: 820, height: 520)
        window.center()
        window.setFrameAutosaveName("MovieStreamLibrary")
        window.isReleasedWhenClosed = false
        window.delegate = self
        host.player.report = { [weak self] error in self?.host.show(error) }
        installMenus()
        show()
        host.launch()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        host.visible = false
        sender.orderOut(nil)
        return false
    }

    func windowDidMiniaturize(_ notification: Notification) { host.visible = false }
    func windowDidDeminiaturize(_ notification: Notification) { host.visible = true }
    func applicationDidHide(_ notification: Notification) { host.visible = false }
    func applicationDidUnhide(_ notification: Notification) { host.visible = window.isVisible && !window.isMiniaturized }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if finished { return .terminateNow }
        // A quit may come from a main-actor task. Return to the event loop so
        // final progress writes and server shutdown can complete before exit.
        if !quitting {
            quitting = true
            Task {
                await host.quit()
                finished = true
                sender.terminate(nil)
            }
        }
        return .terminateCancel
    }

    private func installMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        let app = menu("MovieStream")
        app.delegate = self
        let file = menu("File")
        item(file, "Choose Movies Folder…", #selector(choose), "o")
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Edit")
        for (title, action, key) in [("Undo","undo:","z"), ("Redo","redo:","Z"), ("Cut","cut:","x"),
                                     ("Copy","copy:","c"), ("Paste","paste:","v"), ("Select All","selectAll:","a")] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        edit.addItem(.separator())
        item(edit, "Find Movie", #selector(findMovie), "f")
        let windows = menu("Window")
        item(windows, "Show MovieStream", #selector(show))
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Keep the full-color window mark intact while macOS tints its menu bar copy.
        if let icon = NSImage(named: "mark")?.copy() as? NSImage {
            icon.size = NSSize(width: 17, height: 17)
            icon.isTemplate = true
            icon.accessibilityDescription = "MovieStream"
            status.button?.image = icon
        } else {
            status.button?.image = NSImage(systemSymbolName: "play.rectangle.fill", accessibilityDescription: "MovieStream")
        }
        status.button?.toolTip = "MovieStream"
        status.menu = NSMenu()
        status.menu?.delegate = self
        menuNeedsUpdate(app)
    }

    @discardableResult
    private func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let tray = menu === status?.menu
        if tray { item(menu, "Show MovieStream", #selector(show)) }
        else { menu.addItem(withTitle: "About MovieStream", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "") }
        item(menu, "Settings…", #selector(settings), tray ? "" : ",")
        menu.addItem(.separator())
        if tray {
            item(menu, "Open in Browser", #selector(browser)).isEnabled = host.model.server != nil
            item(menu, host.running ? "Stop Sharing" : "Start Sharing", #selector(toggle))
                .isEnabled = host.busy == nil && host.folder != nil && (host.running || host.model.server == nil)
        } else {
            if host.updater.ready != nil { item(menu, "Restart to Update", #selector(restart)) }
            item(menu, "Check for Updates…", #selector(check))
            item(menu, "Check for Updates Automatically", #selector(automatic)).state = host.preferences.auto_update ? .on : .off
            menu.addItem(.separator())
            menu.addItem(withTitle: "Hide MovieStream", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        }
        menu.addItem(.separator())
        item(menu, "Quit MovieStream", #selector(quit), tray ? "" : "q")
    }

    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        host.visible = true
    }
    @objc private func settings() { show(); host.settings = true }
    @objc private func browser() { host.openBrowser() }
    @objc private func choose() { show(); if host.busy == nil { host.chooseFolder() } }
    @objc private func toggle() {
        if host.running { Task { await host.stop() } } else { host.start() }
    }
    @objc private func findMovie() {
        show()
        host.settings = false
        DispatchQueue.main.async { self.host.find += 1 }
    }
    @objc private func check() { settings(); host.updater.check() }
    @objc private func automatic() { host.toggleUpdates() }
    @objc private func restart() { host.updater.restart() }
    @objc private func quit() { NSApp.terminate(nil) }
}
