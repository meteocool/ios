//
//  NativeMapModel.swift
//  meteocool
//
//  The native map's state that its controls and sheets show (core's
//  `src/stores.ts`, where its counterparts are kept).
//

import Combine
import MapKit
import CoreLocation
import Foundation

/// What the native map's SwiftUI parts observe: which map is shown, what is
/// selected, who to credit, what the newest data is.
@MainActor
final class NativeMapModel: ObservableObject {
    /// core's maps (`lm.currentCap`): the radar, the lightning map, the
    /// precipitation types, the 3D storms, the clouds.
    enum Capability: String, CaseIterable {
        case radar
        case lightning
        /// As core names it in a link (`layer=precipTypes`).
        case precipitationTypes = "precipTypes"
        case cells3d
        /// What a satellite saw of the clouds (`layer=clouds`).
        case clouds
    }

    @Published var capability: Capability = .radar
    /// Bumped on each foreground and wake, for the pill's dimming.
    @Published var wakes = 0
    /// Who the data on screen is from (core's `layers/attributions.ts`).
    @Published var credits = ""
    /// The selected storm's id (`/storms/{id}`), nil without one.
    @Published var selectedStorm: String?
    /// The long-pressed point (core's `point=`), nil without one.
    @Published var point: CLLocationCoordinate2D?
    /// The user's position while the location button is on.
    @Published var userLocation: CLLocation?
    /// The newest observed scan on the radar, and the server's clock then.
    @Published var newestScan: Date?
    @Published var serverTime: Date?
    /// Whether the socket is connected: live, rather than polled.
    @Published var connected = false
    /// The map is drawn dark (core's dark basemap rules: labels, casings, wash).
    @Published var isDark = false
    /// The base map is the satellite imagery (`baseLayer` of `satellite`),
    /// which counts as dark (core's `isDarkBasemap`).
    @Published var satellite = false
    /// Something the map put over the controls, by owner; the controls hide
    /// while any is set.
    @Published var covers = Set<String>()
    /// The panels in the top right corner of a wide screen, by owner.
    @Published var panels = Set<String>()
    /// The tray is out of the way (a storm's sheet is up).
    @Published var trayHidden = false
    /// The model comparison is open (`modelCompareAt`).
    @Published var compareOpen = false
    /// A cross-section is being drawn or shown (`sectionLine`, `sectionPlacing`).
    @Published var sectionOpen = false
    /// The point menu's "Cross-section": the line starts here (`startSectionAt`).
    let sectionStart = PassthroughSubject<CLLocationCoordinate2D, Never>()
    /// One sheet at a time (core's App.svelte): a storm's, a station's, the
    /// model comparison's or the cross-section's owner says so as it opens,
    /// and the others put theirs away.
    let sheetOpened = PassthroughSubject<String, Never>()
    /// When the other maps' picture was made (`capLastUpdated`).
    @Published var lastUpdated: Date?
    /// A box of sky to open as a storm, from the 3D map (core's `cloud`).
    @Published var volumeRequest: RadarVolume?
    /// Whether a storm is open anywhere: the 3D map lets go of its own
    /// highlight when it closes.
    @Published var stormOpen = false
    /// The storm cores listed now (`/cells/volumes`), for the selection.
    @Published var volumes: [RadarVolume] = []
    /// Where the 3D map opens next instead of the flat map's view
    /// (`openStormIn3D`).
    var focus3D: ThreeDFocus?
    /// The map and view a storm was opened on the 3D map from (core's
    /// `lib/open3d.ts` origin, `detourOrigin`): while there is one, the 3D
    /// map offers a button back to it (`BackFrom3D`). The view is dropped
    /// once the 3D map is moved, and the whole of it once another map is
    /// picked.
    @Published var detour: (capability: Capability, camera: MKMapCamera?)?
    /// The place the tray's bars are for (core's strip title): the place
    /// name once known, else what the bars measure; nil without a position.
    @Published var trayTitle: String?
    /// The name of the place the bars are for, from reverse geocoding.
    @Published var placeName: String?
    /// The legend shows dBZ values instead of pictograms (`radarLegendUnit`).
    @Published var legendDBZ = false
    /// The observed picture chosen (`radarProduct`).
    @Published var product = RadarProduct.hx
    /// How the 3D map draws its storms (core's `cloudStyle`, the
    /// `layer3dStyle` setting; `CloudStyle`).
    @Published var cloudStyle = CloudStyle.default
    /// What the clouds map colours the clouds by (core's `cloudMapProduct`):
    /// their kind until picked otherwise, each visit.
    @Published var cloudProduct = CloudMap.Product.type
    /// Whom the clouds map's pictures in view are from.
    @Published var cloudCredits: [String] = []
    /// The radar is behind (core's `radarStale`): dimmed, "Out of date".
    @Published var stale = false
    /// A toast at the top (core's `reportToast`), gone after a while.
    @Published var toast: String?
    /// What the backend's trusted status says of this screen (core's
    /// `statusVerdict` over `serverStatus`); nil without one, when the map's
    /// own rules judge, and in a past window.
    @Published var statusVerdict: StatusVerdict?
    /// The socket has been gone for a while (core's `socketDown`): the status
    /// sheet says so, and the map asks on a timer of its own.
    @Published var socketDown = false
    /// A notice is in the slot above the tray: the dry outlook gives way.
    @Published var noticeShown = false
    /// The past window the map is used in (the archive), nil live. Set
    /// before its steps land; `RadarPlayer.window` is the strip's.
    @Published var window: RadarWindow?
    /// The open storm's slice, turned in its panel, cut on the 3D map.
    let cut = StormCut()
    /// The radar open on the flat map in its own sweep (site mode).
    let site = SiteSweepState()
    /// DWD's weather stations over the radar map.
    let stations = StationState()
    /// The layer switches that are on, for the chrome that follows them.
    @Published var layersOn = Set<NativeMapLayer>()
    /// What the storm key turned off (core's `hiddenStormMarks`), kept.
    @Published var hiddenStormMarks: Set<StormMarkToggle> = NativeMapModel.storedHiddenMarks() {
        didSet {
            guard storingMarks else { return }
            NativeMapModel.defaults?.set(hiddenStormMarks.map(\.rawValue).sorted(), forKey: NativeMapModel.hiddenMarksKey)
        }
    }
    private var storingMarks = true

