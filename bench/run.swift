// The benchmark's runner, on this Mac: `swift bench/run.swift <mac|iphone> <Browser.app> <results.json>`
// (`mise run bench:mac` and `mise run bench:iphone` build and call it).
//
// It serves bench/site, starts Browser's debug build in benchmark mode (Shared/Bench.swift) out of the
// way (the iPhone app in the booted simulator, started by whoever runs this once it says so), and every
// half second adds up the memory footprint and CPU time of Browser and of every process macOS holds it
// responsible for: WebKit's web content, networking and GPU processes. Then it writes what it measured:
//
//   launch      seconds from the process starting to Browser ready
//   open        seconds to open and load every tab, one after another
//   idleCPU     CPU used while idle with the tabs open, as a share of one core
//   footprint   MB in use at the end of the idle stretch, Browser and its processes together
//   peak        the most MB in use at any sample
//   processes   how many processes that is, at the end
import Darwin
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4, ["mac", "iphone"].contains(arguments[1]) else {
    print("usage: swift bench/run.swift <mac|iphone> <Browser.app> <results.json>")
    exit(2)
}
let platform = arguments[1], app = URL(fileURLWithPath: arguments[2]), out = URL(fileURLWithPath: arguments[3])
let tabs = 10
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

// MARK: Processes

typealias Responsible = @convention(c) (pid_t) -> pid_t
let responsible = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"), to: Responsible.self)
var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)

struct Usage {
    var footprint: UInt64 = 0
    var processes = 0
    /// Each process's CPU seconds so far, and its footprint by name.
    var cpu: [pid_t: Double] = [:]
    var byName: [String: UInt64] = [:]
}

func allPids() -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: 8192)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return Array(pids.prefix(Int(max(0, count))))
}

/// Browser and every process macOS holds it responsible for: its WebKit processes. Browser is started
/// through LaunchServices, in the background, so it answers for those and nothing else.
///
/// In the simulator nothing is held responsible: there they're the processes the simulator's launchd started
/// for this device since Browser did.
func info(_ pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
    return info
}

