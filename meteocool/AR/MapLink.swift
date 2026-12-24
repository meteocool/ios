//
//  MapLink.swift
//  meteocool
//
//  The way back from the AR view to the same storm on the map.
//

import Foundation

/// The search part of a link that opens a storm on the 3D map, in the
/// parameters core's deep links read (`src/lib/deepLink.ts`).
enum MapLink {
    /// A tracked cell wins over its box, as core settles it: the cell has a
    /// track and a history, the box only a volume.
    static func search(for entry: StormEntry, cell: TrackedCell?) -> String? {
        if let code = cell?.code, isCellCode(code) {
            return "?layer=cells3d&cell=\(code)"
        }
        guard let link = cloudLink(entry.path) else { return nil }
        return "?layer=cells3d&cloud=\(link)"
    }

    /// `meteoradar/volumes/20261005T015000/de-T100053300344.mcvx` to
    /// `20261005T015000/de-T100053300344`, as core's `cloudLink`: a map tile
    /// (`T` + zoom + x + y) since tiles, a storm's peak (`G`) or a cell (`R`)
    /// before them.
    static func cloudLink(_ path: String) -> String? {
        let pattern = #"^meteoradar/volumes/(\d{8}T\d{6})/((?:[a-z]{2}-)?(?:T\d{12}|G\d{10}|R\d{1,12}))\.mcvx$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
              let scan = Range(match.range(at: 1), in: path), let name = Range(match.range(at: 2), in: path) else { return nil }
        return "\(path[scan])/\(path[name])"
    }

    /// A volume path, as the map names it in `openAR:` and `cloudSelected:`.
    static func isVolumePath(_ value: String) -> Bool { cloudLink(value) != nil }

    /// A KONRAD3D track code: 22 digits.
    static func isCellCode(_ value: String) -> Bool {
        value.count == 22 && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The search of a shared map link (core's `lib/shareLink.ts`), or nil
    /// for a URL that is not one: another host, another page (`ios.html`),
    /// or the bare root, which is the website rather than a place on the map.
    /// Other apps open the map with `meteocool://map?…` (Better Rain Alarm
    /// does), the same query on meteocool's own scheme; `meteocool://` alone
    /// just opens the app.
    static func search(opening url: URL) -> String? {
        if url.scheme == "meteocool" {
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.host == "map", components.path.isEmpty || components.path == "/",
                  let query = components.percentEncodedQuery, !query.isEmpty else { return nil }
            return "?" + query
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.port == nil,
              let host = components.host, MeteocoolEnvironment.isLinkHost(host) else { return nil }
        let query = components.percentEncodedQuery ?? ""
        // The 3D map's own page (core's `lib/map3dPath.ts`): a link there
        // that names no map is a link to the 3D one, the page alone too.
        if map3dPaths.contains(components.path) {
            let named = query.split(separator: "&").contains { $0.hasPrefix("layer=") }
            return named ? "?" + query : "?layer=cells3d" + (query.isEmpty ? "" : "&" + query)
        }
        guard components.path == "/" || components.path.isEmpty, !query.isEmpty else { return nil }
        return "?" + query
    }

    /// The 3D map's page by its file or its short names (core's `isMap3dPath`).
    static let map3dPaths: Set<String> = ["/3d.html", "/3d", "/3d/"]

    /// The query of a flight's link (core's `lib/studio/flightLink.ts`), or
    /// nil for a URL that is not one: meteoair.html on one of the app's
    /// hosts, with the flight's start in the query, or "" for the flight's
    /// page alone. The map opens it in its meteoair mode, which takes off at
    /// once where the query names a start.
    static func flight(opening url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.port == nil,
              let host = components.host, MeteocoolEnvironment.isLinkHost(host),
              ["/meteoair.html", "/meteoair"].contains(components.path.lowercased()) else { return nil }
        return components.percentEncodedQuery ?? ""
    }

    /// Whether a page meteoair goes to is the radar map rather than its own:
    /// on one of the app's hosts, and neither meteoair.html nor at
    /// `#meteoair`. Where meteoair's way back leads (core's `radarMapHref`,
    /// lib/studio/flightPage.ts), which over the native map is the native map.
    static func leavesFlight(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, MeteocoolEnvironment.isWebHost(host) else { return false }
        return url.fragment?.lowercased() != "meteoair"
            && !["/meteoair.html", "/meteoair"].contains(url.path.lowercased())
    }

    /// JavaScript that opens a link's search in the map without reloading
    /// it: through `window.openLink` where core has it, and otherwise the way
    /// the browser's back button does, which core's urlState already follows.
    static func openScript(search: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [search]),
              let array = String(data: data, encoding: .utf8) else { return nil }
        return """
        (function (search) {
          if (typeof window.openLink === "function") { window.openLink(search); return; }
          window.history.pushState(window.history.state, "", search);
          window.dispatchEvent(new PopStateEvent("popstate", { state: window.history.state }));
        })(\(array)[0]);
        """
    }
}
