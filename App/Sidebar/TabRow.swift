import AzaUI
import AppKit
import BrowserKit

/// One tab in the list: its site's icon, its
/// title, and an ✕ while the pointer is over it. The selected tab is
/// tinted; a Persist tab is sky blue. Middle-click closes it.
final class TabRow: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = TabIcon()
    /// How far its page has loaded: the row fills from the left, as a download's does.
    private let loaded = CALayer()
    private let close = NSButton()
    /// A Persist tab is sky blue, lightening towards the bottom, and deeper
    /// when selected.
    private let sky = CAGradientLayer()
    private var tracking: NSTrackingArea?
    private var hovering = false { didSet { close.isHidden = !hovering; needsDisplay = true } }
    private var isSelected = false
    private var isPersist = false

    // Weakly: AppKit keeps rows for reuse, and a closed tab must go, jar and all.
    private weak var tab: Tab?
    private weak var browser: Browser?
    private var following: Observer?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Corner.small
        layer?.cornerCurve = .continuous
        sky.startPoint = CGPoint(x: 0.5, y: 1)
        sky.endPoint = CGPoint(x: 0.5, y: 0)
        sky.cornerRadius = Corner.small
        sky.cornerCurve = .continuous
        sky.opacity = 0
        layer?.addSublayer(sky)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        loaded.opacity = 0
        layer?.addSublayer(loaded)
        layer?.masksToBounds = true
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "Close Tab"
        close.target = self
        close.action = #selector(closeTab)
        close.isHidden = true
        for view in [icon, label, close] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -6),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 22),
            close.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The row is `tab`'s from now on, and keeps up with it.
    func show(_ tab: Tab, in browser: Browser) {
        self.tab = tab
        self.browser = browser
        following?.cancel()
        following = Observer { [weak self, weak tab, weak browser] in
            guard let self, let tab else { return }
            update(tab, selected: browser?.selected === tab)
        }
    }

    /// What the row shows, so that only what's different is touched: every
    /// row in sight hears of every switch between tabs.
    private struct Shown: Equatable {
        var title: String
        var address: String?
        var icon: ObjectIdentifier?
        /// Nil once it has loaded.
        var progress: Double?
        var isPopup, isSelected, isPersist: Bool
    }

    private var shown: Shown?
    private static let quiet = NSFont.systemFont(ofSize: 13), strong = NSFont.systemFont(ofSize: 13, weight: .medium)

    private func update(_ tab: Tab, selected: Bool) {
        let image = Favicons.shared.icon(for: tab.url)
        let new = Shown(title: tab.title.isEmpty ? (tab.url.map(AddressField.display) ?? "New Tab") : tab.title, address: tab.url?.absoluteString,
                        icon: image.map(ObjectIdentifier.init), progress: tab.isLoading && !selected ? tab.progress : nil, isPopup: tab.isPopup, isSelected: selected, isPersist: tab.persist)
        guard new != shown else { return }
        let old = shown
        shown = new
        if old?.title != new.title { label.stringValue = new.title }
        if old?.address != new.address { toolTip = new.address }
        if old?.icon != new.icon || old?.isPopup != new.isPopup { icon.set(image, popup: new.isPopup) }
        if old?.progress != new.progress { load(from: old?.progress, to: new.progress) }
        guard old?.isSelected != new.isSelected || old?.isPersist != new.isPersist else { return }
        label.font = selected ? TabRow.strong : TabRow.quiet
        label.textColor = selected ? .labelColor : .secondaryLabelColor
        isSelected = selected
        isPersist = new.isPersist
        needsDisplay = true
    }

    /// The selected tab's page has a line of its own to say it.
    private func load(from old: Double?, to new: Double?) {
        let width = { [bounds] (progress: Double) in bounds.width * max(0.08, progress) }
        if old == nil, let new { CATransaction.run { loaded.frame = NSRect(x: 0, y: 0, width: width(new), height: bounds.height) } }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(LayerMotion.ease)
        loaded.frame.size.width = width(new ?? 1)
        loaded.opacity = new == nil ? 0 : 1
        CATransaction.commit()
    }

    /// A person closing the tab: a Persist tab asks first.
    @objc private func closeTab() {
        guard let tab, let browser else { return }
        Task { await browser.closeAsking(tab) }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill: NSColor = isPersist ? .clear
                : isSelected ? NSColor.labelColor.withAlphaComponent(0.07)
                : hovering ? NSColor.labelColor.withAlphaComponent(0.035) : NSColor.labelColor.withAlphaComponent(0)
            LayerMotion.set(layer, "backgroundColor", fill.cgColor)
            loaded.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            LayerMotion.set(sky, "colors", NSColor.sky(selected: isSelected, dark: isDark).map(\.cgColor), duration: 0.25)
            LayerMotion.set(sky, "opacity", Float(isPersist ? 1 : 0), duration: 0.25)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.run { sky.frame = bounds }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { closeTab() } else { super.otherMouseUp(with: event) }
    }
}

/// The site's icon, faded in when it arrives; nothing until then, or when
/// a site has none.
final class TabIcon: NSView {
    private let image = NSImageView()
    private let arrow = NSTextField(labelWithString: "↳")
    private var hasIcon = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.cornerRadius = Corner.small / 2
        image.layer?.masksToBounds = true
        arrow.font = .systemFont(ofSize: 11, weight: .semibold)
        arrow.textColor = .tertiaryLabelColor
        for view in [image, arrow] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            image.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            image.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            image.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            arrow.centerXAnchor.constraint(equalTo: centerXAnchor),
            arrow.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A popup with no icon yet shows ↳, to say whose it is.
    func set(_ icon: NSImage?, popup: Bool) {
        let arriving = icon != nil && !hasIcon
        hasIcon = icon != nil
        image.image = icon
        arrow.isHidden = hasIcon || !popup
        if arriving {
            image.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                image.animator().alphaValue = 1
            }
        }
    }
}
