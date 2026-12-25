import WebKit

/// Says where a page is scrolled to whenever it comes to rest, from the
/// isolated world, so going back, reloading and coming back after a sleep
/// or a relaunch land where someone was. The page can't tell.
final class ScrollPlaces: NSObject, WKScriptMessageHandler {
    private static let shared = ScrollPlaces()
    private static let name = "browserScrolled"

    private static let script = WKUserScript(source: """
    (() => {
      let said = 0, waiting = 0;
      const say = () => {
        clearTimeout(waiting); waiting = 0;
        const y = Math.round(scrollY);
        if (y !== said) { said = y; window.webkit.messageHandlers.\(name).postMessage([scrollX, scrollY]); }
      };
      addEventListener('scrollend', say, {capture: true, passive: true});
      addEventListener('scroll', () => { if (!waiting) waiting = setTimeout(say, 512); }, {capture: true, passive: true});
      addEventListener('pagehide', say, true);
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    static func install(in controller: WKUserContentController) {
        controller.add(shared, contentWorld: .defaultClient, name: name)
        controller.addUserScript(script)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab = Tab.showing(message.webView), let place = message.body as? [Double], place.count == 2 else { return }
        tab.scrolled(to: CGPoint(x: place[0], y: place[1]))
    }
}
