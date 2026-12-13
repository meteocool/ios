//
//  SectionReel.swift
//  meteocool
//
//  One line's cross-sections over time, as a reel the panel plays on its
//  own (core's `lib/sectionReel.ts`).
//
//  The map's player shows the rain from above and goes on into the
//  forecast; a section is only of what the radars saw, and its sheet covers
//  the map's player. So the panel has its own steps, its own play button and
//  its own place in time, and neither player moves the other, unless the
//  reader ties the two together: then the reel goes along with the map
//  (`follow`).
//
//  A step is one request, and one nobody asked for before takes a second or
//  more. Until it is first played only the step on screen is asked for. Then
//  they come coarse to fine, a few at a time: every fourth step first, so there
//  is motion within seconds rather than after all of them, then the ones
//  between. Each stays on screen for as long as the gap to the next one is,
//  so the rain moves at one pace while the gaps fill. What has come is kept
//  for as long as the line stays where it is, and the second time round
//  plays from memory. Paused or scrubbed it goes on loading, one at a time,
//  until all are here.
//
//  A step that could not be had is passed over, and two in a row stop it: it
//  is not the steps then. An answer of "not just now" is neither: it is
//  asked for again, less and less often, for over a minute.
//
//  No app dependencies: scripts/check.sh compiles it with
//  tests/NativeMapSectionCheck.swift (core's `sectionReel.test.ts`).
//

import Foundation

/// What the reel shows and where it is.
struct ReelState<Frame> {
    enum Trouble { case gone, failed }

    /// The steps it can show, unix seconds, oldest first.
    var steps: [Int] = []
    /// The one it is at; 0 without any.
    var step = 0
    var playing = false
    /// The steps already here.
    var loaded = Set<Int>()
    /// What is on screen: the step's own picture, or the one before it while that is on its way.
    var frame: Frame?
    /// Whether the step, or while playing the one after it, is still on its way.
    var waiting = false
    /// Why the step has no picture: no longer kept, or it could not be had.
    var trouble: Trouble?
}

/// What a step was answered with.
enum ReelAnswer<Frame> {
    case frame(Frame)
    /// No longer kept: nothing to try again for.
    case gone
    /// Not just now: worth a longer wait than any other failure.
    case busy
    case failed
}

struct ReelTiming {
    /// How long a step stays on screen while playing, all of them here.
    var frame = 0.45
    /// How long the last one does before the reel starts over.
    var last = 1.2
    /// How long before a step that failed is tried again; doubled each time, up to four times it.
    var retry = 2.0
    /// How long the scrubber rests on a step before it is asked for: a scrub passes many.
    var settle = 0.15
}

@MainActor
final class SectionReel<Frame> {
    typealias Load = (_ step: Int, _ answer: @escaping @MainActor (ReelAnswer<Frame>) -> Void) -> Void

    /// How many steps are asked for at once while playing (`AT_ONCE`); the
    /// one being waited for is asked for alone, so it comes soonest.
    private static var atOnce: Int { 2 }
    private static var mostTries: Int { 2 }
    private static var mostBusyTries: Int { 10 }
    /// How many steps in a row may fail before it stops (`FAILURES`).
    private static var mostFailures: Int { 2 }
    /// How coarse the reel starts, in steps of what it ends at, halved each time round.
    private static var passes: [Int] { [4, 2, 1] }
    /// The most it plays: a past window of a day is played at half hours, and scrubbed at every step.
    private static var most: Int { 48 }

    private var steps: [Int] = []
    /// The step it is at; 0 without any.
    private(set) var step = 0
    private var playing = false
    private var frame: Frame?
    private var held: [Int: Frame] = [:]
    private var lost: [Int: ReelState<Frame>.Trouble] = [:]
    /// The steps on their way, each by the request it is wanted from: an
    /// answer to any other is let go.
    private var coming: [Int: Int] = [:]
    private var requests = 0
    /// To the next step while playing; to asking for the one scrubbed to while not.
    private var timer: Task<Void, Never>?
    /// Whether the step on screen has had its time, and the next is all that is missing.
    private var due = false
    /// The steps that failed since the last that came.
    private var failures = 0
    /// Going along with another player that is playing.
    private(set) var riding = false
    /// Played since the line was drawn: the rest is worth having, playing or not.
    private var started = false

    private let load: Load
    private let publish: (ReelState<Frame>) -> Void
    private let timing: ReelTiming

    init(timing: ReelTiming = ReelTiming(), load: @escaping Load, publish: @escaping (ReelState<Frame>) -> Void) {
        self.timing = timing
        self.load = load
        self.publish = publish
    }

    /// A new line, or other steps altogether: forget every picture and stand
    /// still at `step`. The one on screen stays until its own is here.
    func show(_ steps: [Int], at step: Int) {
        forget()
        self.steps = steps
        self.step = step
        fill()
        tell()
    }

    /// Nothing to show: no line.
    func clear() {
        forget()
        steps = []
        step = 0
        frame = nil
        tell()
    }

    /// The newest step moved on. At the newest and standing still the reel
    /// goes with it; anywhere else it stays.
    func extend(_ next: [Int]) {
        guard let first = next.first, let last = next.last, next != steps, let end = steps.last else { return }
        let atEnd = step == end
        steps = next
        held = held.filter { $0.key >= first }
        if atEnd, !playing { move(to: last) } else if step < first { move(to: first) }
        fill()
        tell()
    }

    /// The reader's hand on the scrubber: there, and standing still.
    func seek(_ step: Int) {
        halt()
        if step != self.step { move(to: step) }
        // What is on its way makes room for this one, if this one is missing.
        if !started || held[step] == nil { drop() }
        after(timing.settle) { $0.fill() }
        tell()
    }

