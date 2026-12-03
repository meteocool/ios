import Foundation

@main
enum EnvironmentCheck {
    static func main() {
        let suite = "meteocool.environment-check.\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        func migrate(experimental: Bool?, demo: Bool?) -> MeteocoolEnvironment {
            defaults.removePersistentDomain(forName: suite)
            if let experimental { defaults.set(experimental, forKey: "experimentalFeatures") }
            if let demo { defaults.set(demo, forKey: "demoMode") }
            return MeteocoolEnvironment.stored(in: defaults)
        }

        precondition(migrate(experimental: nil, demo: nil) == .app, "A new install starts on production")
        precondition(migrate(experimental: true, demo: false) == .app, "Experimental Features resets to production")
        precondition(defaults.object(forKey: "experimentalFeatures") == nil, "The old switches are removed")
        precondition(migrate(experimental: false, demo: true) == .app, "Demo Mode, retired, goes back to production")
        precondition(defaults.string(forKey: "environment") == "app")
        defaults.set("demo", forKey: "environment")
        precondition(MeteocoolEnvironment.stored(in: defaults) == .app, "The retired Demo mode goes back to production")
        precondition(defaults.string(forKey: "environment") == "app")
        precondition(MeteocoolEnvironment.allCases == [.app, .staging], "Mode offers Production and Experimental Features")

        defaults.set("staging", forKey: "environment")
        defaults.set(true, forKey: "demoMode")
        precondition(MeteocoolEnvironment.stored(in: defaults) == .staging, "A stored mode wins over leftover switches")
        defaults.set("bogus", forKey: "environment")
        defaults.removeObject(forKey: "demoMode")
        precondition(MeteocoolEnvironment.stored(in: defaults) == .app, "An unknown mode falls back to production")
        precondition(MeteocoolEnvironment.staging.hasExperimentalFeatures, "Experimental Features offers them")
        precondition(!MeteocoolEnvironment.app.hasExperimentalFeatures, "Production hides the experimental features")
        print("Environment selection and migration checks passed")
    }
}
