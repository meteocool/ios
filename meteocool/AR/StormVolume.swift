//
//  StormVolume.swift
//  meteocool
//
//  One storm's radar volume, as the data service publishes it.
//

import Foundation
import simd

/// A storm's reflectivity and confidence on a regular grid around its core.
///
/// The file is an `.mcvx` volume, the same bytes core raymarches on the 3D map
/// (`src/lib/cellCutaway.ts`): `MCVX`, a little-endian `u32` version (1), a
/// `u32` header length, a JSON header, then `nx * ny * nz` pairs of bytes,
/// `[dBZ, confidence]`, x fastest, then y, then z. Served gzipped with
/// `Content-Encoding: gzip`, so URLSession has usually inflated it already;
/// `decode` accepts either.
///
/// Since 2026-10-05 a box is one Web Mercator map tile of sky (`tile`): about
/// 26 x 26 x 16 km at zoom 10, 13 km at zoom 11 where a storm's core is, laid
/// out so neighbouring tiles' columns meet. Each carries a one-voxel `apron`
/// of its neighbours' ground, sampled so the field blends across a seam but
/// never drawn as this box. One storm covers as many tiles as it needs, which
/// share a `system`. Before tiles a box was 40 x 40 x 16 km in its own
/// azimuthal-equidistant frame, centred on one storm's peak, with no apron.
/// Either way: x east, y north, z up from sea level. Voxel `i` along an axis has its centre at
/// `origin_m + (i + 0.5) * step_m`, so the normalised texture coordinate of a
/// point is exactly `(p - origin_m) / extent`.
struct StormVolume: Sendable {
    struct Header: Decodable, Sendable {
        let code: String
        let referenceTime: String
        /// The core's peak, and the centre of the box.
        let lon: Double
        let lat: Double
        let nx: Int
        let ny: Int
        let nz: Int
        /// Voxel size in metres, x then y then z.
        let stepM: [Double]
        /// The box's lower corner relative to its centre, in metres.
        let originM: [Double]
        /// Reflectivity is `byte / dbzScale + dbzFloor`.
        let dbzFloor: Double
        let dbzScale: Double
        let sites: [String]?
        let coverage: Double?
        let network: String?
        /// 1: drawn but not seen well enough to open; 2: openable.
        let tier: Int?
        let scannedAt: String?
        let oldestScanAt: String?
        /// The Web Mercator tile the box fills, z, x, y; nil before tiles.
        let tile: [Int]?
        /// Voxels at each end of each axis that are the neighbours' ground; nil before tiles.
        let apron: [Int]?

        enum CodingKeys: String, CodingKey {
            case code, lon, lat, nx, ny, nz, sites, coverage, network, tier, tile, apron
            case referenceTime = "reference_time"
            case stepM = "step_m"
            case originM = "origin_m"
            case dbzFloor = "dbz_floor"
            case dbzScale = "dbz_scale"
            case scannedAt = "scanned_at"
            case oldestScanAt = "oldest_scan_at"
        }
    }

    enum DecodeError: Error, Equatable {
        case notAVolume
        case unknownVersion(UInt32)
        case badHeader
        case wrongSize(got: Int, wanted: Int)
        case corruptGzip
    }

    let header: Header
    /// Interleaved `[dBZ, confidence]` bytes, ready for a `.rg8Unorm` 3D texture.
    let voxels: Data
    /// Which contents of its path this is, as the list named them when it was
    /// fetched; see `StormEntry.edition`.
    var edition: String?

