#if DEBUG
import AppKit
import AVFoundation
import BrowserKit
import WebKit

/// Debug builds only: `-browserFilm <file>` films Browser's own window at 60 frames a second, animations on, while it
/// goes through what a person does with it. The window lies behind the wallpaper, where nobody sees it, and is told
/// it can be seen, so it draws as if it could. Nothing else on the screen is captured.
enum Film {
    static var file: String? { UserDefaults.standard.string(forKey: "browserFilm") }

    /// Before the window is made: every window says it's visible, or macOS and WebKit would stop drawing it.
    static func prepare() {
        let visible: @convention(block) (NSWindow) -> UInt = { _ in NSWindow.OcclusionState.visible.rawValue }
        guard file != nil, let method = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.occlusionState)) else { return }
        method_setImplementation(method, imp_implementationWithBlock(visible))
    }

    static func place(_ window: NSWindow) {
        window.ignoresMouseEvents = true
        window.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 800), display: true)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.hasShadow = false
        window.orderBack(nil)
    }

    static func run(_ shell: BrowserWindowController) {
        guard let file, let window = shell.window else { return }
        Task {
            let act = SelfTest.film(shell, window)
            let camera = Camera(window.windowNumber, to: URL(filePath: file))
            NSLog("Browser film: animations \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "OFF (Reduce Motion)" : "on"), window \(window.frame)")
            await play(shell, act, camera)
            await camera.stop()
            exit(EXIT_SUCCESS)
        }
    }

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func play(_ shell: BrowserWindowController, _ act: SelfTest, _ camera: Camera) async {
        let browser = shell.browser, page = { browser.selected?.webView }
        func note(_ what: String) { NSLog("Browser film: \(String(format: "%.2f", camera.time)) \(what)") }
        /// One turn of the wheel or the fingers, on the page or a list.
        func scroll(_ view: NSView?, _ steps: [CGFloat]) async {
            for step in steps {
                if let list = view as? NSScrollView {
                    let clip = list.contentView, most = max(0, (list.documentView?.frame.height ?? 0) - clip.bounds.height)
                    clip.scroll(to: NSPoint(x: 0, y: min(max(clip.bounds.minY - step, 0), most)))
                    list.reflectScrolledClipView(clip)
                    await pause(1 / 60)
                    continue
                }
                let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(step), wheel2: 0, wheel3: 0)
                if let e = e.flatMap(NSEvent.init(cgEvent:)) { view?.scrollWheel(with: e) }
                await pause(1 / 60)
            }
        }
        func swipe(_ steps: [CGFloat], letGo: Bool = true) async {
            shell.swipes.follow(.began, dx: steps[0], dy: 0)
            for s in steps.dropFirst() { shell.swipes.follow(.changed, dx: s, dy: 0); await pause(1 / 60) }
            if letGo { shell.swipes.follow(.ended, dx: 0, dy: 0) }
        }
        await pause(2)
        note("tab to tab")
        for n in [1, 2, 3, 2, 1] where n < browser.tabs.count { browser.select(browser.tabs[n]); await pause(0.4) }
        note("sidebar list flicked")
        let list = act.views(NSScrollView.self, in: shell.sidebar).max { $0.frame.height < $1.frame.height }
        await scroll(list, (0 ..< 40).map { -120 * pow(0.94, CGFloat($0)) }); await pause(0.4)
        await scroll(list, (0 ..< 40).map { 120 * pow(0.94, CGFloat($0)) }); await pause(0.4)
        note("page scrolled, a link, back halfway, back")
        await scroll(page(), (0 ..< 40).map { -60 * pow(0.95, CGFloat($0)) }); await pause(1.2)
        _ = try? await page()?.evaluateJavaScript("document.querySelector('a').click()"); await pause(1.5)
        await swipe(Array(repeating: 12, count: 40) + Array(repeating: -12, count: 38)); await pause(0.6)
        await swipe(Array(repeating: 16, count: 40)); await pause(1.2)
        note("forward"); browser.selected?.goForward(); await pause(1)
        note("new tab"); act.key("t"); await pause(0.8)
        note("typing"); act.key("l"); await pause(0.2)
        for c in "harbour" { await act.type(String(c)); await pause(0.08) }
        await pause(0.8)
        await act.type("\r"); await pause(1.5)
        note("sidebar away, turned round, back"); act.key("s"); await pause(0.12); act.key("s"); await pause(0.7)
        act.key("s"); await pause(0.7); act.key("s"); await pause(0.7)
        note("find"); act.key("f"); await pause(0.5); await act.type("tide"); await pause(0.5); await act.type("\u{1b}"); await pause(0.5)
        note("history"); act.key("h"); await pause(1)
        let old = act.views(NSScrollView.self, in: shell.pageArea).max { $0.frame.height < $1.frame.height }
        await scroll(old, (0 ..< 90).map { -900 * pow(0.97, CGFloat($0)) }); await pause(0.6)
        note("settings"); act.key(","); await pause(1.2)
        note("closing tabs"); for _ in 0 ..< 3 { act.key("w"); await pause(0.3) }
        await pause(0.6)
        note("end")
    }
}

/// Pictures of one window from the window server, 60 a second, into a film.
nonisolated final class Camera: @unchecked Sendable {
    private typealias Capture = @convention(c) (Int32, UnsafePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?
    private let queue = DispatchQueue(label: "browser.film", qos: .userInteractive), timer: DispatchSourceTimer
    private let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let start = ContinuousClock.now
    private var taken = 0, missed = 0
    static let size = (width: 1280, height: 800)

    var time: Double { (ContinuousClock.now - start) / .seconds(1) }

    init(_ window: Int, to file: URL) {
        try? FileManager.default.removeItem(at: file)
        writer = try! AVAssetWriter(outputURL: file, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.size.width, AVVideoHeightKey: Self.size.height,
                                                                      AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Self.size.width, kCVPixelBufferHeightKey as String: Self.size.height])
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        // The window server's own copy of the window: a few milliseconds, and as it is without its transparency.
        let server = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        let capture = unsafeBitCast(dlsym(server, "SLSHWCaptureWindowList"), to: Capture.self)
        let connection = unsafeBitCast(dlsym(server, "SLSMainConnectionID"), to: (@convention(c) () -> Int32).self)()
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .nanoseconds(0))
        // Only this window's number is asked for: no other app can be in it.
        timer.setEventHandler { [unowned self] in 
            var id = UInt32(window)
            frame((capture(connection, &id, 1, 1 << 11 | 1 << 8)?.takeRetainedValue() as? [CGImage])?.first)
        }
        timer.resume()
    }

    private func frame(_ image: CGImage?) {
        guard let image, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { missed += 1; return }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let made else { return }
        CVPixelBufferLockBaseAddress(made, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(made), width: Self.size.width, height: Self.size.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let all = CGRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height)
        // Used buffers come round again, with what was in them.
        context?.clear(all)
        context?.draw(image, in: all)
        CVPixelBufferUnlockBaseAddress(made, [])
        adaptor.append(made, withPresentationTime: CMTime(seconds: time, preferredTimescale: 60000)); taken += 1
    }

    func stop() async {
        timer.cancel()
        queue.sync {}
        input.markAsFinished()
        await writer.finishWriting()
        NSLog("Browser film: \(taken) frames in \(time) s, \(missed) missed")
    }
}
#endif
