//
//  GroundReports.swift
//  meteocool
//
//  "What's falling here?": one tap says it, and the radar's own reading for
//  the same spot comes back beside it. Native only. The position goes out in
//  the one request and nowhere else; nothing of a report is kept on the phone.
//

import Combine
import CoreLocation
import MapKit
import SwiftUI
import UIKit

/// What the button and the panel show.
@MainActor
final class GroundReportState: ObservableObject {
    enum Problem: Equatable {
        case noLocation, imprecise, offline, refused, failed
        case limited(TimeInterval?)
    }

    enum Phase: Equatable {
        case asking
        /// Hail was chosen: how large?
        case sizing
        case sending
        case compared(ReportRules.Report, ReportRules.Comparison)
        /// It was not sent, and could be again.
        case problem(Problem, ReportRules.Report)
    }

    @Published var phase = Phase.asking
    @Published var open = false
    @Published var dark = false
    var toggle: () -> Void = {}
    var close: () -> Void = {}
    var choose: (ReportRules.Falling) -> Void = { _ in }
    var send: (ReportRules.Report) -> Void = { _ in }
    var again: () -> Void = {}
}

/// The button in the left column, the panel in the dock, and the sending.
@MainActor
final class GroundReports: NativeMapFeature, LocationObserver {
    private weak var map: NativeMapContext?
    let state = GroundReportState()
    /// The panel opened: another in its place is put away.
    var onOpen: () -> Void = {}
    private var button: UIView?
    private var panel: UIView?
    private var sending: Task<Void, Never>?
    /// When the last answer was compared, or turned out not to be sent.
    private var settledAt = Date.distantPast
    private var observers = Set<AnyCancellable>()

    /// Without a cache, so no answer about a position is kept on disk.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.value]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private static let owner = "report"

    func attach(to map: NativeMapContext) {
        self.map = map
        state.toggle = { [weak self] in self?.toggle() }
        state.close = { [weak self] in self?.close() }
        state.choose = { [weak self] falling in
            if falling == .hail { self?.move(to: .sizing) } else { self?.send(ReportRules.Report(falling: falling)) }
        }
        state.send = { [weak self] in self?.send($0) }
        state.again = { [weak self] in self?.move(to: .asking) }

        let button = map.addToLeftColumn(GroundReportButton(state: state))
        button.isHidden = true
        self.button = button
        let panel = map.addToDock(GroundReportPanel(state: state))
        panel.isHidden = true
        self.panel = panel

        map.model.$isDark
            .sink { [weak self] dark in self?.state.dark = dark }
            .store(in: &observers)
        Publishers.CombineLatest(map.model.$covers, map.model.$trayHidden)
            .sink { [weak self] _, _ in DispatchQueue.main.async { self?.updateOffer() } }
            .store(in: &observers)
        // What it says changes its height: measured again, or it spills over the bars under it.
        state.objectWillChange
            .sink { [weak self] in DispatchQueue.main.async { self?.panel?.invalidateIntrinsicContentSize() } }
            .store(in: &observers)
        // One of the map's sheets at a time.
        map.model.sheetOpened
            .sink { [weak self] owner in if owner != Self.owner { self?.close() } }
            .store(in: &observers)
    }

    func settingsDidChange() { updateOffer() }
    func capabilityDidChange(_ capability: NativeMapModel.Capability) { updateOffer() }
    func windowDidChange(_ window: RadarWindow?) { updateOffer() }

    /// After a while the answer, compared or not sent, was of another moment.
    func wake() {
        switch state.phase {
        case .compared, .problem: if Date().timeIntervalSince(settledAt) > 300 { move(to: .asking) }
        case .asking, .sizing, .sending: break
        }
    }

    /// Nor is an old one sent again from a panel left open.
    func tick() { if case .problem = state.phase { wake() } }

