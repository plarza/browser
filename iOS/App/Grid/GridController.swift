import AzaUI
import BrowserKit
import SwiftUI
import UIKit

/// The tab grid: two columns of cards, in the order of the tabs. Cards
/// fade out under its name and the way to Settings. Along the bottom, an
/// address bar that opens a new tab. It stays laid out under the page, so the page
/// always knows where its card is.
final class GridController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let browser: Browser
    private let pictures: Pictures
    private unowned let screen: ScreenActions

    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout())
    private var cards: UICollectionViewDiffableDataSource<Int, UUID>!
    private let fade = BackdropFade()
    /// With no tabs: where he usually goes at this hour, one tap each.
    private lazy var empty = UIHostingController(rootView: StartPage(browser: browser) { [unowned self] in screen.go($0) })
    /// Settings, open or not.
    let door = SettingsDoor.shared
    private lazy var top = UIHostingController(rootView: GridTop(door: door, screen: screen))
    /// The grid's own bar, which rises as the grid comes.
    let bar = UIView()
    private var following: Observer?

    /// The tab whose page is on its way to or from its card: the page's
    /// picture stands in for the card's until it lands.
    var away: UUID? {
        didSet {
            for case let card as Card in collection.visibleCells { card.isAway = card.tab?.id == away }
        }
    }

    init(browser: Browser, pictures: Pictures, screen: ScreenActions) {
        self.browser = browser
        self.pictures = pictures
        self.screen = screen
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.backgroundColor = .clear
        collection.delegate = self
        collection.prefetchDataSource = self
        collection.alwaysBounceVertical = true
        collection.showsVerticalScrollIndicator = false
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collection)
        view.addSubview(fade)

        addChild(empty)
        empty.view.backgroundColor = .clear
        view.addSubview(empty.view)
        empty.didMove(toParent: self)

        addChild(top)
        top.view.backgroundColor = .clear
        view.addSubview(top.view)
        top.didMove(toParent: self)

        let content = UIHostingController(rootView: GridBar(browser: browser, screen: screen))
        addChild(content)
        content.view.backgroundColor = .clear
        content.view.frame = bar.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bar.addSubview(content.view)
        view.addSubview(bar)
        content.didMove(toParent: self)

        let registration = UICollectionView.CellRegistration<Card, UUID> { [weak self] card, _, id in
            guard let self, let tab = browser.tab(id) else { return }
            card.show(tab, in: browser, pictures: pictures) { [weak self] in await self?.browser.closeAsking(tab) ?? false }
            card.isAway = id == away
        }
        cards = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, id in
            collection.dequeueConfiguredReusableCell(using: registration, for: index, item: id)
        }
        following = Observer { [weak self] in self?.update() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        fade.layout(in: view.bounds, top: view.safeAreaInsets.top + GridTop.height)
        top.view.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: GridTop.height)
        empty.view.frame = view.bounds
        let height = Look.barHeight + view.safeAreaInsets.bottom
        bar.bounds = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
        bar.center = CGPoint(x: view.bounds.midX, y: view.bounds.maxY - height / 2)
    }

    /// Two cards to a row, each as tall as its picture and its title.
    private func layout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let width = (environment.container.effectiveContentSize.width - Card.spacing) / 2
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Card.height(forWidth: width)))
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: size, repeatingSubitem: NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(0.5), heightDimension: .fractionalHeight(1))), count: 2)
            row.interItemSpacing = .fixed(Card.spacing)
            let section = NSCollectionLayoutSection(group: row)
            section.interGroupSpacing = 18
            section.contentInsets = NSDirectionalEdgeInsets(top: GridTop.height + 4, leading: 16, bottom: Look.barHeight + 28, trailing: 16)
            return section
        }
    }

    /// The cards, in the order of the tabs. A closed tab's card goes and
    /// the rest close up, on the spring.
    private func update() {
        let ids = browser.tabs.map(\.id)
        empty.view.isHidden = !ids.isEmpty
        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
        guard snapshot.itemIdentifiers != cards.snapshot().itemIdentifiers else { return }
        let showing = view.window != nil && view.alpha > 0
        UIView.animate(springDuration: Move.duration, bounce: Move.bounce) { // aza: Springs.move, on UIKit's layers
            cards.apply(snapshot, animatingDifferences: showing)
        }
    }

    // MARK: The page's card

    /// Opening the grid scrolls it to the selected card.
    func scroll(to tab: Tab) {
        guard let index = cards.indexPath(for: tab.id) else { return }
        collection.scrollToItem(at: index, at: .centeredVertically, animated: false)
        collection.layoutIfNeeded()
    }

    /// Where `tab`'s picture sits in its card, in `view`'s coordinates:
    /// what the page shrinks into. Nil for a tab with no card yet.
    func picture(of tab: Tab, in view: UIView) -> CGRect? {
        guard let index = cards.indexPath(for: tab.id), let card = collection.layoutAttributesForItem(at: index) else { return nil }
        var frame = card.frame
        frame.size.height = Card.pictureHeight(forWidth: frame.width)
        return collection.convert(frame, to: view)
    }

    // MARK: Cards

    /// Their pictures are read before they scroll in.
    func collectionView(_ collection: UICollectionView, prefetchItemsAt indexes: [IndexPath]) {
        pictures.prepare(indexes.compactMap { cards.itemIdentifier(for: $0) })
    }

    func collectionView(_ collection: UICollectionView, didSelectItemAt index: IndexPath) {
        collection.deselectItem(at: index, animated: false)
        guard let tab = (collection.cellForItem(at: index) as? Card)?.tab else { return }
        screen.show(tab)
    }

    /// Long press: Persist, Close Tab.
    func collectionView(_ collection: UICollectionView, contextMenuConfigurationForItemsAt indexes: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard let index = indexes.first, let tab = (collection.cellForItem(at: index) as? Card)?.tab else { return nil }
        return UIContextMenuConfiguration(identifier: index as NSIndexPath, previewProvider: nil) { [browser] _ in
            var actions: [UIMenuElement] = []
            if !tab.isPopup {
                actions.append(UIAction(title: "Persist", image: UIImage(systemName: "lock"), state: tab.persist ? .on : .off) { _ in
                    tab.persist.toggle()
                })
            }
            actions.append(UIAction(title: "Close Tab", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in
                Task { await browser.closeAsking(tab) }
            })
            return UIMenu(children: actions)
        }
    }

    /// The menu lifts the card's picture, in its own shape.
    func collectionView(_ collection: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration, highlightPreviewForItemAt index: IndexPath) -> UITargetedPreview? {
        (collection.cellForItem(at: index) as? Card)?.preview
    }

    func collectionView(_ collection: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration, dismissalPreviewForItemAt index: IndexPath) -> UITargetedPreview? {
        (collection.cellForItem(at: index) as? Card)?.preview
    }
}

/// Along the bottom of the grid: an address bar that opens a new tab.
private struct GridBar: View {
    let browser: Browser
    unowned let screen: ScreenActions

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    screen.edit(.newTab)
                } label: {
                    Text(Look.placeholder)
                        .type(.body)
                        .foregroundStyle(Color.quiet)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .lineLimit(1).minimumScaleFactor(0.875)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .barGlass(.capsule)
                // Closed the wrong one: it comes back.
                if browser.canReopenClosedTab {
                    GlassCircle(symbol: "arrow.uturn.backward", label: "Reopen Closed Tab") { AzaUI.move { browser.reopenClosedTab() } }
                        .transition(.appear)
                }
            }
            .motion(.move, value: browser.canReopenClosedTab)
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 4)
    }
}