    /// What a link put away, for this visit: the reader's own stay stored.
    func holdHiddenMarks(_ marks: Set<StormMarkToggle>) {
        storingMarks = false
        hiddenStormMarks = marks
        storingMarks = true
    }

    private static let hiddenMarksKey = "nativeMap.hiddenStormMarks"
    private static let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    private static func storedHiddenMarks() -> Set<StormMarkToggle> {
        Set((defaults?.stringArray(forKey: hiddenMarksKey) ?? []).compactMap(StormMarkToggle.init))
    }
    /// The storm open, as the 3D map finds and cuts it; nil without one.
    @Published var opened: OpenedStorm?
}

/// The open storm, by what the 3D map knows its storms by: a tracked cell's
/// code, a volume's path; and the way its track runs, which its cut is
/// measured from.
struct OpenedStorm: Equatable {
    var cell: String?
    var volume: String?
    var headingDeg: Double?
    /// Where a box of sky stands, for its successor once a newer scan has
    /// replaced it.
    var latitude: Double?
    var longitude: Double?

    init(_ selection: StormSelection) {
        cell = selection.cell?.code
        volume = selection.cell?.volume?.path ?? selection.volume?.path
        headingDeg = StormSelect.headingOf(selection)
        latitude = selection.volume?.lat
        longitude = selection.volume?.lon
    }

    /// The same storm, perhaps with a newer heading.
    func isSame(as other: OpenedStorm?) -> Bool {
        guard let other else { return false }
        return cell == other.cell && volume == other.volume
    }
}

/// A storm to frame when the 3D map opens: where, and how big as drawn.
struct ThreeDFocus: Equatable {
    var latitude: Double
    var longitude: Double
    var widthM: Double
    var heightM: Double

    /// A box of sky's or a storm's, from its area above the threshold; its
    /// height as the 3D map stretches it, the echo top where one is known.
    init(latitude: Double, longitude: Double, areaKm2: Double?, topM: Double?) {
        self.latitude = latitude
        self.longitude = longitude
        widthM = max(2 * (max(areaKm2 ?? 300, 1) / .pi).squareRoot() * 1000, 8_000)
        heightM = (topM ?? 12_000) * ThreeDScale.vertical
    }
}
