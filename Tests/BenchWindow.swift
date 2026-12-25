#if DEBUG
import AppKit
import BrowserKit

/// Debug builds only: `-browserBenchWindow <file>` times what a person waits
/// for, in a window out of the way, with the tabs and history the store
/// holds: launch until the window can be typed in, a new tab, switching
/// tabs, and the list under the address field after each letter. Then it
/// sits still for 20 seconds, for the runner (bench/window.py) to read the
/// processor and memory. It uses only what both versions of Browser have,
/// so the same file is put into the one it's compared with.
enum BenchWindow {
    static var file: String? { UserDefaults.standard.string(forKey: "browserBenchWindow") }
    private static var lines: [String] = []

    private static func note(_ what: String, _ ms: Double) { lines.append("\(what) \(ms)") }

    private static func write() {
        if let file { try? (lines.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8) }
    }

    /// Milliseconds since this process was started.
    private static func sinceStart() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6) * 1000
    }

    private static func until(_ seconds: Double = 5, _ done: @escaping @MainActor () -> Bool) async -> Bool {
        let start = ContinuousClock.now
        while !done() {
            if ContinuousClock.now - start > .seconds(seconds) { return false }
            await Task.yield()
        }
        return true
    }

    private static func time(_ what: String, in window: NSWindow, _ act: () -> Void, until done: @escaping @MainActor () -> Bool) async {
        let start = ContinuousClock.now
        act()
        let came = await until(5, done)
        window.displayIfNeeded()
        CATransaction.flush()
        let took = ContinuousClock.now - start
        note(came ? what : what + "-late", took / .milliseconds(1))
    }

    static func run(_ shell: BrowserWindowController) {
        guard file != nil, let window = shell.window else { return }
        let browser = shell.browser, field = shell.sidebar.addressField, table = shell.sidebar.tabList.table
        Task {
            _ = await until { table.numberOfRows == browser.tabs.count && !browser.tabs.isEmpty && window.isVisible }
            window.displayIfNeeded()
            CATransaction.flush()
            note("launch", sinceStart())
            try? await Task.sleep(for: .seconds(4))

            for _ in 0 ..< 16 {
                await time("new-tab", in: window) { browser.newTab() } until: {
                    shell.pageArea.stage.page === browser.selected?.view && field.isEditing && table.numberOfRows == browser.tabs.count
                }
                try? await Task.sleep(for: .milliseconds(120))
                if let blank = browser.selected { browser.close(blank) }
                try? await Task.sleep(for: .milliseconds(120))
            }

            // Sixteen of them loaded, the rest as they came back.
            let some = Array(browser.tabs.prefix(16))
            for tab in some {
                browser.select(tab)
                _ = await until(10) { !tab.isLoading && tab.webView.url != nil }
            }
            for round in 0 ..< 4 {
                for step in some.indices {
                    let tab = some[(step * 5 + round) % some.count]
                    guard browser.selected !== tab else { continue }
                    await time("switch", in: window) { browser.select(tab) } until: { shell.pageArea.stage.page === tab.view }
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }

            for text in ["article 7", "site9", "github", "subject 12 parts", "nothing like it"] {
                field.focus()
                guard let editor = field.currentEditor() as? NSTextView else { continue }
                editor.selectAll(nil)
                editor.delete(nil)
                var typed = ""
                for letter in text {
                    typed.append(letter)
                    let before = field.suggestions.visits.map(\.url), looked = ContinuousClock.now
                    let typed = typed
                    await time("letter", in: window) {
                        editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
                    } until: {
                        // The list changed, or enough time has passed that it won't.
                        field.suggestions.visits.map(\.url) != before || ContinuousClock.now - looked > .milliseconds(250)
                    }
                    if lines.last.map({ Double($0.split(separator: " ")[1])! > 249 }) == true { lines.removeLast() }
                    _ = typed
                }
                window.makeFirstResponder(nil)
                try? await Task.sleep(for: .milliseconds(100))
            }
            note("idle", Date().timeIntervalSince1970)
            write()
            try? await Task.sleep(for: .seconds(22))
            exit(EXIT_SUCCESS)
        }
    }
}
#endif