func belongs(_ pid: pid_t, to root: pid_t) -> Bool {
    if pid == root || responsible(pid) == root { return true }
    guard platform == "iphone", let mine = info(root), let other = info(pid), other.pbi_ppid == mine.pbi_ppid else { return false }
    let name = withUnsafeBytes(of: other.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    // The kernel keeps the first 15 characters of a name.
    return name.hasPrefix("com.apple.WebKi") && other.pbi_start_tvsec >= mine.pbi_start_tvsec
}

func usage(of root: pid_t) -> Usage {
    var total = Usage()
    for pid in allPids() where belongs(pid, to: root) {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { continue }
        total.footprint += info.ri_phys_footprint
        total.cpu[pid] = Double(info.ri_user_time + info.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        total.processes += 1
        var name = [CChar](repeating: 0, count: 256)
        proc_name(pid, &name, 256)
        total.byName[String(cString: name), default: 0] += info.ri_phys_footprint
    }
    return total
}

func started(_ pid: pid_t) -> Double? {
    info(pid).map { Double($0.pbi_start_tvsec) + Double($0.pbi_start_tvusec) / 1e6 }
}

@discardableResult
func run(_ path: String, _ args: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

// MARK: The site

let port = 8000 + Int.random(in: 100 ..< 900)
let server = Process()
server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", here.appending(path: "site").path]
server.standardOutput = FileHandle.nullDevice
server.standardError = FileHandle.nullDevice
try server.run()
defer { server.terminate() }
Thread.sleep(forTimeInterval: 0.5)
let page = "http://localhost:\(port)/page.html"

// MARK: Browser

// A warm data folder, as a real install has: the filter lists fetched and compiled once, by a first launch
// kept for every later run (build/bench-store), and copied fresh for each.
let warm = here.deletingLastPathComponent().appending(path: "build/bench-store")
let store = FileManager.default.temporaryDirectory.appending(path: "browser-bench-\(UUID().uuidString)")
func compiled(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: "filters-rules.json").path) }
var log: URL
var root: pid_t
if platform == "mac" {
    if !compiled(warm) {
        print("Compiling the filter lists once, into build/bench-store…")
        let first = Process()
        first.executableURL = app.appending(path: "Contents/MacOS/Browser")
        first.arguments = ["-browserStore", warm.path, "-browserBench", warm.appending(path: "bench.log").path, "-browserBenchPage", page, "-browserBenchTabs", "1"]
        let began = Date()
        try first.run()
        while !compiled(warm), Date().timeIntervalSince(began) < 600 { Thread.sleep(forTimeInterval: 0.5) }
        print("Compiled in \(Int(Date().timeIntervalSince(began))) s")
        first.terminate()
        first.waitUntilExit()
        for name in ["tabs.json", "history.db", "history.db-wal", "history.db-shm", "bench.log"] { try? FileManager.default.removeItem(at: warm.appending(path: name)) }
    }
    try FileManager.default.copyItem(at: warm, to: store)
    log = store.appending(path: "bench.log")
    // -g: never in front; -j: hidden; -n: a new instance, beside any Browser already open.
    // BENCH_ARGS: more launch options, such as -browserSleepAfter 10.
    let extra = ProcessInfo.processInfo.environment["BENCH_ARGS"]?.split(separator: " ").map(String.init) ?? []
    run("/usr/bin/open", ["-g", "-j", "-n", app.path, "--args", "-browserStore", store.path, "-browserBench", log.path,
                          "-browserBenchPage", page, "-browserBenchTabs", String(tabs)] + extra)
    var found: pid_t = 0
    let binary = app.appending(path: "Contents/MacOS/Browser").path
    while found == 0 {
        found = run("/usr/bin/pgrep", ["-f", binary]).split(separator: "\n").compactMap { pid_t($0) }.last ?? 0
        if found == 0 { Thread.sleep(forTimeInterval: 0.02) }
    }
    root = found
} else {
    // The simulator's own data folder for Browser, warmed by a first launch whose filter lists are left
    // compiled, then emptied of tabs and History before the measured launch.
    let id = "network.aza.browser"
    run("/usr/bin/xcrun", ["simctl", "terminate", "booted", id])
    run("/usr/bin/xcrun", ["simctl", "uninstall", "booted", id])
    run("/usr/bin/xcrun", ["simctl", "install", "booted", app.path])
    // BENCH_ARGS: more launch options, such as -browserSleepAfter 10, as the app's defaults.
    let extra = ProcessInfo.processInfo.environment["BENCH_ARGS"]?.split(separator: " ").map(String.init) ?? []
    let more = stride(from: 0, to: extra.count - 1, by: 2).map { (String(extra[$0].dropFirst()), extra[$0 + 1]) }
    for (key, value) in [("browserBench", "1"), ("browserBenchPage", page), ("browserBenchTabs", String(tabs))] + more {
        run("/usr/bin/xcrun", ["simctl", "spawn", "booted", "defaults", "write", id, key, value])
    }
    let container = run("/usr/bin/xcrun", ["simctl", "get_app_container", "booted", id, "data"]).trimmingCharacters(in: .whitespacesAndNewlines)
    let folder = URL(fileURLWithPath: container).appending(path: "Library/Application Support/Browser")
    log = folder.appending(path: "bench.log")
    func launched() -> pid_t {
        print("OPEN: open network.aza.browser in the simulator now")
        fflush(stdout)
        while true {
            let pids = run("/usr/bin/pgrep", ["-f", "/Browser.app/Browser$"]).split(separator: "\n").compactMap { pid_t($0) }
            if let pid = pids.last { return pid }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
    let warming = launched()
    while !(compiled(folder) && ((try? String(contentsOf: log, encoding: .utf8))?.contains(" done") ?? false)) {
        if kill(warming, 0) != 0 { break }
        Thread.sleep(forTimeInterval: 0.5)
    }
    run("/usr/bin/xcrun", ["simctl", "terminate", "booted", id])
    while kill(warming, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
    for name in ["tabs.json", "history.db", "history.db-wal", "history.db-shm", "bench.log"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    root = launched()
}

// MARK: Sampling

struct Sample { var at: Double; var usage: Usage }
var samples: [Sample] = []
var events: [String: Double] = [:]
let launchedAt = started(root) ?? Date().timeIntervalSince1970
let deadline = Date().addingTimeInterval(240)
while Date() < deadline {
    let now = Date().timeIntervalSince1970
    let current = usage(of: root)
    if current.processes > 0 { samples.append(Sample(at: now, usage: current)) }
    if let text = try? String(contentsOf: log, encoding: .utf8) {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2, let time = Double(parts[0]) { events[String(parts[1])] = time }
        }
    }
    if events["done"] != nil || kill(root, 0) != 0 { break }
    Thread.sleep(forTimeInterval: 0.5)
}
if platform == "iphone" { run("/usr/bin/xcrun", ["simctl", "terminate", "booted", "network.aza.browser"]) }
try? FileManager.default.removeItem(at: store)

guard let ready = events["ready"], let opened = events["opened"], let idle = events["idle"], let done = events["done"] else {
    print("The benchmark didn't finish: \(events)")
    exit(1)
}
func sample(near time: Double) -> Usage { samples.min { abs($0.at - time) < abs($1.at - time) }?.usage ?? Usage() }
let atIdle = sample(near: idle), atDone = samples.last { $0.at <= done && $0.usage.footprint > 0 }?.usage ?? sample(near: done)
// CPU while idle: for every process seen since, the last time it was seen less where it stood at the start
// (nothing, if it started since). A process that quit takes its last few hundred milliseconds with it.
var lastSeen: [pid_t: Double] = [:]
for sample in samples where sample.at >= idle && sample.at <= done + 0.6 { lastSeen.merge(sample.usage.cpu) { max($0, $1) } }
let idleCPU = lastSeen.reduce(0.0) { $0 + max(0, $1.value - (atIdle.cpu[$1.key] ?? 0)) }
let results: [String: Any] = [
    "platform": platform,
    "tabs": tabs,
    "launch": (ready - launchedAt).rounded(to: 3),
    "open": (opened - ready).rounded(to: 3),
    "idleCPU": (idleCPU / (done - idle)).rounded(to: 4),
    "byProcess": atDone.byName.mapValues { (Double($0) / 1_048_576).rounded(to: 1) },
    "footprint": (Double(atDone.footprint) / 1_048_576).rounded(to: 1),
    "peak": (Double(samples.map(\.usage.footprint).max() ?? 0) / 1_048_576).rounded(to: 1),
    "processes": atDone.processes,
    "date": ISO8601DateFormatter().string(from: Date()),
]
let data = try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
try data.write(to: out)
print(String(decoding: data, as: UTF8.self))

extension Double {
    func rounded(to places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (self * scale).rounded() / scale
    }
}
