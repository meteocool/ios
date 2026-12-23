import Foundation

/// Which meteocool deployment the app talks to.
///
/// The web map and the native API must always use the same deployment:
/// - Each core build is built against one backend's contract
///   (`--mode next` in meteocool/core, or its default production mode).
/// - A push registration posted to the wrong deployment never produces a notification.
///
/// Both URLs are defined here. Call sites read `MeteocoolEnvironment.current`
/// and never hardcode a host.
enum MeteocoolEnvironment: String, CaseIterable {
    /// The default, "Production" in Settings: app.meteocool.com, for the map
    /// and the API alike.
    /// It is a custom domain of whichever core Worker the app should use, and
    /// that Worker forwards the API calls to its own backend (core's
    /// `worker/api.ts`). Moving the domain to another Worker moves the app,
    /// map and registrations together, without an app release.
    case app
    /// "Experimental Features" in Settings: the staging API and core's
    /// `--mode staging` build.
    case staging

    /// Posted on the main thread after `select(_:)` changes `current`.
    /// The map pages reload and the push registration moves to the new API.
    static let didChange = Notification.Name("MeteocoolEnvironmentChanged")

    /// The deployment chosen under Mode in Settings, stored under `environment`.
    ///
    /// Only `select(_:)` changes it, and it posts `didChange` so the web map
    /// and the native API move together. Nothing reads the stored value
    /// directly: a reader that cached it could end up on another deployment
    /// than the map.
    // Written only on the main thread, by `select(_:)`.
    nonisolated(unsafe) private(set) static var current: MeteocoolEnvironment = stored(in: UserDefaults(suiteName: "group.org.frcy.app.meteocool"))

    /// The stored deployment, migrating the two switches that preceded Mode.
    ///
    /// Up to 2.x the deployment was two switches, "Experimental Features" and
    /// "Demo Mode". Neither carries over: everyone who had one on goes back to
    /// production once, and picks Experimental Features again under Mode if
    /// they want it. Demo, a mode of its own until core retired it (core
    /// `6e7bde62`), goes back to production too: its hosts are gone.
    /// No app dependencies here: the check scripts compile this file alone.
    static func stored(in defaults: UserDefaults?) -> MeteocoolEnvironment {
        if let value = defaults?.string(forKey: "environment"), let environment = MeteocoolEnvironment(rawValue: value) {
            return environment
        }
        let environment: MeteocoolEnvironment = .app
        defaults?.set(environment.rawValue, forKey: "environment")
        defaults?.removeObject(forKey: "demoMode")
        defaults?.removeObject(forKey: "experimentalFeatures")
        return environment
    }

    /// Switches the whole app to `environment`, without a restart.
    /// The observers of `didChange` reload the map pages and move a push
    /// registration: it is removed from the old API, then made on the new one.
    @MainActor static func select(_ environment: MeteocoolEnvironment) {
        guard environment != current else { return }
        UserDefaults(suiteName: "group.org.frcy.app.meteocool")?.set(environment.rawValue, forKey: "environment")
        current = environment
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Whether this is "Experimental Features" under Mode, the one deployment
    /// that offers the features not ready for everyone: the storm log, the AR
    /// storm view and flash to bang. Production hides them.
    var hasExperimentalFeatures: Bool { self == .staging }

    /// Base URL for the unversioned mobile API (`post_location`,
    /// `clear_notification`, `unregister`).
    ///
    /// These are served by the v4 backend's legacy compatibility router, which
    /// accepts the same payloads as the old Flask service.
    var apiBaseURL: URL {
        switch self {
        case .app:
            return URL(string: "https://app.meteocool.com/")!
        case .staging:
            return URL(string: "https://api-next.meteocool.com/")!
        }
    }

    /// The API URL a stored registration origin is known by now, or nil if it
    /// is not one of this app's APIs.
    /// Staging's API was renamed from `staging.meteocool.com` to
    /// `api-next.meteocool.com`. Both names reach the same API, so a
    /// registration stored under the old name belongs to staging.
    static func apiBaseURL(forStored stored: URL) -> URL? {
        if stored == URL(string: "https://staging.meteocool.com/") { return staging.apiBaseURL }
        return allCases.map(\.apiBaseURL).first { $0 == stored }
    }

    /// Base URL of the data service: storms, their volumes' index, cell
    /// tracks, lightning and mesocyclones. Read by the
    /// AR storm view.
    ///
    /// App has no data host of its own, for the same reason it has no API
    /// host: app.meteocool.com is a custom domain of one of core's Workers,
    /// which forwards these paths to its own environment's data service
    /// (core's `worker/api.ts`). Moving the domain moves the AR view with the
    /// map and the registrations.
    var dataBaseURL: URL {
        switch self {
        case .app:
            return URL(string: "https://app.meteocool.com/")!
        case .staging:
            return URL(string: "https://data-staging.meteocool.com/")!
        }
    }

    /// Base URL the storms' volume files are fetched from. A volume's `path`
    /// from the data service is appended to it as is.
    /// On app, core's Worker redirects volume paths to its asset host.
    var assetBaseURL: URL {
        switch self {
        case .app:
            return URL(string: "https://app.meteocool.com/")!
        case .staging:
            return URL(string: "https://assets-staging.meteocool.com/")!
        }
    }

    /// The web map's root, which a shared link (`MapLink`) or a widget opens
    /// with the view in its query.
    var mapURL: URL { URL(string: webHost)! }

    /// Web hosts: custom domains of core's Workers, set in core/wrangler.jsonc.
    private var webHost: String {
        switch self {
        case .app:
            return "https://app.meteocool.com"
        case .staging:
            return "https://next.meteocool.com"
        }
    }

    /// The page the map `WKWebView` loads.
    ///
    /// `ios.html` is a named entry point of core's multi-page Vite build.
    /// The Worker is configured with `html_handling: "none"`, so the `.html`
    /// URL resolves directly and is not redirected to `/ios`.
    var webURL: URL {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["MC_TEST_MAP"] == "1", let local = NetworkHelper.simulatorTestAPI {
            return local.appendingPathComponent("ios.html")
        }
        #endif
        return page()
    }

    /// The map page in meteoair mode, opened at a flight's link: `query` is
    /// the link's own (`MapLink.flight`), which core reads to take off at
    /// once, beside the page's version.
    func flightURL(query: String) -> URL {
        var components = URLComponents(url: webURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = [components.percentEncodedQuery, query]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        components.fragment = "meteoair"
        return components.url!
    }

    /// Whether `host` serves one of the environments' web maps, so a link on
    /// it is a link to the map.
    /// demo.meteocool.com is one still: core retired the demo, and its old
    /// links open on the live weather.
    static func isWebHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "demo.meteocool.com" || allCases.contains { URL(string: $0.webHost)?.host == host }
    }

    /// The website's hosts, whose shared links open in the app too. No
    /// environment loads its map from them, so they are not web hosts.
    private static let websiteHosts: Set<String> = [
        "meteocool.com", "www.meteocool.com", "meteocool.de", "www.meteocool.de",
    ]

    /// Whether a link on `host` is one the app opens: the environments' web
    /// maps and the website. The app claims these hosts' universal links in
    /// meteocool.entitlements, apart from the retired demo's.
    static func isLinkHost(_ host: String) -> Bool {
        isWebHost(host) || websiteHosts.contains(host.lowercased())
    }

    private func page(query: [String: String] = [:]) -> URL {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        var components = URLComponents(string: "\(webHost)/ios.html")!
        components.queryItems = [URLQueryItem(name: "version", value: version)]
            + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }
}
