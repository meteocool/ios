//
//  SectionPanel.swift
//  meteocool
//
//  The cross-section the reader drew (core's `SectionPanel.svelte`):
//  reflectivity against height along the line, from every radar in reach,
//  and a player of its own: the last two hours of it, whatever the map
//  behind shows; in the corner panel a switch ties it to the map's. A half sheet on a phone, the corner panel on a wider screen
//  (MapDrawer), as the model comparison's.
//

import SwiftUI
import UIKit

/// What the panel shows (core's `sectionView`): the line's reel, at its own
/// step in time, or why the line has none.
@MainActor
final class SectionPanelModel: ObservableObject {
    /// Why there is nothing to play at all.
    enum Refusal {
        /// A past window older than the radars' sweeps are kept.
        case gone
        /// A line no section is drawn along: its length is what is wrong.
        case unfit
    }

    @Published private(set) var reel = ReelState<CrossSection>()
    @Published private(set) var refusal: Refusal?
    @Published var dark = false
    @Published var palette = "classic"
    /// Whether this player and the map's go together (core's `sectionSync`).
    @Published var synced = false
    /// What is at either end, once looked up; on the map they are only A and B.
    @Published var fromName: String?
    @Published var toName: String?
    var setSynced: (Bool) -> Void = { _ in }
    var retry: () -> Void = {}
    var close: () -> Void = {}
    /// A radar the caption names was tapped: its own page.
    var about: (String) -> Void = { _ in }
    var playPause: () -> Void = {}
    /// The scrubber moved to a step, unix seconds.
    var seek: (Int) -> Void = { _ in }

    var section: CrossSection? { reel.frame }

    /// Where the line runs and how long it is; nil until a section is here.
    var place: String? {
        section.map {
            CoreStrings.t("section.place", ["from": SectionRules.endLabel(fromName, "A"), "to": SectionRules.endLabel(toName, "B"),
                                            "km": SectionRules.lengthKm($0.header)])
        }
    }

    func show(_ state: ReelState<CrossSection>) {
        refusal = nil
        reel = state
    }

    func refuse(_ why: Refusal) {
        refusal = why
    }
}

struct SectionPanel: View {
    @ObservedObject var model: SectionPanelModel
    let wide: Bool
    /// The tallest the caption has been: its lines come and go with the
    /// radars in each step, and the corner panel would jump as it plays.
    @State private var captionHeight: CGFloat = 0

    /// The plot's height; its width follows the panel. Lower in the half
    /// sheet, so the player under it is on screen without pulling it up.
    private var plotHeight: CGFloat { wide ? 200 : 170 }

