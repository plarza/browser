<p align="center"><img src="release/icon.png" width="112" height="112" alt="Aza Browser"></p>

<h1 align="center">Aza Browser</h1>

<p align="center">A private, opinionated browser for Mac and iPhone.</p>

<p align="center"><img src="release/screenshot.webp" alt="Tabs in the sidebar and the new tab page"></p>

Every tab is its own identity: its own cookies, storage, cache and web process, thrown away on
every reload, typed address or new site unless you Persist it (⌘I). Ads and trackers are blocked
inside WebKit, tracking parameters are stripped, HTTPS is enforced and device permissions are
denied. Userscripts and Safari web extensions run built in. No telemetry; signed in with aza,
tabs, history, settings and userscripts sync end-to-end encrypted.

## Run

```sh
mise run libraries       # the Rust core and the aza libraries, first
mise run build:mac       # debug build in build/mac/Build/Products/Debug/Browser.app
mise run install         # Release build into /Applications
mise run testflight      # iPhone build to TestFlight
mise run screenshot      # redraw the screenshot above from release/screenshot.txt
```

## How a page loads

1. **Navigate.** [`BrowserKit`](BrowserKit/) strips tracking parameters, upgrades to HTTPS and
   resolves bangs (`!w`, `!gh` and about 300 more) from a table in the app.
2. **Isolate.** A new site gets a fresh data store and network session; links, back and forward
   within one site keep it. Hidden tabs sleep after five minutes.
3. **Block.** Content rules compiled daily from the main filter lists block ads and trackers in
   WebKit's networking, and their scriptlets run only on the sites a rule names.
4. **Run.** Violentmonkey-style userscripts and Safari web extensions run on WebKit's own engines.
   Favicons stay local; `about://history` and `about://help` list the rest.
5. **Remember.** [`Libraries/core`](Libraries/core/) keeps history, settings and scripts in one store
   and in memory: suggestions come inside the keystroke, and what's erased leaves every file.

What it does and leaves out is in [SPEC.md](SPEC.md).

## Build and test

Needs Apple Silicon, macOS 27, Xcode 27 and mise.

```sh
mise run test:core             # history, sync and import, in Rust
mise run test                  # self-test against a local site, no internet needed
mise run test -- 'tab list'    # one case
mise run bench:mac             # launch, 10 busy tabs, 30 s idle: CPU and memory
mise run release               # Developer ID signed and notarised .dmg
```

Pushing a `v*` tag runs `release` on the Forgejo runner. The iPhone app uses WebKit's private
API, so it goes only as far as TestFlight.
