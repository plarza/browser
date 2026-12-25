import AzaUI
import BrowserKit
import SwiftUI

/// Everything he can set, as data: AzaUI draws it, on the iPhone as a sheet and on the Mac in a tab at about://settings.
struct BrowserSettings: View {
    /// Where to open it: the names of the pages that lead there.
    var path: Binding<[String]> = .constant([])
    /// A page of the web, from History.
    var open: (URL) -> Void = { _ in }
    #if os(macOS)
    /// One of Browser's own pages, in a tab.
    let show: (InternalPage) -> Void
    #endif
    @Bindable private var preferences = Preferences.shared
    @Environment(Account.self) private var account

    var body: some View {
        AzaUI.SettingsPage(sync: status) {
            search
            tabs
            newTab
            privacy
            #if os(macOS)
            extensions
            #endif
        }
        .storage {
            kept
            if account.client != nil {
                for part in Records.Part.allCases {
                    Setting.toggle("Sync \(part.label.lowercased())", symbol: part.symbol, Binding { Records.shared.isOn(part) } set: { Records.shared.set(part, on: $0) })
                }
            }
        }
        .signsOut {}
        .opens(path)
    }

    // MARK: Search

    private var engine: SearchEngine? { SearchEngine.all.first { $0.template == preferences.settings.searchTemplate } }

    private var search: SettingGroup {
        SettingGroup("Search", symbol: "magnifyingglass", value: engine?.name ?? (preferences.settings.searchTemplate.isEmpty ? "None" : "Your own"), warns: problem != nil) {
            Setting.choice("Search engine", symbol: "magnifyingglass", $preferences.settings.searchTemplate, SearchEngine.all.map { Setting.Option($0.template, $0.name, picture: $0.picture) },
                           none: preferences.settings.searchTemplate.isEmpty ? "Choose" : "Your own")
                .words("google", "duckduckgo", "brave", "startpage", "kagi")
            Setting.text("Its address", $preferences.settings.searchTemplate, prompt: "https://example.com/search?q=%s", .address).symbol("link")
                .detail("%s stands for what you search for").problem(problem)
        }
    }

    /// An address nothing could be searched for with.
    private var problem: String? {
        let address = preferences.settings.searchTemplate
        return address.isEmpty || address.contains("%s") ? nil : "It needs %s where the words go"
    }

    // MARK: Tabs

    private var tabs: SettingGroup {
        SettingGroup("Tabs", symbol: "square.on.square", value: position(preferences.settings.newTabPosition)) {
            Setting.choice("New tabs open", symbol: "plus.square.on.square", $preferences.settings.newTabPosition, [.below, .top, .bottom], name: position)
        }
    }

    private func position(_ at: BrowserKit.Settings.TabPosition) -> String {
        switch at {
        case .below: "Next"
        case .top: "First"
        case .bottom: "Last"
        }
    }

    private func shows(_ page: BrowserKit.Settings.NewTabPage) -> String {
        switch page {
        case .image: "Picture"
        case .color: "Colour"
        case .blank: "Blank"
        }
    }

    private var newTab: SettingGroup {
        SettingGroup("New tab page", symbol: "photo", value: shows(preferences.settings.newTabPage)) {
            Setting.choice("Shows", symbol: "photo", $preferences.settings.newTabPage, [.image, .color, .blank], name: shows)
            if preferences.settings.newTabPage == .image {
                Setting.picture("Picture", symbol: "photo.on.rectangle", picture, standard: preferences.newTabImage == nil, pick: keep) { preferences.setNewTabImage(nil) }
            }
            if preferences.settings.newTabPage == .color {
                Setting.colour("Colour", Binding { String(preferences.settings.newTabColor.drop { $0 == "#" }) } set: { preferences.settings.newTabColor = "#" + $0 },
                               ["2E4B76", "1C1C1E", "3A5A40", "7A3B2E", "5B4B8A", "B08968"]).symbol("paintpalette")
            }
            #if os(macOS)
            Setting.toggle("Fill behind the sidebar", symbol: "sidebar.left", $preferences.settings.fill)
            if preferences.settings.fill, preferences.settings.newTabPage == .image {
                Setting.slider("Blur", symbol: "drop", $preferences.settings.fillBlur, in: 0 ... BrowserKit.Settings.fillMax, says: share)
            }
            if preferences.settings.fill {
                Setting.slider("Transparency", symbol: "square.on.square.dashed", $preferences.settings.fillTransparency, in: 0 ... BrowserKit.Settings.fillMax, says: share)
            }
            #endif
        }
    }

