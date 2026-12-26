import MapKit
import SwiftUI
import XCTest
@testable import meteocool

/// An open radar's sweep against the step on screen, with every answer held
/// until the test gives it.
@MainActor
final class SiteSweepsTests: XCTestCase {
    private var map: HeldMap!
    private var sites: SiteSweeps!
    private let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 300).rounded(.down) * 300)

    override func setUp() async throws {
        map = HeldMap()
        sites = SiteSweeps(motion: { nil }, hitsStorm: { _ in false })
        sites.attach(to: map)
        sites.regionDidChange()
        let marks = try XCTUnwrap(map.take { $0.query.contains("bbox=") }, "The radars in view must be asked for")
        XCTAssertTrue(marks.query.contains("brief=true"), "The marks need no scans")
        marks.answer(listing("deisn", [0.5: ["new": -120]]))
        sites.open("deisn")
        try await settle()
    }

    override func tearDown() async throws {
        sites = nil
        map = nil
    }

    func testALiveSweepDoesNotStandInForAnEarlierStep() async throws {
        let own = try XCTUnwrap(map.take { $0.query.contains("site=deisn") })
        try drawNewest()
        XCTAssertEqual(map.model.site.view?.scannedAt, stamp(-120), "The newest sweep is drawn before the radar's own listing is in")

        sites.stepDidChange(RadarStep(time: seconds(-1800), isLive: false, isForecast: false))
        XCTAssertFalse(map.isSweepDrawn, "The live sweep must not stay on the map under an earlier time")
        XCTAssertNil(map.model.site.view)

        own.answer(listing("deisn", [0.5: ["new": -120, "old": -1860], 2.5: ["high": -1860]]))
        try XCTUnwrap(map.take { $0.url.lastPathComponent == "old" }, "The step's own sweep must be fetched").answer(sweep("deisn", -1860))
        XCTAssertTrue(map.isSweepDrawn)
        XCTAssertEqual(map.model.site.view?.scannedAt, stamp(-1860))
        XCTAssertEqual(map.model.site.view?.tilts.map(\.elevation), [0.5, 2.5])
    }

    func testAListingThatCannotBeHadIsSaidAndAskedForAgain() async throws {
        try drawNewest()
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") }).answer(nil)
        XCTAssertTrue(map.isSweepDrawn, "The live sweep is still the newest there is")

        sites.stepDidChange(RadarStep(time: seconds(-1800), isLive: false, isForecast: false))
        XCTAssertFalse(map.isSweepDrawn)
        XCTAssertEqual(map.model.site.view?.status, .failed, "Not known is not the same as no sweep")
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") }, "The next step must ask again")
            .answer(listing("deisn", [0.5: ["new": -120]]))
        XCTAssertEqual(map.model.site.view?.status, SiteSweepView.Status.none)
    }

    func testAnUnlistedRadarDoesNotKeepTheLastOnesSweep() async throws {
        try drawNewest()
        map.model.site.mode = SiteMode(site: "deoft", quantity: .reflectivity, elevation: 0)
        try await settle()
        XCTAssertFalse(map.isSweepDrawn, "One radar's sweep must not stay under another's name")
        XCTAssertNil(map.model.site.view)
        try XCTUnwrap(map.take { $0.query.contains("site=deoft") }).answer(listing("deoft", [0.5: ["other": -60]]))
        try XCTUnwrap(map.take { $0.url.lastPathComponent == "other" }).answer(sweep("deoft", -60))
        XCTAssertTrue(map.isSweepDrawn)
        XCTAssertEqual(map.model.site.view?.site.site, "deoft")
    }

    func testAnUnlistedRadarWhoseListingCannotBeHadSaysSo() async throws {
        try drawNewest()
        map.player.only = [seconds(-300)]
        map.model.site.mode = SiteMode(site: "deoft", quantity: .reflectivity, elevation: 0)
        try await settle()
        try XCTUnwrap(map.take { $0.query.contains("site=deoft") }).answer(nil)
        XCTAssertEqual(map.model.site.view?.status, .failed)
        XCTAssertNil(map.player.only, "The timeline must not keep to the last radar's sweeps")
    }

    func testARadarWithNothingToListIsNotAskedForAgain() async throws {
        try drawNewest()
        map.player.setTimeline(timeline([-600, -300, 0]))
        for (code, status) in [("deisn", SiteSweepView.Status.shown), ("deoft", .none)] {
            map.model.site.mode = SiteMode(site: code, quantity: .reflectivity, elevation: 0)
            try await settle()
            try XCTUnwrap(map.take { $0.query.contains("site=\(code)") }).answer(Data(#"{"sites":[]}"#.utf8))
            XCTAssertEqual(map.model.site.view?.status, status)
        }
        XCTAssertNil(map.player.only, "With no sweep to keep to, the timeline plays as ever")
        sites.stepDidChange(RadarStep(time: seconds(-1800), isLive: false, isForecast: false))
        XCTAssertEqual(map.model.site.view?.status, SiteSweepView.Status.none, "It was answered: there is no sweep")
        XCTAssertNil(map.take { $0.query.contains("site=") })
    }

    func testAnotherRadarsSweepIsGoneBeforeThisOnesIsIn() async throws {
        try drawNewest()
        sites.wake()
        try XCTUnwrap(map.take { $0.query.contains("bbox=") }).answer(listing("deoft", [0.5: ["other": -60]]))
        sites.open("deoft")
        try await settle()
        XCTAssertFalse(map.isSweepDrawn)
        XCTAssertEqual(map.model.site.view?.status, .loading)
        XCTAssertNil(map.model.site.view?.scannedAt, "Nor when the last one was scanned")
        // The last radar's listing stalls. This one's fails, and is asked for again all the same.
        try XCTUnwrap(map.take { $0.query.contains("site=deoft") }).answer(nil)
        sites.stepDidChange(RadarStep(time: seconds(-1800), isLive: false, isForecast: false))
        XCTAssertEqual(map.model.site.view?.status, .failed)
        XCTAssertNotNil(map.take { $0.query.contains("site=deoft") })
    }

    func testASweepReplacedAtItsPathIsFetchedAgainAndNeverGoneBackFrom() async throws {
        try drawNewest()
        let first = try XCTUnwrap(map.take { $0.query.contains("site=deisn") })
        sites.wake()
        let second = try XCTUnwrap(map.take { $0.query.contains("site=deisn") })
        second.answer(listing("deisn", [0.5: ["new": -120]], bytes: 2))
        XCTAssertTrue(map.isSweepDrawn, "The old one stays until the new one is in")
        try XCTUnwrap(map.take { $0.url.lastPathComponent == "new" }, "Replaced, so fetched again").answer(sweep("deisn", -60))
        XCTAssertEqual(map.model.site.view?.scannedAt, stamp(-60))
        first.answer(listing("deisn", [0.5: ["new": -120]]))
        XCTAssertEqual(map.model.site.view?.scannedAt, stamp(-60), "An older listing that comes late does not bring the old file back")
    }

    func testALateAnswerCountsWhenTheNextRequestFailed() async throws {
        map.model.site.mode?.elevation = 2.5
        try await settle()
        let first = try XCTUnwrap(map.take { $0.query.contains("site=deisn") })
        sites.wake()
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") }).answer(nil)
        XCTAssertEqual(map.model.site.view?.status, .failed)
        first.answer(listing("deisn", [0.5: ["new": -120], 2.5: ["high": -120]]))
        XCTAssertNotNil(map.take { $0.url.lastPathComponent == "high" })
    }

    func testAWindowsStepsAreAllInReachAndNotSaidToHaveNoSweepTooSoon() async throws {
        let window = try XCTUnwrap(RadarWindow(start: seconds(-7200), end: seconds(0)))
        func step(_ ago: Int) -> RadarStep { RadarStep(time: seconds(ago), isLive: false, isForecast: false, window: window) }
        map.model.window = window
        sites.windowDidChange(window)
        map.player.setTimeline(timeline(Array(stride(from: -7200, through: 0, by: 300)), window: window))
        sites.stepDidChange(step(-6000))
        let first = try XCTUnwrap(map.take { $0.query.contains("site=deisn") && $0.query.contains("at=") })
        sites.stepDidChange(step(-3000))
        first.answer(listing("deisn", [0.5: ["past": -6060]]))
        XCTAssertNil(map.player.only, "Listed for one step: that says nothing of those after it")
        XCTAssertEqual(map.model.site.view?.status, .loading, "Nor whether this one has a sweep")
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") && $0.query.contains("at=") }).answer(listing("deisn", [0.5: ["past": -6060]]))
        XCTAssertEqual(map.model.site.view?.status, SiteSweepView.Status.none)
    }

    func testAPastWindowsSweepIsNotDrawnAsNow() async throws {
        try drawNewest()
        let live = try XCTUnwrap(map.take { $0.query.contains("site=deisn") })
        map.model.window = try XCTUnwrap(RadarWindow(start: seconds(-86_400), end: seconds(-79_200)))
        sites.windowDidChange(map.model.window)
        XCTAssertFalse(map.isSweepDrawn, "Nor the live one in the past")
        sites.wake()
        live.answer(listing("deisn", [0.5: ["new": -120]]))
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") }).answer(listing("deisn", [0.5: ["past": -79_260]]))
        map.model.window = nil
        sites.windowDidChange(nil)
        XCTAssertTrue(map.mapView.annotations.contains { $0 is RadarSiteAnnotation }, "The marks stay while they are listed again")
        sites.wake()
        sites.stepDidChange(RadarStep(time: seconds(-300), isLive: true, isForecast: false))
        XCTAssertFalse(map.isSweepDrawn)
        try XCTUnwrap(map.take { $0.query.contains("site=deisn") }).answer(nil)
        XCTAssertFalse(map.isSweepDrawn, "Yesterday's sweep must not stand under Now")
        XCTAssertEqual(map.model.site.view?.status, .failed)
    }

    // MARK: - Answers

    private func drawNewest() throws {
        try XCTUnwrap(map.take { $0.url.lastPathComponent == "new" }, "The newest sweep must be fetched at once").answer(sweep("deisn", -120))
        XCTAssertTrue(map.isSweepDrawn)
    }

    /// The mode is published, then taken up on the next turns of the main queue.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }

    private func timeline(_ steps: [Int], window: RadarWindow? = nil) -> RadarTimeline {
        RadarTimeline(steps: steps.map(seconds), gridNow: seconds(0), now: seconds(0), lastPlayable: seconds(0), layers: [:], dbz: [:],
                      serverTime: seconds(0), window: window)
    }

    private func seconds(_ ago: Int) -> Int { Int(now.timeIntervalSince1970) + ago }
    private func stamp(_ ago: Int) -> String { now.addingTimeInterval(TimeInterval(ago)).formatted(.iso8601) }

    /// `/sweeps` with one radar's reflectivity: by tilt, each scan's path and age, and the files' size.
    private func listing(_ site: String, _ tilts: [Double: [String: Int]], bytes: Int = 1) -> Data {
        json(["sites": [["site": site, "network": "de", "lat": 48.17, "lon": 12.1, "newest": stamp(0),
                         "reflectivity": tilts.sorted { $0.key < $1.key }.map { elevation, scans in
            ["elevation_deg": elevation, "scans": scans.sorted { $0.value > $1.value }.map { ["path": $0.key, "scanned_at": stamp($0.value), "bytes": bytes] }]
        }]]])
    }

    /// A sweep's file: `MCSW`, the version, the header's length, the header, the bins.
    private func sweep(_ site: String, _ ago: Int) -> Data {
        let header = json(["site": site, "network": "de", "lat": 48.17, "lon": 12.1, "height_m": 678, "elevation_deg": 0.5,
                           "range_start_m": 0, "range_step_m": 1000, "nrays": 4, "nbins": 100, "azimuth0_deg": 45, "azimuth_step_deg": 90,
                           "encoding": Sweep.rvp6, "scanned_at": stamp(ago)])
        var file = Data("MCSW".utf8)
        for word in [UInt32(1), UInt32(header.count)] { withUnsafeBytes(of: word.littleEndian) { file.append(contentsOf: $0) } }
        return file + header + Data(repeating: 120, count: 400)
    }

    private func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }
}

