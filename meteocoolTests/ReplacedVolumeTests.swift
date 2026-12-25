import MetalKit
import XCTest
@testable import meteocool

/// A storm's volume replaced at its path, wherever it is drawn. As in Better Rain, whose panel also has the wind.
final class ReplacedVolumeTests: XCTestCase {
    @MainActor
    func testStormPanelDrawsAVolumeReplacedAtItsPath() async throws {
        let loader = VolumeLoader(session: ReplacedVolumeProtocol.session(echo: 100))
        let path = ReplacedVolumeProtocol.path
        func until(_ echo: UInt8) async throws {
            let deadline = Date().addingTimeInterval(5)
            while loader.volume?.voxels.first != echo, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(loader.volume?.voxels.first, echo)
        }
        loader.load(path, edition: "a")
        try await until(100)

        ReplacedVolumeProtocol.echo = 120
        loader.load(path, edition: nil)
        loader.load(path, edition: "a")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(ReplacedVolumeProtocol.asked, 1, "Nothing replaced, nothing fetched")

        loader.load(path, edition: "b")
        XCTAssertEqual(loader.volume?.voxels.first, 100, "The old one stays until the new one is in")
        try await until(120)

        ReplacedVolumeProtocol.echo = nil
        loader.load(path, edition: "c")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(loader.volume?.voxels.first, 120, "And stays if it will not come")
        XCTAssertFalse(loader.failed)
    }

    /// The panel shows a cell's own volume before the box of sky's: the list's
    /// new edition reaches both.
    @MainActor
    func testSelectedCellFollowsItsVolumeReplacedAtItsPath() throws {
        let path = ReplacedVolumeProtocol.path
        let store = StormStore()
        var cell = TrackProperties(code: "cell", firstSeen: "", lastSeen: "")
        cell.volume = CellVolume(path: path, coverage: 0.4, sites: ["deisn"], tier: 1, version: "a")
        store.selection = StormSelection(cell: cell)
        let listed = RadarVolume(path: path, coverage: 0.9, code: "box", lon: 8, lat: 48, referenceTime: "", sites: ["deisn", "demem"], version: "b")
        store.offerVolumes([listed])
        XCTAssertEqual(store.selection?.cell?.volume,
                       CellVolume(path: path, coverage: 0.9, sites: ["deisn", "demem"], tier: 2, version: "b"),
                       "And what the panel says of it: which radars saw it, and how well")
    }

    @MainActor
    func testStormTexturesFollowAVolumeReplacedAtItsPath() throws {
        let renderer = try XCTUnwrap(StormRenderer(view: MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())))
        func texel(_ echo: UInt8, _ edition: String) throws -> UInt8 {
            var volume = try StormVolume.decode(ReplacedVolumeProtocol.volume(echo: echo))
            volume.edition = edition
            let storm = StormRenderer.Storm(path: ReplacedVolumeProtocol.path, volume: volume, uniforms: VolumeUniforms(),
                                            boxToWorld: matrix_identity_float4x4, distance: 1, system: "a")
            var bytes = [UInt8](repeating: 0, count: 2)
            try XCTUnwrap(renderer.texture(for: storm)).getBytes(&bytes, bytesPerRow: 2, bytesPerImage: 2,
                                                                 from: MTLRegionMake3D(0, 0, 0, 1, 1, 1), mipmapLevel: 0, slice: 0)
            return bytes[0]
        }
        XCTAssertEqual(try texel(100, "a"), 100)
        XCTAssertEqual(try texel(120, "b"), 120)
    }
}

private final class ReplacedVolumeProtocol: URLProtocol, @unchecked Sendable {
    static let path = "meteoradar/volumes/20261005T015000/de-T100053300356.mcvx"
    nonisolated(unsafe) static var echo: UInt8?
    nonisolated(unsafe) static var asked = 0

    static func session(echo: UInt8) -> URLSession {
        (Self.echo, asked) = (echo, 0)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReplacedVolumeProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func volume(echo: UInt8) -> Data {
        let header: [String: Any] = ["code": "T100053300356", "reference_time": "2026-10-05T01:50:00Z", "lon": 7.4, "lat": 48,
                                     "nx": 4, "ny": 4, "nz": 1, "step_m": [1000, 1000, 1000], "origin_m": [0, 0, 0],
                                     "dbz_floor": -32, "dbz_scale": 2, "tile": [10, 533, 356], "network": "de"]
        let json = try! JSONSerialization.data(withJSONObject: header)
        var data = Data("MCVX".utf8)
        for value in [UInt32(1), UInt32(json.count)] { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        return data + json + [UInt8](repeating: echo, count: 32)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.contains("/volumes/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.asked += 1
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { [self] in
            guard let echo = Self.echo else {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.volume(echo: echo))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
