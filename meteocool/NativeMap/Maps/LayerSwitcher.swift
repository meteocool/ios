//
//  LayerSwitcher.swift
//  meteocool
//
//  The layers button's panel: core's maps as tiles (`McLayerSwitcher.svelte`,
//  `MiniMap.svelte`) with meteoair's among them, and what the radar map draws over the radar, which
//  core keeps in its settings (`SettingsDialog.svelte`). The stations, the
//  lightning and the mesocyclones are not among them: they switch only from
//  the map, on the tray's stations pill and in the storm key, as core's do.
//

import SwiftUI

struct LayerSwitcherView: View {
    @ObservedObject var model: NativeMapModel
    let isOn: (NativeMapLayer) -> Bool
    let setOn: (NativeMapLayer, Bool) -> Void
    let fromStart: Binding<Bool>
    let choose: (NativeMapModel.Capability) -> Void
    /// To meteoair, the flight through the 3D map's storms, on a page of its own.
    let fly: () -> Void
    let close: () -> Void

    /// Bumped on a switch, so the rows read the stored values again.
    @State private var revision = 0

    private struct Tile {
        /// The map it chooses; nil for meteoair's, which is not a map.
        let map: NativeMapModel.Capability?
        let label: String
    }

    /// core's, in its order: meteoair's beside the 3D map, whose storms it flies through.
    private var tiles: [Tile] {
        [
            Tile(map: .radar, label: "🌧 " + CoreStrings.t("rain_and_thunderstorms")),
            Tile(map: .cells3d, label: "⛰ " + CoreStrings.t("storm_cells_3d")),
            Tile(map: nil, label: "✈️ meteoair"),
            Tile(map: .precipitationTypes, label: "💧 " + CoreStrings.t("precipitation_types")),
            Tile(map: .lightning, label: "⚡️ " + CoreStrings.t("lightning")),
            Tile(map: .clouds, label: "☁️ " + CoreStrings.t("clouds")),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    grid
                    section(CoreStrings.t("rain_and_thunderstorms")) {
                        toggle(CoreStrings.t("chrome.playback.cells"), .storms)
                        toggle(CoreStrings.t("chrome.playback.radar_sites"), .sites)
                        toggle(CoreStrings.t("chrome.playback.motion"), .motion)
                        if MeteocoolEnvironment.current.hasExperimentalFeatures { toggle(ReportText.t("layer"), .reports) }
                    }
                    section(CoreStrings.t("settings.playback")) {
                        Toggle(CoreStrings.t("settings.playback_from_start"), isOn: fromStart)
                            .accessibilityIdentifier("nativeMap.layers.fromStart")
                    }
                    section(CoreStrings.t("settings.map_3d") + ": " + CoreStrings.t("style_3d.title")) {
                        ForEach(CloudStyle.allCases, id: \.self) { style in styleRow(style) }
                    }
                    section(CoreStrings.t("settings.map_3d")) {
                        toggle(CoreStrings.t("settings.konrad_cells"), .cells3d)
                        toggle(CoreStrings.t("settings.terrain"), .terrain3d)
                    }
                }
                .padding(16)
            }
            .navigationTitle(CoreStrings.t("chrome.layer_switcher"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: close) { Image(systemName: "xmark") }
                        .accessibilityLabel(CoreStrings.t("close"))
                        .accessibilityIdentifier("nativeMap.layers.close")
                }
            }
        }
        // A container: its own children keep their identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nativeMap.layers")
    }

    /// The hero across the top, the rest two across; an odd one out spans its row.
    private var grid: some View {
        let rest = Array(tiles.dropFirst())
        let spans = rest.count % 2 == 1
        return VStack(spacing: 10) {
            tile(tiles[0], height: 150)
            if spans, let first = rest.first { tile(first, height: 110) }
            let pairs = Array(spans ? rest.dropFirst() : rest[...])
            ForEach(Array(stride(from: 0, to: pairs.count, by: 2)), id: \.self) { i in
                HStack(spacing: 10) {
                    tile(pairs[i], height: 110)
                    if i + 1 < pairs.count { tile(pairs[i + 1], height: 110) }
                }
            }
        }
    }

    @ViewBuilder private func tile(_ tile: Tile, height: CGFloat) -> some View {
        if let map = tile.map { mapTile(map, label: tile.label, height: height) } else { flightTile(label: tile.label, height: height) }
    }

    /// meteoair's: a sky at dusk and a plane taking off (core's `.cell.flight`).
    private func flightTile(label: String, height: CGFloat) -> some View {
        Button(action: fly) {
            LinearGradient(colors: [Color(red: 0.05, green: 0.16, blue: 0.31), Color(red: 0.18, green: 0.43, blue: 0.70),
                                    Color(red: 0.66, green: 0.79, blue: 0.92)],
                           startPoint: .top, endPoint: .bottom)
                .overlay {
                    RadialGradient(colors: [Color(red: 1, green: 0.62, blue: 0.04).opacity(0.55), .clear],
                                   center: UnitPoint(x: 0.7, y: 1.1), startRadius: 0, endRadius: height)
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay {
                    Image(systemName: "airplane.departure")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                        .offset(y: -height * 0.12)
                        .accessibilityHidden(true)
                }
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) { tileLabel(label) }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel("meteoair")
        .accessibilityIdentifier("nativeMap.layers.meteoair")
    }

    private func tileLabel(_ label: String) -> some View {
        Text(label)
            .scaledFont(15, weight: .semibold, relativeTo: .subheadline)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            .padding(10)
    }

    private func mapTile(_ map: NativeMapModel.Capability, label: String, height: CGFloat) -> some View {
        let active = model.capability == map
        return Button { choose(map) } label: {
            // The tile's size is its own; the picture fills it and is cut to it.
            Color.secondary.opacity(0.15)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay {
                    // A storm on that map, as it draws one (`LayerPreview-*`,
                    // taken by `testCaptureLayerPreviews`): what its colours
                    // mean, where a tint over the view said nothing.
                    Image("LayerPreview-\(map.rawValue)").resizable().scaledToFill()
                }
                .overlay {
                    // The label's ground.
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) { tileLabel(label) }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(active ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: active ? 3 : 1))
                // Clipping draws the picture to the tile but leaves its taps
                // where it was filled to, over the tiles around it.
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("nativeMap.layers.map.\(map.rawValue)")
    }

    private func section(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).scaledFont(17, weight: .bold, relativeTo: .body)
            VStack(spacing: 12) { rows() }
                .padding(14)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    /// How the 3D map draws its storms: one of a group, ticked (core's
    /// `layer3dStyle` radio group), its name and what it is for.
    private func styleRow(_ style: CloudStyle) -> some View {
        let chosen = model.cloudStyle == style
        return Button { model.cloudStyle = style } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(CoreStrings.t("style_3d.\(style.rawValue)")).foregroundStyle(Color.primary)
                    Text(CoreStrings.t("style_3d.\(style.rawValue)_body")).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor).opacity(chosen ? 1 : 0)
            }
            .contentShape(Rectangle())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("nativeMap.layers.style.\(style.rawValue)")
    }

    /// A layer's switch. One with no past is greyed in a past window, its
    /// setting kept for live (core's `shownIn`).
    private func toggle(_ label: String, _ layer: NativeMapLayer) -> some View {
        let kept = layer.hasPast || model.window == nil
        return Toggle(isOn: Binding(get: { _ = revision; return isOn(layer) },
                                    set: { setOn(layer, $0); revision += 1 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                if !kept {
                    Text(CoreStrings.t("chrome.archive.no_past")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(!kept)
        .accessibilityIdentifier("nativeMap.layers.\(layer.rawValue)")
    }
}
