#if DEBUG
import AppKit
import BrowserKit

/// What reaches the window when another device changes something. The
/// syncing itself is tested in Libraries/core, between two devices and a
/// node; here the change is put where it would arrive, in the store.
extension SelfTest {
    var syncCases: [Case] {
        [
            Case("another device's changes") { await self.anotherDevicesChanges() },
            Case("open tab from the address field") { await self.openTabFromTheField() },
        ]
    }

    private func anotherDevicesChanges() async {
        Records.shared.follow()
        Preferences.shared.settings.searchTemplate = "https://here.example/?q=%s"
        let script = Userscripts.shared.create(), other = Userscripts.shared.create()
        await Records.shared.settled()

        Records.shared.elsewhere(setting: "searchTemplate", to: "\"https://there.example/?q=%s\"")
        await expect("another device's setting comes in", { Preferences.shared.settings.searchTemplate == "https://there.example/?q=%s" },
                     "template=\(Preferences.shared.settings.searchTemplate)")
        check("…and no other setting changes", Preferences.shared.settings.whitelist == SelfTest.settings(for: server).whitelist)

        // Changed here at the same moment: what was done last, here, stands.
        Records.shared.elsewhere(setting: "newTabColor", to: "\"#111111\"")
        Preferences.shared.settings.newTabColor = "#222222"
        await Records.shared.settled()
        try? await Task.sleep(for: .milliseconds(300))
        check("a setting changed here since stands", Preferences.shared.settings.newTabColor == "#222222", "color=\(Preferences.shared.settings.newTabColor)")

        Records.shared.elsewhere(tabs: "[{\"title\":\"Open There\",\"url\":\"https://other.example/open\"}]", of: "Their iPhone")
        await expect("another device's open tabs show", { Records.shared.devices.first?.tabs.first?.title == "Open There" },
                     "devices=\(Records.shared.devices.map(\.name))")
        Records.shared.elsewhere(value: "\"far\"", for: "from", of: other.id)
        await expect("a value a script stored elsewhere is here too", { Userscripts.shared.values(of: other.id)["from"] == "\"far\"" })
        Records.shared.elsewhere(removing: script.id)
        await expect("a script another device removed goes here too", { Userscripts.shared.script(script.id) == nil },
                     "scripts=\(Userscripts.shared.scripts.map(\.id))")
        check("…and only that one", Userscripts.shared.script(other.id) != nil)

        Records.shared.set(.tabs, on: false)
        await expect("with tabs off, no other device's tabs show", { Records.shared.devices.isEmpty && !Records.shared.isOn(.tabs) })
        Records.shared.set(.tabs, on: true)
        await expect("…and on again they do", { !Records.shared.devices.isEmpty })

        // A part kept off syncing works as before, and comes together again.
        Records.shared.set(.settings, on: false)
        Preferences.shared.settings.newTabColor = "#333333"
        await Records.shared.settled()
        Records.shared.set(.settings, on: true)
        await expect("settings changed while kept off syncing stand", { Records.shared.isOn(.settings) && Preferences.shared.settings.newTabColor == "#333333" })
    }

    /// Typing an open tab's name goes to it instead of loading it twice, and
    /// the new tab it was typed in goes.
    private func openTabFromTheField() async {
        let first = await open(server.url("/page/WebKit-Test-Page"))
        _ = await open(server.url("/page/two"))
        browser.newTab()
        await shown()
        let count = browser.tabs.count, field = shell.sidebar.addressField
        field.focus()
        await type("webkit")
        await expect("an open tab is offered first", {
            if case .tab(let tab)? = field.suggestions.all.first { tab === first } else { false }
        })
        fieldEditor?.doCommand(by: #selector(NSResponder.moveDown(_:)))
        fieldEditor?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await expect("Return goes to it, and the new tab goes", { browser.selected === first && browser.tabs.count == count - 1 },
                     "selected=\(browser.selected?.title ?? "nil") tabs=\(browser.tabs.count)")
    }
}
#endif