/// A map whose requests wait for the test.
@MainActor
private final class HeldMap: NativeMapContext {
    struct Request {
        let url: URL
        let handler: @MainActor (Data?, Int?) -> Void
        var query: String { url.query ?? "" }
        @MainActor func answer(_ data: Data?) { handler(data, data == nil ? nil : 200) }
    }

    let mapView = MKMapView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    let model = NativeMapModel()
    let endpoints = NativeMapEndpoints(api: URL(string: "http://127.0.0.1:1")!, data: URL(string: "http://127.0.0.1:1")!,
                                       tiles: URL(string: "http://127.0.0.1:1")!)
    private(set) lazy var radar = RadarEngine(mapView: mapView, endpoints: endpoints, palette: "classic")
    private var requests: [Request] = []

    var player: RadarPlayer { radar.player }
    var host: NativeMapHost? { nil }
    var zoomLevel: Double { 8 }
    var view: UIView { mapView }
    var isSweepDrawn: Bool { mapView.overlays.contains { $0 is SiteSweepOverlay } }

    /// The oldest open request that matches, for the test to answer.
    func take(_ matching: (Request) -> Bool) -> Request? {
        requests.firstIndex(where: matching).map { requests.remove(at: $0) }
    }

    func fetch(_ url: URL, _ handler: @escaping @MainActor (Data?, Int?) -> Void) { requests.append(Request(url: url, handler: handler)) }
    func isOn(_ layer: NativeMapLayer) -> Bool { true }
    func setOn(_ layer: NativeMapLayer, _ on: Bool) {}
    func place(_ link: NativeMapLink, animated: Bool) {}
    func addChrome<Content: View>(_ content: Content) -> UIView { UIView() }
    func addToDock<Content: View>(_ content: Content) -> UIView { UIView() }
    func addToLeftColumn<Content: View>(_ content: Content) -> UIView { UIView() }
    func setCapability(_ capability: NativeMapModel.Capability) {}
    func openLink(_ parameters: [String: String]) {}
    func shareMap(title: String, source: UIView?, center: CLLocationCoordinate2D?, extra: [String: String]) {}
}
