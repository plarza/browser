# Browser

Browser is a macOS browser with isolated tab identities and system WebKit privacy protections. The UI is kept deliberately plain, just enough to use it as a browser.

## Shape

```
BrowserKit/  Swift framework, shared by the Mac and the iPhone: tabs, sessions, wipe, blocking,
             bangs, policy. Every rule below lives here or in the system WebKit configuration.
             Its API has no switches that weaken them. It also holds the tabs themselves (which
             are open, which is showing, what closing and reopening do), so a shell only draws.
Libraries/   the Rust core (history, what syncs, bringing over an older version's files) and the aza
             libraries, built into one Swift package
App/         the Mac's thin AppKit shell: window, vertical tabs, address field, settings
iOS/         the iPhone's shell (see iPhone)
Tests/       the end-to-end self-test, compiled into the Mac's debug builds
release/     build, sign, notarize, publish to Forgejo
```

- Apple Silicon only, on the current macOS.
- The app uses the system WebKit and JavaScriptCore. Engine updates follow the operating system.

## Tabs

- Tabs run down the left, in a vertical list, in a pure white sidebar, flush with the page and with no dividing line, whose edge drags (200–420 pt). The page fills the rest of the window. Every launch opens the window filling the screen, short of the menu bar and Dock, not in full screen. There are no pinned tabs, no back/forward buttons and no New Tab button: ⌘T, ⌘[ and ⌘] do those, and a two-finger swipe goes back or forward.
- The page area shows the selected tab's page and nothing else. No tab ever shows another tab's page, or a picture of one: showing a tab takes everything else out of the page area, and a blank tab shows only the new tab page.
- Each tab is a separate identity, with its own web process and its own network session. The session holds the tab's cookies, localStorage, sessionStorage, IndexedDB, Cache API, service workers, HTTP cache, HSTS, TLS session cache, connection pool and DNS cache.
- **Wipe.** Every reload, every typed address, and every top-level navigation to another site throws the whole session away and starts the next load in a brand-new one, in a new web process. Links, back and forward, and redirects initiated by the page that stay on the site showing (the same registrable domain, by the public suffix list: `github.com` to `gist.github.com`, not `a.github.io` to `b.github.io`) keep the session and the web view, so they load with its cache and connections. Going to another site and coming back starts afresh. A page reloading itself with no click or key (a check that sets a cookie and reloads, as Google's search does) is the same visit and keeps its session; a reload you ask for wipes it. Logins do not survive a reload. The page showing stays up, frozen, until the next one has drawn (or three seconds after it commits), as Safari keeps a page up, so a wipe never flashes blank. WebKit keeps a web process started ahead of time, so a wipe doesn't wait for one.
- **Persist** (⌘I, or right-click › Persist Tab). The tab keeps its session through reloads and navigation. The tab turns a soft sky blue while it is on. Persist belongs to the tab, not the site. Turning it on moves the tab into a jar of its own on disk, taking its cookies and the current page's storage with it, so the tab and its session survive quitting Browser. Closing the tab, or turning Persist off, deletes that jar; jars nothing refers to are deleted at launch. Closing a Persist tab yourself (⌘W, its ✕, its menu, middle-click) asks first; a page or extension closing it doesn't.
- **Popups.** A `window.open` popup, such as an OAuth or 3-D Secure window, shares its opener's session and dies with it. Links opened in a new tab (⌘-click, middle-click) start fresh.
- **Closing a tab** destroys its session. Quitting the app destroys every session.
- **Sleep.** A tab not shown for five minutes, or every tab not shown when the system runs short of memory, gives up its web process and keeps its address, its place and a small picture of the page, in memory only; showing it again shows the picture at once and loads the address under it. A tab with a popup, a page playing sound, the camera or microphone on, or a load under way stays awake. A tab has no web view until it has something to load, so a hundred tabs come back at launch for next to nothing. Web processes start with their first load, not with their web view.
- **Typing goes to open tabs too.** What's typed in the address field offers up to two open tabs first, marked Open Tab, whose title or address has a word starting with each word typed. Going to one from a new tab closes the new tab.

## Whitelist

- Settings holds a list of domains, meant for your self-hosted sites. A whitelisted domain and its subdomains get one jar on disk (encrypted at rest by FileVault), shared by every tab, that survives refresh, close and quit. The jar holds both cookies and site storage.

## Fingerprinting

Browser uses Safari's user agent and WebKit's existing privacy protections. Fingerprint noise is managed by WebKit; wiping a tab clears its website data, with no guarantee that every fingerprint surface changes. Browser does not patch page prototypes to disguise browser APIs.

- **Protections:** baseline protections, fingerprinting protections and link-decoration filtering are enabled through WebKit's private webpage-policy API on every navigation. Browser does not force a hardware concurrency value or the separate script-tracking privacy policy.
- **User agent:** Safari's for this macOS version.
- **Language and time zone:** the app requests en-US and sets UTC for its WebKit process pool.
- **Screen, fonts, canvas, audio and WebGL:** WebKit's own behavior and fingerprinting mitigations apply.
- **JavaScript engine.** JavaScript and WebAssembly use JavaScriptCore's normal JIT policy. There is no Browser setting to disable it.
- **WebRTC.** WebKit's default behavior applies, including its candidate filtering. Browser does not force TURN relays.
- **Media devices.** WebKit's default applies: no labels and no IDs until permission is granted.

## Network

- No proxy or Tor is built in. The user brings their own VPN. Browser does not enable WebKit's enhanced network privacy (iCloud Private Relay); traffic follows the system network configuration.
- **HTTPS-only.** Every load is upgraded to HTTPS, except to this Mac itself (`localhost`, `127.0.0.1`, `::1`), which never leaves the machine. If the upgrade fails, an interstitial offers to continue over HTTP for that one load in that tab.
- **Third-party cookies** are never allowed. Referer is trimmed to the origin when the request crosses sites.
- **Tracking parameters** (`utm_*`, `fbclid`, `gclid`, `mc_eid` and similar) are stripped from every navigation.
- **Content blocking** happens in the engine, through WebKit content rule lists compiled from filter lists (split into lists of at most 150,000 rules, WebKit's limit). The defaults are uBO filters, EasyList, EasyPrivacy, Peter Lowe's list, URLhaus and AdGuard Cookie Notices. The lists are fetched once a day, and their URLs can be edited in Settings. Lists whose text hasn't changed since the last compile aren't compiled again; each compiled list is named by a hash of what it was compiled from, so WebKit's store keeps it until its source changes. Element-hiding (cosmetic) rules are applied too. A site's hides are matched against the address of each page or frame from that site, as uBlock Origin matches them, so WebKit skips them for every other page and every subresource instead of checking tens of thousands of rules on each request.
- **Scriptlets.** The lists' `+js(…)` rules run too, from Browser's own library of uBlock Origin's scriptlets (`set-constant`, `json-prune`, the fetch and XHR response editors, `abort-on-property-read` and the rest): what blocking a request can't do, such as taking YouTube's ads out of its player data, which comes from the same servers as its videos. As each frame's navigation is decided, the scriptlets for that host are worked out in the app, and only those go into the page, in its own world, before any of its scripts; a site no rule names runs none. They are something a page can notice. `trusted-` scriptlets, which can run any code, run only from uBlock Origin's own lists, as in uBlock Origin. Scriptlets that reload the page to set a cookie are left out, since a reload wipes it.

## JavaScript

- JavaScript is on everywhere. **JIT is on** for JavaScript and WebAssembly on macOS. It has no setting.

## Permissions

- Location, notifications, MIDI, USB, serial, HID, Bluetooth, sensors, clipboard reads and persistent storage are always denied.
- Camera and microphone ask every time, and the answer is never remembered.

## Address field and search

- One field takes both URLs and search terms. Browser has **no default search engine**: until you set one in Settings, plain words show "No search engine set".
- **Bangs** (`!g`, `!w`, `!gh` and so on) come from Browser's own table, compiled into the app and matched locally. Nothing is fetched for them. A bang works whether or not a search engine is set.

## Remembered on disk

- **History:** each page's address, title, visit count, when it was last visited and its frecency, with no icons or page contents. Frecency works as Firefox's does: each visit adds its weight (2 typed or picked in the address field, 1 a link, ¼ a reload, a tab reopened at launch, or a page that sent itself on by script) and the total halves every 30 days. History also keeps what was typed before picking a page from the list under the address field; each pick counts more, up to a limit, and fades by 2.5% a day, gone after about 90 days unused. All of it is read into memory at launch, so the address field answers inside the keystroke: inline completion of a visited site's name (the most frecent), and a list of matching pages underneath, with pages picked before for what's typed first (at most half the list), then the rest by where the words match plus frecency. ↓ in an empty new tab lists the sites it's likeliest to go to at this hour. And **about://history** (⌘H): a page of its own, opened in a new tab, under days, that searches every word across addresses and titles, removes entries one at a time, or clears everything. Removing a page or clearing History removes its picks too, and nothing of it is left in the store's files; a record's ID is a hash of its address, so what's left to stop an old device bringing it back doesn't name it. Like about://settings and about://help, it is a native view in the tab, not a web page.
- **Open tabs:** URLs, and for a Persist tab the id of its jar. They come back on the next launch: a Persist tab in its jar, every other tab in a fresh session. Until first shown, a reopened tab has the title it was left with.
- **Whitelist jars**, as described under Whitelist.
- **Extension data.** Extensions' own storage, such as the Bitwarden vault, is kept.
- **Userscripts:** each script's source, the @require and @resource files it fetched when installed, its switch, and the values it stored with GM_setValue.
- Settings.
- All of these are in one store, `Records` in Browser's folder. A part of it kept off syncing on this device is in `Apart`.
- **Favicons** are read from the page's own `<link rel=icon>` through WebKit's isolated client world (invisible to the page) and fetched with no cookies. An icon is kept on disk, under a hashed name, only for a site already in History or on the whitelist, so it records nothing those don't. Removing a site from History removes its icon; clearing History clears them all. A kept icon is never fetched again.
- **Downloads:** each file's name, where it was saved, its size and the site it came from, for about://downloads, until Clear Downloads.
- Nothing else is written: no cache.

## Extensions

- Only Safari web extensions run: Browser finds them inside the apps in /Applications and ~/Applications and loads them, unmodified, on WebKit's WKWebExtension engine. Settings lists them with a switch each. Their pages load from `safari-web-extension://`, as in Safari, at an address fixed per extension, so what they store survives a relaunch. Each extension's id is Safari's, the bundle id with its signing team (`me.proton.pass.catalyst.safari-extension (2SB5Z68H26)`), because sites that message an extension (`externally_connectable`, as Proton's sign-in does) address it by that id. Bitwarden is the expected password manager. Browser has no built-in password store.
- Extension content scripts can change pages in ways that are visible, so turning an extension on is a fingerprinting trade-off the user chooses to make. Enabled extensions can access Browser’s ephemeral tabs within their requested site permissions.
- Extension buttons can be dragged into a new order, which is saved. Popups fit their contents, with an opaque background unless the extension supplies its own.

## Userscripts

- Browser runs userscripts itself, written for Violentmonkey: its metadata block (`@match`, `@include` with globs, `.tld` and `/regular expressions/`, `@exclude`, `@exclude-match`, `@require`, `@resource`, `@grant`, `@run-at` start, body, end and idle, `@noframes`, `@inject-into`, `@top-level-await`, `@updateURL`, `@downloadURL`), and its APIs in both spellings, `GM_*` and `GM.*`: values (one at a time and many, with change listeners that hear other tabs), resources, `addStyle`, `addElement`, `xmlHttpRequest`, `download`, `openInTab` (with `close()` and `onclose`), `registerMenuCommand`, `notification` (with `onclick`, `ondone`, `image`, `tag`, `timeout` and `remove()`, as macOS notifications Browser asks permission for the first time a script sends one), `setClipboard`, `log`, the `window.close` and `window.focus` grants (the script's own `window`, which closes or brings forward its tab, the page's own staying as it was), `GM_info` (which says Violentmonkey) and `unsafeWindow`. A script with no @match or @include runs everywhere, as in Violentmonkey.
- **@unwrap** scripts run as written, at the page's top level, with no GM APIs: what they declare is the page's. Since such a script can't check the address itself, its copy for the top frame is decided again at every top-frame navigation; in frames it runs in a function of its own.
- **Where they run.** As with the scriptlets, the scripts for an address are worked out in the app as each frame's navigation is decided, and only those go into the page, before any of its scripts; a script then waits for its @run-at. A site no script names runs none. A script runs in the page's world (Violentmonkey's page mode), or in a world of Browser's own with `@inject-into content`. Each is a function of its own: what it declares stays out of the page.
- **The bridge.** The GM APIs reach the app through one message handler, there only where a script runs. Every message carries a secret made at launch that only the scripts hold, where the page's code can't reach it; a message without it does nothing. A script gets only the APIs it @grants, and the app checks the grant again.
- **Requests.** `GM_xmlhttpRequest` goes from the app, so it isn't held to CORS, with Safari's user agent and the tab's own cookies (none with `anonymous`); cookies it is sent go back into the tab's jar. Its events come as they happen: readyState 2 with the headers, then progress as the body arrives (at most every 50 ms), then the load; `redirect` (`follow`, `manual`, `error`) is honoured. It is HTTPS-only, as every load is, except to this Mac.
- **Downloads.** `GM_download` goes through Browser's own downloads (the save panel, about://downloads), suggesting the name the script gives, with `onprogress`, `onload`, `onerror`, `onabort` and `abort()`.
- **Installing.** A `.user.js` file the tab shows as text, from a link or a path, gets a bar along the top of the page with the script's name, version and sites and Install (Update or Reinstall when a script with the same @name and @namespace is installed; it keeps that one's values and switch). Installing fetches its @require and @resource files, so it never fetches them as it runs. A script JavaScriptCore can't parse isn't installed or saved, and says why.
- **about://userscripts** (Browser › Userscripts): the scripts down the left, each with its name, its sites and a switch; the one picked on the right, as code, with JavaScript's colours and the find bar. ⌘S saves while the editor has the keyboard (elsewhere ⌘S still hides the sidebar). New, Revert and Remove (which asks). **Import…** takes Violentmonkey's backup (its exported .zip: each script, its switch, whether it updates, and its values, in either of Violentmonkey's value formats) or .user.js files; each script's @require and @resource files are fetched again. A change reaches a page at its next load: nothing reloads, since a reload wipes.
- **The userscripts' button** sits after the extensions' buttons while any script is installed, with the number that ran on the page showing. Its menu lists the scripts for that page, on or off, with a checkmark to switch each, and the menu commands of those running.
- **Updates.** Once a day, with the filter lists, each script not edited in Browser checks its @updateURL, @downloadURL or where it came from, and installs itself again when @version went up.
- Scripts run on ephemeral tabs as on any other, and their values survive the wipe and quitting: a script that writes values can carry something from one identity to the next. Turning on a script is the user's choice, as with extensions.

## Mouse and trackpad

- The mouse's back and forward buttons, and two-finger swipes, go through Browser's own back and forward lists, the same as ⌘[ and ⌘]. As in Safari, a swipe back slides the page off to the right with the fingers, a picture of the page before coming out from under it; forward slides the page after in over it. Pictures of the last few pages are kept in memory only, never on disk. A swipe belongs to the tab it started in: changing tabs, or a second swipe starting, ends it in place, and it follows the fingers off the page so its end is never lost. A closed tab's pictures go with it.
- Middle-clicking a link opens it in a fresh tab. Hovering a tab reveals an x to close it.

## Downloads

- Every download opens the save panel at `~/Downloads`. Cancelling one asks first, then deletes the partial file and takes it off the sidebar; about://downloads lists it as Cancelled. Files keep their quarantine flag.
- This session's downloads sit at the foot of the sidebar in the tabs' row style, newest first, each row's background filling as it downloads, its total size on the right. Hovering a download in progress turns the size into an x that cancels it; a finished one has a minus that takes it off, and goes by itself after a minute. Clicking a finished one shows it in Finder.
- Browser's own pages (about://history, downloads, settings, userscripts, help) show the logo in grey as their icon.
- **about://downloads** (⌘J) lists every download until it is cleared.

## Settings (the whole list)

Settings is a page, **about://settings** (⌘,), with: where new tabs open (below the current tab, at the top, or at the bottom); what a blank tab shows (a picture, the default or one chosen in Finder; a colour; or blank, the desktop frosted through the window), and whether that fills the whole window behind a frosted sidebar, with sliders for the sidebar's blur and transparency that apply as they move;

1. Sync: Sign in with aza, then Tabs, History, Settings and Userscripts, each on or off for this device
2. Search engine (URL template)
3. Cookie whitelist (domains)
4. Filter list URLs
5. Extensions

## Sync

Signing in with aza (from Settings only; Browser never asks) syncs through the person's aza node, encrypted so only their devices read it. The app ID is `browser.aza.network`; its server there only hands a Mac its sign-in, since a Mac has no aza app and signs in by scanning a QR code with the phone's. Changes go as they're made and come in as they happen, over one quiet connection:

- **Tabs**: each device's open tabs and its name. The other devices' show at the top of History. A device not heard from in 30 days is left out.
- **History**: every page, what was typed before picking each, and the sites gone to on purpose. Visits on two devices add up. A page removed, or History cleared, goes on every device.
- **Settings**: each by itself, and the new tab picture. The later change stands.
- **Userscripts**: each script, what it requires and each value it stored. The later change stands.

A part turned off stays as it is on this device and goes on by itself; turned on again, what changed here meanwhile joins what changed elsewhere. Signed in to another account, everything here goes along to it.

Downloads stay on the device that saved them, and so do whitelisted sites' cookies and storage: WebKit can't move a site's storage. Signing out leaves everything here.

## Keyboard

Listed at about://help (⇧⌘/), read from the menus. In every dialog, Return confirms and Escape cancels.

## Builds and updates

- **System engine.** Every build links directly to macOS WebKit. The app contains one executable and its resources.

- **Source.** The repository is `aza/browser` on `git.aza.network` (Forgejo), mirrored publicly to `github.com/plarza/browser` by a Forgejo push mirror on every push (an SSH deploy key, so Forgejo holds no GitHub token); push to Forgejo only. A `forgejo-runner` in host mode runs on this Mac with the label `macos-arm64`.
- **Releases.** Pushing a tag builds the app, signs it with the Developer ID, notarizes them, and uploads the DMG to Forgejo Releases.
- **Updates** are manual: install the new DMG from the release. Browser never checks for updates itself.
- **Telemetry.** None. The only requests Browser makes on its own are the daily filter-list fetch and, with it, installed userscripts' update checks, and, once signed in with aza, sync with the person's aza node.

Appearance in Settings offers Light, Dark and System. System is the default and follows macOS, including changes while Browser is open. Browser’s internal pages use the grey logo glyph with no background.

## Known gaps

System WebKit does not give Browser control over fingerprint noise lifetimes. WebGL results, fonts, speech voices and media device kinds may remain recognisable across identity wipes. Storage isolation does not guarantee anonymity against fingerprinting.

## iPhone

The iPhone app is `iOS/`, a shell of its own on top of BrowserKit, which compiles for iOS (UIKit where AppKit differs). Every Tabs, Whitelist, Network, Permissions, Address and History rule above holds. What follows is what differs from the Mac, and what was learned building it.

### The app

- Called Browser, bundle id `network.aza.browser`, team `H5A6B4L9W8`, iPhone only, portrait only, iOS 27 and later. Icon from `release/Browser.icon`; the default new tab picture is `release/morning.webp`; search engine icons are in `release/engines`.
- Animations run at up to 120 Hz (`CADisableMinimumFrameDurationOnPhone`).
- Camera and microphone ask every time: "A website asked for the camera. Browser asks you each time." (and the same for the microphone). Saving an image from a page asks for photo library add access.
- Downloads go to `Downloads` in Browser's own folder in the Files app (file sharing on, opened in place). A name already taken gets " 2", " 3" and so on before its extension. Starting one says "Downloading <name>".
- `ITSAppUsesNonExemptEncryption` is NO.
- Only the system's WebKit runs on iOS outside the EU and Japan. Safari extensions belong to other apps and are out of reach, so there are none. Browser uses WebKit's private API, so it is never sent to the App Store; it goes out through TestFlight, to internal testers only.
- `mise run build:iphone` builds for the simulator; `mise run testflight` archives a Release build with a build number higher than the last (the UTC time, `YYYYMMDDHHMM`) and uploads it with the App Store Connect key in `ASC_KEY_ID` and `ASC_ISSUER_ID` (the key at `~/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8`).
- Before WebKit starts a process, the app sets `AppleLanguages` to `en-US` and `AppleLocale` to `en_US` in its own defaults, so every web process reports en-US. BrowserKit's configuration already sets UTC.
- Open tabs are saved whenever the app leaves the foreground, and come back at launch as on the Mac. http and https links from other apps open in a new tab. iOS sends such links only to the default browser, which an app can be only with Apple's default-browser entitlement (`com.apple.developer.web-browser`); Browser doesn't have it, so until it does, none arrive.

### Look

- Liquid Glass throughout. Behind the grid and the cards, Arc's and Safari's soft lavender: light, a diagonal of `#E8E6F7`, `#DBDBF0`, `#EBE3ED`; dark, `#1F1F2B` to `#141419`.
- Persist is the Mac's blue, `#5C99FF`: a ring on a Persist tab's address bar and on its card.
- A frost behind the clock fades into the page, so text scrolling up never runs into the clock.
- Short messages ("No search engine set. Add one in Settings.") drop in as a glass capsule along the top and go by themselves.
- Appearance (Light, Dark, System) applies to the whole app.

### Bar

- Along the bottom, over the page: Arc's stack of tabs, the address bar (the site's name, without `www.`; Browser's own pages by name), and New Tab.
- **The stack.** Small pictures of the tabs, slightly turned: the tab to the left of the one showing at the back, the one showing in front. A swipe between tabs deals them along with the finger. Tapping it opens the grid.
- Scrolling down the page shrinks the bar to the site's name alone; scrolling back up, reaching the top, or tapping it brings it back.
- A thin line along the address bar's bottom edge shows loading.
- Long press on the address bar: Persist (not for a popup), Reload, Copy Link, Find on Page (the system's find bar), Share.
- Dragging the address bar sideways pulls the next or previous tab in beside the page, 12 pt apart, as in Safari. The address changes as the swipe passes halfway. Letting go past a third of the way (counting the flick) moves to that tab; at the first or last tab the page only gives a little.
- Dragging it up shrinks the page into its card in the grid, under the finger (about 320 pt takes it all the way). Letting go finishes or springs back at the finger's speed.

### Pages

- Back and forward are swipes from the screen's left and right edges, as in Safari. Going back, the page follows the finger off to the right, with a shadow, and the page before comes out from under it, moving a third as far. Going forward, the page after slides in over it. Letting go past a third of the way (counting the flick) finishes; the picture stays until the real page draws (see `Tab.view.hold`). Pull down to reload. Both are buttons under the address too.
- The page fills the screen and scrolls under the clock and the bar. WebKit is told what they cover, so a page's top starts below the clock and its end scrolls clear of the bar.
- Browser's own pages (History, Downloads, Settings, Help) show in the tab as native screens. History's search field is at the top: along the bottom, the bar would cover it.
- A tab with nowhere to go shows the new tab page: the picture, colour or blank chosen in Settings.
- A page's alert, confirm and prompt are system alerts. The file picker is WebKit's own.

### Address sheet

- Tapping the address bar (or New Tab) brings up a glass sheet from the bottom. What's behind steps back into a card above it: scaled to 92% from its top, 36 pt down, its corners rounded. Tapping the card, or pulling the sheet down, puts it away.
- At the top of the sheet, the field, already focused, with the address selected to type over (New Tab: empty). For a page, under it: Back, Forward, Reload, Find, Share and Copy, until something is typed. Under it, pages from History (BrowserKit's completion, looked up as you type). If what's typed isn't an address, a last row searches for it. Nothing is fetched while typing. The list scrolls clear of the keyboard; the keyboard covers whatever is under it, and nothing moves out of its way.
- Typing more fills in the rest of the most frecent site, selected, as Safari does; deleting never fills back in. Picking a page tells History what was typed.
- New Tab opens no tab until you go somewhere, so there are no blank tabs. What steps back behind the sheet becomes the new tab page (its picture or colour), and before anything is typed the list holds the sites you're likeliest to go to: frecency, lifted by where you go at this hour on this kind of day and from the site showing, leaving out sites already open.
- The sheet sits on the keyboard, showing the field and three and a half rows above it; the card above shows the rest.

### Tab grid

- Two columns of cards, in the order of the tabs: each a picture of the page, its favicon and title underneath (a tab never shown since launch: its icon and host instead), and an ✕ in its corner. Swiping a card sideways closes it. Long press: Persist, Close Tab. Cards fade out under the clock. Opening the grid scrolls it to the selected card.
- The tab you came from has a ring, clear of its picture. ↶ in the bar brings back a closed tab, and is there only when there is one.
- Closing a Persist tab yourself asks first: "Close “<title>”? Its cookies and site data will be deleted." A page closing one doesn't ask.
- Along the bottom: Settings (…) and an address bar that opens a new tab. Closing the last tab leaves the sites you usually go to at this hour, as icons over the bar; "No Tabs" with no history yet.
- Settings is a sheet with the Mac's settings: the search engine (a URL template field, with Google, DuckDuckGo, Brave, Startpage and Kagi to pick), appearance, where new tabs open, the new tab page (a picture from Photos or the default, a colour, or blank), the cookie whitelist, the filter lists (Update Now, Defaults), and links to History and Downloads. Removing a whitelisted domain asks, since its jar goes with it.

### Motion

The point is Safari's smoothness: nothing stutters, nothing flashes, nothing pops.

- One spring for every move and fade: Apple's, with no bounce, 0.45 s, long enough to rise with the keyboard; always carrying the finger's speed when a finger lets go. Every move can be grabbed and turned around midway.
- Moves run in Core Animation, off the main thread, so a page loading never stutters them. SwiftUI and UIKit keep step through `context.animate` in a representable, or `UIView.animate` with a SwiftUI `Animation`.
- Opening the grid, the page shrinks into its card: scaled to the card's width, cut to its height, its corners going from the screen's own to the card's (22 pt). Coming back, it grows out of the card. The grid fades up behind it, and the bar sinks and fades. With no card to land on, the page shrinks towards the middle and fades.
- At every handover between the live page and a picture, both look identical.

### Facts that cost time to find out

- WebKit moves a page's scroll position when it sees its own view scaled. The live page is never scaled: a picture of it (`snapshotView(afterScreenUpdates: false)` is exact and costs nothing) does the shrinking. Sliding sideways is fine.
- WebKit keeps a page's place and drawing only while its view is in the window, and a hidden web view still in the window is never throttled: its timers and animations run at full speed. Keep a tab's web view in the window, hidden, for ten seconds after it stops showing, so swiping back is instant, then take it out. A page shown again can take a moment to draw, so it shows its picture until then.
- iOS starts a web process for every `WKWebView` as it is made, before anything loads; `_setDelaysWebProcessLaunchUntilFirstLoad:` on the configuration waits for the first load. A web view given up has to be `_close`d, or its process lives on while anything holds the view.
- A page that loaded while hidden starts at offset 0, under the clock, and WebKit can move it back to 0 just after it shows. Until a finger moves it, put its top back below the clock.
- Telling WebKit what the clock and the bar cover (`obscuredContentInsets`) starts a page below the clock but doesn't keep it there: scrolled back to the top, or let go after a pull down, it comes to rest at 0, under the clock. Give the scroll view the same insets as well (`contentInset`, with `contentInsetAdjustmentBehavior` at `.never`); the page's end then scrolls clear of the bar by the same means. A page shorter than the screen pulls down to reload only with `alwaysBounceVertical`.
- `drawHierarchy` costs several milliseconds on the main thread. Take pictures for the grid, the stack and swipes when nothing moves (a page coming to rest, finishing loading, or coming on screen), never as a move starts. Keep them in memory only: each tab's current page, and the last few others of its back and forward list.
- A wipe replaces the web view; a link within the site keeps it. `Tab.view` (BrowserKit's `PageView`) already keeps the old page up until the next one draws; show `tab.view`, not `tab.webView`. Each new web view arrives through `tab(_:didReplace:)` before it loads: give it its insets, pull to reload and find then.
- A view controller's view hosted inside SwiftUI without being a child view controller gets no margins and no safe area. A bottom search field ignores safe area padding.
