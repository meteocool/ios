//
//  GroundReportViews.swift
//  meteocool
//
//  The ground reports' button, their panel (the question, hail's size, the
//  comparison with the radar) and the card of an area others reported from.
//  Native only.
//

import SwiftUI

// MARK: - Text

enum ReportText {
    static func t(_ key: String, _ args: CVarArg...) -> String {
        String(format: PointText.local("report_" + key), arguments: args)
    }

    static func falling(_ falling: ReportRules.Falling) -> String {
        falling == .nothing ? t("nothing") : word(falling.rawValue)
    }

    /// One of core's words for a kind of precipitation, without its soft hyphens.
    static func word(_ kind: String) -> String {
        CoreStrings.t(kind).replacingOccurrences(of: "&shy;", with: "")
    }

    static func size(_ millimetres: Int) -> String {
        if millimetres < 10 { return t("hail_under") }
        return millimetres >= 50 ? t("hail_over") : t("hail_cm", millimetres / 10)
    }

    /// "Hail, 2 cm".
    static func answer(_ falling: ReportRules.Falling, hailMm: Int?) -> String {
        let word = Self.falling(falling)
        return hailMm.map { word + ", " + size($0) } ?? word
    }

    /// The radar's reading: its words where the backend has the app's
    /// language, else what core calls the kind, else the figure alone.
    static func reading(_ reading: ReportRules.Reading) -> String {
        if !reading.seen { return t("nothing") }
        if !reading.wordsSuffice, let kind = reading.kind { return word(kind) }
        if AlertLanguage.current == CoreStrings.language { return reading.text }
        return reading.kind.map(word) ?? dbz(reading.dbz)
    }

    static func dbz(_ value: Double) -> String { "\(Int(value.rounded())) dBZ" }

    static func ago(_ unix: Int, now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: CoreStrings.language)
        formatter.unitsStyle = .full
        // Whole minutes, and never ahead of the phone's clock.
        let minutes = max(0, Int(now.timeIntervalSince1970) - unix) / 60
        return minutes == 0 ? CoreStrings.t("now") : formatter.localizedString(fromTimeInterval: TimeInterval(-60 * minutes))
    }

    /// Why a report was not sent.
    static func problem(_ problem: GroundReportState.Problem) -> String {
        switch problem {
        case .noLocation: PointText.local("flash_bang_no_location")
        case .imprecise: t("imprecise")
        case .offline: t("offline")
        case .refused: t("refused")
        case .failed: t("failed")
        case .limited(let wait?): t("limited", Self.wait(wait))
        case .limited(nil): t("limited_later")
        }
    }

    static func wait(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: CoreStrings.language)
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        return formatter.string(from: TimeInterval(60 * ReportRules.minutes(seconds))) ?? ""
    }
}

extension ReportRules.Falling {
    var symbol: String {
        switch self {
        case .nothing: "circle.slash"
        case .drizzle: "cloud.drizzle.fill"
        case .rain: "cloud.rain.fill"
        case .hail: "cloud.hail.fill"
        case .snow: "cloud.snow.fill"
        }
    }
}

extension ReportRules.Reading {
    var symbol: String {
        guard seen else { return ReportRules.Falling.nothing.symbol }
        switch kind {
        case "sleet": return "cloud.sleet.fill"
        case "graupel": return "cloud.hail.fill"
        // An echo of no known kind.
        default: return kind.flatMap(ReportRules.Falling.init)?.symbol ?? "antenna.radiowaves.left.and.right"
        }
    }
}

// MARK: - Reporting

/// The disc that opens the panel, first under the logo and the logbook.
struct GroundReportButton: View {
    @ObservedObject var state: GroundReportState

    var body: some View {
        let theme = ChromeTheme(dark: state.dark)
        Button(action: state.toggle) {
            Image(systemName: "plus.bubble")
                .scaledFont(20, weight: .medium, relativeTo: .body)
                .foregroundStyle(state.open ? theme.accent : theme.text)
                .frame(width: 52, height: 52)
                .chromeGlass(theme, in: Circle(), interactive: true)
        }
        .buttonStyle(PressScale())
        .environment(\.colorScheme, theme.colorScheme)
        .accessibilityLabel(ReportText.t("title"))
        .accessibilityAddTraits(state.open ? .isSelected : [])
        .accessibilityIdentifier("nativeMap.report")
    }
}