    /// The box's size in metres.
    let extentM: SIMD3<Double>
    /// The box's lower corner relative to its centre, in metres.
    let originM: SIMD3<Double>
    /// Where the peel stops: the reflectivity only the storm's strongest
    /// voxels reach. Matches core's `coreDbz`.
    let coreDbz: Double
    /// The strongest reflectivity anywhere the radars saw well.
    let maxDbz: Double
    /// The highest voxel above 20 dBZ, in metres above sea level: in the
    /// tile, or near the core of a box from before tiles, which also holds its
    /// neighbours. Where a label sits. Nil for a box with no echo there.
    let echoTopM: Double?
    /// The part of the unit cube that is this box's to draw: all of it, bar a
    /// tile's apron.
    let drawnMin: SIMD3<Float>
    let drawnMax: SIMD3<Float>
    /// The drawn part cut down to where it holds any echo, a voxel's margin
    /// round it (core's `echoPart`): what a ray marches. Nil when there is
    /// none, and then nothing is drawn.
    let marchBounds: (min: SIMD3<Float>, max: SIMD3<Float>)?
    /// The same down to the 3D map's glow's fainter floor (`glowFloor`),
    /// which draws echo the cloud leaves out.
    let glowBounds: (min: SIMD3<Float>, max: SIMD3<Float>)?

