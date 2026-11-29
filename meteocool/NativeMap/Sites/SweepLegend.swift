// Core components/scales/SweepScaleLine.svelte and lib/siteSweeps.ts.
import SwiftUI

struct SweepLegend: View {
    let quantity: SiteQuantity
    let theme: ChromeTheme

    private var knots: [Double] {
        switch quantity {
        case .rhohv: [0.2, 0.5, 0.7, 0.8, 0.9, 0.95, 1, 1.05]
        case .zdr: [-4, 8]
        case .shear: [-0.007, 0.007]
        default: [-0.013, 0.013]
        }
    }

    private func value(at position: Double) -> Double {
        let scaled = min(1, max(0, position)) * Double(knots.count - 1)
        let i = min(Int(scaled), knots.count - 2)
        return knots[i] + (scaled - Double(i)) * (knots[i + 1] - knots[i])
    }

    private func label(_ value: Double) -> String {
        let shown = quantity.perTilt ? value * 1000 : value
        return (shown > 0 && quantity != .rhohv ? "+" : "") + shown.formatted(.number.precision(.fractionLength(0 ... 2)))
    }

    private var stops: [Gradient.Stop] {
        let encoding: String
        switch quantity {
        case .rhohv: encoding = "rhohv-u8"
        case .zdr: encoding = "zdr-u8"
        case .shear: encoding = "shear-u8"
        default: encoding = "divshear-u8"
        }
        return (0 ... 60).map { index in
            let position = Double(index) / 60
            let value = value(at: position)
            let byte: Double
            switch quantity {
            case .rhohv: byte = 2 + (value - 0.2) / 0.004
            case .zdr: byte = 128 + value * 16
            case .shear: byte = 128 + value / 0.0001
            default: byte = 128 + value / 0.0002
            }
            let rgba = SweepPalettes.tables[encoding]![min(254, max(2, Int(byte.rounded())))]
            let alpha = max(1, Double(rgba >> 24))
            let color = Color(.sRGB, red: Double(rgba & 255) / alpha, green: Double(rgba >> 8 & 255) / alpha,
                              blue: Double(rgba >> 16 & 255) / alpha, opacity: 1)
            return Gradient.Stop(color: color, location: position)
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            Capsule().fill(LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)).frame(height: 10)
            HStack {
                Text(label(knots[0]))
                Spacer(minLength: 0)
                Text(CoreStrings.plain("site.legend.\(quantity.rawValue)"))
                Spacer(minLength: 0)
                Text(label(knots.last!))
            }
            .scaledFont(9, weight: .medium, relativeTo: .caption2)
            .foregroundStyle(theme.text2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CoreStrings.plain("site.legend.\(quantity.rawValue)"))
        .accessibilityHint(CoreStrings.plain("site.legend.\(quantity.rawValue)_hint"))
        .accessibilityIdentifier("nativeMap.site.legend")
    }
}