/// A panel of the dock: its title, a Close button, and what it holds.
private struct ReportTray<Content: View>: View {
    let title: String
    let theme: ChromeTheme
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(title)
                    .scaledFont(15, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .scaledFont(13, weight: .semibold, relativeTo: .footnote)
                        .foregroundStyle(theme.text3)
                        .hitTarget()
                }
                // The target reaches into the tray's own margin.
                .padding(.vertical, -12)
                .accessibilityLabel(CoreStrings.t("close"))
                .accessibilityIdentifier("nativeMap.report.close")
            }
            .padding(.leading, 6)
            content
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chromeGlass(theme, in: RoundedRectangle(cornerRadius: ChromeTheme.trayRadius, style: .continuous))
        .padding(.horizontal, ChromeTheme.gutter)
        .environment(\.colorScheme, theme.colorScheme)
        .accessibilityElement(children: .contain)
    }
}

struct GroundReportPanel: View {
    @ObservedObject var state: GroundReportState
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = ChromeTheme(dark: state.dark)
        ReportTray(title: ReportText.t(state.phase == .sizing ? "hail_size" : "title"), theme: theme, close: state.close) {
            switch state.phase {
            case .asking:
                choices(ReportRules.Falling.allCases, theme) { falling in
                    ReportChoice(symbol: falling.symbol, title: ReportText.falling(falling), theme: theme,
                                 id: falling.rawValue) { state.choose(falling) }
                }
                note(ReportText.t("note_position") + " " + ReportText.t("note_shared"), theme)
            case .sizing:
                choices(ReportRules.hailSizes, theme) { size in
                    ReportChoice(symbol: nil, title: ReportText.size(size), theme: theme, id: "hail\(size)") {
                        state.send(ReportRules.Report(falling: .hail, hailMm: size))
                    }
                }
                action(ReportText.t("change"), "change", theme, state.again)
            case .sending:
                HStack(spacing: 8) {
                    ProgressView()
                    Text(ReportText.t("sending")).scaledFont(15, relativeTo: .subheadline).foregroundStyle(theme.text2)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("nativeMap.report.sending")
            case .compared(let report, let comparison):
                ReportComparison(report: report, comparison: comparison, theme: theme, stacked: typeSize >= .xxLarge)
                note(ReportText.t("note_shared"), theme)
                action(ReportText.t("change"), "change", theme, state.again)
            case .problem(let problem, let report):
                Label(ReportText.problem(problem), systemImage: Self.symbol(problem))
                    .scaledFont(15, relativeTo: .subheadline)
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("nativeMap.report.problem")
                action(CoreStrings.t("retry"), "retry", theme) { state.send(report) }
            }
        }
        .accessibilityIdentifier("nativeMap.report.panel")
    }

