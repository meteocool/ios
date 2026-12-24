import Foundation

// Checks StormCard: when the card over the map comes, stays away and goes,
// and which answer is worth a word to VoiceOver.

@main
enum StormCardCheck {
    static func check(_ condition: Bool, _ message: String, line: Int = #line) {
        guard !condition else { return }
        print("StormCardCheck failed at line \(line): \(message)")
        exit(1)
    }

    static func main() {
        let start = Date(timeIntervalSince1970: 1_766_580_000)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        func storm(_ phase: String, _ outcome: String? = nil, seen: TimeInterval = 0) -> StormApproach {
            StormApproach(phase: phase, outcome: outcome, over: true, observed: Int(at(seen).timeIntervalSince1970),
                          headline: .init(title: "Storm", detail: nil, times: nil))
        }

        // MARK: Coming and going

        var card = StormCard()
        check(!card.isShown(now: start), "nothing asked yet")
        check(card.receive(nil, now: start) == nil && !card.isShown(now: start), "no storm")
        check(card.receive(storm("approaching"), now: start) == .began && card.isShown(now: start), "one comes up")
        check(card.receive(storm("approaching", seen: 30), now: at(30)) == nil, "the same again is no news")
        check(card.receive(storm("overhead", seen: 60), now: at(60)) == .changed, "it arrives")
        check(card.receive(storm("passing", seen: 90), now: at(90)) == .changed, "it moves away")
        check(card.receive(storm("ended", "passed", seen: 90), now: at(120)) == .changed && card.isShown(now: at(120)), "it is over")
        check(card.receive(storm("ended", "passed", seen: 90), now: at(150)) == nil && card.isShown(now: at(179)), "said for a minute")
        check(!card.isShown(now: at(180)), "counted from when it was first said")
        check(card.storm != nil, "while the details can still show it")
        check(card.receive(storm("approaching", seen: 200), now: at(200)) == .changed && card.isShown(now: at(200)), "the next storm")
        check(card.receive(nil, now: at(230)) == nil && card.storm == nil && !card.isShown(now: at(230)), "none any more")

        card = StormCard()
        check(card.receive(storm("approaching"), now: start) == .found, "one under way when the app opens")

        // MARK: Closing

        for phase in ["approaching", "passing"] {
            card = StormCard()
            _ = card.receive(storm(phase), now: start)
            card.close()
            check(!card.isShown(now: start), "closed")
            _ = card.receive(storm(phase, seen: 30), now: at(30))
            check(!card.isShown(now: at(30)), "it stays closed")
            _ = card.receive(storm("overhead", seen: 60), now: at(60))
            check(card.isShown(now: at(60)), "until the storm is here")
        }
        card.close()
        _ = card.receive(storm("overhead", seen: 90), now: at(90))
        check(!card.isShown(now: at(90)), "closed while it is here, it stays closed")
        _ = card.receive(storm("ended", "died", seen: 90), now: at(120))
        check(!card.isShown(now: at(120)), "and says nothing of its end")
        _ = card.receive(storm("approaching", seen: 150), now: at(150))
        check(card.isShown(now: at(150)), "the next storm is another")
        card.close()
        _ = card.receive(nil, now: at(180))
        _ = card.receive(storm("approaching", seen: 210), now: at(210))
        check(card.isShown(now: at(210)), "so is one after none")

        // The backend goes straight on with the next storm when one ends
        // while another is on its way, and a storm can turn back.
        for phase in ["passing", "overhead"] {
            card = StormCard()
            _ = card.receive(storm(phase), now: start)
            card.close()
            check(card.receive(storm("approaching", seen: 30), now: at(30)) == .changed && card.isShown(now: at(30)),
                  "one on its way after one \(phase)")
            card.close()
            _ = card.receive(storm("approaching", seen: 60), now: at(60))
            check(!card.isShown(now: at(60)), "closed again, it stays closed")
            _ = card.receive(storm("passing", seen: 90), now: at(90))
            check(!card.isShown(now: at(90)), "and as it moves away")
            // The app was away until that one was too old to show.
            card.tick(now: at(40 * 60))
            check(card.storm == nil, "dropped")
            _ = card.receive(storm("approaching", seen: 40 * 60), now: at(40 * 60))
            check(card.isShown(now: at(40 * 60)), "the next one, though nothing was heard in between")
        }

        // MARK: Out of date

        card = StormCard()
        _ = card.receive(storm("approaching"), now: start)
        card.tick(now: at(30 * 60))
        check(card.isShown(now: at(30 * 60)), "out of date, and shown so")
        card.close()
        card.tick(now: at(30 * 60 + 1))
        check(card.storm == nil, "then dropped")
        check(card.receive(storm("approaching"), now: at(30 * 60 + 2)) == nil && card.storm == nil, "nor taken again")
        _ = card.receive(storm("approaching", seen: 31 * 60), now: at(32 * 60))
        check(card.storm != nil && !card.isShown(now: at(32 * 60)), "the radar is back: still the storm that was closed")
        card = StormCard()
        _ = card.receive(storm("ended", "passed"), now: at(40 * 60))
        check(card.isShown(now: at(40 * 60)), "an end is never out of date")

        // MARK: Asking

        check(StormCard.pollInterval(failures: 0) == 30, "every 30 s")
        check([1, 2, 3, 4, 50].map { StormCard.pollInterval(failures: $0) } == [60, 120, 240, 300, 300], "backing off")

        print("StormCardCheck passed")
    }
}
