import WebKit

/// Find on page, with WebKit's own find engine (Safari's): every match
/// highlighted, the current one marked, and a count. Nothing is put into
/// the page.
extension Tab {
    /// WebKit's answer to a search.
    public struct Found: Equatable, Sendable {
        public var matches: Int
        /// Which match is the current one, counting from 0.
        public var current: Int?
    }

    /// `_WKFindOptions`: case-insensitive, wrap around, show the indicator,
    /// show the highlight, report the match index.
    private static let options: UInt = (1 << 0) | (1 << 4) | (1 << 6) | (1 << 7) | (1 << 9)
    private static let backwards: UInt = 1 << 3

    /// The next (or previous) match; the answer arrives in `found`.
    public func find(_ text: String, backwards: Bool = false) {
        guard hasWebView, !text.isEmpty else {
            hideFind()
            found = Found(matches: 0)
            return
        }
        typealias Delegate = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Find = @convention(c) (AnyObject, Selector, NSString, UInt, UInt) -> Void
        guard let (delegate, setDelegate) = webView.privateMethod("_setFindDelegate:", as: Delegate.self),
              let (find, name) = webView.privateMethod("_findString:options:maxCount:", as: Find.self)
        else { return }
        finder.tab = self
        finder.wanted = text
        delegate(webView, setDelegate, finder)
        find(webView, name, text as NSString, Tab.options | (backwards ? Tab.backwards : 0), 1000)
    }

    public func hideFind() {
        typealias Hide = @convention(c) (AnyObject, Selector) -> Void
        // An answer still on its way is to a question nobody asks any more.
        let asked = finder.wanted != nil
        finder.wanted = nil
        if hasWebView, asked, let (hide, name) = webView.privateMethod("_hideFindUI", as: Hide.self) { hide(webView, name) }
        if found != nil { found = nil }
    }
}

/// WebKit's find delegate (`_WKFindDelegate`).
final class FindReporter: NSObject {
    weak var tab: Tab?
    /// What's being looked for now; nil once Find is put away.
    var wanted: String?

    @objc(_webView:didFindMatches:forString:withMatchIndex:)
    func didFind(_ webView: WKWebView, matches: UInt, string: String, index: Int) {
        guard string == wanted else { return }
        tab?.found = Tab.Found(matches: Int(matches), current: index >= 0 ? index : nil)
    }

    @objc(_webView:didFailToFindString:)
    func didFail(_ webView: WKWebView, string: String) {
        guard string == wanted else { return }
        tab?.found = Tab.Found(matches: 0)
    }
}
