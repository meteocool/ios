//
//  StormCardHost.swift
//  meteocool
//
//  Puts the storm's card over the map, the native one or the web's, among
//  the app's own controls: under the status pill and beside the column under
//  the logo, clear of the buttons on the right, and on a wide screen of a
//  panel in the top right corner. It is away while something covers the
//  controls (`ViewController.Cover`), and while such a panel leaves no room.
//

import Combine
import SwiftUI
import UIKit

@MainActor final class StormCardHost {
    private weak var map: ViewController?
    private let model: StormProximityModel
    private let card = UIHostingController(rootView: AnyView(EmptyView()))
    private weak var details: UIViewController?
    private var top: NSLayoutConstraint?
    private var height: NSLayoutConstraint?
    private var narrow: [NSLayoutConstraint] = []
    private var wide: [NSLayoutConstraint] = []
    private var observers = Set<AnyCancellable>()
    private var isShown = false

    /// Set while the map's controls are hidden.
    var covered = false {
        didSet { if covered != oldValue { update(model.card, now: model.now) } }
    }
    /// Set while the native map has a panel in the top right corner.
    var panelOpen = false {
        didSet { if panelOpen != oldValue { update(model.card, now: model.now) } }
    }

    /// The narrowest a card beside a panel gets.
    private static let leastWidth: CGFloat = 200
    /// What a panel and the buttons right of it take, with a gutter.
    private static let panelRoom = ChromeTheme.controlColumn + StormSheet.panelWidth + ChromeTheme.gutter
    /// Under the page's way back from its 3D map, a 32 pt button on the line
    /// under the status pill, at 60 pt. The page says nothing of when it is up.
    private static let webTop: CGFloat = 60 + 32 + ChromeTheme.gutter

    init(over map: ViewController, model: StormProximityModel = SharedStormProximity) {
        self.map = map
        self.model = model
        card.rootView = AnyView(StormCardView(model: model,
                                              open: { [weak self] in self?.openDetails() },
                                              close: { [weak self] in self?.close() },
                                              resized: { [weak self] height in self?.height?.constant = height.rounded(.up) }))
        // As high as the card says it is (`resized`): a host's own size is that of one long line.
        card.sizingOptions = []
        card.safeAreaRegions = []
        install(in: map)
        model.$card.combineLatest(model.$now)
            .sink { [weak self] card, now in self?.update(card, now: now) }
            .store(in: &observers)
        model.onNews = { [weak self] news, storm in self?.tell(news, storm) }
    }

    private func install(in map: ViewController) {
        let view: UIView = card.view, area = map.view.safeAreaLayoutGuide
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        view.alpha = 0
        map.addChild(card)
        map.view.addSubview(view)
        card.didMove(toParent: map)

        // Lower where the native map has something there (`NativeMapView.makeRoom`).
        let top = view.topAnchor.constraint(equalTo: area.topAnchor, constant: Self.webTop)
        top.priority = .defaultHigh
        self.top = top
        let height = view.heightAnchor.constraint(equalToConstant: 80)
        self.height = height
        // The disc columns, left and right, reach equally far in.
        NSLayoutConstraint.activate([top, height, view.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: ChromeTheme.controlColumn)])
        narrow = [view.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -ChromeTheme.controlColumn)]
        let width = view.widthAnchor.constraint(equalToConstant: 360)
        width.priority = .defaultHigh
        let clearOfPanel = view.trailingAnchor.constraint(
            lessThanOrEqualTo: area.trailingAnchor, constant: -Self.panelRoom)
        clearOfPanel.priority = UILayoutPriority(999)
        wide = [width, clearOfPanel, view.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.leastWidth)]
        layOut(for: map.traitCollection)
        map.registerForTraitChanges([UITraitHorizontalSizeClass.self]) { [weak self] (map: ViewController, _: UITraitCollection) in
            self?.layOut(for: map.traitCollection)
        }
    }

    private func layOut(for traits: UITraitCollection) {
        let isWide = traits.horizontalSizeClass == .regular
        NSLayoutConstraint.deactivate(isWide ? narrow : wide)
        NSLayoutConstraint.activate(isWide ? wide : narrow)
    }

    /// The native map came or went.
    func mapChanged() {
        top?.constant = map?.nativeMap == nil ? Self.webTop : NativeMapView.topLineHeight + ChromeTheme.gutter
        map?.nativeMap?.makeRoom(for: isShown ? card.view : nil)
    }

    /// A panel is up in a window too narrow for the card beside it. A window
    /// resized meanwhile is seen at the model's next tick.
    private var isCrowdedOut: Bool {
        guard panelOpen, let view = map?.view else { return false }
        return view.safeAreaLayoutGuide.layoutFrame.width < ChromeTheme.controlColumn + Self.leastWidth + Self.panelRoom
    }

    private func update(_ card: StormCard, now: Date) {
        let wanted = card.isShown(now: now) && !covered && !isCrowdedOut
        if wanted != isShown { show(wanted) }
        // Nothing left to tell. An ended storm keeps its details until they are closed.
        if card.storm == nil, let details {
            self.details = nil
            details.dismiss(animated: true)
        }
    }

    /// Fades, without moving, so that Reduce Motion needs nothing else.
    private func show(_ shown: Bool) {
        isShown = shown
        mapChanged()
        let view: UIView = card.view
        if shown { view.isHidden = false }
        UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState) {
            view.alpha = shown ? 1 : 0
        } completion: { [weak self] _ in
            // Shown again meanwhile, it stays.
            if self?.isShown == false { view.isHidden = true }
        }
    }

    private func close() {
        model.close()
        // The element VoiceOver was on is gone.
        UIAccessibility.post(notification: .layoutChanged, argument: nil)
    }

    /// Says a new phase to VoiceOver, with a tap for a storm that is new or here.
    private func tell(_ news: StormCard.News, _ storm: StormApproach) {
        guard isShown || details != nil else { return }
        let phase = StormApproachRules.phase(storm)
        if news != .found, phase == .approaching || phase == .overhead {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        let now = Date(), stale = StormApproachRules.isStale(storm, now: now)
        let words = [StormApproachRules.text(storm, at: now).title,
                     StormApproachRules.leadText(storm, now: now, stale: stale),
                     StormApproachRules.detailText(storm, now: now, stale: stale)].compactMap { $0 }
        UIAccessibility.post(notification: .announcement, argument: words.joined(separator: ". "))
    }

    /// A popover from the card on an iPad, which is a sheet on a phone.
    private func openDetails() {
        guard let map, details?.presentingViewController == nil, let storm = model.card.storm else { return }
        let content = UIHostingController(rootView: StormProximityDetails(model: model, opened: storm))
        content.title = NSLocalizedString("storm_proximity_name", comment: "the storm heading for the phone")
        content.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak content] _ in
            content?.dismiss(animated: true)
        })
        let sheet = UINavigationController(rootViewController: content)
        sheet.modalPresentationStyle = .popover
        sheet.preferredContentSize = CGSize(width: 380, height: 560)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = card.view
            popover.permittedArrowDirections = [.up, .left]
            popover.adaptiveSheetPresentationController.detents = [.medium(), .large()]
            popover.adaptiveSheetPresentationController.prefersGrabberVisible = true
        }
        // Over the map's own sheet when one is up: a storm's leaves the map,
        // and the card on it, in use.
        guard map.presentOnTop(sheet) else { return }
        details = sheet
    }
}
