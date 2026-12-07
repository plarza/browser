#if DEBUG
import BrowserKit
import Foundation

/// Debug builds only: `-browserBench <file>` (on the iPhone, any value: the
/// file is bench.log in Browser's folder) runs the benchmark `mise run bench`
/// measures from outside. It opens `-browserBenchTabs` tabs of
/// `-browserBenchPage` one after another, each once it has loaded, shows the
/// first, then sits idle for 30 seconds and quits, writing when each step
/// happened (seconds since 1970) for the runner to line its samples up with.
enum Bench {
    static var enabled: Bool { UserDefaults.standard.string(forKey: "browserBench") != nil }

    private static var log: URL {
        #if os(macOS)
        URL(fileURLWithPath: UserDefaults.standard.string(forKey: "browserBench")!)
        #else
        Store.url("bench.log")
        #endif
    }

    static func run(_ browser: Browser) {
        guard enabled, let page = UserDefaults.standard.string(forKey: "browserBenchPage").flatMap(URL.init(string:)) else { return }
        let count = max(1, UserDefaults.standard.integer(forKey: "browserBenchTabs"))
        try? Data().write(to: log)
        note("ready")
        Task {
            var tabs: [Tab] = []
            for index in 0 ..< count {
                var components = URLComponents(url: page, resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "tab", value: String(index))]
                let url = components.url!
                let tab = browser.newTab(url)
                tabs.append(tab)
                while tab.isLoading || tab.url != url { try? await Task.sleep(for: .milliseconds(5)) }
                note("loaded \(index)")
            }
            note("opened")
            if let first = tabs.first { browser.select(first) }
            try? await Task.sleep(for: .seconds(1))
            note("idle")
            try? await Task.sleep(for: .seconds(30))
            note("done")
            browser.save()
            exit(EXIT_SUCCESS)
        }
    }

    private static func note(_ event: String) {
        let line = "\(Date().timeIntervalSince1970) \(event)\n"
        guard let handle = try? FileHandle(forWritingTo: log) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    }
}
#endif
