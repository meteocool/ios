//
//  StormProximityModel.swift
//  meteocool
//
//  Asks the backend for the storm heading for the phone, while the map is in
//  front and the user has the mode on, and keeps the answer for the card over
//  the map (`StormCardHost`). With the app closed, the storm's Live Activity
//  tells of it instead.
//

import Combine
import UIKit

@MainActor let SharedStormProximity = StormProximityModel()

@MainActor final class StormProximityModel: ObservableObject {
    @Published private(set) var card = StormCard()
    /// The clock the card counts down by, set every few seconds while there is a storm.
    @Published private(set) var now = Date()
    /// What of an answer is news, once `card` has it.
    var onNews: ((StormCard.News, StormApproach) -> Void)?

    /// Whether the map is in front: set by the view controller.
    var active = false {
        didSet {
            guard active != oldValue else { return }
            tick()
            follow()
        }
    }

    private var asking: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var lastAsked: Date?
    private var failures = 0

    /// A registration that finishes just after an answer is not worth another.
    private static let settled: TimeInterval = 10

    /// No answer is kept on disk.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": UserAgent.value]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    init() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(follow), name: StormProximityConsent.didChange, object: nil)
        // Rain alerts turned on or off: without them the backend has no registration.
        center.addObserver(self, selector: #selector(follow), name: NSNotification.Name("SettingsChanged"), object: nil)
        center.addObserver(self, selector: #selector(environmentChanged), name: MeteocoolEnvironment.didChange, object: nil)
    }

    /// The card's close button.
    func close() { card.close() }

    /// A registration was accepted. `known`: only its fix is new, and while
    /// driving with CarPlay one follows another every second.
    func registered(known: Bool) {
        let recent = lastAsked.map { Date().timeIntervalSince($0) < Self.settled } ?? false
        guard asking != nil, !known || !recent else { return }
        failures = 0
        ask()
    }

    // MARK: - Asking

    private var isOn: Bool { StormProximityConsent.isOn && SharedNotificationManager.enabled }

    /// Starts asking, or stops, as the mode and the app now are.
    @objc private func follow() {
        if !isOn, card != StormCard() { card = StormCard() }
        if !isOn || !active {
            asking?.cancel()
            asking = nil
        } else if asking == nil {
            failures = 0
            ask()
        }
        runClock()
    }

    /// The other deployment knows another storm, or none.
    @objc private func environmentChanged() {
        asking?.cancel()
        asking = nil
        card = StormCard()
        follow()
    }

    /// Asks at once, and again and again after that.
    private func ask() {
        asking?.cancel()
        asking = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.askOnce() else { return }
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
        }
    }

    /// One question; how long to wait before the next, nil once this is over.
    private func askOnce() async -> TimeInterval? {
        lastAsked = Date()
        // Not registered yet: `registered` asks as soon as it is.
        guard let token = StormLogViewController.registeredToken else { return interval }
        let answer = await Self.fetch(StormApproachRules.request(api: NetworkHelper.apiURL, token: token))
        guard !Task.isCancelled else { return nil }
        if let answer {
            failures = 0
            receive(answer.storm)
        } else {
            failures += 1
        }
        return interval
    }

    private var interval: TimeInterval {
        #if DEBUG && targetEnvironment(simulator)
        // UI tests do not wait half a minute for each state.
        if let seconds = ProcessInfo.processInfo.environment["MC_STORM_POLL"].flatMap({ TimeInterval($0) }), seconds > 0 { return seconds }
        #endif
        return StormCard.pollInterval(failures: failures)
    }

    private static func fetch(_ request: URLRequest) async -> StormApproachAnswer? {
        guard let (data, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200 ..< 300).contains(status) else { return nil }
        return StormApproachRules.decode(data)
    }

    private func receive(_ answer: StormApproach?) {
        var next = card
        let news = next.receive(answer, now: Date())
        now = Date()
        if next != card { card = next }
        runClock()
        if let news, let storm = card.storm { onNews?(news, storm) }
    }

    // MARK: - Time

    /// Counts down, goes out of date and away without the network.
    private func runClock() {
        guard active, card.storm != nil else {
            clock?.cancel()
            clock = nil
            return
        }
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        var next = card
        next.tick(now: Date())
        now = Date()
        guard next != card else { return }
        card = next
        runClock()
    }
}
