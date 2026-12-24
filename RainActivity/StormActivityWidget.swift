import ActivityKit
import SwiftUI
import WidgetKit

/// The storm Live Activity: the storm heading for the phone, how long until
/// it is here, and what the radar and the lightning say of it.
struct StormActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StormActivityAttributes.self) { context in
            // As for the rain's: the one moment this process surely sees it.
            let _ = LiveActivityAlert.record(context.state, activityID: context.activityID)
            StormActivityContent(storm: context.state, stale: context.isStale)
                .activityBackgroundTint(nil)
        } dynamicIsland: { context in
            let storm = context.state, stale = context.isStale
            LiveActivityAlert.record(storm, activityID: context.activityID)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StormSymbol(storm: storm)
                        .font(.title)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StormStrikes(storm: storm)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    StormHeadline(storm: storm, stale: stale, detailLines: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // Clear of the rounded corners, which cut into the last line.
                    StormIslandFacts(storm: storm, stale: stale)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
            } compactLeading: {
                StormSymbol(storm: storm, spoken: true)
            } compactTrailing: {
                StormGlance(storm: storm, stale: stale)
            } minimal: {
                StormSymbol(storm: storm, spoken: true)
            }
            .keylineTint(StormApproachRules.tint(storm).colour)
        }
        .supplementalActivityFamilies([.small, .medium])
    }
}

/// The Lock Screen, and with it StandBy and iPad; `small` is Apple Watch and CarPlay.
struct StormActivityContent: View {
    @Environment(\.activityFamily) private var family
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let storm: StormApproach
    let stale: Bool

    var body: some View {
        Group {
            if family == .small {
                small
            } else {
                // Large type leaves out the least first: the note, then the facts, then the detail.
                ViewThatFits(in: .vertical) {
                    lockScreen(facts: true, note: true)
                    lockScreen(facts: true, note: false)
                    lockScreen(facts: false, note: false)
                    lockScreen(facts: false, note: false, detailLines: 0)
                }
                .padding(14)
            }
        }
        .contentTransition(reduceMotion ? .identity : .interpolate)
        .accessibilityElement(children: .combine)
    }

    private func lockScreen(facts: Bool, note: Bool, detailLines: Int = 2) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                StormSymbol(storm: storm)
                    .font(.title2)
                StormHeadline(storm: storm, stale: stale, detailLines: detailLines)
            }
            StormFacts(storm: storm, stale: stale, facts: facts, note: note)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 6) {
                StormSymbol(storm: storm)
                    .font(.caption)
                StormHeadline(storm: storm, stale: stale, compact: true)
            }
            StormCountdown(storm: storm, stale: stale)
                .font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        // Dark on a dark tint, whatever the phone's: see `RainActivityWidget`.
        .environment(\.colorScheme, .dark)
        .activityBackgroundTint(.black)
    }
}

/// The backend's sentence, or that it is old.
struct StormHeadline: View {
    let storm: StormApproach
    let stale: Bool
    var compact = false
    var detailLines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
                .font(compact ? .caption.weight(.semibold) : .headline)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            if detailLines > 0, let detail {
                detail
                    .font(compact ? .caption2 : .subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(compact ? 1 : detailLines)
                    .minimumScaleFactor(0.75)
            }
        }
    }

    private var title: Text {
        let headline = storm.headline
        guard !headline.title.isEmpty, let text = headline.text(headline.title) else {
            return Text(StormApproachRules.ownTitle(storm))
        }
        return text
    }

    private var detail: Text? {
        let now = Date()
        if StormApproachRules.isOutdated(storm, now: now, stale: stale) {
            return Text(StormApproachRules.localized("storm_proximity_stale"))
        }
        let lead = StormApproachRules.lead(storm, now: now, stale: stale)
        // The countdown says it already, and the small layout has no room for both.
        guard !StormApproachRules.repeats(storm.headline.detail, lead), !(compact && StormCountdown.shows(lead, storm)),
              let detail = storm.headline.detail, !detail.isEmpty else { return nil }
        return storm.headline.text(detail)
    }
}

/// "in 12 minutes", counting itself down between updates without the app; the
/// time it was expected at once no update came (`StormApproachRules.expected`).
struct StormCountdown: View {
    let storm: StormApproach
    let stale: Bool

