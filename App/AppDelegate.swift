import AppKit
import BrowserKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The one window and everything in it.
    private(set) var shell: BrowserWindowController?
    private var theme: ThemeSync?
    /// Links and files another app sent before the window was up.
    private var waiting: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        theme = ThemeSync()
        #if DEBUG
        Tooling.prepare()
        Film.prepare()
        #endif
        Blocker.shared.start()
        Userscripts.shared.start()
        let shell = BrowserWindowController()
        self.shell = shell
        NSApp.mainMenu = Menus.build(app: self, commands: shell.commands)
        Extensions.shared.windowOpened()
        Extensions.shared.start()
        #if DEBUG
        SelfTest.start(shell)
        Probe.run(shell)
        Bench.run(shell.browser)
        BenchWindow.run(shell)
        #endif
        shell.browser.restore()
        waiting.forEach(shell.open)
        waiting = []
        #if DEBUG
        Screenshot.run(shell)
        // Tooling runs behind whatever is in front, and never takes focus,
        // nor syncs with an account.
        if OutOfTheWay.enabled {
            OutOfTheWay.place(shell)
            Film.run(shell)
            return
        }
        #endif
        AccountSync.shared.start()
        shell.showWindow(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Back in front: an account that couldn't be reached is tried again.
    func applicationDidBecomeActive(_ notification: Notification) {
        AccountSync.shared.resume()
    }

    /// Left for another app: the page showing is kept as it looks.
    func applicationDidResignActive(_ notification: Notification) {
        guard let shell, let tab = shell.browser.selected else { return }
        shell.swipes.pictures.keep(tab)
    }

    func applicationWillTerminate(_ notification: Notification) {
        shell?.browser.save()
        Userscripts.shared.flush()
        Records.shared.flush()
    }

    /// Links, and the pages Finder opens with Browser, from other apps.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "http" || url.scheme == "https" || url.isFileURL {
            if let shell { shell.open(url) } else { waiting.append(url) }
        }
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Browser",
            .credits: NSAttributedString(
                string: "Uses macOS WebKit.",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            ),
        ])
    }
}
