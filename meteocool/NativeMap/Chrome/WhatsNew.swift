//
//  WhatsNew.swift
//  meteocool
//
//  The "New" badge on a feature the reader has not tried yet: shown beside
//  its row or picker until it is first used, then gone for good.
//

import SwiftUI

/// The features a "New" badge points at.
enum WhatsNew: String, CaseIterable {
    /// The point menu's "Cross-section".
    case section
    /// The radar menu's reflectivity heights.
    case heights
}

/// Which badges the reader has dismissed by trying the feature, kept across launches.
@MainActor
final class WhatsNewStore: ObservableObject {
    static let shared = WhatsNewStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool") ?? .standard) {
        self.defaults = defaults
    }

    private static func key(_ item: WhatsNew) -> String { "nativeMap.whatsNew.\(item.rawValue)" }

    func isNew(_ item: WhatsNew) -> Bool { !defaults.bool(forKey: Self.key(item)) }

    /// The feature has been used: its badge goes.
    func seen(_ item: WhatsNew) {
        guard isNew(item) else { return }
        objectWillChange.send()
        defaults.set(true, forKey: Self.key(item))
    }
}

/// A small tinted capsule reading "New". VoiceOver reads it as part of the
/// row's value (`label`), so the badge itself is hidden from it.
struct NewBadge: View {
    static var label: String { NSLocalizedString("layers_new", value: "New", comment: "") }

    var body: some View {
        Text(Self.label)
            .scaledFont(11, weight: .semibold, relativeTo: .caption2)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.15), in: Capsule())
            .fixedSize()
            .accessibilityHidden(true)
    }
}
