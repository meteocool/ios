//
//  RadarCompositorCheck.swift
//  Coverage answers against the pictures already put together, without the
//  network: the step's index has no tiles, so its pictures are blank and need
//  none, but are kept and lost like any other.
//

import Foundation
import MapKit

@main
struct RadarCompositorCheck {
    static func main() throws {
        let document = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let bundled = RadarCoverage(json: document)!, answered = RadarCoverage(json: document, confirmed: true)!
        precondition(bundled == answered, "the same ground is the same, whoever says so")

        let compositor = RadarCompositor(store: RadarTileStore(base: URL(string: "http://127.0.0.1:1")!, palette: "classic"),
                                         coverage: bundled)
        let blank = TileIndex(["6": TileRows(x: 0, y: 0, w: 0, h: 0, bits: Data())])
        let layer = RadarLayer(key: "de", bucket: "meteoradar", tileId: "step", index: blank, maxZoom: 6, clip: .whole)
        let frame = RadarFrameRef(layers: [layer], coverage: bundled)
        let munich = MKMapPoint(CLLocationCoordinate2D(latitude: 48.14, longitude: 11.58))
        let side = MKMapSize.world.width / 64
        let x = Int(munich.x / side), y = Int(munich.y / side)
        func isKept() -> Bool {
            if case .pending = compositor.cached(frame, z: 6, x: x, y: y) { return false }
            return true
        }
        _ = compositor.picture(frame, z: 6, x: x, y: y)
        precondition(isKept())

        compositor.setCoverage(answered)
        precondition(isKept(), "an unchanged coverage answer must not drop the pictures")

        var domains = answered.domains
        domains["fr"] = nil
        compositor.setCoverage(RadarCoverage(domains: domains, confirmed: true))
        precondition(!isKept(), "pictures cut to the old ground must go")
        print("Radar compositor checks passed")
    }
}
