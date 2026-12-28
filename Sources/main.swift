import AppKit

final class FeatherApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var player: PlayerView!
    private var pendingFiles: [URL] = []
    private var openRequest: DispatchWorkItem?
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: iconURL)
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "feather"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.minSize = NSSize(width: 560, height: 320)
        window.collectionBehavior = .fullScreenPrimary
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(type)?.isHidden = true }
        let plugins = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/plugins").path
        player = PlayerView(frame: NSRect(x: 0, y: 0, width: 960, height: 540), pluginDirectory: plugins)
        player.onOpen = { [weak self] in self?.openPanel() }
        window.contentView = player
        configureMenus()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        pendingFiles += CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) }
        flushOpenRequest()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        pendingFiles += filenames.map { URL(fileURLWithPath: $0) }
        openRequest?.cancel()
        let request = DispatchWorkItem { [weak self] in self?.flushOpenRequest() }
        openRequest = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: request)
        sender.reply(toOpenOrPrint: .success)
    }

    private func flushOpenRequest() {
        guard player != nil, !pendingFiles.isEmpty else { return }
        player.open(pendingFiles)
        pendingFiles.removeAll()
    }

    @objc private func openPanel() {
        let panel = NSOpenPanel()
        panel.title = "open media"
        panel.prompt = "open"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = MediaFiles.contentTypes
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.player.open(panel.urls) }
        }
        if let content = panel.contentView { FeatherAppearance.apply(to: content) }
    }

    private func configureMenus() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "feather")
        appMenu.addItem(withTitle: "about feather", action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "settings…", action: #selector(PlayerView.showSettings), keyEquivalent: ",").target = player
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "hide feather", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "quit feather", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "file")
        fileMenu.addItem(withTitle: "open…", action: #selector(openPanel), keyEquivalent: "o").target = self
        fileMenu.addItem(withTitle: "close current media", action: #selector(PlayerView.closeCurrentMedia), keyEquivalent: "").target = player
        fileMenu.addItem(withTitle: "close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        menu.addItem(fileItem)
        let playbackItem = NSMenuItem()
        let playbackMenu = NSMenu(title: "playback")
        for (title, action) in [("play / pause", #selector(PlayerView.togglePlayback)), ("back 5 seconds", #selector(PlayerView.backFiveSeconds)), ("forward 5 seconds", #selector(PlayerView.forwardFiveSeconds)), ("previous file", #selector(PlayerView.previousFile)), ("next file", #selector(PlayerView.nextFile)), ("mute / unmute", #selector(PlayerView.toggleMute)), ("full screen", #selector(PlayerView.toggleFullscreen))] {
            playbackMenu.addItem(withTitle: title, action: action, keyEquivalent: "").target = player
        }
        playbackItem.submenu = playbackMenu
        menu.addItem(playbackItem)
        for item in [menu, appMenu, fileMenu, playbackMenu] { item.font = FeatherAppearance.font(13) }
        NSApp.mainMenu = menu
    }

    @objc private func showAbout() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let alert = NSAlert()
        alert.messageText = "feather"
        alert.informativeText = "version \(version)\nnative playback · avfoundation\nfallback · libvlc / videolan.org"
        alert.addButton(withTitle: "close")
        if let content = alert.window.contentView { FeatherAppearance.apply(to: content) }
        alert.beginSheetModal(for: window)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        guard player != nil else { return .terminateNow }
        player.engine.shutDown { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

let application = NSApplication.shared
let delegate = FeatherApplication()
application.setActivationPolicy(.regular)
application.delegate = delegate
application.run()