    /// What a ray marches: for the glow, or for the cloud.
    func marchBounds(glow: Bool) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        glow ? glowBounds : marchBounds
    }

    /// Core's tinted hull: the strongest measured echo above 4 km per column.
    func aloftMaximum() -> [UInt8] {
        var maximum = [UInt8](repeating: 0, count: header.nx * header.ny)
        voxels.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for z in 0 ..< header.nz where originM.z + (Double(z) + 0.5) * header.stepM[2] >= 4000 {
                for column in maximum.indices {
                    let index = (z * maximum.count + column) * 2
                    if bytes[index + 1] > 0 { maximum[column] = max(maximum[column], bytes[index]) }
                }
            }
        }
        return maximum
    }

    /// Bytes of 3D texture it takes.
    var textureBytes: Int { voxels.count }

    /// Reflectivity below this is drizzle or the fringe of the anvil (core's `DBZ_LOW`).
    static let dbzLow = 20.0
    /// The width of the ramp from transparent to as opaque as it gets (core's `PEEL_BAND`).
    static let peelBand = 14.0
    /// The weakest echo the 3D map's glow shows (`CloudStyle.glow.floor`).
    static let glowFloor = 5.0
    /// How many voxels the peel leaves standing (core's `PEEL_CORE_VOXELS`).
    static let peelCoreVoxels = 300

    static func decode(_ input: Data) throws -> StormVolume {
        let data = try isGzip(input) ? gunzip(input) : input
        guard data.count >= 12, data.prefix(4) == Data("MCVX".utf8) else { throw DecodeError.notAVolume }
        let version = data.littleEndianUInt32(at: 4)
        guard version == 1 else { throw DecodeError.unknownVersion(version) }
        let headerLength = Int(data.littleEndianUInt32(at: 8))
        guard data.count >= 12 + headerLength else { throw DecodeError.badHeader }
        let headerBytes = data.subdata(in: data.startIndex + 12 ..< data.startIndex + 12 + headerLength)
        guard let header = try? JSONDecoder().decode(Header.self, from: headerBytes),
              header.stepM.count == 3, header.originM.count == 3,
              header.nx > 0, header.ny > 0, header.nz > 0, header.dbzScale > 0 else {
            throw DecodeError.badHeader
        }
        let voxels = data.subdata(in: data.startIndex + 12 + headerLength ..< data.endIndex)
        let shape = [header.nx, header.ny, header.nz]
        let apron = header.apron ?? [0, 0, 0]
        guard apron.count == 3, abs(header.lat) <= 90, abs(header.lon) <= 180,
              [dbzLow, glowFloor].allSatisfy({ Int(exactly: (($0 - header.dbzFloor) * header.dbzScale).rounded(.up)) != nil }) else {
            throw DecodeError.badHeader
        }
        var wanted = 2
        for axis in shape.indices {
            let count = shape[axis]
            let (bytes, overflow) = wanted.multipliedReportingOverflow(by: count)
            guard !overflow, apron[axis] >= 0, apron[axis] <= (count - 1) / 2,
                  header.stepM[axis] > 0, Float(Double(count) * header.stepM[axis]).isFinite else { throw DecodeError.badHeader }
            wanted = bytes
        }
        guard voxels.count == wanted else { throw DecodeError.wrongSize(got: voxels.count, wanted: wanted) }
        return StormVolume(header: header, voxels: voxels)
    }

    private init(header: Header, voxels: Data) {
        self.header = header
        self.voxels = voxels
        extentM = SIMD3(Double(header.nx) * header.stepM[0],
                        Double(header.ny) * header.stepM[1],
                        Double(header.nz) * header.stepM[2])
        originM = SIMD3(header.originM[0], header.originM[1], header.originM[2])

        let nx = header.nx, ny = header.ny, nz = header.nz
        let apron = header.apron.flatMap { $0.count == 3 ? $0 : nil } ?? [0, 0, 0]
        drawnMin = SIMD3(Float(apron[0]) / Float(nx), Float(apron[1]) / Float(ny), Float(apron[2]) / Float(nz))
        drawnMax = SIMD3<Float>(repeating: 1) - drawnMin
        let isTile = header.tile != nil

        // One pass for the histogram (core's `coreDbz`), the strongest echo,
        // the echo top, and where in the box there is any echo at all.
        var counts = [Int](repeating: 0, count: 256)
        var strongest: UInt8 = 0
        var topLevel = -1
        var lo = SIMD3<Int>(nx, ny, nz), hi = SIMD3<Int>(-1, -1, -1)
        var glowLo = lo, glowHi = hi
        let lowByte = UInt8(clamping: Int(((Self.dbzLow - header.dbzFloor) * header.dbzScale).rounded(.up)))
        let glowByte = UInt8(clamping: Int(((Self.glowFloor - header.dbzFloor) * header.dbzScale).rounded(.up)))
        // A box from before tiles holds its neighbours too, and their tops are
        // not this storm's: within 4 km of the core only. A tile is a piece of
        // its storm, and its top is wherever its echo reaches, apron aside.
        let radiusX = 4000.0 / header.stepM[0], radiusY = 4000.0 / header.stepM[1]
        let cx = Double(nx) / 2, cy = Double(ny) / 2
        voxels.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for z in 0 ..< nz {
                for y in 0 ..< ny {
                    let dy = (Double(y) + 0.5 - cy) / radiusY
                    let insideY = y >= apron[1] && y < ny - apron[1]
                    let row = (z * ny + y) * nx
                    for x in 0 ..< nx {
                        let i = (row + x) * 2
                        let dbz = bytes[i], confidence = bytes[i + 1]
                        if dbz >= glowByte, confidence > 0 {
                            glowLo = simd_min(glowLo, SIMD3(x, y, z))
                            glowHi = simd_max(glowHi, SIMD3(x, y, z))
                            if dbz >= lowByte {
                                lo = simd_min(lo, SIMD3(x, y, z))
                                hi = simd_max(hi, SIMD3(x, y, z))
                            }
                        }
                        guard confidence >= 128 else { continue }
                        counts[Int(dbz)] += 1
                        if dbz > strongest { strongest = dbz }
                        if dbz >= lowByte, z > topLevel {
                            if isTile {
                                if insideY, x >= apron[0], x < nx - apron[0] { topLevel = z }
                            } else {
                                let dx = (Double(x) + 0.5 - cx) / radiusX
                                if dx * dx + dy * dy <= 1 { topLevel = z }
                            }
                        }
                    }
                }
            }
        }
        var remaining = Self.peelCoreVoxels
        var byte = 255
        while byte > 0 {
            remaining -= counts[byte]
            if remaining <= 0 { break }
            byte -= 1
        }
        coreDbz = max(Self.dbzLow, Double(byte) / header.dbzScale + header.dbzFloor - Self.peelBand)
        maxDbz = Double(strongest) / header.dbzScale + header.dbzFloor
        echoTopM = topLevel >= 0 ? header.originM[2] + (Double(topLevel) + 1) * header.stepM[2] : nil
        let size = SIMD3<Float>(Float(nx), Float(ny), Float(nz))
        let (drawnMin, drawnMax) = (drawnMin, drawnMax)
        func bounds(_ lo: SIMD3<Int>, _ hi: SIMD3<Int>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
            guard hi.x >= 0 else { return nil }
            let echoMin = simd_clamp(SIMD3<Float>(lo &- 1) / size, SIMD3(repeating: 0), SIMD3(repeating: 1))
            let echoMax = simd_clamp(SIMD3<Float>(hi &+ 2) / size, SIMD3(repeating: 0), SIMD3(repeating: 1))
            let lower = simd_max(echoMin, drawnMin), upper = simd_min(echoMax, drawnMax)
            return all(upper .> lower) ? (lower, upper) : nil
        }
        marchBounds = bounds(lo, hi)
        glowBounds = bounds(glowLo, glowHi)
    }

    /// Reflectivity and confidence of the voxel containing a normalised point,
    /// or nil outside the box.
    func sample(_ p: SIMD3<Float>) -> (dbz: Float, confidence: Float)? {
        guard all(p .>= SIMD3<Float>(repeating: 0)), all(p .< SIMD3<Float>(repeating: 1)) else { return nil }
        let x = Int(p.x * Float(header.nx)), y = Int(p.y * Float(header.ny)), z = Int(p.z * Float(header.nz))
        let i = ((z * header.ny + y) * header.nx + x) * 2
        let dbz = voxels[voxels.startIndex + i], confidence = voxels[voxels.startIndex + i + 1]
        return (Float(dbz) / Float(header.dbzScale) + Float(header.dbzFloor), Float(confidence) / 255)
    }

    private func density(at p: SIMD3<Float>, uniforms u: VolumeUniforms) -> Float {
        guard let (dbz, confidence) = sample(p) else { return 0 }
        if u.mode == 1 {
            let offset = min(abs(dbz - u.shells.x), abs(dbz - u.shells.y), abs(dbz - u.shells.z)) / 1.6
            return 3 * confidence * exp(-offset * offset)
        }
        let t = min(1, max(0, (dbz - u.low) / (u.high - u.low)))
        if u.mode == 2 { return t * t * t * confidence }
        let density = t * t * (3 - 2 * t) * confidence
        guard u.mode == 5 else { return density }
        let voxel = p * SIMD3<Float>(Float(header.nx), Float(header.ny), Float(header.nz)) - 0.5
        let radius = 0.08 + 0.37 * t
        let edge = min(1, max(0, (length(voxel - voxel.rounded(.toNearestOrAwayFromZero)) / radius - 0.8) * 5))
        return density * (1 - edge * edge * (3 - 2 * edge))
    }

    func firstHit(origin: SIMD3<Float>, direction: SIMD3<Float>, uniforms u: VolumeUniforms, within limit: Float) -> Float? {
        guard let bounds = marchBounds(glow: u.mode != 0),
              let range = Self.intersect(origin: origin, direction: direction, min: bounds.min, max: bounds.max) else { return nil }
        var near = range.0, end = min(range.1, limit)
        if u.planeNormal.w > 0 {
            let point = SIMD3(u.planePoint.x, u.planePoint.y, u.planePoint.z)
            let normal = SIMD3(u.planeNormal.x, u.planeNormal.y, u.planeNormal.z)
            let facing = dot(direction, normal)
            let offset = dot(point - origin, normal)
            if abs(facing) < 1e-9 {
                if offset < 0 { return nil }
            } else if facing > 0 {
                end = min(end, offset / facing)
            } else {
                near = max(near, offset / facing)
            }
        }
        guard end > near else { return nil }
        let voxel = SIMD3<Float>(1 / Float(header.nx), 1 / Float(header.ny), 1 / Float(header.nz))
        let perStep = length(direction / voxel)
        let dt = perStep > 0 ? (u.mode == 5 ? 0.1 : 0.5) / perStep : (end - near)
        var t = near
        while t < end {
            if density(at: origin + direction * t, uniforms: u) > 0.002 { return t }
            guard t + dt > t else { break }
            t += dt
        }
        return nil
    }

    /// Where a ray enters and leaves a box in unit-cube coordinates, entry clamped to zero.
    static func intersect(origin: SIMD3<Float>, direction: SIMD3<Float>,
                          min boxMin: SIMD3<Float> = .zero, max boxMax: SIMD3<Float> = .one) -> (Float, Float)? {
        let inverse = SIMD3<Float>(1, 1, 1) / direction
        let a = (boxMin - origin) * inverse
        let b = (boxMax - origin) * inverse
        let low = simd_min(a, b), high = simd_max(a, b)
        let near = max(max(low.x, low.y), max(low.z, 0))
        let far = min(min(high.x, high.y), high.z)
        return far > near ? (near, far) : nil
    }

    // MARK: Gzip

    private static func isGzip(_ data: Data) -> Bool {
        data.count > 18 && data[data.startIndex] == 0x1f && data[data.startIndex + 1] == 0x8b
    }

    /// Inflates a gzip member (RFC 1952) with the system's raw DEFLATE decoder.
    ///
    /// URLSession inflates `Content-Encoding: gzip` itself; this is for a
    /// fixture on disk or a proxy that strips the header but not the encoding.
    private static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes[2] == 8 else { throw DecodeError.corruptGzip }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {
            guard index + 2 <= bytes.count else { throw DecodeError.corruptGzip }
            index += 2 + Int(bytes[index]) + Int(bytes[index + 1]) << 8
        }
        if flags & 0x08 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x10 != 0 { while index < bytes.count, bytes[index] != 0 { index += 1 }; index += 1 }
        if flags & 0x02 != 0 { index += 2 }
        guard index < bytes.count - 8 else { throw DecodeError.corruptGzip }
        let deflated = Data(bytes[index ..< bytes.count - 8])
        guard let inflated = try? (deflated as NSData).decompressed(using: .zlib) as Data else {
            throw DecodeError.corruptGzip
        }
        return inflated
    }
}