    var body: some View {
        if wide {
            content
        } else {
            // The half sheet has no room for a long list of radars: from the
            // top, so the title stays and the list is what runs off.
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            plot
            if model.reel.steps.count > 1 {
                player
                // Over the map on a phone: nothing to see moving behind it.
                if wide { sync }
            }
            caption
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { captionHeight = max(captionHeight, $0) }
                .frame(minHeight: wide ? captionHeight : nil, alignment: .top)
        }
        .padding(.horizontal, 16)
        .padding(.top, wide ? 14 : 18)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nativeMap.section.panel")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(CoreStrings.t("section.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let place = model.place {
                    Text(place)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("nativeMap.section.place")
                }
            }
            Spacer()
            Button(action: model.close) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    .hitTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CoreStrings.t("close"))
            .accessibilityIdentifier("nativeMap.section.close")
        }
    }

    private var plot: some View {
        ZStack {
            SectionPlot(section: model.section, image: image, dark: model.dark)
                .frame(height: plotHeight)
                .accessibilityElement()
                .accessibilityLabel(CoreStrings.t("section.aria"))
                .accessibilityValue(model.place ?? "")
                .accessibilityIdentifier("nativeMap.section.plot")
            // Not for a step that comes at once, or it blinks as it plays.
            ProgressView()
                .padding(10)
                .background(model.section == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
                .opacity(model.reel.waiting ? 1 : 0)
                .animation(model.reel.waiting ? .easeIn(duration: 0.15).delay(0.35) : nil, value: model.reel.waiting)
                .accessibilityHidden(!model.reel.waiting)
        }
    }

    /// The panel's own play button and scrubber, a step a notch.
    private var player: some View {
        let steps = model.reel.steps, playing = model.reel.playing
        let index = steps.firstIndex(of: model.reel.step) ?? 0
        let clock = StatusPill.clock(model.reel.step)
        return HStack(spacing: 12) {
            Button(action: model.playPause) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .scaledFont(15, weight: .semibold, relativeTo: .subheadline)
                    .offset(x: playing ? 0 : 2)
                    .foregroundStyle(.white)
                    .frame(width: ChromeTheme.control, height: ChromeTheme.control)
                    .background(Color.accentColor, in: Circle())
                    .hitTarget()
            }
            .buttonStyle(PressScale())
            .accessibilityLabel(CoreStrings.t(playing ? "section.pause" : "section.play"))
            .accessibilityIdentifier("nativeMap.section.play")
            Text(StatusPill.clock(steps[0]))
                .scaledFont(13, weight: .medium, relativeTo: .footnote, digits: true)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .fixedSize()
            Slider(value: Binding(get: { Double(index) }, set: { value in
                let to = min(max(Int(value.rounded()), 0), steps.count - 1)
                if steps[to] != model.reel.step { model.seek(steps[to]) }
            }), in: 0 ... Double(steps.count - 1))
                .accessibilityLabel(CoreStrings.t("section.time"))
                .accessibilityValue(clock)
                .accessibilityAdjustableAction { direction in
                    let to = index + (direction == .increment ? 1 : -1)
                    if steps.indices.contains(to) { model.seek(steps[to]) }
                }
                .accessibilityIdentifier("nativeMap.section.scrubber")
            Text(clock)
                .scaledFont(13, weight: .semibold, relativeTo: .footnote, digits: true)
                .accessibilityHidden(true)
                .fixedSize()
        }
    }

    private var sync: some View {
        Toggle(CoreStrings.t("section.sync"), isOn: Binding(get: { model.synced }, set: { model.setSynced($0) }))
            .scaledFont(13, weight: .medium, relativeTo: .footnote)
            .accessibilityIdentifier("nativeMap.section.sync")
    }

    /// The cells as a picture, one pixel a cell, in the reader's palette.
    private var image: CGImage? {
        guard let section = model.section else { return nil }
        let table = ColormapTables.tables[model.palette] ?? ColormapTables.tables["classic"]!
        let pixels = SectionRules.paint(section, table: SectionRules.table(rgba: table.rgba, leftPad: table.leftPad),
                                        ink: model.dark ? .light : .dark)
        let n = section.header.n, nz = section.header.nz
        guard n > 0, nz > 0, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: n, height: nz, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// "Radars: Essen, Hannover", each name a link to that radar's own page,
    /// so the list wraps as a sentence does.
    private func radars(_ codes: [String]) -> AttributedString {
        var text = AttributedString(CoreStrings.t("section.radars") + " ")
        for (index, code) in codes.enumerated() {
            if index > 0 { text += AttributedString(", ") }
            let site = RadarSites.site(code)
            var name = AttributedString(site?.name ?? code.uppercased())
            if site != nil { name.link = URL(string: "radar:///\(code)") }
            text += name
        }
        return text
    }

    @ViewBuilder private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.refusal == .gone || model.reel.trouble == .gone {
                // Nothing went wrong, so nothing to retry.
                Text(CoreStrings.t("section.gone")).foregroundStyle(.primary)
            } else if model.refusal == .unfit {
                // Asking again would not help: the line has to change.
                Text(CoreStrings.t("section.unfit", ["min": Int(SectionRules.minM / 1000), "max": Int(SectionRules.maxM / 1000)]))
                    .foregroundStyle(.primary)
            } else if model.reel.trouble == .failed {
                HStack {
                    Text(CoreStrings.t("section.failed")).foregroundStyle(.primary)
                    Button(CoreStrings.t("retry"), action: model.retry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("nativeMap.section.retry")
                }
            } else if let section = model.section {
                if section.header.sites.isEmpty {
                    Text(CoreStrings.t("section.no_radar"))
                } else {
                    Text(radars(section.header.sites))
                        .environment(\.openURL, OpenURLAction { url in
                            model.about(url.lastPathComponent)
                            return .handled
                        })
                        .accessibilityIdentifier("nativeMap.section.radars")
                    if let scanned = SectionRules.latestScan(section.header) {
                        Text(CoreStrings.t("section.latest_scan", ["time": StatusPill.clock(scanned)]))
                            .accessibilityIdentifier("nativeMap.section.scan")
                    }
                }
            } else {
                Text(CoreStrings.t("section.loading"))
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        // Its words can be copied with a long press (core's `.mc-selectable`).
        .textSelection(.enabled)
    }
}

/// The plot: the picture scaled into it, height up the side every 4 km,
/// round kilometres along the bottom, the ends named A and B as the handles
/// are. A Canvas drawing: its labels keep their size.
private struct SectionPlot: View {
    let section: CrossSection?
    let image: CGImage?
    let dark: Bool

    private static let left: CGFloat = 30
    private static let bottom: CGFloat = 22
    private static let top: CGFloat = 16
    private static let right: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let ink = Color.primary.opacity(0.7)
            let faint = Color.primary.opacity(0.12)
            let plot = CGRect(x: Self.left, y: Self.top, width: size.width - Self.left - Self.right,
                              height: size.height - Self.top - Self.bottom)
            if let image {
                context.draw(Image(decorative: image, scale: 1), in: plot)
            }
            // Height: a label every 4 km, up to the ceiling.
            let ceiling = section?.header.ceilingKm ?? 16
            var km = 0.0
            while km <= ceiling + 0.001 {
                let y = plot.maxY - km / ceiling * plot.height
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y))
                line.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(line, with: .color(faint), lineWidth: 1)
                context.draw(Text("\(Int(km))").font(.system(size: 10, weight: .medium)).foregroundStyle(ink),
                             at: CGPoint(x: plot.minX - 5, y: y), anchor: .trailing)
                km += 4
            }
            // Distance: round kilometres, A at the left and B at the right.
            let length = section?.header.lengthM ?? 0
            let ticks = SectionRules.axisTicks(lengthM: length, everyKm: SectionRules.tickSpacingKm(lengthM: length))
            for tick in ticks {
                let x = plot.minX + tick.at * plot.width
                var mark = Path()
                mark.move(to: CGPoint(x: x, y: plot.maxY))
                mark.addLine(to: CGPoint(x: x, y: plot.maxY + 3))
                context.stroke(mark, with: .color(faint), lineWidth: 1)
            }
            for label in SectionRules.axisLabels(ticks) {
                context.draw(Text(label.text).font(.system(size: 10, weight: .medium)).foregroundStyle(ink),
                             at: CGPoint(x: plot.minX + label.at * plot.width, y: plot.maxY + 5), anchor: .top)
            }
            context.draw(Text("A").font(.system(size: 11, weight: .bold)).foregroundStyle(ink),
                         at: CGPoint(x: plot.minX + 1, y: plot.maxY + 5), anchor: .topLeading)
            context.draw(Text("B").font(.system(size: 11, weight: .bold)).foregroundStyle(ink),
                         at: CGPoint(x: plot.maxX - 1, y: plot.maxY + 5), anchor: .topTrailing)
            context.draw(Text("km").font(.system(size: 9, weight: .medium)).foregroundStyle(ink),
                         at: CGPoint(x: 2, y: 1), anchor: .topLeading)
        }
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}