    private func share(_ of: Double) -> String { (of / BrowserKit.Settings.fillMax).formatted(.percent.precision(.fractionLength(0))) }

    /// The picture blank tabs show now.
    private var picture: Image? {
        _ = preferences.newTabImageVersion
        guard let path = preferences.newTabImageInUse?.path else { return nil }
        #if os(macOS)
        return NSImage(contentsOfFile: path).map(Image.init(nsImage:))
        #else
        return UIImage(contentsOfFile: path).map(Image.init(uiImage:))
        #endif
    }

    private func keep(_ data: Data) async throws {
        #if os(macOS)
        guard NSImage(data: data) != nil else { throw Refused("That isn’t a picture") }
        preferences.setNewTabImage(data)
        #else
        // Kept at most as large as a screen needs.
        guard let image = UIImage(data: data), let fitted = await image.byPreparingThumbnail(ofSize: image.size.fitting(2622)),
              let jpeg = fitted.jpegData(compressionQuality: 0.9) else { throw Refused("That isn’t a picture") }
        preferences.setNewTabImage(jpeg)
        #endif
    }

    // MARK: Privacy

    private var privacy: SettingGroup {
        let kept = preferences.settings.whitelist.count, blocker = Blocker.shared
        return SettingGroup("Privacy", symbol: "hand.raised", value: kept == 0 ? "No site kept" : kept == 1 ? "1 site kept" : "\(kept.formatted()) sites kept") {
            Setting.page("Keep cookies from", symbol: "lock", value: kept == 0 ? "None" : kept.formatted()) { cookies }.words("whitelist", "logins", "stay signed in")
            Setting.page("Filter lists", symbol: "line.3.horizontal.decrease", value: blocker.isRefreshing ? "Updating" : rules(blocker.ruleCount)) { filters }.words("ads", "blocking", "trackers")
        }
    }

    private func rules(_ count: Int) -> String { count == 1 ? "1 rule" : "\(count.formatted()) rules" }

    @SettingsBuilder private var cookies: [SettingGroup] {
        SettingGroup(note: "Every other site is forgotten when its tab goes. Taking a site off deletes its cookies and data.") {
            Setting.list("Keep cookies from", $preferences.settings.whitelist, prompt: "Add a site", kind: .address, clean: {
                guard let site = Whitelist.normalise([$0]).first else { throw Refused("That isn’t a site’s address") }
                return site
            }, about: { Setting.Entrant(picture: icon(of: $0)) }, asks: { Setting.Question("Remove \($0)?", "Its cookies and site data are deleted.", yes: "Remove") })
        }
    }

    private func icon(of site: String) -> Image? {
        guard let icon = URL(string: "https://\(site)").flatMap({ Favicons.shared.icon(for: $0) }) else { return nil }
        #if os(macOS)
        return Image(nsImage: icon)
        #else
        return Image(uiImage: icon)
        #endif
    }