    /// Goes where another player is: to its step, or the nearest there is.
    /// While that one is `running` the rest is asked for ahead of it, as when
    /// playing; a step it passes before its picture is here keeps the one
    /// before it.
    func follow(_ other: Int, running: Bool) {
        guard let step = steps.last(where: { $0 <= other }) ?? steps.first else { return }
        guard step != self.step || running != riding || playing else { return }
        guard running else { return seek(step) }
        if !riding {
            pardon()
            halt()
            riding = true
            started = true
        }
        if step != self.step { move(to: step) }
        fill()
        tell()
    }

    func play() {
        guard !playing, steps.count > 1 else { return }
        // Pressed again after a run that lost some: they are worth another try.
        pardon()
        halt()
        playing = true
        started = true
        advance()
    }

    func pause() {
        guard playing else { return }
        halt()
        fill()
        tell()
    }

    func toggle() {
        if playing { pause() } else { play() }
    }

    /// The panel's retry.
    func retry() {
        pardon()
        failures = 0
        fill()
        tell()
    }

    private func pardon() {
        lost = lost.filter { $0.value == .gone }
    }

    private func forget() {
        halt()
        started = false
        coming = [:]
        held = [:]
        lost = [:]
    }

    private func halt() {
        playing = false
        riding = false
        due = false
        failures = 0
        timer?.cancel()
        timer = nil
    }

    private func move(to step: Int) {
        self.step = step
        frame = lost[step] == nil ? held[step] ?? frame : nil
    }

    private func after(_ seconds: Double, _ then: @escaping @MainActor (SectionReel) -> Void) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            then(self)
        }
    }

    /// How many steps apart the ones played are once all are here.
    private var finest: Int {
        max(1, Int((Double(steps.count - 1) / Double(Self.most)).rounded(.up)))
    }

    /// The steps after the one on screen, round the end, every `stride`th
    /// counted back from the newest, that may still have a picture.
    private func ahead(_ stride: Int) -> [Int] {
        let at = steps.firstIndex(of: step) ?? -1, last = steps.count - 1
        guard last > 0 else { return [] }
        return (0 ..< last).map { (at + 1 + $0) % steps.count }
            .filter { (last - $0) % stride == 0 }
            .map { steps[$0] }
            .filter { lost[$0] == nil }
    }

    /// The step to play next: the first that is here, but none of the coarse ones left out.
    private var next: Int? {
        let coarse = Set(ahead(finest * Self.passes[0]))
        return ahead(finest).first { held[$0] != nil || coarse.contains($0) }
    }

    /// To the next step, if it is here; else as soon as it is.
    private func advance() {
        guard !ahead(finest).isEmpty else {
            halt()
            tell()
            return
        }
        if let next, held[next] != nil {
            due = false
            move(to: next)
            after(dwell) { $0.advance() }
        } else {
            due = true
        }
        fill()
        tell()
    }

    /// How long the step on screen stays: the gap to the next one, at the pace the whole reel plays.
    private var dwell: Double {
        guard let next, let to = steps.firstIndex(of: next), let at = steps.firstIndex(of: step), to > at else { return timing.last }
        return timing.frame * min(max(Double(to - at) / Double(finest), 1), Double(Self.passes[0]))
    }

    /// Standing still, a step scrubbed or played past is not worth waiting for.
    private func drop() {
        coming = coming.filter { $0.key == step }
    }

    /// Ask for what is missing: the step on screen, and once played the others, coarse to fine.
    private func fill() {
        guard !steps.isEmpty else { return }
        let moving = playing || riding
        if !started { drop() }
        // Not playing, it has nothing to stop when they fail: it only asks for no more.
        let rest = started && (playing || failures < Self.mostFailures)
        let wanted = [step] + (rest ? Self.passes.flatMap { ahead(finest * $0) } : [])
        for step in wanted {
            guard coming.count < (moving && !due ? Self.atOnce : 1) else { return }
            if held[step] == nil, lost[step] == nil, coming[step] == nil { ask(step) }
        }
    }

    private func ask(_ step: Int) {
        requests += 1
        let request = requests
        coming[step] = request
        attempt(step, request: request, tries: 1)
    }

    private func attempt(_ step: Int, request: Int, tries: Int) {
        load(step) { [weak self] answer in
            guard let self, self.coming[step] == request else { return }
            let most = switch answer {
            case .frame, .gone: 1
            case .busy: Self.mostBusyTries
            case .failed: Self.mostTries
            }
            if tries < most {
                Task { [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(for: .seconds(self.timing.retry * min(pow(2, Double(tries - 1)), 4)))
                    if self.coming[step] == request { self.attempt(step, request: request, tries: tries + 1) }
                }
                return
            }
            self.came(step, answer)
        }
    }

    private func came(_ step: Int, _ answer: ReelAnswer<Frame>) {
        coming[step] = nil
        switch answer {
        case .frame(let picture):
            held[step] = picture
            failures = 0
            if step == self.step { frame = picture }
        case .gone:
            lost[step] = .gone
            // Not the picture before it: that was another line's, or another step's.
            if step == self.step { frame = nil }
        case .busy, .failed:
            lost[step] = .failed
            if step == self.step { frame = nil }
            failures += 1
            if playing, failures >= Self.mostFailures {
                halt()
                started = false
                move(to: step)
            }
        }
        if playing, due {
            advance()
        } else {
            fill()
            tell()
        }
    }

    private func tell() {
        let trouble = lost[step]
        publish(ReelState(steps: steps, step: step, playing: playing || riding, loaded: Set(held.keys), frame: frame,
                          waiting: !steps.isEmpty && trouble == nil && (due || held[step] == nil), trouble: trouble))
    }
}
