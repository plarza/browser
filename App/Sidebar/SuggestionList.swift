import AzaUI
import AppKit
import BrowserKit

/// What's offered under the address field as you type: open tabs to go to,
/// then pages from History, each with its icon, title and address. ↑ and ↓
/// move through them, Return or a click opens one.
final class SuggestionList: NSView {
    enum Suggestion {
        case tab(Tab)
        case page(History.Visit)
    }

    var onPick: (Suggestion) -> Void = { _ in }
    private(set) var all: [Suggestion] = []
    /// The pages among them.
    var visits: [History.Visit] { all.compactMap { if case .page(let visit) = $0 { visit } else { nil } } }
    /// The list is up, or on its way; false as soon as it starts to go.
    private(set) var isShown = false
    private var index = -1
    private let stack = NSStackView()
    /// Rows once made, used again at every keystroke.
    private var rows: [SuggestionRow] = []
    var selected: Suggestion? { all.indices.contains(index) ? all[index] : nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Corner.medium
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)
        stack.orientation = .vertical
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 5, bottom: 5, right: 5)
        addPinned(stack)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    /// A page already open is offered once, as its tab.
    func show(tabs: [Tab], pages: [History.Visit]) {
        let open = Set(tabs.compactMap { $0.url?.absoluteString })
        all = tabs.map(Suggestion.tab) + pages.filter { !open.contains($0.url) }.prefix(max(0, 8 - tabs.count)).map(Suggestion.page)
        select(-1)
        let show = !all.isEmpty
        // On its way out, it keeps what it had: emptied, it would shrink first.
        if show {
            while rows.count < all.count { addRow() }
            for (place, row) in rows.enumerated() {
                row.isHidden = place >= all.count
                if place < all.count { row.show(all[place]) }
            }
        }
        guard show != isShown else { return }
        isShown = show
        if show {
            // At once: it answers the key just pressed.
            NSAnimationContext.runAnimationGroup { $0.duration = 0; animator().alphaValue = 1 }
            isHidden = false
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 0
        } completionHandler: {
            // Still wanted gone: typing on can bring it back before it fades.
            MainActor.assumeIsolated { if !self.isShown { self.isHidden = true } }
        }
    }

    private func addRow() {
        let row = SuggestionRow(), place = rows.count
        row.onHover = { [weak self] in self?.select(place) }
        row.onClick = { [weak self] in
            guard let self, all.indices.contains(place) else { return }
            onPick(all[place])
        }
        rows.append(row)
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -10).isActive = true
    }

    func hide() { show(tabs: [], pages: []) }

    /// ↑/↓: false when there is nothing to move through. It wraps, by way
    /// of what was typed: ↑ from there goes to the bottom of the list, ↓
    /// from the bottom comes back to it.
    func move(_ by: Int) -> Bool {
        guard isShown, !all.isEmpty else { return false }
        let positions = all.count + 1
        select((index + 1 + by + positions) % positions - 1)
        return true
    }

    private func select(_ place: Int) {
        index = place
        for (at, row) in rows.enumerated() where row.isSelected != (at == place) { row.isSelected = at == place }
    }
}

/// One line, the size of a tab: the icon, the page's title, then its
/// address in grey. An open tab says so at its end.
final class SuggestionRow: NSView {
    var onHover: () -> Void = {}
    var onClick: () -> Void = {}
    var isSelected = false { didSet { needsDisplay = true } }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let open = NSTextField(labelWithString: "Open Tab")
    private var toOpen: NSLayoutConstraint?, toEdge: NSLayoutConstraint?
    private static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Corner.small
        layer?.cornerCurve = .continuous
        icon.contentTintColor = .tertiaryLabelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.usesSingleLineMode = true
        label.cell?.wraps = false
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        open.font = .systemFont(ofSize: 11, weight: .medium)
        open.textColor = .secondaryLabelColor
        for view in [icon, label, open] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        toOpen = label.trailingAnchor.constraint(lessThanOrEqualTo: open.leadingAnchor, constant: -8)
        toEdge = label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10)
        // The same measures as a tab row's, so a suggestion lines up with a tab.
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            open.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            open.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ suggestion: SuggestionList.Suggestion) {
        let (title, address, isTab) = switch suggestion {
        case .tab(let tab): (tab.name, tab.url?.absoluteString ?? "", true)
        case .page(let visit): (visit.title, visit.url, false)
        }
        icon.image = Favicons.shared.icon(for: URL(string: address)) ?? SuggestionRow.globe
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: paragraph]
        let text = NSMutableAttributedString()
        if !title.isEmpty {
            text.append(NSAttributedString(string: title + "  ", attributes: base.merging([.foregroundColor: NSColor.labelColor]) { $1 }))
        }
        text.append(NSAttributedString(string: History.bare(address), attributes: base.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }))
        label.attributedStringValue = text
        open.isHidden = !isTab
        (isTab ? toEdge : toOpen)?.isActive = false
        (isTab ? toOpen : toEdge)?.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(isTab ? "Open tab, \(title)" : title.isEmpty ? address : title)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isSelected ? 0.07 : 0).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) { onHover() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick() }
}
