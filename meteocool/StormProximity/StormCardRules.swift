//
//  StormCardRules.swift
//  meteocool
//
//  When the card over the map is up: from the answers of the storm heading
//  for the phone, one after another, what the card shows, whether it is
//  hidden, and which change is worth telling.
//
//  No app dependencies here: `scripts/check.sh` compiles this file with
//  StormApproachRules.swift and what that needs alone.
//

import Foundation

struct StormCard: Equatable, Sendable {
    /// An ended storm's card goes away by itself after this long.
    static let endedFor: TimeInterval = 60
    /// Shown as out of date from `StormApproachRules.staleAfter` on, a storm
    /// the radar saw longer ago than this is no longer shown at all.
    static let dropAfter: TimeInterval = 30 * 60

    enum News: Equatable, Sendable {
        /// The first answer has a storm: it may have been under way for long.
        case found
        /// There was none a moment ago.
        case began
        /// It arrived, starts to move away, or is over.
        case changed
    }

    private(set) var storm: StormApproach?
    /// Closed by the user, for as long as this storm is on its way or moving away.
    private var closed = false
    /// The last phase taken, also of one dropped since as out of date.
    private var last: StormApproachRules.Phase?
    /// When its end was first seen here.
    private var endedAt: Date?
    private var answered = false

    /// Takes the backend's answer; what of it is news.
    mutating func receive(_ answer: StormApproach?, now: Date) -> News? {
        let first = !answered
        answered = true
        guard let answer else {
            storm = nil
            closed = false
            last = nil
            endedAt = nil
            return nil
        }
        // Too old to show, but still the storm that was closed.
        guard !Self.isTooOld(answer, now: now) else {
            storm = nil
            return nil
        }
        let before = storm.map(StormApproachRules.phase), phase = StormApproachRules.phase(answer)
        // Another storm after one that ended, and a storm that is here now, whatever was closed.
        if before == .ended, phase != .ended { closed = false }
        if phase == .overhead, before != .overhead { closed = false }
        // One that was here or moving away and is on its way: the next storm
        // took over, which no "ended" says, or the same one turned back. Also
        // after a while without answers, the app away or the phone offline.
        if phase == .approaching, last == .passing || last == .overhead { closed = false }
        last = phase
        endedAt = phase == .ended ? endedAt ?? now : nil
        storm = answer
        guard let before else { return first ? .found : .began }
        return before == phase ? nil : .changed
    }

    /// Time went by without an answer.
    mutating func tick(now: Date) {
        if let storm, Self.isTooOld(storm, now: now) { self.storm = nil }
    }

    /// Hides it for this storm, until it is overhead or heads here again.
    mutating func close() { closed = true }

    func isShown(now: Date) -> Bool {
        guard storm != nil, !closed else { return false }
        return endedAt.map { now.timeIntervalSince($0) < Self.endedFor } ?? true
    }

    /// An ended one stays as it ended: the backend stops serving it.
    private static func isTooOld(_ storm: StormApproach, now: Date) -> Bool {
        StormApproachRules.phase(storm) != .ended
            && now.timeIntervalSince(Date(timeIntervalSince1970: TimeInterval(storm.observed))) > dropAfter
    }

    /// How long to wait before asking again after `failures` in a row: twice
    /// as long each time, five minutes at the most.
    static func pollInterval(failures: Int) -> TimeInterval {
        min(StormApproachRules.pollInterval * pow(2, Double(min(max(failures, 0), 8))), 5 * 60)
    }
}