private extension Data {
    func littleEndianUInt32(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
}

/// The radar map's palettes, looked up the way core's `dbz2color` does.
enum Colormaps {
    /// The palettes the settings offer, plus viridis, which core still has.
    static let names = ["classic", "nws", "viridis", "pyart_stepseq", "homeyer", "lang"]

    /// RGB, 0-255, of a reflectivity in a palette; black below the palette's
    /// first entry (core paints those transparent; a volume never draws them,
    /// because its density is zero there). Unknown names fall back to classic,
    /// as core's `cmapFromString` does.
    static func colour(dbz: Double, palette: String) -> SIMD3<UInt8> {
        let table = ColormapTables.tables[palette] ?? ColormapTables.tables["classic"]!
        let index = Int(((dbz + 32.5) * 2).rounded(.toNearestOrAwayFromZero))
        guard index >= table.leftPad else { return SIMD3(0, 0, 0) }
        let packed = table.rgba[min(index - table.leftPad, table.rgba.count - 1)]
        return SIMD3(UInt8(packed >> 24), UInt8((packed >> 16) & 0xFF), UInt8((packed >> 8) & 0xFF))
    }

    /// The 256-entry ramp the shader samples: -32 to +64 dBZ, the range the
    /// stored byte covers, as core's `rampTexture` builds it. RGBA8, opaque.
    static func ramp(palette: String) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: 256 * 4)
        for i in 0 ..< 256 {
            let rgb = colour(dbz: -32 + Double(i) / 255 * 96, palette: palette)
            pixels[i * 4] = rgb.x
            pixels[i * 4 + 1] = rgb.y
            pixels[i * 4 + 2] = rgb.z
        }
        return pixels
    }
}