    /// The choices side by side, or three to a row where the text is large.
    private func choices<Value: Hashable, Choice: View>(_ values: [Value], _ theme: ChromeTheme,
                                                        @ViewBuilder _ choice: @escaping (Value) -> Choice) -> some View {
        let across = typeSize >= .xxLarge ? 3 : values.count
        return VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: values.count, by: across)), id: \.self) { first in
                HStack(spacing: 6) {
                    ForEach(values[first ..< min(first + across, values.count)], id: \.self) { choice($0) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String, _ theme: ChromeTheme) -> some View {
        Text(text)
            .scaledFont(12, relativeTo: .caption)
            .foregroundStyle(theme.text2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
    }

    private func action(_ title: String, _ id: String, _ theme: ChromeTheme, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title)
                .scaledFont(15, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(theme.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(theme.accentTint, in: Capsule())
        }
        .buttonStyle(PressScale())
        .accessibilityIdentifier("nativeMap.report." + id)
    }

    private static func symbol(_ problem: GroundReportState.Problem) -> String {
        switch problem {
        case .noLocation, .imprecise: "location.slash"
        case .offline: "wifi.exclamationmark"
        case .limited: "hourglass"
        case .refused, .failed: "exclamationmark.triangle"
        }
    }
}

/// One answer to tap.
private struct ReportChoice: View {
    let symbol: String?
    let title: String
    let theme: ChromeTheme
    let id: String
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            VStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .scaledFont(22, weight: .medium, relativeTo: .title2)
                        .frame(minHeight: 28)
                }
                Text(title)
                    .scaledFont(13, weight: .medium, relativeTo: .footnote)
                    .multilineTextAlignment(.center)
                    .lineLimit(symbol == nil ? 2 : 1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(theme.text)
            .padding(.horizontal, 2)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: symbol == nil ? 52 : 68, maxHeight: .infinity)
            .background(theme.tint, in: RoundedRectangle(cornerRadius: ChromeTheme.trayRadius - 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(title)
        .accessibilityIdentifier("nativeMap.report." + id)
    }
}

/// The two side by side, and what a difference comes from. The person is
/// not said to be wrong: a difference is explained from the radar's side.
private struct ReportComparison: View {
    let report: ReportRules.Report
    let comparison: ReportRules.Comparison
    let theme: ChromeTheme
    let stacked: Bool

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                side(ReportText.t("you"), symbol: report.falling.symbol, text: ReportText.answer(report.falling, hailMm: report.hailMm),
                     detail: nil, id: "you")
                if let radar = comparison.radar {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let figure = ReportText.dbz(radar.dbz)
                        let title = comparison.figureAlone ? figure : ReportText.reading(radar)
                        side(ReportText.t("radar"), symbol: radar.symbol, text: title,
                             detail: (radar.seen && title != figure ? figure + " · " : "") + ReportText.ago(radar.measuredAt, now: context.date),
                             id: "radar")
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Text(ReportText.t(comparison.verdict.rawValue))
                .scaledFont(15, relativeTo: .subheadline)
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("nativeMap.report.verdict")
        }
    }

    private func side(_ who: String, symbol: String, text: String, detail: String?, id: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .scaledFont(20, weight: .medium, relativeTo: .title3)
                .frame(minWidth: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(who).scaledFont(12, relativeTo: .caption).foregroundStyle(theme.text2)
                Text(text).scaledFont(15, weight: .semibold, relativeTo: .subheadline)
                if let detail { Text(detail).scaledFont(12, relativeTo: .caption, digits: true).foregroundStyle(theme.text2) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.text)
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.tint, in: RoundedRectangle(cornerRadius: ChromeTheme.trayRadius - 10, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("nativeMap.report." + id)
    }
}

// MARK: - Others' reports

@MainActor
final class ReportAreaState: ObservableObject {
    @Published var area: ReportRules.Area?
    @Published var dark = false
    var close: () -> Void = {}
}

/// What people in the tapped area reported, in the dock.
struct ReportAreaCard: View {
    @ObservedObject var state: ReportAreaState

    var body: some View {
        let theme = ChromeTheme(dark: state.dark)
        ReportTray(title: ReportText.t("area"), theme: theme, close: state.close) {
            if let area = state.area {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(area.answers, id: \.falling) { said in
                        HStack(spacing: 10) {
                            Image(systemName: said.falling.symbol)
                                .scaledFont(20, weight: .medium, relativeTo: .title3)
                                .frame(minWidth: 30)
                            Text(ReportText.answer(said.falling, hailMm: said.hailMm))
                                .scaledFont(17, weight: .semibold, relativeTo: .body)
                            Spacer(minLength: 8)
                            Text(ReportText.t("count", said.reports))
                                .scaledFont(15, relativeTo: .subheadline, digits: true)
                                .foregroundStyle(theme.text2)
                        }
                        .foregroundStyle(theme.text)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("nativeMap.report.said.\(said.falling.rawValue)")
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(ReportText.t("area_note", ReportText.ago(area.newestAt, now: context.date)))
                            .scaledFont(12, relativeTo: .caption, digits: true)
                            .foregroundStyle(theme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 6)
            }
        }
        .accessibilityIdentifier("nativeMap.report.card")
    }
}