    /// An answer still waiting for a position would go out later, as if it
    /// were of then: it is asked for again.
    func stop() {
        guard sending != nil else { return }
        cancelSending()
        state.phase = .asking
    }

    private func cancelSending() {
        sending?.cancel()
        sending = nil
    }

    /// Offered where the dock is, in the Experimental Features mode only,
    /// and live: a report is of now. The mode can switch while the map is
    /// up: it reaches here as a settings change.
    private func updateOffer() {
        guard let map else { return }
        let capability = map.model.capability
        let offered = MeteocoolEnvironment.current.hasExperimentalFeatures && map.model.window == nil
            && (capability == .radar || capability == .lightning) && !map.model.trayHidden
        button?.isHidden = !offered || !map.model.covers.isEmpty
        if !offered, state.open { close() }
        // Nor to the other backend.
        if !MeteocoolEnvironment.current.hasExperimentalFeatures { cancelSending() }
    }

    // MARK: - The panel

    private func toggle() {
        if state.open { close() } else { open() }
    }

    private func open() {
        onOpen()
        map?.model.sheetOpened.send(Self.owner)
        if sending == nil { state.phase = .asking }
        state.open = true
        updatePanel()
        announce()
    }

    /// An answer on its way still goes out: it was given.
    func close() {
        guard state.open else { return }
        state.open = false
        updatePanel()
    }

    private func updatePanel() {
        guard let panel, panel.isHidden == state.open else { return }
        let shown = state.open
        UIView.animate(withDuration: 0.2) {
            panel.isHidden = !shown
            panel.alpha = shown ? 1 : 0
            panel.invalidateIntrinsicContentSize()
            panel.superview?.layoutIfNeeded()
        }
        dockDidLayout()
    }

    func dockDidLayout() {
        if let panel { map?.makeRoom(for: panel, shown: state.open, owner: Self.owner) }
    }

    private func move(to phase: GroundReportState.Phase) {
        state.phase = phase
        announce()
    }

    private func announce() {
        if state.open, let panel { UIAccessibility.post(notification: .screenChanged, argument: panel) }
    }

    /// Speaks what came of an answer, whose button is gone from under the focus.
    private func say(_ words: String) {
        guard state.open else { return }
        let spoken = NSAttributedString(string: words, attributes: [.accessibilitySpeechAnnouncementPriority: UIAccessibilityPriority.high])
        DispatchQueue.main.async { UIAccessibility.post(notification: .announcement, argument: spoken) }
    }

    // MARK: - Sending

    private func send(_ report: ReportRules.Report) {
        sending?.cancel()
        state.phase = .sending
        say(ReportText.t("sending"))
        sending = Task { [weak self] in
            let phase = await self?.sent(report)
            // Put away, or another was sent, meanwhile.
            guard let self, let phase, !Task.isCancelled else { return }
            self.sending = nil
            self.settledAt = Date()
            self.state.phase = phase
            guard self.state.open else { return }
            switch phase {
            case .compared(_, let comparison):
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.say(ReportText.t(comparison.verdict.rawValue))
            case .problem(let problem, _):
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                self.say(ReportText.problem(problem))
            case .asking, .sizing, .sending: break
            }
        }
    }

    private func sent(_ report: ReportRules.Report) async -> GroundReportState.Phase {
        // Allowed and not found, or only roughly: the location button brings nothing better.
        guard let fix = await position() else { return .problem(located ? .imprecise : .noLocation, report) }
        guard fix.horizontalAccuracy <= ReportRules.leastAccuracy else { return .problem(.imprecise, report) }
        guard let token = await token() else { return .problem(.refused, report) }
        let place = ReportRules.Place(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude, accuracy: fix.horizontalAccuracy)
        guard !Task.isCancelled,
              let request = ReportRules.request(api: NetworkHelper.apiURL, token: token, report: report, place: place,
                                                language: AlertLanguage.current) else { return .problem(.failed, report) }
        do {
            let (data, response) = try await Self.session.data(for: request)
            guard let response = response as? HTTPURLResponse else { return .problem(.failed, report) }
            switch ReportRules.outcome(status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"), data: data) {
            case .compared(let comparison): return .compared(report, comparison)
            case .limited(let wait): return .problem(.limited(wait), report)
            case .refused: return .problem(.refused, report)
            case .failed:
                // The status alone: the body went out with a position.
                NSLog("Ground report failed (HTTP %d)", response.statusCode)
                return .problem(.failed, report)
            }
        } catch {
            return .problem(.offline, report)
        }
    }

