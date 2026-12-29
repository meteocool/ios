import MapKit
import XCTest
@testable import meteocool

@MainActor
final class RadarCoverageTests: XCTestCase {
    func testSwitchingEndpointsReusesUnconfirmedCoverage() throws {
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1/"))
        let endpoints = NativeMapEndpoints(api: base, data: base, tiles: base)
        let radar = RadarEngine(mapView: MKMapView(), endpoints: endpoints, palette: "classic")
        let initial = radar.coverage
        XCTAssertFalse(initial.domains.isEmpty)

        radar.setEndpoints(NativeMapEndpoints(api: base.appendingPathComponent("other"), data: base, tiles: base))

        XCTAssertTrue(radar.coverage.allNetworks === initial.allNetworks)
        XCTAssertFalse(radar.coverage.confirmed)
    }
}
