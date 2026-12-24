//
//  StormCardView.swift
//  meteocool
//
//  The storm heading for the phone, over the map: a small card with the
//  countdown and the backend's sentence, and the details it opens, with what
//  the radar and the lightning say and how far off the estimate can be.
//

import SwiftUI

/// The card. A tap opens the details; the close button hides it for this
/// storm. It keeps its place among the map's controls, so it grows with the
/// text size only as far as they do; the details carry the larger sizes.
struct StormCardView: View {
    @ObservedObject var model: StormProximityModel
    let open: () -> Void
    let close: () -> Void
    /// The card's height at the width it has.
    let resized: (CGFloat) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ChromeTheme.cardRadius, style: .continuous)
        ZStack(alignment: .topTrailing) {
            if let storm = model.card.storm {
                Button(action: open) {
                    StormCardLines(storm: storm, now: model.now)
                        .padding(.leading, 14)
                        .padding(.trailing, 12)
                        .padding(.vertical, 10)
                        .contentShape(shape)
                }
                .buttonStyle(PressScale())
                .accessibilityLabel(StormApproachRules.spoken(storm, now: model.now, stale: StormApproachRules.isStale(storm, now: model.now)))
                .accessibilityHint(StormApproachRules.localized("storm_proximity_hint"))
                .accessibilityIdentifier("stormProximity.card")
                Button(action: close) {
                    Image(systemName: "xmark")
                        .scaledFont(13, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(ChromeTheme(dark: colorScheme == .dark).text2)
                        .hitTarget()
                }
                .accessibilityLabel(CoreStrings.t("close"))
                .accessibilityIdentifier("stormProximity.close")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .chromeGlass(ChromeTheme(dark: colorScheme == .dark), in: shape, strong: true, interactive: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .chromeTypeSize()
    }
}

/// The countdown large, or the title where there is nothing to count; then
/// the title and the detail.
private struct StormCardLines: View {
    @Environment(\.colorScheme) private var colorScheme
    let storm: StormApproach
    let now: Date

    var body: some View {
        let stale = StormApproachRules.isStale(storm, now: now)
        let title = StormApproachRules.text(storm, at: now).title
        let lead = StormApproachRules.leadText(storm, now: now, stale: stale)
        VStack(alignment: .leading, spacing: 3) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StormPhaseSymbol(storm: storm)
                        .font(.headline)
                    Text(lead ?? title)
                        .font(lead == nil ? .headline : .title3.weight(.bold).monospacedDigit())
                }
                if lead != nil {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                }
            }
            // Clear of the close button.
            .padding(.trailing, 28)
            HStack(alignment: .lastTextBaseline, spacing: 6) {
                if let detail = StormApproachRules.detailText(storm, now: now, stale: stale) {
                    Text(detail)
                        .font(.subheadline)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.semibold))
            }
            // As the rest of the chrome: `.secondary` fades out on the dark map's glass.
            .foregroundStyle(ChromeTheme(dark: colorScheme == .dark).text2)
        }
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the card opens: the same again, the facts, and what they are worth.
/// It follows the storm while it is up.
struct StormProximityDetails: View {
    @ObservedObject var model: StormProximityModel
    /// The storm it was opened on, for while it is closing after the last one went.
    let opened: StormApproach

    var body: some View {
        let storm = model.card.storm ?? opened, now = model.now
        let stale = StormApproachRules.isStale(storm, now: now)
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        StormPhaseSymbol(storm: storm)
                        Text(StormApproachRules.text(storm, at: now).title)
                    }
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    if let lead = StormApproachRules.leadText(storm, now: now, stale: stale) {
                        Text(lead)
                            .font(.largeTitle.weight(.bold).monospacedDigit())
                    }
                    if let detail = StormApproachRules.detailText(storm, now: now, stale: stale) {
                        Text(detail)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("stormProximity.details.storm")
                if StormApproachRules.isInReach(storm) {
                    fact(StormApproachRules.localized("native_map_flash_bang_shelter"), "exclamationmark.triangle.fill", .red)
                        .font(.headline)
                        .accessibilityIdentifier("stormProximity.details.shelter")
                }
            }
            let measured = facts(storm)
            if !measured.isEmpty {
                Section {
                    ForEach(measured, id: \.symbol) { fact($0.text, $0.symbol, $0.tint) }
                }
            }
            Section {
                ForEach(Self.notes, id: \.self) { key in
                    Text(StormApproachRules.localized(key))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    static let notes = ["storm_proximity_note_estimate", "storm_proximity_note_fades", "storm_proximity_note_official"]

    private struct Fact {
        let text: String
        let symbol: String
        let tint: Color
    }

    private func facts(_ storm: StormApproach) -> [Fact] {
        var facts: [Fact] = []
        // While it moves away the detail says how far off it is.
        if StormApproachRules.phase(storm) == .approaching, let away = storm.away {
            facts.append(Fact(text: StormApproachRules.away(away), symbol: "location.fill", tint: .blue))
        }
        if let top = StormApproachRules.top(storm) {
            facts.append(Fact(text: top, symbol: "arrow.up.to.line", tint: .secondary))
        }
        if let hail = StormApproachRules.hail(storm) {
            facts.append(Fact(text: hail, symbol: "cloud.hail.fill", tint: .cyan))
        }
        if let strikes = StormApproachRules.strikes(storm) {
            facts.append(Fact(text: strikes, symbol: "bolt.fill", tint: .orange))
        }
        return facts
    }

    private func fact(_ text: String, _ symbol: String, _ tint: Color) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
    }
}

/// The storm's phase as a symbol. The title says it, so VoiceOver skips it.
private struct StormPhaseSymbol: View {
    let storm: StormApproach

    var body: some View {
        Image(systemName: StormApproachRules.symbol(storm))
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }

    private var tint: Color {
        switch StormApproachRules.tint(storm) {
        case .orange: .orange
        case .red: .red
        case .blue: .blue
        case .grey: .secondary
        }
    }
}
