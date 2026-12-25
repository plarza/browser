import BrowserKit
import SwiftUI
import UIKit

/// The address sheet: glass, up from the bottom. What's behind steps back
/// into a card above it; tapping the card, or pulling the sheet down, puts
/// the sheet away.
final class AddressSheetController: UIViewController, UIGestureRecognizerDelegate {
    /// What was typed or picked: true if the sheet has done its job.
    private let go: (String, AddressSheetTarget) -> Bool
    /// The sheet has come to rest, up or down.
    private let landed: () -> Void
    /// What's behind, which steps back as the sheet comes up.
    private let behind: UIView

    private let sheet = UIView()
    private let card = UIControl()
    private let content = UIHostingController(rootView: AddressSheet?.none)
    private var target = AddressSheetTarget.newTab
    private var grabbedAt: CGFloat = 0
    /// How much of the screen the keyboard covers: the last it said, kept
    /// for the next time, so the sheet comes up already the right height.
    private var keyboard: CGFloat = UserDefaults.standard.double(forKey: "keyboardHeight") {
        didSet { UserDefaults.standard.set(keyboard, forKey: "keyboardHeight") }
    }
    /// What an iPhone's keyboard covers, before it has said.
    private static let usualKeyboard: CGFloat = 336
    /// What shows of the sheet above the keyboard: the field and three and a
    /// half rows, the half saying there are more.
    private static let aboveKeyboard: CGFloat = 12 + 52 + 6 + 61 * 3.5

    /// How far up the sheet is: 0 away, 1 up.
    private(set) lazy var move = Move(in: view, moving: { [unowned self] in [sheet, behind] }) { [unowned self] in place($0) }

    init(behind: UIView, go: @escaping (String, AddressSheetTarget) -> Bool, landed: @escaping () -> Void) {
        self.behind = behind
        self.go = go
        self.landed = landed
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var isUp: Bool { move.value > 0 || move.isMoving }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isHidden = true
        card.addAction(UIAction { [weak self] _ in self?.lower() }, for: .touchUpInside)
        card.accessibilityLabel = "Close"
        view.addSubview(card)
        view.addSubview(sheet)

        addChild(content)
        content.view.backgroundColor = .clear
        content.view.frame = sheet.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sheet.addSubview(content.view)
        content.didMove(toParent: self)

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)

        let pull = UIPanGestureRecognizer(target: self, action: #selector(pulled))
        pull.delegate = self
        sheet.addGestureRecognizer(pull)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !move.isMoving else { return }
        fit()
    }

    /// The sheet sits on the keyboard, showing the field and a few rows
    /// above it; the card above shows the rest of what stepped back.
    private func fit() {
        let covered = keyboard > 0 ? keyboard : Self.usualKeyboard
        let top = max(view.safeAreaInsets.top + 130, view.bounds.height - covered - Self.aboveKeyboard)
        card.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        let transform = sheet.transform
        sheet.transform = .identity
        sheet.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        sheet.transform = transform
        if !move.isMoving { place(move.value) }
    }

    /// The keyboard's height, when it says another: up already, the sheet goes there with the keyboard. On its way,
    /// it goes on from where it shows, at the speed it has, to its new place.
    @objc private func keyboardChanged(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let window = view.window else { return }
        let end = view.convert(window.convert(frame, from: nil), from: nil)
        let height = max(0, view.bounds.maxY - end.minY)
        // Going away as the sheet does: the height it had stays.
        guard height > 100, abs(height - keyboard) > 0.5 else { return }
        let shows = sheet.frame.minY, speed = move.speed, up = move.shown
        keyboard = height
        guard isUp, !view.isHidden else { return fit() }
        guard !move.isHeld, move.isMoving, move.value == 1 else {
            let info = note.userInfo, curve = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 7
            return UIView.animate(withDuration: info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25, delay: 0, // aza: the keyboard's own
                                  options: [.init(rawValue: curve << 16), .beginFromCurrentState, .allowUserInteraction]) { self.fit() }
        }
        // `shows` is where the spring is taking it; this is where it is.
        let now = shows + (1 - up) * sheet.bounds.height
        fit()
        move.set(1 - (now - card.frame.height) / sheet.bounds.height)
        move.carry(to: 1, velocity: speed)
    }

    /// The sheet `up` from 0 to 1, and what's behind stepped back by as
    /// much: scaled to 92% from its top, 36 pt down, its corners rounded.
    private func place(_ up: CGFloat) {
        sheet.transform = CGAffineTransform(translationX: 0, y: (1 - up) * sheet.bounds.height)
        let scale = 1 - 0.08 * up
        // Scaled about the middle of its top edge.
        behind.transform = CGAffineTransform(translationX: 0, y: 36 * up - behind.bounds.height * (1 - scale) / 2).scaledBy(x: scale, y: scale)
        let screen = Look.screenRadius(of: view)
        behind.layer.cornerRadius = screen + (Look.steppedRadius / 0.92 - screen) * up
    }

    // MARK: Up and down

    /// Comes up, the field focused: on the tab's address, selected to type
    /// over, or empty for a new tab, which shows the sites it's likeliest
    /// to go to from the page `after` with `besides` open.
    func raise(for target: AddressSheetTarget, address: String, after: URL?, besides: [URL], page: Tab? = nil, tabs: @escaping (String) -> [Tab] = { _ in [] }, show: @escaping (Tab) -> Void = { _ in }) {
        self.target = target
        view.isHidden = false
        view.layoutIfNeeded()
        let newTab = target == .newTab ? (after: after, besides: besides) : nil
        content.rootView = AddressSheet(address: address, newTab: newTab, page: page, tabs: tabs, go: { [weak self] text in self?.submit(text) },
                                        act: { [weak self] action in self?.lower(); action() }, show: { [weak self] tab in self?.lower(); show(tab) })
        content.view.layoutIfNeeded()
        move.carry(to: 1)
    }

    /// Goes away, at the finger's speed if a finger let it go.
    func lower(velocity: CGFloat = 0) {
        view.endEditing(true)
        move.carry(to: 0, velocity: velocity) { [weak self] in
            guard let self else { return }
            view.isHidden = true
            content.rootView = nil
            landed()
        }
    }

    private func submit(_ text: String) {
        if go(text, target) { lower() }
    }

    // MARK: Pulling it down

    /// A pull begins downwards, and not on a list that has somewhere to
    /// scroll back to.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pull = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pull.velocity(in: view)
        guard velocity.y > abs(velocity.x) else { return false }
        var view = sheet.hitTest(pull.location(in: sheet), with: nil)
        while let inside = view, inside !== sheet {
            if let scroll = inside as? UIScrollView, scroll.contentOffset.y > -scroll.adjustedContentInset.top { return false }
            view = inside.superview
        }
        return true
    }

    /// The list waits for the pull to say whether the drag is its.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view is UIScrollView
    }

    @objc private func pulled(_ pull: UIPanGestureRecognizer) {
        let height = sheet.bounds.height
        let down = pull.translation(in: view).y, speed = pull.velocity(in: view).y
        switch pull.state {
        case .began:
            grabbedAt = move.hold()
        case .changed:
            move.set(min(1, max(0, grabbedAt - down / height)))
        case .ended, .cancelled, .failed:
            if pull.state == .ended, (1 - move.value) * height + speed * 0.15 > 140 {
                lower(velocity: -speed / height)
            } else {
                move.carry(to: 1, velocity: -speed / height) { [weak self] in self?.landed() }
            }
        default:
            break
        }
    }
}
