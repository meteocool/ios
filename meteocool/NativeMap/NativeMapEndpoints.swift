// Core volumesRequest.test.ts: archived cells/volumes and sweeps use at=.
//
//  NativeMapEndpoints.swift
//  meteocool
//
//  The hosts the native map reads from (core's `src/urls.ts`, and the
//  services its clients are bound to, `api/client.ts`).
//

import Foundation

/// Where the native map gets its data: the same hosts core's own build
/// uses (core's `src/urls.ts`).
///
/// The app's other features go through app.meteocool.com, whose Worker
/// forwards their paths. It does not forward tiles, coverage, `/storms` or
/// the socket, so the map talks to the cluster directly, as the web map at
/// app.meteocool.com does, on the selected deployment.
struct NativeMapEndpoints: Equatable, Sendable {
    /// `/v3/radar/timeseries`, `/v3/radar/coverage`, and the socket.
    let api: URL
    /// `/lightning_cache`, `/mesocyclones/all/`, `/storms`.
    let data: URL
    /// The value tiles.
    let tiles: URL

    static func of(_ environment: MeteocoolEnvironment) -> NativeMapEndpoints {
        switch environment {
        case .app:
            return NativeMapEndpoints(api: URL(string: "https://api.meteocool.com/")!,
                                      data: URL(string: "https://data.meteocool.com/")!,
                                      tiles: URL(string: "https://assets.meteocool.com/")!)
        case .staging:
            return NativeMapEndpoints(api: URL(string: "https://api-next.meteocool.com/")!,
                                      data: URL(string: "https://data-staging.meteocool.com/")!,
                                      tiles: URL(string: "https://assets-staging.meteocool.com/")!)
        }
    }

    /// The radar's steps; with a point, its readings there, from `network`'s
    /// composite where the point is on that network's ground.
    func timeseries(latitude: Double?, longitude: Double?, network: String?, products: [String] = []) -> URL {
        var components = URLComponents(url: api.appendingPathComponent("v3/radar/timeseries"), resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []
        if let latitude, let longitude {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.4f", latitude)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.4f", longitude)))
        }
        if let network { items.append(URLQueryItem(name: "network", value: network)) }
        for product in products + ["nowcast"] { items.append(URLQueryItem(name: "products", value: product)) }
        components.queryItems = items.isEmpty ? nil : items
        return components.url!
    }

    /// A past window's steps (`start`, `end`): observed only, so no
    /// nowcast; no point, so no readings.
    func timeseries(window: RadarWindow, network: String?, products: [String] = []) -> URL {
        var components = URLComponents(url: api.appendingPathComponent("v3/radar/timeseries"), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "start", value: String(window.start)), URLQueryItem(name: "end", value: String(window.end))]
        if let network { items.append(URLQueryItem(name: "network", value: network)) }
        for product in products { items.append(URLQueryItem(name: "products", value: product)) }
        components.queryItems = items
        return components.url!
    }

    /// What the archive covers (404 while it keeps nothing).
    var archive: URL { api.appendingPathComponent("v3/archive") }

    /// The strikes from `since` up to `until`, unix seconds, at most three hours apart.
    func strikes(since: Int, until: Int) -> URL {
        query(api.appendingPathComponent("v3/lightning/strikes"), ["since": String(since), "until": String(until)])
    }

    /// The snowfields or the precipitation types measured at or before `at`.
    func snow(at: Int) -> URL { query(snow, ["at": String(at)]) }
    func classification(at: Int?) -> URL {
        let url = api.appendingPathComponent("v3/radar/classification")
        return at.map { query(url, ["at": String($0)]) } ?? url
    }

    /// The satellites' newest picture of the clouds, a frame for each area;
    /// with `at`, as seen at or before it (404 where there is none).
    func cloudCover(at: Int?) -> URL {
        let url = api.appendingPathComponent("v3/radar/cloudcover")
        return at.map { query(url, ["at": String($0)]) } ?? url
    }

    private func query(_ url: URL, _ items: [String: String]) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = items.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }

    /// Every radar in a box that has published sweeps lately, or one radar
    /// alone, with each tilt's newest sweeps (site mode). A sweep itself is
    /// fetched from `tiles` by its `path`. With `at` (a past window's step),
    /// as they were listed then.
    /// The radars in view, brief: each quantity's lowest tilt and newest sweep alone, a fortieth of the answer.
    func sweeps(bbox: String, at: Int? = nil) -> URL { sweeps(["bbox": bbox, "brief": "true"], at: at) }
    func sweeps(site: String, at: Int? = nil) -> URL { sweeps(["site": site], at: at) }

    private func sweeps(_ items: [String: String], at: Int?) -> URL {
        // In one order, so a window's answers are found again in the cache.
        query(data.appendingPathComponent("sweeps"), items.merging(at.map { ["at": RadarWindow.at($0)] } ?? [:]) { $1 })
    }

    /// The boxes of sky of each network's newest scan; with `at` (a past
    /// window's step), of its newest scan at or before it.
    func volumes(at: Int?) -> URL {
        let url = data.appendingPathComponent("cells/volumes")
        return at.map { query(url, ["at": RadarWindow.at($0)]) } ?? url
    }

    /// A cross-section of reflectivity along a line at a moment (core's
    /// `lib/SectionManager.ts`, `sectionQuery`): `MCXS`, gzipped; 410 for a
    /// moment whose sweeps are no longer kept.
    func section(from: (lon: Double, lat: Double), to: (lon: Double, lat: Double), at: Date) -> URL {
        var components = URLComponents(url: data.appendingPathComponent("sections"), resolvingAgainstBaseURL: false)!
        components.queryItems = SectionRules.query(from: from, to: to, at: at).map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }

    var coverage: URL { api.appendingPathComponent("v3/radar/coverage") }
    /// What the backend judges late, and its notices (404 from a backend without it).
    var status: URL { api.appendingPathComponent("v3/status") }
    /// The newest tile set of the rain's motion arrows (404 until a motion
    /// field has been found anywhere).
    var motionLayer: URL { api.appendingPathComponent("v3/motion/layer") }
    var snow: URL { api.appendingPathComponent("v3/radar/snow") }
    var lightning: URL { data.appendingPathComponent("lightning_cache") }
    var mesocyclones: URL { data.appendingPathComponent("mesocyclones/all/") }

    /// Storms around a box, seen in the last three hours (core's `StormManager`);
    /// with `until`, every storm that overlapped a past window.
    func storms(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double, since: Date, until: Date? = nil) -> URL {
        stormsQuery("storms", minLon: minLon, minLat: minLat, maxLon: maxLon, maxLat: maxLat, since: since, until: until)
    }

    /// The groups of two or more storms that are one system, for the same
    /// box and window as `storms` (core's `fetchStormGroups`).
    func stormGroups(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double, since: Date, until: Date? = nil) -> URL {
        stormsQuery("storms/groups", minLon: minLon, minLat: minLat, maxLon: maxLon, maxLat: maxLat, since: since, until: until)
    }

    private func stormsQuery(_ path: String, minLon: Double, minLat: Double, maxLon: Double, maxLat: Double, since: Date,
                             until: Date?) -> URL {
        var components = URLComponents(url: data.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let iso = ISO8601DateFormatter()
        components.queryItems = [
            URLQueryItem(name: "bbox", value: [minLon, minLat, maxLon, maxLat].map { String(format: "%.3f", $0) }.joined(separator: ",")),
            URLQueryItem(name: "since", value: iso.string(from: since)),
        ] + (until.map { [URLQueryItem(name: "until", value: iso.string(from: $0))] } ?? [])
        return components.url!
    }
}