    var body: some View {
        let now = Date(), lead = StormApproachRules.lead(storm, now: now, stale: stale)
        let expected = StormApproachRules.expected(storm, now: now, stale: stale).map(Self.clock)
        if Self.shows(lead, storm), let text = expected ?? text(lead) {
            text
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }

    /// How far off it is stands in the detail, with the side; here only without one.
    static func shows(_ lead: StormApproachRules.Lead, _ storm: StormApproach) -> Bool {
        switch lead {
        case .arrival, .anyMinute: return true
        case .away: return (storm.headline.detail ?? "").isEmpty
        // The title says it.
        case .overhead, .none: return false
        }
    }

    /// As the backend's sentence has it (`Headline.text`).
    static func clock(_ date: Date) -> Text { Text(date, format: .dateTime.hour().minute()) }

    private func text(_ lead: StormApproachRules.Lead) -> Text? {
        switch lead {
        case .arrival(let date): return Text(.currentDate, format: .reference(to: date, allowedFields: [.hour, .minute]))
        case .anyMinute: return Text(StormApproachRules.localized("storm_proximity_any_minute"))
        case .away(let km): return Text(StormApproachRules.away(km))
        case .overhead, .none: return nil
        }
    }
}

/// The countdown large, then the height, hail and lightning, and what all of
/// it is worth.
struct StormFacts: View {
    let storm: StormApproach
    let stale: Bool
    var facts = true
    var note = true
    /// For the Dynamic Island, which has the strikes at its top and is low.
    var island = false

    var body: some View {
        VStack(alignment: .leading, spacing: island ? 2 : 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    countdown.fixedSize()
                    if facts { radar }
                }
                VStack(alignment: .leading, spacing: island ? 0 : 2) {
                    countdown
                    if facts { radar }
                }
            }
            if facts, !island, let strikes = StormApproachRules.strikes(storm) {
                StormFact(text: strikes, symbol: "bolt.fill", tint: .yellow)
            }
            if note {
                Text(StormApproachRules.localized("storm_proximity_disclaimer"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
    }

    private var countdown: some View {
        StormCountdown(storm: storm, stale: stale)
            .font((island ? Font.title3 : .title2).weight(.bold).monospacedDigit())
    }

    private var radar: some View {
        HStack(spacing: 12) {
            if let top = StormApproachRules.top(storm) {
                StormFact(text: top, symbol: "arrow.up.to.line", tint: .secondary)
            }
            if let hail = StormApproachRules.hail(storm) {
                StormFact(text: hail, symbol: "cloud.hail.fill", tint: .cyan)
            }
        }
    }
}

/// The bottom of the expanded Dynamic Island. iOS cuts the island off at
/// 160 pt, and the note comes last: with large type the height and hail go
/// before it does. Not by `ViewThatFits`: iOS offers less height than there is.
/// They stand under the countdown there, whose text iOS gives the whole width.
struct StormIslandFacts: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let storm: StormApproach
    let stale: Bool

    var body: some View {
        StormFacts(storm: storm, stale: stale, facts: typeSize <= .xLarge, island: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// The strikes beside the camera of the expanded Dynamic Island, as a number.
struct StormStrikes: View {
    let storm: StormApproach

    var body: some View {
        if let strikes = storm.strikes {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill")
                    .imageScale(.small)
                    .foregroundStyle(.yellow)
                Text(strikes, format: .number)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.callout.weight(.semibold).monospacedDigit())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StormApproachRules.strikes(storm) ?? "")
        }
    }
}

private struct StormFact: View {
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .imageScale(.small)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.footnote)
    }
}

/// What fits beside the camera.
struct StormGlance: View {
    let storm: StormApproach
    let stale: Bool

    var body: some View {
        let now = Date()
        if let expected = StormApproachRules.expected(storm, now: now, stale: stale) {
            StormCountdown.clock(expected)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else {
            lead(StormApproachRules.lead(storm, now: now, stale: stale))
        }
    }

    @ViewBuilder private func lead(_ lead: StormApproachRules.Lead) -> some View {
        switch lead {
        case .arrival(let date):
            // "12 min", not "12 minutes": the island grows over the clock with it.
            Text(.currentDate, format: .offset(to: date, allowedFields: [.minute], maxFieldCount: 1, sign: .never))
                .textVariant(.sizeDependent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: 54, alignment: .trailing)
        case .anyMinute: word("storm_proximity_soon")
        case .overhead: word("storm_proximity_now")
        case .away(let km): Text(verbatim: "\(km) km").monospacedDigit()
        case .none: EmptyView()
        }
    }

    private func word(_ key: String) -> some View {
        Text(StormApproachRules.localized(key))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

struct StormSymbol: View {
    let storm: StormApproach
    /// Where it stands alone, it says the title.
    var spoken = false

    var body: some View {
        Image(systemName: StormApproachRules.symbol(storm))
            .symbolRenderingMode(.palette)
            .foregroundStyle(Color.primary, StormApproachRules.tint(storm).colour)
            .accessibilityLabel(StormApproachRules.text(storm, at: Date()).title)
            .accessibilityHidden(!spoken)
    }
}

extension StormApproachRules.Tint {
    var colour: Color {
        switch self {
        case .orange: return .orange
        case .red: return .red
        case .blue: return .blue
        case .grey: return .gray
        }
    }
}