    /// The token the phone gets alerts by, asked for if it never had one:
    /// that needs no permission, and turns no alert on.
    private func token() async -> String? {
        #if DEBUG && targetEnvironment(simulator)
        // The loopback recorder's synthetic token, as `NotificationManager` registers with.
        if NetworkHelper.simulatorTestAPI != nil { return String(repeating: "a", count: 64) }
        #endif
        if let token = SharedNotificationManager.reportToken { return token }
        UIApplication.shared.registerForRemoteNotifications()
        for _ in 0 ..< 20 where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if let token = SharedNotificationManager.reportToken { return token }
        }
        return nil
    }

    // MARK: - Where the person is

    /// The newest fix there is, if it is no older than `age`.
    private func known(within age: TimeInterval) -> CLLocation? {
        [map?.model.userLocation, SharedLocationUpdater.getCurrentLocation()].compactMap { $0 }
            .filter { $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) <= age }
            .max { $0.timestamp < $1.timestamp }
    }

    private var located: Bool { [.authorizedAlways, .authorizedWhenInUse].contains(SharedLocationUpdater.authorizationStatus) }

    /// Where the person is now: a fresh fix, or one asked for and waited for
    /// a little. Without permission it is asked for first.
    private func position() async -> CLLocation? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MC_USER_LOCATION"] != nil { return map?.model.userLocation }
        #endif
        if SharedLocationUpdater.authorizationStatus == .notDetermined {
            await withCheckedContinuation { answered in
                SharedLocationUpdater.requestAuthorization { _, _ in answered.resume() }
            }
        } else if !located {
            // Says where to allow it.
            SharedLocationUpdater.requestLocation(observer: self, explicit: true)
        }
        guard located else { return nil }
        if let fix = known(within: ReportRules.freshFix), fix.horizontalAccuracy <= ReportRules.leastAccuracy { return fix }
        // Only roughly known by the user's choice: waiting brings nothing better.
        if CLLocationManager().accuracyAuthorization == .fullAccuracy, let fix = await Self.nextFix() { return fix }
        return known(within: ReportRules.oldestFix)
    }

    /// The next good fix, waited for eight seconds.
    private nonisolated static func nextFix() async -> CLLocation? {
        await withTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let fix = update.location, abs(fix.timestamp.timeIntervalSinceNow) <= ReportRules.freshFix,
                           (0 ... ReportRules.leastAccuracy).contains(fix.horizontalAccuracy) { return fix }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// A fix is read when a report is sent; the prompt's own needs nothing here.
    func notify(location: CLLocation) {}
}

extension NativeMapContext {
    /// Puts the app's own controls away while a panel of the dock reaches up
    /// to them: with large text, or on a small phone. They lie over the map's
    /// view, and so over the panel's Close button.
    func makeRoom(for panel: UIView, shown: Bool, owner: String) {
        guard shown else {
            if model.covers.contains(owner) { model.covers.remove(owner) }
            return
        }
        // Until it closes, or they would come and go with what it says.
        guard !model.covers.contains(owner) else { return }
        view.layoutIfNeeded()
        // The right-hand column: five discs of 52 pt, 8 apart, 12 under the status bar.
        let column = view.safeAreaInsets.top + 12 + 5 * 52 + 4 * 8
        if panel.convert(panel.bounds, to: view).minY < column { model.covers.insert(owner) }
    }
}
