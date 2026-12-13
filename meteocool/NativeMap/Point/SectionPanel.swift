//
//  SectionPanel.swift
//  meteocool
//
//  The cross-section the reader drew (core's `SectionPanel.svelte`):
//  reflectivity against height along the line, from every radar in reach,
//  for the timeline's step. A half sheet on a phone, the corner panel on a
//  wider screen (MapDrawer), as the model comparison's.
//

import SwiftUI
import UIKit

/// What the panel shows (core's `sectionView`): the section fetched for the
/// line and the step, whether it is on its way, and why there is none.
@MainActor
final class SectionPanelModel: ObservableObject {
    @Published private(set) var section: CrossSection?
    @Published var loading = false
    @Published private(set) var failed = false
    /// False on a forecast step, whose section is of the newest observation.
    @Published var observed = true
    /// A past window's step older than the radars' sweeps are kept.
    @Published private(set) var gone = false
    /// A line no section is drawn along: its length is what is wrong.
    @Published private(set) var unfit = false
    @Published var dark = false
    @Published var palette = "classic"
    var retry: () -> Void = {}
    var close: () -> Void = {}

    /// A section, or why there is none. Never the picture before it then:
    /// that was another line's, or another step's.
    func show(_ section: CrossSection?, gone: Bool = false, unfit: Bool = false, failed: Bool = false) {
        self.section = section
        self.gone = gone
        self.unfit = unfit
        self.failed = failed
        loading = false
    }

    /// Another section is on its way; the one on screen stays until it is here.
    func wait() {
        loading = true
        failed = false
        gone = false
        unfit = false
    }

    func reset() {
        section = nil
        loading = false
        failed = false
        observed = true
        gone = false
        unfit = false
    }
}

struct SectionPanel: View {
    @ObservedObject var model: SectionPanelModel
    let wide: Bool

    /// The plot's height; its width follows the panel.
    private static let plotHeight: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            plot
            caption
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
                if let section = model.section {
                    Text(CoreStrings.t("section.place", ["km": SectionRules.lengthKm(section.header)]))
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
                .frame(height: Self.plotHeight)
                .accessibilityElement()
                .accessibilityLabel(CoreStrings.t("section.aria"))
                .accessibilityValue(model.section.map { CoreStrings.t("section.place", ["km": SectionRules.lengthKm($0.header)]) } ?? "")
                .accessibilityIdentifier("nativeMap.section.plot")
            if model.loading {
                ProgressView()
                    .padding(10)
                    .background(model.section == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
            }
        }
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

    @ViewBuilder private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.gone {
                // Nothing went wrong, so nothing to retry.
                Text(CoreStrings.t("section.gone")).foregroundStyle(.primary)
            } else if model.unfit {
                // Asking again would not help: the line has to change.
                Text(CoreStrings.t("section.unfit", ["min": Int(SectionRules.minM / 1000), "max": Int(SectionRules.maxM / 1000)]))
                    .foregroundStyle(.primary)
            } else if model.failed {
                HStack {
                    Text(CoreStrings.t("section.failed")).foregroundStyle(.primary)
                    Button(CoreStrings.t("retry"), action: model.retry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("nativeMap.section.retry")
                }
            } else if let section = model.section {
                let names = section.header.sites.map { RadarSites.site($0)?.name ?? $0.uppercased() }
                if names.isEmpty {
                    Text(CoreStrings.t("section.no_radar"))
                } else {
                    let ages = SectionRules.sweepAges(section.header)
                    Text(CoreStrings.t("section.caption", ["radars": names.joined(separator: ", "), "count": names.count])
                         + (ages.map { " " + CoreStrings.t($0.newest == $0.oldest ? "section.age_one" : "section.age",
                                                          ["newest": $0.newest, "oldest": $0.oldest]) } ?? ""))
                        .accessibilityIdentifier("nativeMap.section.caption")
                }
                if !model.observed {
                    Text(CoreStrings.t("section.forecast_step"))
                }
                Text(CoreStrings.t("section.unseen"))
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
            for tick in SectionRules.axisTicks(lengthM: length, everyKm: SectionRules.tickSpacingKm(lengthM: length)) {
                let x = plot.minX + tick.at * plot.width
                var mark = Path()
                mark.move(to: CGPoint(x: x, y: plot.maxY))
                mark.addLine(to: CGPoint(x: x, y: plot.maxY + 3))
                context.stroke(mark, with: .color(faint), lineWidth: 1)
                // Not under A's or B's own label.
                if tick.at > 0.06, tick.at < 0.93 {
                    context.draw(Text("\(tick.km)").font(.system(size: 10, weight: .medium)).foregroundStyle(ink),
                                 at: CGPoint(x: x, y: plot.maxY + 5), anchor: .top)
                }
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