    @SettingsBuilder private var filters: [SettingGroup] {
        let blocker = Blocker.shared
        SettingGroup(note: "The rules of every list are put together. New ones come each day, while nobody waits for this device.") {
            Setting.list("Filter lists", $preferences.settings.filterLists, prompt: "Add a list’s address", kind: .address, clean: {
                guard let url = URL(string: $0), url.scheme == "https", url.host() != nil else { throw Refused("It has to start with https://") }
                return $0
            }, about: { list in
                switch blocker.standing[list] {
                case .some(.some(let rules)): Setting.Entrant(detail: self.rules(rules))
                case .some(.none): Setting.Entrant(problem: "Couldn’t be fetched")
                case .none: Setting.Entrant()
                }
            })
        }
        SettingGroup {
            Setting.status("Rules", blocker.ruleCount.formatted())
            Setting.status("Updated", blocker.lastFetched?.formatted(.relative(presentation: .named)) ?? "Never")
            Setting.action("Update now") { await blocker.updateNow() }.problem(blocker.trouble)
            if preferences.settings.filterLists != BrowserKit.Settings.defaultFilterLists {
                Setting.action("Use the standard lists", asks: Setting.Question("Use the standard lists?", "Lists you added are taken off.", yes: "Use them")) {
                    preferences.settings.filterLists = BrowserKit.Settings.defaultFilterLists
                }
            }
        }
    }

    // MARK: The Mac's

    #if os(macOS)
    private var extensions: SettingGroup {
        let all = Extensions.shared
        return SettingGroup("Safari extensions", symbol: "puzzlepiece.extension", value: all.enabled.isEmpty ? "None on" : "\(all.enabled.count.formatted()) on", note: all.trouble) {
            for item in all.found {
                Setting.toggle(item.name, symbol: "puzzlepiece.extension", isOn: all.enabled.contains(item.id)) { await all.setEnabled(item.id, $0) }.id(item.id)
            }
            if all.found.isEmpty { Setting.status("None installed", symbol: "puzzlepiece.extension") }
        }
    }
    #endif

    // MARK: What's kept

    @SettingsBuilder private var kept: [Setting] {
        #if os(macOS)
        Setting.action("History", symbol: "clock") { show(.history) }.words("visited", "clear")
        Setting.action("Downloads", symbol: "arrow.down.circle") { show(.downloads) }
        Setting.action("Userscripts", symbol: "curlybraces") { show(.userscripts) }
        #else
        Setting.page("History", symbol: "clock") { HistoryScreen(open: open) }.words("visited", "clear")
        Setting.page("Downloads", symbol: "arrow.down.circle", value: Downloads.shared.items.isEmpty ? "None" : Downloads.shared.items.count.formatted()) { DownloadsScreen() }
        Setting.page("Userscripts", symbol: "curlybraces", value: Userscripts.shared.scripts.isEmpty ? "None" : Userscripts.shared.scripts.count.formatted()) { UserscriptsScreen() }
        #endif
    }

    private var status: SyncStatus {
        switch Records.shared.standing {
        case .well(let last): SyncStatus(.done(last))
        case .syncing: SyncStatus(.syncing)
        case .offline: SyncStatus(.offline)
        case .full: SyncStatus(.full)
        case .problem(let why): SyncStatus(.problem(why))
        }
    }
}

/// Why something typed or picked isn't kept, in words.
private struct Refused: LocalizedError {
    let errorDescription: String?
    init(_ why: String) { errorDescription = why }
}

/// The theme is AzaUI's to set; Browser's own settings carry it to his other devices. Kept for as long as it's held.
final class ThemeSync {
    private var following: [Observer] = []
    /// The theme last taken from the settings, or given to them.
    private var came = Appearance.shared.mode

    init() {
        let synced = { (mode: Appearance.Mode) in BrowserKit.Settings.Appearance(rawValue: mode.rawValue) ?? .dark }
        following = [
            Observer { [weak self] in
                let set = Preferences.shared.settings.appearance
                // OLED Dark is this Mac's own kind of dark: elsewhere it's dark.
                guard let self, synced(Appearance.shared.mode) != set else { return }
                let mode = Appearance.Mode(rawValue: set.rawValue) ?? .system
                came = mode
                Appearance.shared.mode = mode
            },
            Observer { [weak self] in
                // Only what he chose here: what came from the settings, coming back late, would undo the next change to them.
                let mode = Appearance.shared.mode
                guard let self, mode != came else { return }
                came = mode
                if Preferences.shared.settings.appearance != synced(mode) { Preferences.shared.settings.appearance = synced(mode) }
            },
        ]
        Appearance.shared.apply()
    }
}
