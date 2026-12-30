import CoreLocation
import XCTest

/// The native MapKit map (`meteocool/NativeMap`), against the staging
/// backend: these need the network. The storms and their cores are core's
/// pinned weather (`pinned`): a past window of 2026-11-25, 14:00 to 16:00
/// UTC, thunderstorms from Provence to Corsica, the day core records its own
/// UI tests from (core `0a7f0354`). The demo deployment that replayed a
/// storm for them is retired (core `6e7bde62`).
final class NativeMapUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Starts the app on the native map: `link` is a map search to open at
    /// (`MC_NATIVE_MAP_LINK`, read by simulator debug builds). Experimental
    /// Features (staging), or `production` for app.meteocool.com, where the
    /// experimental features are hidden. `pinned` opens the link in the
    /// pinned window, on its last frame.
    private func launch(link: String? = nil, pinned: Bool = false, production: Bool = false, arguments: [String] = []) {
        app.launchArguments = ["--ui-test-reset", "--native-map", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-environment", production ? "app" : "staging"] + arguments
        let link = pinned ? "?\(Self.pinnedWindow)" + (link.map { "&" + $0.drop { $0 == "?" } } ?? "") : link
        if let link { app.launchEnvironment["MC_NATIVE_MAP_LINK"] = link }
        app.launch()
    }

    /// Core's pinned weather: the window as a link opens it (`from=`, `to=`).
    static let pinnedWindow = "from=20261125T1400Z&to=20261125T1600Z"
    /// The window's last frame, which a link without `t=` opens on.
    static let pinnedEnd = "2026-11-25T16:00:00Z"

    private var map: XCUIElement { app.otherElements["nativeMap"].firstMatch }
    private var timeline: XCUIElement { app.descendants(matching: .any)["nativeMap.timeline"].firstMatch }
    private var playButton: XCUIElement { app.buttons["nativeMap.play"].firstMatch }
    private func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }

    /// The timeline once the series has loaded: its value names a step.
    private func waitForSeries(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(map.waitForExistence(timeout: 15), "No native map", file: file, line: line)
        XCTAssertTrue(timeline.waitForExistence(timeout: 15), "No timeline", file: file, line: line)
        // Polled rather than awaited with a predicate expectation, which now
        // and then never saw the value the element plainly had.
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if let value = timeline.value as? String, !value.isEmpty { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("The series did not load", file: file, line: line)
    }

    /// Polls `element`'s value until `matches` holds: a predicate
    /// expectation now and then never saw the value the element plainly had.
    @discardableResult
    private func waitForValue(_ element: XCUIElement, timeout: TimeInterval = 10, _ matches: (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = element.value as? String, matches(value) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return false
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        // Also onto the Mac's disk, to look at without the result bundle
        // (`TEST_RUNNER_SHOT_DIR`).
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            let file = name.replacingOccurrences(of: " ", with: "-") + ".png"
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
        }
    }

    /// The storms' discs and the "3D" tags on screen, from one snapshot:
    /// queried one by one, a live list reorders under the query.
    private func markFrames() -> (storms: [CGRect], tags: [CGRect]) {
        var storms: [CGRect] = [], tags: [CGRect] = []
        func collect(_ node: XCUIElementSnapshot) {
            let id = node.identifier
            if id == "nativeMap.cloudHint" { tags.append(node.frame) }
            // A storm's disc, by its id (a ULID); not its panel's parts.
            if id.hasPrefix("nativeMap.storm.01") { storms.append(node.frame) }
            node.children.forEach(collect)
        }
        if let snapshot = try? app.snapshot() { collect(snapshot) }
        return (storms, tags)
    }

    /// Holds the map at a point given as fractions of its size, or the
    /// nearest spot clear of the marks live data puts there (a core's 3D tag,
    /// a storm's disc), which a hold would open instead.
    private func hold(_ dx: CGFloat, _ dy: CGFloat) {
        let frame = map.frame
        // One snapshot of the screen: the live marks come and go between
        // queries made one by one.
        var marks: [CGRect] = []
        func collect(_ node: XCUIElementSnapshot) {
            let id = node.identifier
            if id == "nativeMap.cloudHint" || (id.hasPrefix("nativeMap.storm.") && id.contains(where: \.isNumber)) {
                marks.append(node.frame.insetBy(dx: -24, dy: -24))
            }
            node.children.forEach(collect)
        }
        if let snapshot = try? app.snapshot() { collect(snapshot) }
        let tries = [(dx, dy), (dx, dy + 0.08), (dx, dy - 0.08), (dx - 0.2, dy), (dx + 0.2, dy), (dx - 0.2, dy + 0.1), (dx + 0.2, dy + 0.1)]
        let spot = tries.first { x, y in
            let point = CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
            return !marks.contains { $0.contains(point) }
        } ?? (dx, dy)
        map.coordinate(withNormalizedOffset: CGVector(dx: spot.0, dy: spot.1)).press(forDuration: 1.0)
    }

    // MARK: - Radar and its tray

    func testNativeMapOpensOnTheLiveRadar() {
        launch()
        waitForSeries()
        XCTAssertTrue(element("nativeMap.pill").exists)
        XCTAssertTrue(element("nativeMap.legend").exists)
        XCTAssertTrue(app.buttons["map.layers"].isEnabled)
        // Live: no way back to it needed.
        XCTAssertFalse(element("nativeMap.backToNow").exists)
        screenshot("native map")
    }

    /// Data Licenses: small print in the bottom-right corner, on the line of
    /// Apple's logo and Legal link across from it and clear of the tray,
    /// opens every data source and the open-source licences.
    func testDataLicencesLinkOpensTheSourcesAndLicences() {
        launch()
        let link = element("map.dataLicences")
        XCTAssertTrue(link.waitForExistence(timeout: 20))
        let legal = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Legal'")).firstMatch
        XCTAssertTrue(legal.waitForExistence(timeout: 10), "Apple's Legal link")
        let tray = element("nativeMap.player")
        XCTAssertTrue(tray.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(link.frame.maxX, app.frame.width - 60, "In the right-hand corner")
        XCTAssertEqual(link.frame.midY, legal.frame.midY, accuracy: 4, "On the line of Apple's Legal link")
        XCTAssertGreaterThan(link.frame.minX, legal.frame.maxX + 24, "Clear of Apple's Legal link")
        XCTAssertLessThanOrEqual(link.frame.maxY, tray.frame.minY, "Clear of the tray")
        link.tap()
        let sheet = app.tables["dataLicences"]
        XCTAssertTrue(sheet.staticTexts["© Deutscher Wetterdienst (DWD)"].waitForExistence(timeout: 5))
        let openSource = sheet.staticTexts["Open Source Licenses"]
        for _ in 0..<10 where !openSource.isHittable { sheet.swipeUp() }
        openSource.tap()
        XCTAssertTrue(app.tables["licences"].staticTexts["SwiftFSM"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(link.isHittable)
    }

    func testPlayingMovesThroughTheSteps() {
        // Staging's live map, with its forecast to play into.
        launch()
        waitForSeries()
        let start = timeline.value as? String ?? ""
        playButton.tap()
        XCTAssertEqual(playButton.value as? String, "playing")
        XCTAssertTrue(waitForValue(timeline, timeout: 20) { $0 != start }, "Playback moved on")
        XCTAssertTrue(element("nativeMap.backToNow").waitForExistence(timeout: 5))
        playButton.tap()
        XCTAssertEqual(playButton.value as? String, "paused")
    }

    /// The loop keeps playing while the map is panned and zoomed: a step
    /// is not held for pictures of a view the map is only passing through.
    func testPlayingGoesOnWhileTheMapMoves() {
        launch(link: "?latLonZ=47.0,8.0,7")
        waitForSeries()
        playButton.tap()
        XCTAssertEqual(playButton.value as? String, "playing")
        var seen = Set<String>()
        for i in 0 ..< 6 {
            let from = map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            let to = map.coordinate(withNormalizedOffset: CGVector(dx: i % 2 == 0 ? 0.3 : 0.7, dy: 0.45))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            if let value = timeline.value as? String { seen.insert(value) }
            if i == 3 { map.pinch(withScale: 1.6, velocity: 1) }
        }
        XCTAssertGreaterThan(seen.count, 2, "Played on while the map moved: \(seen)")
        XCTAssertEqual(playButton.value as? String, "playing")
        playButton.tap()
    }

    func testScrubbingBackAndBackToNow() {
        launch()
        waitForSeries()
        let live = timeline.value as? String ?? ""
        let middle = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.4))
        middle.press(forDuration: 0.05, thenDragTo: start)
        XCTAssertTrue(waitForValue(timeline) { $0.hasPrefix("-") }, "Scrubbed back")
        let back = element("nativeMap.backToNow")
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        // Live again: the button goes. The live step is the one it left, or
        // a later one if a newer scan came in meanwhile.
        XCTAssertTrue(back.waitForNonExistence(timeout: 5))
        func minutes(_ label: String) -> Int? {
            if label == "Now" { return 0 }
            var total = 0, sign = 1, number = 0
            for character in label {
                if character == "-" { sign = -1 } else if let digit = character.wholeNumberValue { number = number * 10 + digit }
                else if character == "h" { total += number * 60; number = 0 } else if character == "m" { total += number; number = 0 }
            }
            return label.contains(where: \.isNumber) ? sign * total : nil
        }
        // Labels count from the clock: one that ticks past a five-minute
        // cadence before the next scan lands calls the same live step -5m.
        let left = (minutes(live) ?? 0) - 5
        XCTAssertTrue(waitForValue(timeline) { (minutes($0) ?? .min) >= left }, "Back to \(live) or later, at \(timeline.value ?? "")")
    }

    // MARK: - Links and the timeline

    /// A link to a frame opens on it, off live, with the way back.
    func testFrameLinkOpensOnItsFrame() {
        let half = Date().addingTimeInterval(-40 * 60)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmm'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        var minute = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: half).minute ?? 0
        minute -= minute % 5
        var components = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: half)
        components.minute = minute
        let t = formatter.string(from: Calendar(identifier: .gregorian).date(from: components)!)
        launch(link: "?latLonZ=48.14,11.58,8&t=\(t)")
        waitForSeries()
        XCTAssertTrue(waitForValue(timeline, timeout: 20) { $0.hasPrefix("-") }, "On the linked frame: \(timeline.value ?? "")")
        XCTAssertTrue(element("nativeMap.backToNow").waitForExistence(timeout: 5))
    }

    /// A tap on the strip goes straight to that step.
    func testTimelineTapGoesToTheStep() {
        launch()
        waitForSeries()
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)).tap()
        XCTAssertTrue(waitForValue(timeline) { $0.hasPrefix("-1h") }, "Tapped back: \(timeline.value ?? "")")
        XCTAssertTrue(element("nativeMap.backToNow").waitForExistence(timeout: 5))
    }

    /// What staging's `/v3/archive` answers: 404 while it keeps nothing,
    /// as until ng's archive is deployed there.
    private func stagingArchiveStatus() -> Int? {
        var status: Int?
        let done = DispatchSemaphore(value: 0)
        var request = URLRequest(url: URL(string: "https://api-next.meteocool.com/v3/archive")!)
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { _, response, _ in
            status = (response as? HTTPURLResponse)?.statusCode
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return status
    }

    /// The archive: the tray's calendar opens the picker; Open puts the map
    /// in a past window, with clock times on the strip and the way back to
    /// live, which goes back to offsets from now.
    func testArchiveOpensAPastWindow() throws {
        let status = stagingArchiveStatus()
        launch()
        waitForSeries()
        let archive = app.buttons["nativeMap.archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 10), "The tray's archive button")
        archive.tap()
        XCTAssertTrue(element("nativeMap.archive.sheet").waitForExistence(timeout: 10), "The archive's sheet")
        if status == 404 {
            XCTAssertTrue(element("nativeMap.archive.empty").waitForExistence(timeout: 20), "The sheet says the archive is empty")
            throw XCTSkip("Staging's /v3/archive answers 404: the archive is not deployed there yet")
        }
        let open = app.buttons["nativeMap.archive.open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Open, once the archive has answered")
        XCTAssertTrue(open.isEnabled)
        // The system's calendar, start and length, in core's words; it starts
        // on the last three hours kept, 37 frames.
        // Up to its large detent: the start and length are under the calendar,
        // and at the largest text sizes the calendar under the lede.
        element("nativeMap.archive.sheet").swipeUp()
        XCTAssertTrue(element("nativeMap.archive.day").waitForExistence(timeout: 5), "The day")
        for _ in 0 ..< 4 where !element("nativeMap.archive.start").exists { element("nativeMap.archive.sheet").swipeUp() }
        XCTAssertTrue(element("nativeMap.archive.start").waitForExistence(timeout: 5), "The start")
        XCTAssertTrue(element("nativeMap.archive.length").exists, "The length")
        let summary = element("nativeMap.archive.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.hasSuffix(", 37 frames"), "Three hours: \(summary.label)")
        screenshot("archive picker")
        open.tap()
        // The window's steps: clock times, never offsets from now.
        let clock = { (value: String) in value.contains(":") && !value.hasPrefix("-") && !value.hasPrefix("+") }
        XCTAssertTrue(waitForValue(timeline, timeout: 60, clock), "In the window: \(timeline.value ?? "")")
        screenshot("archive window")
        // The frame's tab is the way back to live.
        let back = element("nativeMap.archive.tab.live")
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The way back to live")
        back.tap()
        XCTAssertTrue(waitForValue(timeline, timeout: 60) { !$0.contains(":") && !$0.isEmpty }, "Live again: \(timeline.value ?? "")")
    }

    /// A link to a past window (`from=`, `to=`, `t=`, as core writes it)
    /// opens the map in it, on its frame, framed, its tab on the top line
    /// naming the step in place of the pill. Three hours back: within the
    /// day staging keeps even without the archive.
    func testWindowLinkOpensThePast() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmm'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        let end = (Int(Date().timeIntervalSince1970) - 3 * 3600) / 300 * 300
        func link(_ seconds: Int) -> String { formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))) }
        launch(link: "?latLonZ=48.14,11.58,7&from=\(link(end - 3600))&to=\(link(end))&t=\(link(end - 1800))")
        waitForSeries()
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        let shown = clock.string(from: Date(timeIntervalSince1970: TimeInterval(end - 1800)))
        XCTAssertTrue(waitForValue(timeline, timeout: 60) { $0.hasSuffix(shown) }, "On the linked step \(shown): \(timeline.value ?? "")")
        let tab = element("nativeMap.archive.tab")
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "The frame's tab")
        XCTAssertTrue(tab.label.hasPrefix("Archive, ") && tab.label.hasSuffix(shown), "Names the step: \(tab.label)")
        // The pill has nothing to say in the past, nor "Back to now" below.
        XCTAssertFalse(element("nativeMap.pill").exists, "No pill in a window")
        XCTAssertFalse(element("nativeMap.backToNow").exists, "The tab is the way back")
        screenshot("archive link")
        // Scrubbing stays inside the window: its first step at the far left.
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.4)).tap()
        let first = clock.string(from: Date(timeIntervalSince1970: TimeInterval(end - 3600)))
        XCTAssertTrue(waitForValue(timeline) { $0.hasSuffix(first) }, "At the window's start \(first): \(timeline.value ?? "")")
        XCTAssertTrue(tab.label.hasSuffix(first), "The tab follows the step: \(tab.label)")
        // The tab opens the picker.
        tab.tap()
        XCTAssertTrue(element("nativeMap.archive.sheet").waitForExistence(timeout: 10), "The archive's sheet")
        app.buttons["nativeMap.archive.close"].firstMatch.tap()
        XCTAssertTrue(element("nativeMap.archive.sheet").waitForNonExistence(timeout: 5))
        // Its cross leaves the window, and the pill is back.
        element("nativeMap.archive.tab.live").tap()
        XCTAssertTrue(waitForValue(timeline, timeout: 60) { !$0.contains(":") && !$0.isEmpty }, "Live again: \(timeline.value ?? "")")
        XCTAssertTrue(element("nativeMap.pill").waitForExistence(timeout: 5), "The pill again")
        XCTAssertFalse(tab.exists, "No tab live")
    }

    /// A link to a point opens with its ring and its readings.
    func testPointLinkInspectsThePoint() {
        launch(link: "?latLonZ=48.14,11.58,8&point=48.20000,11.60000")
        waitForSeries()
        XCTAssertTrue(element("nativeMap.point.ring").waitForExistence(timeout: 10), "The point's ring")
        XCTAssertTrue(element("nativeMap.clearPoint").waitForExistence(timeout: 10) || element("nativeMap.showForMyLocation").exists)
    }

    /// A link names the map to open: lightning, precipitation types.
    func testLinksOpenTheOtherMaps() {
        launch(link: "?latLonZ=48.14,11.58,7&layer=lightning")
        XCTAssertTrue(element("nativeMap.otherTray").waitForExistence(timeout: 20), "The lightning map")
        XCTAssertFalse(playButton.isHittable)
        app.terminate()
        launch(link: "?latLonZ=48.14,11.58,7&layer=precipTypes")
        XCTAssertTrue(element("nativeMap.otherTray").waitForExistence(timeout: 20), "The precipitation types map")
    }

    /// A link to a storm opens it; with details=0, its hint on a phone first.
    func testStormLinkOpensTheStorm() throws {
        let id = try XCTUnwrap(pinnedStormId(), "Staging lists the pinned window's storms")
        let storm = try XCTUnwrap(pinnedStorm())
        launch(link: "?latLonZ=\(storm.lat),\(storm.lon),7&storm=\(id)&details=0", pinned: true)
        let hint = element("nativeMap.storm.hint"), details = element("nativeMap.storm.details")
        // Selected on the map either way; a wide screen keeps its panel shut for details=0.
        XCTAssertTrue(element("nativeMap.storm.\(id)").waitForExistence(timeout: 30), "The linked storm on the map")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(hint.waitForExistence(timeout: 10), "details=0: the hint first")
            XCTAssertFalse(details.exists)
            // Swiped away, as a notification is: a long pull past the half.
            let start = hint.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: hint.coordinate(withNormalizedOffset: CGVector(dx: -0.4, dy: 0.5)))
            XCTAssertTrue(hint.waitForNonExistence(timeout: 5), "Swiped away")
        }
    }

    /// A turned and tilted 3D map, zoomed in, and the compass puts it
    /// north up and looking straight down.
    func testThreeDMapTurnsAndTheCompassPutsItBack() {
        // Over open ground: a gesture on a storm's label opens the storm.
        launch(link: "?latLonZ=47.5,-0.5,7&layer=cells3d&pitch=40&bearing=120")
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("40,120,") }, "As linked: \(canvas.value ?? "")")
        canvas.pinch(withScale: 2, velocity: 1)
        canvas.doubleTap()
        element("nativeMap.3d.north").tap()
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("0,0,") }, "Put back: \(canvas.value ?? "")")
    }

    func testLegendSwitchesToDbz() {
        launch()
        waitForSeries()
        let legend = element("nativeMap.legend")
        XCTAssertEqual(legend.label, "Show dBZ values")
        legend.tap()
        XCTAssertEqual(legend.label, "Show pictograms")
        legend.tap()
        XCTAssertEqual(legend.label, "Show dBZ values")
    }

    func testProductMenuSwitchesTheScan() {
        launch()
        waitForSeries()
        element("nativeMap.productPill").tap()
        XCTAssertTrue(element("nativeMap.productMenu").waitForExistence(timeout: 5))
        // The EU composite: in view at the sheet's first height.
        let merged = element("nativeMap.product.merged")
        XCTAssertTrue(merged.waitForExistence(timeout: 5))
        merged.tap()
        XCTAssertTrue(element("nativeMap.productMenu").waitForNonExistence(timeout: 5))
        // Chosen: the menu says so the next time it opens.
        element("nativeMap.productPill").tap()
        XCTAssertTrue(element("nativeMap.product.merged").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.product.merged").isSelected)
        screenshot("EU composite")
        // What the pictures are, a tap away.
        element("nativeMap.productHelp").tap()
        XCTAssertTrue(element("nativeMap.explainer").waitForExistence(timeout: 5))
        screenshot("radar explainer")
        element("nativeMap.explainer.close").tap()
        XCTAssertTrue(element("nativeMap.explainer").waitForNonExistence(timeout: 5))
    }

    /// The reflectivity at a height: one row with the heights under it. A
    /// height draws and leaves the menu open; the row closes it (core's
    /// `cappi.spec.ts`).
    func testHeightsAreOneRowWithAPicker() {
        launch()
        waitForSeries()
        element("nativeMap.productPill").tap()
        let menu = element("nativeMap.productMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        let row = element("nativeMap.product.heights")
        let picker = element("nativeMap.product.height")
        for _ in 0 ..< 5 where !picker.isHittable { menu.swipeUp() }
        XCTAssertTrue(row.exists)
        XCTAssertEqual(row.value as? String, "New", "Badged until a height is picked")
        XCTAssertFalse(row.isSelected)
        picker.buttons["5 km"].tap()
        XCTAssertTrue(waitFor(timeout: 5) { row.isSelected }, "A height is the heights' row")
        XCTAssertTrue(menu.exists, "A height leaves the menu open")
        XCTAssertTrue(picker.buttons["5 km"].isSelected)
        XCTAssertNotEqual(row.value as? String, "New")
        screenshot("heights")
        picker.buttons["8 km"].tap()
        XCTAssertTrue(menu.exists)
        row.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5), "The row closes it, as any choice does")
        XCTAssertTrue(app.staticTexts["CAPPI 8 km"].waitForExistence(timeout: 10), "The tray names the height")
    }

    /// The echo tops and VIL: their own group in the menu, each drawn with a
    /// legend in its own unit, and reflectivity's legend again on a step it
    /// does not draw (core's `column-products.spec.ts`).
    func testEchoTopsAndVILHaveTheirOwnLegend() {
        launch()
        waitForSeries()
        XCTAssertTrue(element("nativeMap.legend").exists)
        func choose(_ product: String) {
            element("nativeMap.productPill").tap()
            let menu = element("nativeMap.productMenu")
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            let row = element("nativeMap.product.\(product)")
            for _ in 0 ..< 4 where !row.isHittable { menu.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 5), product)
            row.tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
        }
        element("nativeMap.productPill").tap()
        let menu = element("nativeMap.productMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        // The third group, below the first two.
        for _ in 0 ..< 4 where !element("nativeMap.product.vil").isHittable { menu.swipeUp() }
        for product in ["echotop18", "echotop45", "echotop50", "vil"] {
            XCTAssertTrue(element("nativeMap.product.\(product)").exists, product)
        }
        XCTAssertTrue(app.staticTexts["Echo tops and VIL"].exists)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(element("nativeMap.productMenu").waitForNonExistence(timeout: 5))

        choose("echotop18")
        let column = element("nativeMap.columnLegend")
        XCTAssertTrue(column.waitForExistence(timeout: 20), "The echo top's own legend")
        XCTAssertEqual(column.value as? String, "km")
        XCTAssertFalse(element("nativeMap.legend").exists)
        screenshot("echo top")

        // The forecast is WN's whatever is chosen: read in dBZ.
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)).tap()
        XCTAssertTrue(waitForValue(timeline) { $0.hasPrefix("+") }, "On the forecast: \(timeline.value ?? "")")
        XCTAssertTrue(element("nativeMap.legend").waitForExistence(timeout: 5))
        XCTAssertFalse(column.exists)
        element("nativeMap.backToNow").tap()
        XCTAssertTrue(column.waitForExistence(timeout: 5))

        choose("vil")
        XCTAssertTrue(waitForValue(column) { $0 == "kg/m²" }, "VIL's own legend: \(column.value ?? "")")
        screenshot("VIL")
    }

    /// The pill opens the status sheet, what it sums up in sentences, and
    /// Connection Details behind its last row.
    func testStatusPillOpensTheStatusSheet() {
        launch()
        waitForSeries()
        element("nativeMap.pill").tap()
        let sheet = element("nativeMap.statusSheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        // Staging answers /v3/status: what is late here, or that everything arrives.
        XCTAssertTrue(element("nativeMap.status.arriving").waitForExistence(timeout: 10)
            || app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.status.late.'")).count > 0,
            "The backend's verdict")
        screenshot("status sheet")
        let details = element("nativeMap.status.details")
        for _ in 0 ..< 3 where !details.exists { sheet.swipeUp() }
        details.tap()
        XCTAssertTrue(element("nativeMap.connectionDetails").waitForExistence(timeout: 5))
        screenshot("connection details")
        element("nativeMap.status.close").tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    }

    /// The backend's verdict (`MC_STATUS`): Poland's radar down under the
    /// middle of the screen is "Out of date" on the pill and "not coming in"
    /// above the tray; a warning of ours comes first; the sheet lists it all.
    func testStatusSaysWhatIsLateHere() {
        let now = Int(Date().timeIntervalSince1970)
        app.launchEnvironment["MC_STATUS"] = """
        {"server_time": \(now), "replay": false, "notices": [{"id": "ui-test", "level": "warning", "domains": null, "starts": \(now - 60),
         "ends": null, "text": {"en": "Poland's radars are being serviced."}}],
         "components": [{"kind": "radar", "domain": "de", "state": "ok", "newest": \(now - 300)},
                        {"kind": "radar", "domain": "pl", "state": "down", "newest": \(now - 3600), "since": \(now - 2700)}]}
        """
        launch(link: "?latLonZ=52.2,19.5,7")
        waitForSeries()
        let pill = element("nativeMap.pill")
        XCTAssertTrue(waitForLabel(pill, timeout: 20) { $0 == "Out of date" }, "The pill: \(pill.label)")
        let notice = element("nativeMap.strip.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 10), "Our warning first")
        XCTAssertTrue(notice.staticTexts["Poland's radars are being serviced."].exists)
        screenshot("status notice")
        notice.buttons["Close"].firstMatch.tap()
        let stopped = element("nativeMap.strip.feedStopped")
        XCTAssertTrue(stopped.waitForExistence(timeout: 5), "Then the radar's notice")
        pill.tap()
        XCTAssertTrue(element("nativeMap.statusSheet").waitForExistence(timeout: 5))
        let late = element("nativeMap.status.late.radar.pl")
        // Under the notice; at the largest text sizes, further down the sheet.
        for _ in 0 ..< 3 where !late.waitForExistence(timeout: 2) { element("nativeMap.statusSheet").swipeUp() }
        XCTAssertTrue(late.waitForExistence(timeout: 5), "Poland's radar listed")
        XCTAssertTrue(late.label.contains("Poland") && late.label.contains("Nothing new since"), late.label)
        XCTAssertTrue(element("nativeMap.status.notice").exists, "The notice in the sheet")
        screenshot("status sheet late")
    }


    func testNoForecastStripWhereNoRunHasComeIn() {
        // France without its nowcast, as when a run has not come in: past
        // now, the forecast ground there is empty.
        app.launchEnvironment["MC_NO_NOWCAST"] = "1"
        launch(link: "?latLonZ=46.6,2.4,9")
        waitForSeries()
        let middle = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        middle.press(forDuration: 0.05, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.4)))
        XCTAssertTrue(waitForValue(timeline) { $0.hasPrefix("+") }, "Into the forecast: \(timeline.value ?? "")")
        let strip = element("nativeMap.strip.noForecast")
        XCTAssertTrue(strip.waitForExistence(timeout: 15), "No forecast here")
        screenshot("no forecast here")
        strip.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
    }

    /// A network whose radar has stopped arriving (here Poland's, as the
    /// series would leave it: no frame, no nowcast), by the map's own rules,
    /// says so where it draws,
    /// on the live step and in place of "No Forecast Here" past it.
    func testStalledNetworkSaysRadarNotComingIn() {
        app.launchEnvironment["MC_STALLED_NETWORKS"] = "pl"
        // A backend without /v3/status: the map's own rules judge.
        app.launchEnvironment["MC_STATUS"] = "404"
        launch(link: "?latLonZ=52.2,19.5,7")
        waitForSeries()
        let strip = element("nativeMap.strip.feedStopped")
        XCTAssertTrue(strip.waitForExistence(timeout: 15), "Radar data not coming in")
        XCTAssertTrue(strip.staticTexts["Radar data not coming in"].exists)
        screenshot("radar feed stopped")
        let middle = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        middle.press(forDuration: 0.05, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.4)))
        XCTAssertTrue(waitForValue(timeline) { $0.hasPrefix("+") }, "Into the forecast: \(timeline.value ?? "")")
        XCTAssertTrue(strip.exists, "Still the feed's notice")
        XCTAssertFalse(element("nativeMap.strip.noForecast").exists, "Not \"No Forecast Here\"")
        strip.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.strip.noForecast").exists, "Dismissed, it still is the reason")
    }

    func testSharedLinkSaysHowOld() {
        // Shared twenty minutes ago: the map says so.
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmm'Z'"
        let shared = utc.string(from: Date().addingTimeInterval(-20 * 60))
        launch(link: "?latLonZ=48.14,11.58,8&shared=\(shared)")
        let toast = element("nativeMap.toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 15), "The link's age")
        // A link's time is to the minute, so twenty minutes can read one either side.
        let said = toast.descendants(matching: .staticText)
            .matching(NSPredicate(format: "label MATCHES '.*(19|20|21) minutes ago.*'")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 5), "About twenty minutes ago")
        screenshot("shared link age")
    }

    func testNoRadarStripOverTheAtlantic() {
        launch(link: "?latLonZ=30,-40,6")
        waitForSeries()
        let strip = element("nativeMap.strip.noRadar")
        XCTAssertTrue(strip.waitForExistence(timeout: 15))
        // Nothing to play out here.
        XCTAssertFalse(playButton.isEnabled)
        screenshot("no radar here")
        strip.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
    }

    // MARK: - A hold on the map

    func testHoldInspectsThePoint() {
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        hold(0.5, 0.4)
        XCTAssertTrue(element("nativeMap.point.menu").waitForExistence(timeout: 5))
        screenshot("point menu")
        element("nativeMap.point.radar").tap()
        XCTAssertTrue(element("nativeMap.point.ring").waitForExistence(timeout: 5))
        // The tray takes the place's name once it is known: the hold dodges
        // storm marks, so Munich or a town beside it.
        let title = element("nativeMap.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(title, timeout: 20) { !$0.isEmpty && !$0.hasPrefix("Precipitation") }, "Named: \(title.label)")
        let clear = element("nativeMap.clearPoint")
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(element("nativeMap.point.ring").waitForNonExistence(timeout: 5))
    }

    func testPointMenuStaysOnScreenNearTheEdges() {
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        let window = app.windows.firstMatch.frame
        // Clear of the status bar and Dynamic Island (59 pt on these phones,
        // 24 on an iPad) and of the home indicator.
        let top: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 24 : 54
        let menu = element("nativeMap.point.menu")
        for spot: CGFloat in [0.2, 0.3, 0.6] {
            hold(0.5, spot)
            XCTAssertTrue(menu.waitForExistence(timeout: 5), "A menu for the hold at \(spot)")
            XCTAssertGreaterThanOrEqual(menu.frame.minY, top, "Under the status bar for the hold at \(spot)")
            XCTAssertLessThanOrEqual(menu.frame.maxY, window.maxY - 20, "Off the bottom for the hold at \(spot)")
            if spot == 0.2 { screenshot("point menu near the top") }
            // Put away by a tap beside it, which goes no further: the map
            // under it stays as it was, whatever live mark is there.
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
            XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
            XCTAssertFalse(element("nativeMap.3d").exists, "The tap that put the menu away opened nothing")
            XCTAssertFalse(element("nativeMap.storm.details").exists)
        }
    }

    /// A cross-section has a longest line: a second point past the ring is
    /// refused and says why, and a handle pulled past it stops there.
    func testCrossSectionStopsAtItsLongestLine() {
        launch(link: "?latLonZ=50.2,8.8,5")
        waitForSeries()
        hold(0.5, 0.4)
        let row = element("nativeMap.point.section")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let hint = element("nativeMap.section.hint")
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        screenshot("cross-section: the ring B can go within")
        // Well past the ring wherever the hold went to miss the live marks,
        // and off the middle, where the back-to-now pill keeps its place.
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.66)).tap()
        let refusal = NSPredicate(format: "label CONTAINS 'Too far from A'")
        XCTAssertTrue(app.staticTexts.matching(refusal).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.section.panel").exists, "Nothing was placed")
        XCTAssertFalse(element("nativeMap.section.B").exists)
        screenshot("cross-section: too far from A")
        // Still placing: a tap within reach ends the line.
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.36)).tap()
        XCTAssertTrue(element("nativeMap.section.panel").waitForExistence(timeout: 5))
        let place = element("nativeMap.section.place")
        XCTAssertTrue(place.waitForExistence(timeout: 30), "The section arrived")
        // B pulled off towards the top: the line grows to the limit and no further.
        element("nativeMap.section.B").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.02)))
        let full = NSPredicate(format: "label CONTAINS '400 km'")
        expectation(for: full, evaluatedWith: place)
        waitForExpectations(timeout: 30)
        screenshot("cross-section: held at its longest")
    }

    /// The panel says which places the line runs between, and a radar it names
    /// opens its own page, with the panel still there under it.
    private func checkNamesAndRadars() {
        let named = NSPredicate(format: "label CONTAINS '(A) to ' AND label CONTAINS '(B), '")
        expectation(for: named, evaluatedWith: element("nativeMap.section.place"))
        waitForExpectations(timeout: 15)
        screenshot("cross-section")
        // The first one: the links' own frames are wrong past the first line's
        // start, so a tap on a later one would miss it.
        let radars = element("nativeMap.section.radars").label
        XCTAssertTrue(radars.hasPrefix("Radars: "))
        let first = radars.dropFirst("Radars: ".count).components(separatedBy: ", ")[0]
        app.links[first].tap()
        let page = element("nativeMap.radarInfo")
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        screenshot("cross-section: one of its radars")
        element("nativeMap.radarInfo.close").tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.section.panel").exists)
        XCTAssertTrue(element("nativeMap.section.play").isHittable)
    }

    /// Beside the map (an iPad) a switch ties the panel's player to the
    /// map's; over it (a phone) there is none.
    private func checkSync(play: XCUIElement, scrubber: XCUIElement) {
        let sync = app.switches["nativeMap.section.sync"]
        guard UIDevice.current.userInterfaceIdiom == .pad else { return XCTAssertFalse(sync.exists) }
        let mapPlay = element("nativeMap.play"), idle = mapPlay.label
        XCTAssertTrue(sync.exists)
        if sync.value as? String == "0" { sync.switches.firstMatch.tap() }
        XCTAssertEqual(sync.value as? String, "1")
        // Played from the panel, the map plays too, and never past now.
        play.tap()
        XCTAssertEqual(play.label, "Pause")
        let timeline = element("nativeMap.timeline")
        var seen = Set<String>()
        for _ in 0 ..< 16 {
            if let at = timeline.value as? String { seen.insert(at) }
            usleep(400_000)
        }
        XCTAssertGreaterThanOrEqual(seen.count, 3, "The map went along: \(seen)")
        XCTAssertFalse(seen.contains { $0.contains("+") }, "Never into the forecast: \(seen)")
        screenshot("cross-section: playing with the map")
        // Stopped on the map, the section stops.
        mapPlay.tap()
        let stopped = NSPredicate(format: "label == 'Play the cross-section'")
        expectation(for: stopped, evaluatedWith: play)
        waitForExpectations(timeout: 5)
        // Played from the map, the section goes along.
        mapPlay.tap()
        let going = NSPredicate(format: "label == 'Pause'")
        expectation(for: going, evaluatedWith: play)
        waitForExpectations(timeout: 5)
        play.tap()
        expectation(for: stopped, evaluatedWith: play)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(mapPlay.label, idle)
        sync.switches.firstMatch.tap()
    }

    func testHoldDrawsACrossSection() {
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        hold(0.5, 0.4)
        let row = element("nativeMap.point.section")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "New", "Badged until first drawn")
        screenshot("point menu with the cross-section")
        row.tap()
        // A is down at the hold; the next tap puts B down and opens the panel.
        XCTAssertTrue(element("nativeMap.section.hint").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.section.A").exists)
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)).tap()
        XCTAssertTrue(element("nativeMap.section.panel").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.section.B").exists)
        XCTAssertFalse(element("nativeMap.section.hint").exists)
        XCTAssertTrue(element("nativeMap.section.place").waitForExistence(timeout: 30), "The section arrived")
        checkNamesAndRadars()
        // The panel plays by itself, its button clear of the sheet's edge on a phone too.
        let play = element("nativeMap.section.play"), scrubber = element("nativeMap.section.scrubber")
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(play.label, "Play the cross-section")
        let newest = scrubber.value as? String
        play.tap()
        XCTAssertEqual(play.label, "Pause")
        var seen = Set<String>()
        for _ in 0 ..< 60 where seen.count < 4 {
            if let clock = scrubber.value as? String, clock != newest { seen.insert(clock) }
            usleep(500_000)
        }
        XCTAssertGreaterThanOrEqual(seen.count, 4, "It moved on from step to step: \(seen)")
        screenshot("cross-section: playing in its panel")
        play.tap()
        XCTAssertEqual(play.label, "Play the cross-section")
        checkSync(play: play, scrubber: scrubber)
        // Scrubbed to its start: that step's own section.
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)))
        element("nativeMap.section.close").tap()
        XCTAssertTrue(element("nativeMap.section.panel").waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.section.A").exists, "The line goes with the panel")
        // Tried once, the badge is gone.
        hold(0.5, 0.4)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertNotEqual(row.value as? String, "New")
    }

    func testShowForMyLocationAfterInspectingAPoint() {
        app.launchEnvironment["MC_USER_LOCATION"] = "48.14,11.58"
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        hold(0.5, 0.3)
        element("nativeMap.point.radar").tap()
        XCTAssertTrue(element("nativeMap.point.ring").waitForExistence(timeout: 5))
        // The bars are for the point now; one tap gives them back to the reader.
        let mine = element("nativeMap.showForMyLocation")
        XCTAssertTrue(mine.waitForExistence(timeout: 5))
        screenshot("bars for a point")
        mine.tap()
        XCTAssertTrue(element("nativeMap.point.ring").waitForNonExistence(timeout: 5))
        XCTAssertFalse(mine.exists)
    }

    func testForecastOpensTheModelComparison() {
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        hold(0.5, 0.4)
        element("nativeMap.point.forecast").tap()
        XCTAssertTrue(element("nativeMap.compare").waitForExistence(timeout: 10))
        // The models answer, or say they could not (Open-Meteo is a
        // service of its own, and slow or limited now and then).
        let days = app.staticTexts["Next 7 days"].firstMatch, failed = element("nativeMap.compare.error")
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, !days.exists, !failed.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertTrue(days.exists || failed.exists, "The models answered or said they could not")
        if days.exists {
            element("nativeMap.compare.range").buttons["7 days"].tap()
            // The spread, of temperature instead of rainfall.
            let variable = element("nativeMap.compare.variable")
            for _ in 0 ..< 4 where !variable.isHittable { element("nativeMap.compare").swipeUp() }
            variable.buttons["Temperature"].tap()
            XCTAssertTrue(variable.buttons["Temperature"].isSelected)
            // A finger on the chart picks an hour and a model, and the
            // tooltip says them (VoiceOver reads it, and swipes up or down
            // through the hours).
            let chart = element("nativeMap.compare.chart")
            for _ in 0 ..< 4 where !chart.isHittable { element("nativeMap.compare").swipeUp() }
            XCTAssertTrue(chart.waitForExistence(timeout: 5))
            XCTAssertTrue((chart.value as? String ?? "").hasPrefix("Median:"), "The spread's summary: \(chart.value ?? "")")
            chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(waitForValue(chart) { $0.contains("median") && $0.contains("spread") }, "The tooltip: \(chart.value ?? "")")
            screenshot("model comparison, tooltip")
            let hour = chart.value as? String
            chart.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            XCTAssertTrue(waitForValue(chart) { $0 != hour && $0.contains("spread") }, "A later hour: \(chart.value ?? "")")
            screenshot("model comparison, temperature")
            variable.buttons["Rainfall"].tap()
            XCTAssertTrue(variable.buttons["Rainfall"].isSelected)
        }
        screenshot("model comparison")
        element("nativeMap.compare.close").tap()
        XCTAssertTrue(element("nativeMap.compare").waitForNonExistence(timeout: 5))
    }

    func testModelComparisonRetriesWhatFailed() {
        // Open-Meteo turns the first two asks away: the days and the spread.
        app.launchEnvironment["MC_OPEN_METEO_FAILS"] = "2"
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        hold(0.5, 0.4)
        element("nativeMap.point.forecast").tap()
        let failed = element("nativeMap.compare.error")
        XCTAssertTrue(failed.waitForExistence(timeout: 20))
        XCTAssertTrue(element("nativeMap.compare.title").exists)
        let spread = element("nativeMap.compare.spreadError")
        XCTAssertTrue(spread.waitForExistence(timeout: 10), "The hourly panel remains available when the days fail")
        screenshot("model comparison failed")
        for _ in 0 ..< 4 where !failed.buttons["Retry"].isHittable { element("nativeMap.compare").swipeUp() }
        failed.buttons["Retry"].tap()
        XCTAssertTrue(failed.waitForNonExistence(timeout: 30), "The days, asked again")
        for _ in 0 ..< 4 where !spread.buttons["Retry"].isHittable { element("nativeMap.compare").swipeUp() }
        spread.buttons["Retry"].tap()
        XCTAssertTrue(spread.waitForNonExistence(timeout: 30), "The spread, asked again")
        XCTAssertTrue(element("nativeMap.compare.variable").exists)
    }

    /// A German city the radar has no rain for over the last two hours,
    /// asked of the deployment the app opens on.
    private func dryCity() -> (lat: Double, lon: Double)? {
        // German cities: their readings are DWD's alone, as the app's are
        // there; elsewhere a network's nowcast joins them.
        let cities = [(52.52, 13.40), (48.14, 11.58), (50.94, 6.96), (51.34, 12.37), (49.45, 11.08), (53.55, 9.99), (50.11, 8.68),
                      (51.05, 13.74), (52.37, 9.73), (48.78, 9.18), (53.08, 8.80), (54.32, 10.14), (54.09, 12.10), (47.99, 7.85),
                      (49.24, 6.99), (50.98, 11.03), (52.13, 11.63), (49.01, 12.10), (51.31, 9.48), (51.96, 7.63), (48.57, 13.43)]
        return cities.first { city in
            guard let url = URL(string: "https://api-next.meteocool.com/v3/radar/timeseries?lat=\(city.0)&lon=\(city.1)"),
                  let data = try? Data(contentsOf: url),
                  let series = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let frames = series["frames"] as? [String: Any] else { return false }
            let readings = frames.values.compactMap { ($0 as? [String: Any])?["dbz"] as? Double }
            return !readings.isEmpty && readings.allSatisfy { $0 <= 0 }
        }
    }

    func testDryOutlookOpensTheModelComparison() throws {
        guard let city = dryCity() else { throw XCTSkip("Rain over every city asked") }
        app.launchEnvironment["MC_USER_LOCATION"] = "\(city.lat),\(city.lon)"
        launch(link: "?latLonZ=\(city.lat),\(city.lon),8")
        waitForSeries()
        // Dry here: the outlook of the days to come, and the way to every model.
        XCTAssertTrue(element("nativeMap.outlook").waitForExistence(timeout: 40), "The dry outlook")
        let all = element("nativeMap.outlook.all")
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        screenshot("dry outlook")
        all.tap()
        XCTAssertTrue(element("nativeMap.compare").waitForExistence(timeout: 10))
        element("nativeMap.compare.close").tap()
        XCTAssertTrue(element("nativeMap.compare").waitForNonExistence(timeout: 5))
        // Closed, it stays away for a day, the next launch included.
        let outlook = element("nativeMap.outlook")
        XCTAssertTrue(outlook.waitForExistence(timeout: 10))
        element("nativeMap.outlook.close").tap()
        XCTAssertTrue(outlook.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        waitForSeries()
        XCTAssertFalse(outlook.waitForExistence(timeout: 15), "Closed less than a day ago")
    }

    // MARK: - Storms

    /// The storms staging lists, `pinned`: those of the pinned window;
    /// else those of the last three hours.
    private func storms(pinned: Bool) -> [[String: Any]] {
        let iso = ISO8601DateFormatter()
        let query = pinned ? "since=2026-11-25T13:00:00Z&until=\(Self.pinnedEnd)"
            : "since=\(iso.string(from: Date().addingTimeInterval(-3 * 3600)))"
        return (dataJSON("storms?bbox=-10,35,30,60&\(query)") as? [String: Any])?["features"] as? [[String: Any]] ?? []
    }

    /// The pinned window's storm for a test: of those still seen at its last
    /// frame, where their mark is, the strongest over Provence, else
    /// anywhere. `live`: staging's storm seen last and still active, now.
    private func stormFeature(live: Bool = false) -> [String: Any]? {
        func properties(_ storm: [String: Any]) -> [String: Any] { storm["properties"] as? [String: Any] ?? [:] }
        func point(_ storm: [String: Any]) -> [Double] { (storm["geometry"] as? [String: Any])?["coordinates"] as? [Double] ?? [] }
        let all = storms(pinned: !live).filter { point($0).count >= 2 }
        let seen: [[String: Any]]
        if live {
            let newest = all.compactMap { properties($0)["last_seen"] as? String }.max()
            seen = all.filter { properties($0)["last_seen"] as? String == newest && properties($0)["status"] as? String == "active" }
        } else {
            // Seen at the last frame, and no later: the mark is where its path ends.
            seen = all.filter { ["2026-11-25T16:00:00Z", "2026-11-25T16:05:00Z"].contains(properties($0)["last_seen"] as? String ?? "") }
        }
        let near = seen.filter { abs(point($0)[1] - 43.8) < 1.5 && abs(point($0)[0] - 5.5) < 2 }
        return (near.isEmpty ? seen : near).max { (properties($0)["peak_dbz"] as? Double ?? 0) < (properties($1)["peak_dbz"] as? Double ?? 0) }
    }

    /// The pinned storm's id, for a link to it.
    private func pinnedStormId() -> String? {
        guard let storm = stormFeature() else { return nil }
        return (storm["properties"] as? [String: Any])?["id"] as? String ?? storm["id"] as? String
    }

    /// Where the pinned storm is at the window's last frame.
    private func pinnedStorm() -> (lat: Double, lon: Double)? {
        guard let point = (stormFeature()?["geometry"] as? [String: Any])?["coordinates"] as? [Double], point.count >= 2 else { return nil }
        return (point[1], point[0])
    }

    func testStormTapShowsTheHintThenTheDetails() throws {
        // One on screen, clear of the controls (MapKit lists marks off the
        // edge too), of the "3D" tags, which stand over the discs, and of the
        // other storms: from one snapshot, as a live list reorders under
        // queries made one by one.
        func stormInView() -> CGRect? {
            let screen = app.windows.firstMatch.frame
            let marks = markFrames()
            return marks.storms.first { frame in
                frame.midX > screen.width * 0.08 && frame.midX < screen.width * 0.8
                    && frame.midY > screen.height * 0.17 && frame.midY < screen.height * 0.65
                    && !marks.tags.contains { $0.insetBy(dx: -6, dy: -6).intersects(frame) }
                    && !marks.storms.contains { $0 != frame && $0.insetBy(dx: -4, dy: -4).intersects(frame) }
            }
        }
        // The replay moves its storms on, and a cluster can leave none clear:
        // closer in, they part.
        var onScreen: CGRect?
        for zoom in [8, 9, 10] where onScreen == nil {
            let storm = try XCTUnwrap(pinnedStorm(), "Staging lists the pinned window's storms")
            launch(link: "?latLonZ=\(storm.lat),\(storm.lon),\(zoom)", pinned: true)
            waitForSeries()
            let storms = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
            XCTAssertTrue(storms.firstMatch.waitForExistence(timeout: 30), "The pinned window's storms")
            let deadline = Date().addingTimeInterval(10)
            while onScreen == nil, Date() < deadline {
                onScreen = stormInView()
                if onScreen == nil { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            }
        }
        var target = try XCTUnwrap(onScreen, "A storm in view")
        func tapStorm() { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.midX, dy: target.midY)).tap() }
        tapStorm()
        if UIDevice.current.userInterfaceIdiom == .pad {
            // A wide screen opens the panel at once, beside the map. A storm
            // the replay moved on from under the tap: found again and tapped.
            for _ in 0 ..< 2 where !element("nativeMap.storm.details").waitForExistence(timeout: 5) {
                if let again = stormInView() { target = again }
                tapStorm()
            }
            XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 10))
            XCTAssertTrue(element("nativeMap.storm.title").exists)
            screenshot("storm panel")
            element("nativeMap.storm.close").tap()
            XCTAssertTrue(element("nativeMap.storm.details").waitForNonExistence(timeout: 5))
            return
        }
        let hint = element("nativeMap.storm.hint")
        XCTAssertTrue(hint.waitForExistence(timeout: 10))
        element("nativeMap.storm.hint.details").tap()
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.storm.title").exists)
        screenshot("storm details")
        element("nativeMap.storm.close").tap()
        // Back to the marks and the hint, on a phone.
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        element("nativeMap.storm.hint.clear").tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
    }

    /// A tap on a mesocyclone opens the storm it turns in: the tracked one
    /// nearest it. One detection 4 km east of a live storm and 3 km
    /// north, as EPSG:3857 metres the way the feed files them: too far off
    /// for a tap on it to be a tap on the storm's own mark.
    func testMesocycloneTapOpensTheStormItTurnsIn() throws {
        // Live: a past window draws no mesocyclones.
        guard let feature = stormFeature(live: true) else { throw XCTSkip("Staging has no active storm now") }
        let id = try XCTUnwrap((feature["properties"] as? [String: Any])?["id"] as? String)
        let point = try XCTUnwrap((feature["geometry"] as? [String: Any])?["coordinates"] as? [Double])
        let storm = (lat: point[1], lon: point[0])
        let x = storm.lon * .pi * 6_378_137 / 180
        let y = log(tan(.pi / 4 + storm.lat * .pi / 360)) * 6_378_137
        let scale = 1 / cos(storm.lat * .pi / 180)
        app.launchEnvironment["MC_MESOCYCLONES"] = "[{\"intensity\":3,\"lon\":\(x + 4000 * scale),\"lat\":\(y + 3000 * scale)}]"
        launch(link: "?latLonZ=\(storm.lat),\(storm.lon),10")
        waitForSeries()
        let discs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
        XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 30), "The pinned window's storms")
        // Only a storm still being seen takes a mesocyclone: staging's
        // newest storms now and then lag its newest scan by more than that.
        let disc = element("nativeMap.storm.\(id)")
        guard waitForValue(disc, timeout: 15, { $0.contains("live") }) else {
            throw XCTSkip("Staging's storm \(id) is not live on the map now (\(disc.value ?? "none"))")
        }
        let meso = element("nativeMap.mesocyclone")
        XCTAssertTrue(meso.waitForExistence(timeout: 15), "The mesocyclone on the map")
        meso.tap()
        screenshot("mesocyclone tapped")
        if UIDevice.current.userInterfaceIdiom == .phone {
            let hint = element("nativeMap.storm.hint")
            XCTAssertTrue(hint.waitForExistence(timeout: 10), "The storm it turns in, picked")
            element("nativeMap.storm.hint.details").tap()
        }
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 10), "Its panel")
        let picked = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01' AND selected == true"))
        XCTAssertEqual(picked.count, 1, "One storm opened")
        screenshot("mesocyclone storm")
    }

    /// The storms' discs on screen, by id, with their frames and values (a
    /// debug build's value says "quiet" for a quiet dot), from one snapshot.
    private func stormDiscs() -> [(id: String, frame: CGRect, value: String)] {
        var discs: [(id: String, frame: CGRect, value: String)] = []
        func collect(_ node: XCUIElementSnapshot) {
            if node.identifier.hasPrefix("nativeMap.storm.01") {
                discs.append((String(node.identifier.dropFirst("nativeMap.storm.".count)), node.frame, node.value as? String ?? ""))
            }
            node.children.forEach(collect)
        }
        if let snapshot = try? app.snapshot() { collect(snapshot) }
        return discs
    }

    /// Only the storms the backend calls notable are marked in full; the
    /// rest are quiet dots, which still open, and are drawn in full while
    /// they are.
    func testQuietStormsAreDotsThatStillOpen() throws {
        let storm = try XCTUnwrap(pinnedStorm(), "Staging lists the pinned window's storms")
        var quiet: (id: String, frame: CGRect, value: String)?
        for zoom in [8, 9] where quiet == nil {
            launch(link: "?latLonZ=\(storm.lat),\(storm.lon),\(zoom)", pinned: true)
            waitForSeries()
            let discs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
            XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 30), "The pinned window's storms")
            let screen = app.windows.firstMatch.frame
            let deadline = Date().addingTimeInterval(10)
            while quiet == nil, Date() < deadline {
                let all = stormDiscs()
                let tags = markFrames().tags
                quiet = all.first { disc in
                    disc.value.contains("quiet")
                        && disc.frame.midX > screen.width * 0.08 && disc.frame.midX < screen.width * 0.8
                        && disc.frame.midY > screen.height * 0.17 && disc.frame.midY < screen.height * 0.65
                        && !tags.contains { $0.insetBy(dx: -6, dy: -6).intersects(disc.frame) }
                        && !all.contains { $0.id != disc.id && $0.frame.insetBy(dx: -4, dy: -4).intersects(disc.frame) }
                }
                if quiet == nil { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            }
            if quiet == nil {
                XCTAssertTrue(stormDiscs().contains { !$0.value.contains("quiet") }, "The notable storms marked in full")
                app.terminate()
            }
        }
        let target = try XCTUnwrap(quiet, "A quiet storm in view")
        XCTAssertTrue(stormDiscs().contains { !$0.value.contains("quiet") }, "The notable storms marked in full")
        screenshot("quiet storms and systems")
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.frame.midX, dy: target.frame.midY)).tap()
        let disc = element("nativeMap.storm.\(target.id)")
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !(disc.exists && disc.isSelected) { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(disc.isSelected, "The quiet storm opened")
        XCTAssertFalse((disc.value as? String ?? "").contains("quiet"), "Drawn in full while open")
        screenshot("quiet storm opened")
        // Its panel names its system, when staging groups it with others.
        if UIDevice.current.userInterfaceIdiom == .phone, element("nativeMap.storm.hint.details").waitForExistence(timeout: 5) {
            element("nativeMap.storm.hint.details").tap()
        }
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 10))
        let storms = storms(pinned: true)
        let groups = (dataJSON("storms/groups?bbox=-10,35,30,60&since=2026-11-25T13:00:00Z&until=\(Self.pinnedEnd)") as? [String: Any])?["features"] as? [[String: Any]] ?? []
        let group = storms.compactMap { $0["properties"] as? [String: Any] }.first { $0["id"] as? String == target.id }?["group"] as? String
        let size = groups.first { $0["id"] as? String == group }.flatMap { ($0["properties"] as? [String: Any])?["storms"] as? [Any] }?.count ?? 0
        if size >= 2 {
            let system = element("nativeMap.storm.readings").descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS[c] 'system' AND label CONTAINS 'storms'")).firstMatch
            for _ in 0 ..< 3 where !system.exists { element("nativeMap.storm.details").swipeUp() }
            XCTAssertTrue(system.waitForExistence(timeout: 10), "The panel names its system of \(size)")
            screenshot("quiet storm system")
        }
    }

    /// A backend from before ratings and groups, whose `/storms/groups`
    /// answers 404 or 422: every storm marked as before, no outline, and
    /// nothing said about it.
    func testOlderBackendMarksEveryStormAsBefore() throws {
        let storm = try XCTUnwrap(pinnedStorm(), "Staging lists the pinned window's storms")
        for status in ["404", "422"] {
            app.launchEnvironment["MC_OLDER_STORMS"] = status
            launch(link: "?latLonZ=\(storm.lat),\(storm.lon),8", pinned: true)
            waitForSeries()
            let discs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
            XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 30), "The pinned window's storms")
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let all = stormDiscs()
            XCTAssertGreaterThan(all.count, 1, status)
            XCTAssertFalse(all.contains { $0.value.contains("quiet") }, "\(status): every storm marked in full")
            XCTAssertFalse(element("nativeMap.toast").exists, "\(status): nothing said about it")
            screenshot("older backend \(status)")
            app.terminate()
        }
    }

    /// A step back eases the storms: one that moved slides to where it was
    /// then rather than jumping there. The transition is slowed down to be
    /// watched (`MC_STORM_EASE_MS`).
    func testAStepBackSlidesTheStorms() throws {
        let storm = try XCTUnwrap(pinnedStorm(), "Staging lists the pinned window's storms")
        app.launchEnvironment["MC_STORM_EASE_MS"] = "6000"
        launch(link: "?latLonZ=\(storm.lat),\(storm.lon),9", pinned: true)
        waitForSeries()
        let discs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
        XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 30), "The pinned window's storms")
        // Settled on the first answer, drawn at once.
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        func centres() -> [String: CGPoint] {
            Dictionary(stormDiscs().map { ($0.id, CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) { first, _ in first }
        }
        let before = centres()
        let last = timeline.value as? String ?? ""
        // Ten minutes back in the two hours' window: a step or two, long after the last.
        timeline.coordinate(withNormalizedOffset: CGVector(dx: 1 - 10.0 / 120, dy: 0.4)).tap()
        XCTAssertTrue(waitForValue(timeline) { $0 != last }, "Stepped back: \(timeline.value ?? "")")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let midway = centres()
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        let after = centres()
        let slid = midway.keys.filter { id in
            guard let a = before[id], let m = midway[id], let b = after[id], hypot(b.x - a.x, b.y - a.y) > 4 else { return false }
            // On its way: off where it was and short of where it went.
            return hypot(m.x - a.x, m.y - a.y) > 1 && hypot(b.x - m.x, b.y - m.y) > 1
        }
        XCTAssertFalse(slid.isEmpty, "A storm caught sliding (\(before.count) before, \(after.count) after)")
    }

    // MARK: - Storm cores

    /// Staging's data service's answer at `path`, as JSON.
    private func dataJSON(_ path: String) -> Any? {
        guard let url = URL(string: "https://data-staging.meteocool.com/" + path), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private struct Core {
        let path: String
        let lat: Double
        let lon: Double
        let feature: String?
        /// The `cloud` link's spelling: `<scan>/<name>`.
        var link: String { path.split(separator: "/").suffix(2).joined(separator: "/").replacingOccurrences(of: ".mcvx", with: "") }
    }

    /// Runs `find` on the pinned window's strongest core, and once more on
    /// the next strongest when it finds nothing there.
    private func onPinnedCore<T>(_ find: (Core) throws -> T?) throws -> T? {
        let cores = pinnedCores()
        XCTAssertFalse(cores.isEmpty, "Staging lists the pinned window's storm cores")
        for (attempt, core) in cores.prefix(2).enumerated() {
            if attempt > 0 { app.terminate() }
            if let found = try find(core) { return found }
        }
        return nil
    }

    /// The openable storm cores of the pinned window's last frame, strongest first.
    private func pinnedCores() -> [Core] {
        guard let answer = dataJSON("cells/volumes?at=\(Self.pinnedEnd)") as? [String: Any],
              let volumes = answer["volumes"] as? [[String: Any]] else { return [] }
        return volumes
            .filter { ($0["tier"] as? Int ?? 2) >= 2 && ($0["coarse"] as? Bool) != true }
            .sorted { ($0["peak_dbz"] as? Double ?? 0) > ($1["peak_dbz"] as? Double ?? 0) }
            .compactMap { volume in
                guard let path = volume["path"] as? String, let lat = volume["lat"] as? Double, let lon = volume["lon"] as? Double else { return nil }
                return Core(path: path, lat: lat, lon: lon, feature: volume["feature"] as? String)
            }
    }

    func testCloudLinkOpensItsCoreOnTheThreeDMap() throws {
        let core = try XCTUnwrap(pinnedCores().first, "Staging lists the pinned window's storm cores")
        launch(link: "?latLonZ=\(core.lat),\(core.lon),8&layer=cells3d&cloud=\(core.link)", pinned: true)
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 30))
        // Its slice at a height, and the radars that saw it.
        XCTAssertTrue(element("nativeMap.storm.cappi").waitForExistence(timeout: 30))
        XCTAssertTrue(element("nativeMap.storm.cappi.caption").exists, "What the slice shows, under it")
        // Held at a height by a finger: dragged down, the slice goes down.
        // Into the visible part of the panel, by short drags on the screen
        // (`isHittable` says yes for a slice scrolled out of the sheet); a
        // phone's sheet raised by its grabber first.
        let cappi = element("nativeMap.storm.cappi")
        let window = app.windows.firstMatch
        let height = window.frame.height
        if UIDevice.current.userInterfaceIdiom == .phone {
            let grabber = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: element("nativeMap.storm.details").frame.minY / height + 0.01))
            grabber.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        let screenMiddle = window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.6))
        for _ in 0 ..< 8 {
            let frame = cappi.frame
            if frame.minY < height * 0.15 {
                screenMiddle.press(forDuration: 0.05, thenDragTo: screenMiddle.withOffset(CGVector(dx: 0, dy: 120)))
            } else if frame.maxY > height * 0.9 {
                screenMiddle.press(forDuration: 0.05, thenDragTo: screenMiddle.withOffset(CGVector(dx: 0, dy: -120)))
            } else {
                break
            }
        }
        screenshot("before cappi drag")
        cappi.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: cappi.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.9)))
        let held = cappi.value as? String ?? ""
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(cappi.value as? String, held, "Held where the finger left it")
        if UIDevice.current.userInterfaceIdiom == .phone {
            // The sheet back down, where the map's buttons are not under it.
            let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: element("nativeMap.storm.details").frame.minY / height + 0.01))
            top.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertTrue(element("nativeMap.storm.radars").waitForExistence(timeout: 10))
        // A box of sky is meteocool's own, which needs no badge.
        XCTAssertFalse(element("nativeMap.storm.source.meteocool").exists)
        XCTAssertFalse(element("nativeMap.storm.source.dwd").exists)
        screenshot("storm core on the 3D map")
        // The map draws it cut; the dial turns the cut, which swings on its
        // own until taken hold of.
        let dial = element("nativeMap.storm.dial")
        XCTAssertTrue(dial.waitForExistence(timeout: 10), "The slice dial")
        // The map draws the core cut open where it stands.
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(waitForValue(canvas, timeout: 60) { $0.hasSuffix(",cut") }, "Cut open: \(canvas.value ?? "")")
        let first = dial.value as? String ?? ""
        // Once the map has found the core among its storms.
        XCTAssertTrue(waitForValue(dial, timeout: 40) { $0 != first }, "The slice swings")
        dial.swipeLeft()
        // Back to north–south, from wherever the flick left it.
        let reset = element("nativeMap.storm.dial.reset")
        if reset.waitForExistence(timeout: 3) { reset.tap() }
        XCTAssertTrue(waitForValue(dial) { $0 == "cut north to south" || $0 == "cut along the storm's track" },
                      "Reset: \(dial.value as? String ?? "")")
        screenshot("storm core cut north to south")
        // The layer switcher drops the core, its panel first.
        openLayers()
        XCTAssertTrue(element("nativeMap.storm.details").waitForNonExistence(timeout: 5))
    }

    func testThreeDTagOpensTheCoreOnTheThreeDMap() throws {
        let target = try XCTUnwrap(onPinnedCore { core in try tagSpot(at: core) }, "A tag in view, clear of the storms")
        screenshot("3D tags")
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: target.x, dy: target.y)).tap()
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 20))
        XCTAssertTrue(element("nativeMap.storm.cappi").waitForExistence(timeout: 30))
        screenshot("core opened from its tag")
        // A detour: closing the core leaves the reader on the 3D map, and
        // the button under the top line takes them back to the radar.
        let back = app.buttons["nativeMap.3d.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "The way back to the main map")
        XCTAssertEqual(back.label, "Back to main map")
        element("nativeMap.storm.close").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(element("nativeMap.3d").exists, "Still on the 3D map")
        screenshot("3D map with its way back")
        back.tap()
        XCTAssertTrue(element("nativeMap.3d").waitForNonExistence(timeout: 10))
        XCTAssertTrue(playButton.waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists, "No way back from the main map")
    }

    /// The flat map opened at `core`: where to tap a "3D" tag in view, clear
    /// of the storms' discs.
    private func tagSpot(at core: Core) throws -> CGPoint? {
        launch(link: "?latLonZ=\(core.lat),\(core.lon),8", pinned: true)
        waitForSeries()
        let tags = app.descendants(matching: .any).matching(identifier: "nativeMap.cloudHint")
        guard tags.firstMatch.waitForExistence(timeout: 30) else { return nil }
        // The tags as one snapshot, once the map has come to rest and the
        // list stops changing: queried one by one, a live list reorders
        // under the query, and a tag still sliding is elsewhere by the tap.
        var marks = markFrames()
        for _ in 0 ..< 20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            let now = markFrames()
            if now.tags == marks.tags, !now.tags.isEmpty { marks = now; break }
            marks = now
        }
        // One in the open middle of the screen, clear of the controls and a
        // wide screen's panel, tapped where no storm's disc covers it: a tag
        // stands beside its disc and the two can touch.
        let screen = app.windows.firstMatch.frame
        func spot(on frame: CGRect) -> CGPoint? {
            [0.5, 0.8, 0.2].flatMap { x in [0.5, 0.25, 0.75].map { y in
                CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
            } }.first { point in !marks.storms.contains { $0.insetBy(dx: -3, dy: -3).contains(point) } }
        }
        return marks.tags.lazy.filter { frame in
            frame.midX > screen.width * 0.08 && frame.midX < screen.width * 0.75
                && frame.midY > screen.height * 0.17 && frame.midY < screen.height * 0.65
        }.compactMap(spot).first
    }

    func testThreeDLabelOpensTheStormOnTheFlatMap() throws {
        let core = try XCTUnwrap(pinnedCores().first, "Staging lists the pinned window's storm cores")
        launch(link: "?latLonZ=\(core.lat),\(core.lon),7&layer=cells3d", pinned: true)
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        // A storm's label, in the open part of the screen.
        let labels = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ar.storm.'"))
        XCTAssertTrue(labels.firstMatch.waitForExistence(timeout: 30), "Labelled storms")
        let screen = app.windows.firstMatch.frame
        let label = try XCTUnwrap((0 ..< labels.count).map { labels.element(boundBy: $0) }.first { label in
            label.isHittable && label.frame.midY > screen.height * 0.2 && label.frame.midY < screen.height * 0.7
        }, "A label in view")
        label.tap()
        let open = app.buttons["ar.openOnMap"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        // The flat map, the storm open on it.
        XCTAssertTrue(element("nativeMap.3d").waitForNonExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 20))
        screenshot("storm opened on the flat map")
    }

    func testStormPanelCutsItOpenAndOpensItInThreeD() throws {
        // A cell of the test's own whose volume is a core the window lists:
        // its storms and its cores do not always meet in one scan.
        let core = try XCTUnwrap(pinnedCores().first, "Staging lists the pinned window's storm cores")
        let code = "2026102012009999999998"
        // Seen at the window's last frame, which the link opens on.
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code, lat: core.lat, lon: core.lon, volume: core.path,
                                                                    at: ISO8601DateFormatter().date(from: Self.pinnedEnd)!)
        // Cut across, as the link says.
        launch(link: "?latLonZ=\(core.lat),\(core.lon),8&cell=\(code)&cut=90", pinned: true)
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 30))
        let cutaway = element("nativeMap.storm.cutaway")
        for _ in 0 ..< 4 where !cutaway.exists { element("nativeMap.storm.details").swipeUp() }
        XCTAssertTrue(cutaway.waitForExistence(timeout: 30), "The panel cuts the storm open")
        XCTAssertTrue(waitForValue(cutaway) { $0 == "cut across the storm's track" }, "The link's cut: \(cutaway.value as? String ?? "")")
        XCTAssertTrue(element("nativeMap.storm.cut.caption").exists)
        screenshot("storm cut open")
        // The snaps: back along its track.
        let along = element("nativeMap.storm.cut.along")
        for _ in 0 ..< 3 where !along.isHittable { element("nativeMap.storm.details").swipeUp() }
        along.tap()
        XCTAssertTrue(waitForValue(cutaway) { $0 == "cut along the storm's track" })
        let open3d = element("nativeMap.storm.open3d")
        for _ in 0 ..< 3 where !open3d.isHittable { element("nativeMap.storm.details").swipeUp() }
        XCTAssertTrue(open3d.waitForExistence(timeout: 5))
        open3d.tap()
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 10))
        // Cut on the map where it stands, the dial in the panel to turn it.
        let dial = element("nativeMap.storm.dial")
        XCTAssertTrue(dial.waitForExistence(timeout: 30), "The slice dial")
        XCTAssertTrue(element("nativeMap.storm.cappi").waitForExistence(timeout: 30))
        screenshot("storm cut on the 3D map")
        // Back to the main map with the storm still open, on the flat map's sheet.
        let back = app.buttons["nativeMap.3d.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(element("nativeMap.3d").waitForNonExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 10), "The storm stays open")
    }

    /// A KONRAD3D cell measured in three layers, as `/cells/tracks/{code}`
    /// sends it, seen a minute ago.
    /// `at`: when the cell was last seen, a minute ago unless it is a past window's.
    private static func cellFixture(code: String, lat: Double = 48.14, lon: Double = 11.56, volume: String? = nil,
                                    at: Date = Date().addingTimeInterval(-60)) -> String {
        let iso = ISO8601DateFormatter()
        let seen = iso.string(from: at)
        let born = iso.string(from: at.addingTimeInterval(-39 * 60))
        let before = iso.string(from: at.addingTimeInterval(-10 * 60))
        let volumePart = volume.map { " \"volume\": {\"path\": \"\($0)\", \"coverage\": 0.9, \"sites\": [\"isn\"], \"tier\": 2}," } ?? ""
        return """
        {"type": "Feature", "properties": {"code": "\(code)", "first_seen": "\(born)", "last_seen": "\(seen)",
         "n_steps": 9, "active": true, "max_severity": 2, "max_dbz": 58, "echo_top_max_m": 11000, "echo_bottom_m": 1200,
         "hail_ever": true, "hail_minutes": 20,
         "polygon": [[\(lon - 0.06), \(lat - 0.04)], [\(lon + 0.06), \(lat - 0.04)], [\(lon + 0.06), \(lat + 0.04)], [\(lon - 0.06), \(lat + 0.04)]],
         "series": [{"t": "\(before)", "lon": \(lon - 0.02), "lat": \(lat - 0.01), "severity": 1, "max_dbz": 52, "echo_top_m": 9500, "area_km2": 70, "heading_deg": 60},
                    {"t": "\(seen)", "lon": \(lon), "lat": \(lat), "severity": 2, "max_dbz": 58, "echo_top_m": 11000, "area_km2": 95, "heading_deg": 60, "hail_flag": 1}],\(volumePart)
         "structure": [{"dbz": 30, "area_km2": 95, "top_m": 9200, "volume_km3": 400},
                       {"dbz": 45, "area_km2": 30, "top_m": 7600, "volume_km3": 100},
                       {"dbz": 55, "area_km2": 4, "top_m": 6100, "volume_km3": 12}]}}
        """
    }

    func testStormPanelOpensARWhereThereIsAR() {
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code)
        let details = element("nativeMap.storm.details")
        let ar = element("nativeMap.storm.ar")
        // An experimental feature: not offered in production.
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)", production: true)
        XCTAssertTrue(details.waitForExistence(timeout: 30))
        for _ in 0 ..< 3 { details.swipeUp() }
        XCTAssertFalse(ar.exists, "AR stays hidden outside Experimental Features")
        // Experimental Features this time.
        app.terminate()
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        XCTAssertTrue(details.waitForExistence(timeout: 30))
        for _ in 0 ..< 4 where !ar.isHittable { details.swipeUp() }
        XCTAssertTrue(ar.waitForExistence(timeout: 5), "AR offered in Experimental Features")
        // The camera and the position, asked the first time.
        addUIInterruptionMonitor(withDescription: "AR permissions") { alert in
            for label in ["Allow While Using App", "OK", "Allow"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        ar.tap()
        // The camera's view on a phone, a still sky on the simulator, with the
        // storm the panel was for among the storms drawn.
        let view = element("ar.view")
        for _ in 0 ..< 10 where !view.exists {
            app.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertTrue(view.waitForExistence(timeout: 15), "The AR view, at the storm")
        XCTAssertTrue(element("ar.close").waitForExistence(timeout: 5))
        screenshot("AR from the storm panel")
        element("ar.close").tap()
        XCTAssertTrue(view.waitForNonExistence(timeout: 10))
        // Back on the map it was opened from.
        XCTAssertTrue(element("nativeMap.view").waitForExistence(timeout: 5))
    }

    /// A KONRAD3D cell's panel: DWD's badge and source, a volume that did not
    /// arrive offered again, and its radar opened in its own sweeps.
    func testCellPanelSaysItsSourceRetriesItsVolumeAndOpensItsRadar() {
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code, volume: "meteoradar/volumes/none/missing.mcvol")
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        let details = element("nativeMap.storm.details")
        XCTAssertTrue(details.waitForExistence(timeout: 30))
        XCTAssertTrue(element("nativeMap.storm.source.dwd").waitForExistence(timeout: 5), "DWD's badge")
        // Not there: said so, and offered again.
        let retry = element("nativeMap.storm.volume.retry")
        // The volume is asked for, and refused, before the button is there to scroll to.
        _ = retry.waitForExistence(timeout: 15)
        for _ in 0 ..< 5 where !retry.isHittable { details.swipeUp() }
        XCTAssertTrue(retry.waitForExistence(timeout: 30), "Retry")
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 30), "Still not there, still offered")
        // The radar it was built from, with its flag, opens its sweeps.
        let open = element("nativeMap.storm.radar.open.deisn")
        for _ in 0 ..< 4 where !open.isHittable { details.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 20), "Isen publishes its sweeps")
        let source = element("nativeMap.storm.fact.source")
        for _ in 0 ..< 4 where !source.exists { details.swipeUp() }
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertTrue(source.label.contains("KONRAD3D"), source.label)
        screenshot("cell radars and source")
        // Back up a little, by a drag in the middle: a swipe down at the top
        // would put a phone's sheet away.
        for _ in 0 ..< 4 where !open.isHittable {
            details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                .press(forDuration: 0.05, thenDragTo: details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
        }
        open.tap()
        let tray = element("nativeMap.site")
        XCTAssertTrue(tray.waitForExistence(timeout: 10), "The radar's own sweeps")
        XCTAssertEqual(tray.label, "Isen radar")
    }

    /// The storm key: what the marks mean, each switched off the map, kept.
    func testStormKeySwitchesMarksOffAndKeepsIt() throws {
        let storm = try XCTUnwrap(pinnedStorm(), "Staging lists the pinned window's storms")
        launch(link: "?latLonZ=\(storm.lat),\(storm.lon),8", pinned: true)
        waitForSeries()
        let discs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.storm.01'"))
        XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 30), "Storms on the map")
        let tags = app.descendants(matching: .any).matching(identifier: "nativeMap.cloudHint")
        let pill = element("nativeMap.stormKey.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertEqual(pill.value as? String ?? "", "", "Nothing turned off yet")
        pill.tap()
        XCTAssertTrue(element("nativeMap.stormKey").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.storm.source.meteocool").exists, "meteocool's badge in its row")
        screenshot("storm key")
        // Every strength off: no storm left on the map.
        for band in ["weak", "moderate", "strong", "extreme"] {
            let chip = element("nativeMap.stormKey.band.\(band)")
            XCTAssertTrue(chip.waitForExistence(timeout: 5), band)
            chip.tap()
        }
        let volume = app.switches["nativeMap.stormKey.volume"].firstMatch
        for _ in 0 ..< 3 where !volume.isHittable { element("nativeMap.stormKey").swipeUp() }
        volume.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(volume) { $0 == "0" })
        element("nativeMap.stormKey.close").tap()
        XCTAssertTrue(element("nativeMap.stormKey").waitForNonExistence(timeout: 5))
        XCTAssertTrue(discs.firstMatch.waitForNonExistence(timeout: 10), "Every strength turned off")
        XCTAssertTrue(tags.firstMatch.waitForNonExistence(timeout: 10), "The 3D tags turned off")
        XCTAssertNotEqual(pill.value as? String ?? "", "", "The pill says something is off")
        // Kept: the next launch, with no reset, opens as it was left.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        waitForSeries()
        XCTAssertNotEqual(element("nativeMap.stormKey.pill").value as? String ?? "", "")
        XCTAssertFalse(discs.firstMatch.exists)
        // And back on.
        element("nativeMap.stormKey.pill").tap()
        for band in ["weak", "moderate", "strong", "extreme"] { element("nativeMap.stormKey.band.\(band)").tap() }
        for _ in 0 ..< 3 where !volume.isHittable { element("nativeMap.stormKey").swipeUp() }
        volume.switches.firstMatch.tap()
        element("nativeMap.stormKey.close").tap()
        XCTAssertTrue(discs.firstMatch.waitForExistence(timeout: 20), "Storms back")
    }

    /// A cell's panel, top to bottom: its stats, its signals, its readings,
    /// its history and its facts.
    func testCellPanelShowsEverySection() {
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code)
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        let details = element("nativeMap.storm.details")
        XCTAssertTrue(details.waitForExistence(timeout: 30))
        for (section, what) in [("nativeMap.storm.stats", "Status, tracked, updated"), ("nativeMap.storm.signals", "Hail"),
                                ("nativeMap.storm.readings", "Peak, echo top"), ("nativeMap.storm.history.dbz", "Its history"),
                                ("nativeMap.storm.facts", "Observed, source")] {
            let item = element(section)
            for _ in 0 ..< 6 where !item.exists { details.swipeUp() }
            XCTAssertTrue(item.waitForExistence(timeout: 5), what)
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Hail'")).firstMatch.exists, "The hail signal")
        screenshot("cell panel bottom")
    }

    /// The panel's words can be copied (core's `.mc-selectable`): a long
    /// press on its text offers Copy, and the panel stays open and scrolls.
    func testPanelTextCanBeCopied() {
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code)
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        let details = element("nativeMap.storm.details")
        XCTAssertTrue(details.waitForExistence(timeout: 30))
        let facts = element("nativeMap.storm.facts")
        for _ in 0 ..< 6 where !facts.exists { details.swipeUp() }
        XCTAssertTrue(facts.waitForExistence(timeout: 5))
        let text = facts.staticTexts.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.press(forDuration: 1.2)
        let copy = app.menuItems["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "Copy offered")
        screenshot("panel text copied")
        copy.tap()
        XCTAssertTrue(details.exists, "Still open")
        details.swipeDown()
        XCTAssertTrue(details.exists)
    }

    func testCellPanelShowsItsMeasuredStructure() {
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code)
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 30))
        let model = element("nativeMap.storm.structure")
        // Below the readings: scrolled to where it is drawn.
        for _ in 0 ..< 4 where !model.exists { element("nativeMap.storm.details").swipeUp() }
        XCTAssertTrue(model.waitForExistence(timeout: 10), "The cell's measured model")
        screenshot("cell structure")
    }

    // MARK: - Layers and the other maps

    private func openLayers() {
        app.buttons["map.layers"].tap()
        XCTAssertTrue(element("nativeMap.layers").waitForExistence(timeout: 5))
    }

    /// The storm key opened from its pill, and its switch for `row` scrolled to.
    private func stormKeySwitch(_ row: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let pill = element("nativeMap.stormKey.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 10), file: file, line: line)
        if !element("nativeMap.stormKey").exists { pill.tap() }
        XCTAssertTrue(element("nativeMap.stormKey").waitForExistence(timeout: 5), file: file, line: line)
        let toggle = app.switches["nativeMap.stormKey.\(row)"].firstMatch
        for _ in 0 ..< 5 where !(toggle.exists && toggle.isHittable) { element("nativeMap.stormKey").swipeUp() }
        XCTAssertTrue(toggle.exists, row, file: file, line: line)
        return toggle
    }

    private func closeStormKey() {
        element("nativeMap.stormKey.close").tap()
        XCTAssertTrue(element("nativeMap.stormKey").waitForNonExistence(timeout: 5))
    }

    /// Rain Motion: off until it is turned on with the other overlays, then
    /// the arrows over the radar (core's `motion.spec.ts`); greyed in a past
    /// window, which has no motion of its own.
    func testRainMotionIsOffUntilTurnedOn() {
        // Live: a past window has no motion of its own.
        launch(link: "?latLonZ=44.3,8.8,6")
        waitForSeries()
        openLayers()
        let motion = app.switches["nativeMap.layers.motion"].firstMatch
        XCTAssertTrue(motion.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 where !motion.isHittable { element("nativeMap.layers").swipeUp() }
        XCTAssertEqual(motion.value as? String, "0", "Off by default")
        motion.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(motion) { $0 == "1" }, "Turned on")
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(element("nativeMap.layers").waitForNonExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        screenshot("rain motion")
        // Kept: the next time the overlays open it is still on.
        openLayers()
        XCTAssertEqual(app.switches["nativeMap.layers.motion"].firstMatch.value as? String, "1")
    }

    /// What has no past is greyed in a window (core's `NO_PAST`), its switch
    /// kept for live: rain motion, mesocyclones, the radars' marks, and the
    /// storm key's mesocyclones.
    func testRainMotionIsGreyedInAPastWindow() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmm'Z'"
        formatter.timeZone = TimeZone(identifier: "UTC")
        let end = (Int(Date().timeIntervalSince1970) - 3 * 3600) / 300 * 300
        func link(_ seconds: Int) -> String { formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds))) }
        launch(link: "?latLonZ=48.14,11.58,7&from=\(link(end - 3600))&to=\(link(end))")
        waitForSeries()
        XCTAssertTrue(element("nativeMap.archive.tab").waitForExistence(timeout: 30), "In the window")
        openLayers()
        let motion = app.switches["nativeMap.layers.motion"].firstMatch
        XCTAssertTrue(motion.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 where !motion.isHittable { element("nativeMap.layers").swipeUp() }
        XCTAssertFalse(motion.isEnabled, "No motion in the past")
        XCTAssertTrue(motion.label.contains("Not in the archive"), "Says why: \(motion.label)")
        // The rest answer for the step, the radars' marks among them.
        // Mesocyclones switch from the storm key alone, below.
        XCTAssertTrue(app.switches["nativeMap.layers.sites"].firstMatch.isEnabled, "The radars' marks have a past")
        XCTAssertTrue(app.switches["nativeMap.layers.storms"].firstMatch.isEnabled, "Storms have a past")
        element("nativeMap.layers.close").tap()
        // The storm key's mesocyclone switch too, saying why.
        let key = element("nativeMap.stormKey.pill")
        XCTAssertTrue(key.waitForExistence(timeout: 10))
        key.tap()
        let mesocyclones = app.switches["nativeMap.stormKey.mesocyclone"].firstMatch
        XCTAssertTrue(element("nativeMap.stormKey").waitForExistence(timeout: 5))
        // The key's last row, under the fold of a lazy list.
        for _ in 0 ..< 5 where !(mesocyclones.exists && mesocyclones.isHittable) { element("nativeMap.stormKey").swipeUp() }
        XCTAssertTrue(mesocyclones.exists)
        XCTAssertFalse(mesocyclones.isEnabled, "No mesocyclones in the past")
        XCTAssertTrue(app.staticTexts["Not in the archive. Go back to live to see it."].exists, "Says why")
        XCTAssertTrue(stormKeySwitch("lightning").isEnabled, "Lightning has a past")
    }

    func testLoopFromTwoHoursBackIsKept() {
        launch()
        waitForSeries()
        openLayers()
        let loop = app.switches["nativeMap.layers.fromStart"].firstMatch
        XCTAssertTrue(loop.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 where !loop.isHittable { element("nativeMap.layers").swipeUp() }
        let before = loop.value as? String
        loop.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(loop) { $0 != before }, "Switched")
        let after = loop.value as? String
        // Put away and opened again: as left.
        element("nativeMap.layers.close").tap()
        openLayers()
        let again = app.switches["nativeMap.layers.fromStart"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertEqual(again.value as? String, after)
        for _ in 0 ..< 4 where !again.isHittable { element("nativeMap.layers").swipeUp() }
        again.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(again) { $0 == before }, "Back as it was")
    }

    /// A link's overlays hold for that visit, over the reader's own
    /// settings, which they leave as they were.
    func testLinkedOverlaysHoldForTheVisitOnly() {
        launch(link: "?latLonZ=48.14,11.58,8&overlays=cells")
        waitForSeries()
        openLayers()
        func value(_ layer: String) -> String? { app.switches["nativeMap.layers.\(layer)"].firstMatch.value as? String }
        XCTAssertEqual(value("storms"), "1")
        element("nativeMap.layers.close").tap()
        XCTAssertEqual(stormKeySwitch("lightning").value as? String, "0", "Off for the link")
        XCTAssertEqual(stormKeySwitch("mesocyclone").value as? String, "0", "Off for the link")
        closeStormKey()
        // Opened again without the link, and without the reset: as the reader had it.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launchEnvironment["MC_NATIVE_MAP_LINK"] = nil
        app.launch()
        waitForSeries()
        XCTAssertEqual(stormKeySwitch("lightning").value as? String, "1", "The reader's own")
        XCTAssertEqual(stormKeySwitch("mesocyclone").value as? String, "1", "The reader's own")
    }

    /// A link says each overlay on or off, the product, the storm marks put
    /// away and what the stations show; all for that visit only.
    func testLinkedChoicesHoldForTheVisitOnly() {
        launch(link: "?latLonZ=50.75,9.3,8&overlays=cells,-lightning,mesocyclones,sites,stations&product=colmax&hide=weak&stationParameter=temperature")
        waitForSeries()
        XCTAssertTrue(element("nativeMap.stations.pill").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.stations.pill").isSelected, "Stations on for the link")
        XCTAssertTrue(app.buttons["Temp"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Temp"].firstMatch.isSelected, "Temperatures, as the link says")
        XCTAssertNotEqual(element("nativeMap.stormKey.pill").value as? String ?? "", "", "A storm mark put away")
        element("nativeMap.productPill").tap()
        let menu = element("nativeMap.productMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        // The last row: under the sheet's first height until scrolled to.
        let colmax = element("nativeMap.product.colmax")
        for _ in 0 ..< 4 where !(colmax.exists && colmax.isHittable) { menu.swipeUp() }
        XCTAssertTrue(colmax.waitForExistence(timeout: 5))
        XCTAssertTrue(colmax.isSelected, "The link's product")
        menu.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
        openLayers()
        XCTAssertEqual(app.switches["nativeMap.layers.storms"].firstMatch.value as? String, "1")
        element("nativeMap.layers.close").tap()
        XCTAssertEqual(stormKeySwitch("lightning").value as? String, "0", "Off for the link")
        closeStormKey()
        // Opened again without the link: the reader's own, none of it stored.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launchEnvironment["MC_NATIVE_MAP_LINK"] = nil
        app.launch()
        waitForSeries()
        XCTAssertTrue(element("nativeMap.stations.pill").waitForExistence(timeout: 10))
        XCTAssertFalse(element("nativeMap.stations.pill").isSelected, "The reader's stations: off")
        XCTAssertEqual(element("nativeMap.stormKey.pill").value as? String ?? "", "", "Nothing put away")
        element("nativeMap.productPill").tap()
        XCTAssertTrue(element("nativeMap.product.hx").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.product.hx").isSelected, "The reader's product")
    }

    /// A link to a station opens its sheet, the stations on; one that has
    /// not reported says so.
    func testLinkedStationOpensItsSheet() throws {
        let since = "max_age_minutes=90&parameter=temperature_c"
        guard let url = URL(string: "https://data-staging.meteocool.com/stations/observations?\(since)"),
              let data = try? Data(contentsOf: url),
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (answer["features"] as? [[String: Any]])?.first,
              let id = (first["properties"] as? [String: Any])?["station"] as? String,
              let name = (first["properties"] as? [String: Any])?["name"] as? String else { throw XCTSkip("No station reporting") }
        launch(link: "?latLonZ=51,10,6&station=\(id)&stationParameter=temperature")
        let sheet = element("nativeMap.station.sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 40), "The station's sheet")
        XCTAssertTrue(app.navigationBars[name].firstMatch.waitForExistence(timeout: 5) || app.staticTexts[name].firstMatch.exists, name)
        XCTAssertTrue(element("nativeMap.station.latest").waitForExistence(timeout: 5), "Its newest values")
        screenshot("linked station")
        element("nativeMap.station.close").tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.stations.pill").isSelected)
        // A station that has not reported: said so.
        app.terminate()
        launch(link: "?latLonZ=51,10,6&station=ZZ999")
        let toast = element("nativeMap.toast")
        XCTAssertTrue(toast.waitForExistence(timeout: 40), "Said so")
        XCTAssertTrue(toast.descendants(matching: .staticText)["That station has not reported lately."].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(sheet.exists)
    }

    /// A station of Europe's, which says neither its state nor its height
    /// and has a WIGOS id: its link opens its sheet, placed by its country
    /// and when it measured, with no height made up.
    func testAStationOfEuropesIsPlacedByItsCountry() throws {
        guard let url = URL(string: "https://data-staging.meteocool.com/stations/observations?max_age_minutes=90&parameter=temperature_c"),
              let data = try? Data(contentsOf: url),
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let abroad = (answer["features"] as? [[String: Any]])?.first(where: { feature in
                  let properties = feature["properties"] as? [String: Any]
                  return properties?["source"] as? String == "esoh" && properties?["state"] == nil && properties?["country"] is String
              }),
              let properties = abroad["properties"] as? [String: Any],
              let id = properties["station"] as? String, let name = properties["name"] as? String,
              let coordinates = (abroad["geometry"] as? [String: Any])?["coordinates"] as? [Double], coordinates.count >= 2
        else { throw XCTSkip("No station of Europe's reporting") }
        launch(link: "?latLonZ=\(coordinates[1]),\(coordinates[0]),6&station=\(id)&stationParameter=temperature")
        let sheet = element("nativeMap.station.sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 40), "The station's sheet")
        XCTAssertTrue(app.navigationBars[name].firstMatch.waitForExistence(timeout: 5) || app.staticTexts[name].firstMatch.exists, name)
        let place = sheet.staticTexts.matching(NSPredicate(format: "label CONTAINS 'measured '")).firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 5), "Where it is and when it measured")
        XCTAssertFalse(place.label.hasPrefix(" "), place.label)
        if properties["elevation_m"] == nil { XCTAssertFalse(place.label.contains(" m · "), place.label) }
        screenshot("station of Europe's")
    }

    /// DWD's weather stations: on from their pill, a parameter chosen over
    /// the player, a station's sheet with its history, and off again.
    func testWeatherStationsShowTheirValuesAndAStationsHistory() {
        launch(link: "?latLonZ=50.75,9.3,9")
        waitForSeries()
        let marks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.station.' AND NOT identifier BEGINSWITH 'nativeMap.station.sheet'"))
        XCTAssertFalse(marks.firstMatch.waitForExistence(timeout: 4), "Off until turned on")
        let pill = element("nativeMap.stations.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        pill.tap()
        XCTAssertTrue(pill.isSelected)
        let status = element("nativeMap.stations.status")
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForLabel(status, timeout: 20) { $0.hasPrefix("Measured ") }, "When they measured: \(status.label)")
        // How long ago, and a tap for the clock.
        XCTAssertTrue(waitForValue(status) { $0.hasSuffix(" ago") }, "How long ago: \(status.value ?? "")")
        status.tap()
        XCTAssertTrue(waitForValue(status) { $0.range(of: #"^\d{2}:\d{2}$"#, options: .regularExpression) != nil }, "The clock")
        status.tap()
        XCTAssertTrue(waitForValue(status) { $0.hasSuffix(" ago") })
        XCTAssertTrue(marks.firstMatch.waitForExistence(timeout: 20), "Wind barbs")
        screenshot("stations wind")
        app.buttons["Temp"].firstMatch.tap()
        XCTAssertTrue(waitForLabel(marks.firstMatch, timeout: 20) { $0.contains(where: \.isNumber) && !$0.contains("kt") }, "Temperatures")
        screenshot("stations temperature")
        // A station's sheet, from one snapshot of the marks in the open middle.
        let screen = app.windows.firstMatch.frame
        var frames: [CGRect] = []
        func collect(_ node: XCUIElementSnapshot) {
            if node.identifier.hasPrefix("nativeMap.station.0") { frames.append(node.frame) }
            node.children.forEach(collect)
        }
        if let snapshot = try? app.snapshot() { collect(snapshot) }
        let target = frames.first { $0.midX > screen.width * 0.15 && $0.midX < screen.width * 0.75 && $0.midY > screen.height * 0.2 && $0.midY < screen.height * 0.55 }
        XCTAssertNotNil(target, "A station in view")
        if let target {
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.midX, dy: target.midY)).tap()
            let sheet = element("nativeMap.station.sheet")
            XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The station's sheet")
            let panels = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'nativeMap.station.panel.'"))
            XCTAssertTrue(panels.firstMatch.waitForExistence(timeout: 20), "Its history")
            app.buttons["7 days"].firstMatch.tap()
            XCTAssertTrue(panels.firstMatch.waitForExistence(timeout: 20), "A week of it")
            screenshot("station sheet")
            element("nativeMap.station.close").tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        }
        // The picker's own way out switches them off.
        element("nativeMap.stations.close").tap()
        XCTAssertTrue(marks.firstMatch.waitForNonExistence(timeout: 10), "Off again")
        XCTAssertFalse(status.exists)
        XCTAssertFalse(pill.isSelected)
    }

    /// The lightning is switched in the storm key (core's `StormKey`), not in
    /// the layer switcher; the key's pill stays with the storm marks off,
    /// with the lightning and the mesocyclones in it, and its dot says the
    /// lightning is off.
    func testStormKeyTurnsLightningOff() {
        launch()
        waitForSeries()
        openLayers()
        screenshot("layer switcher")
        XCTAssertFalse(app.switches["nativeMap.layers.lightning"].firstMatch.exists, "Not in the layer switcher")
        element("nativeMap.layers.close").tap()
        let pill = element("nativeMap.stormKey.pill")
        XCTAssertTrue(pill.waitForExistence(timeout: 10))
        XCTAssertEqual(pill.value as? String ?? "", "", "Nothing off yet")
        let lightning = stormKeySwitch("lightning")
        XCTAssertEqual(lightning.value as? String, "1")
        screenshot("storm key with the lightning")
        lightning.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(lightning) { $0 == "0" })
        closeStormKey()
        XCTAssertNotEqual(pill.value as? String ?? "", "", "The pill says something is off")
        XCTAssertEqual(stormKeySwitch("lightning").value as? String, "0", "Kept")
        closeStormKey()
        // The storm marks off: the pill stays, the key keeps the lightning and the mesocyclones.
        openLayers()
        let storms = app.switches["nativeMap.layers.storms"].firstMatch
        XCTAssertTrue(storms.waitForExistence(timeout: 5))
        storms.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(storms) { $0 == "0" })
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "The pill stays with the storms off")
        let back = stormKeySwitch("lightning")
        XCTAssertTrue(stormKeySwitch("mesocyclone").exists)
        XCTAssertFalse(app.switches["nativeMap.stormKey.meteocool"].firstMatch.exists, "No storm marks to switch")
        screenshot("storm key without the storm marks")
        back.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(back) { $0 == "1" })
        closeStormKey()
    }

    func testLightningMapShowsItsHistogram() {
        launch(link: "?latLonZ=44,3.5,6")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.lightning").tap()
        XCTAssertTrue(element("nativeMap.otherTray").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.lightningChart").waitForExistence(timeout: 10))
        XCTAssertFalse(playButton.isHittable)
        screenshot("lightning map")
    }

    /// Relaunches against the loopback recorder, past onboarding, at a held
    /// position in Munich. The radar itself stays staging's.
    @MainActor
    private func launchForReports(link: String = "?latLonZ=48.14,11.58,9", production: Bool = false,
                                  arguments: [String] = [], answering: String = "ok") async throws -> URL {
        // Another recorder may hold the usual port: `TEST_RUNNER_MC_RECORDER_PORT` names this one's.
        let port = ProcessInfo.processInfo.environment["MC_RECORDER_PORT"] ?? "18765"
        let server = URL(string: "http://127.0.0.1:\(port)/")!
        var reset = URLRequest(url: server.appendingPathComponent("requests"))
        reset.httpMethod = "DELETE"
        do { _ = try await URLSession.shared.data(for: reset) } catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        _ = try await URLSession.shared.data(from: server.appendingPathComponent("ground-reports/\(answering)"))
        app.launchEnvironment["MC_TEST_API_URL"] = server.absoluteString
        app.launchEnvironment["MC_USER_LOCATION"] = "48.14,11.58"
        launch(link: link, production: production, arguments: arguments)
        waitForSeries()
        return server
    }

    /// The ground reports requests the recorder saw, by method.
    private func reportRequests(_ server: URL, _ method: String) async throws -> [[String: Any]] {
        let (data, _) = try await URLSession.shared.data(from: server.appendingPathComponent("requests"))
        let recorded = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["requests"] as? [[String: Any]] ?? []
        return recorded.filter { ($0["path"] as? String)?.hasPrefix("/v4/ground-reports") == true && $0["method"] as? String == method }
    }

    /// One tap sends what is falling, the radar's reading comes back beside
    /// it, and hail is asked its size.
    @MainActor
    func testAGroundReportIsComparedWithTheRadar() async throws {
        let server = try await launchForReports()
        let button = element("nativeMap.report")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        XCTAssertTrue(app.staticTexts["What’s Falling Here?"].waitForExistence(timeout: 5))
        for answer in ["nothing", "drizzle", "rain", "hail", "snow"] {
            XCTAssertTrue(app.buttons["nativeMap.report.\(answer)"].isHittable, answer)
        }
        assertOverTheTray("nativeMap.report.panel")
        screenshot("ground report, asking")
        app.buttons["nativeMap.report.rain"].tap()
        XCTAssertTrue(app.staticTexts["You and the radar agree."].waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.report.you").label.contains("Rain"))
        let radar = element("nativeMap.report.radar").label
        XCTAssertTrue(radar.contains("Moderate rain") && radar.contains("31 dBZ"), radar)
        assertOverTheTray("nativeMap.report.panel")
        screenshot("ground report, compared")

        app.buttons["nativeMap.report.change"].tap()
        app.buttons["nativeMap.report.hail"].tap()
        XCTAssertTrue(app.staticTexts["How big are the largest hailstones?"].waitForExistence(timeout: 5))
        // A slip of the finger is taken back.
        app.buttons["nativeMap.report.change"].tap()
        XCTAssertTrue(app.buttons["nativeMap.report.rain"].waitForExistence(timeout: 5))
        app.buttons["nativeMap.report.hail"].tap()
        screenshot("ground report, hail's size")
        app.buttons["nativeMap.report.hail20"].tap()
        XCTAssertTrue(element("nativeMap.report.verdict").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.report.you").label.contains("Hail, 2 cm"))
        XCTAssertTrue(element("nativeMap.report.radar").label.contains("Heavy rain"))
        assertOverTheTray("nativeMap.report.panel")
        screenshot("ground report, another kind")

        // A strength in words would name rain beside the snow.
        app.buttons["nativeMap.report.change"].tap()
        app.buttons["nativeMap.report.snow"].tap()
        let verdict = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "how strong it is, not what it is")).firstMatch
        XCTAssertTrue(verdict.waitForExistence(timeout: 10))
        let strength = element("nativeMap.report.radar").label
        XCTAssertTrue(strength.contains("24 dBZ") && !strength.contains("rain"), strength)
        screenshot("ground report, the strength alone")

        let sent = try await reportRequests(server, "POST")
        XCTAssertEqual(sent.count, 3)
        for request in sent {
            XCTAssertEqual(request["path"] as? String, "/v4/ground-reports", "Nothing in the URL")
            XCTAssertEqual(request["tokenInHeaderAlone"] as? Bool, true)
        }
        let hail = try XCTUnwrap(sent[1]["body"] as? [String: Any])
        XCTAssertEqual(Set(hail.keys), ["lat", "lon", "accuracy", "falling", "hail_mm", "lang"])
        XCTAssertEqual(hail["hail_mm"] as? Int, 20)
        // The areas are asked for with no position.
        let asked = try await reportRequests(server, "GET")
        XCTAssertGreaterThanOrEqual(asked.count, 1)
        XCTAssertTrue(asked.allSatisfy { $0["path"] as? String == "/v4/ground-reports" })

        app.buttons["nativeMap.report.close"].firstMatch.tap()
        XCTAssertTrue(element("nativeMap.report.panel").waitForNonExistence(timeout: 5))
    }

    /// A panel tall enough to reach the app's own controls puts them away, and brings them back.
    @MainActor
    func testATallReportPanelIsClearOfTheControls() async throws {
        _ = try await launchForReports(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let button = element("nativeMap.report"), share = app.buttons["map.share.button"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(share.isHittable)
        button.tap()
        let rain = app.buttons["nativeMap.report.rain"], close = app.buttons["nativeMap.report.close"].firstMatch
        XCTAssertTrue(rain.waitForExistence(timeout: 5))
        XCTAssertTrue(share.waitForNonExistence(timeout: 5))
        XCTAssertTrue(close.isHittable)
        screenshot("ground report, large text")
        rain.tap()
        XCTAssertTrue(element("nativeMap.report.verdict").waitForExistence(timeout: 10))
        XCTAssertFalse(share.exists, "not back while the panel is up")
        close.tap()
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isHittable)
    }

    /// A panel of the dock ends above the tray, once it has its height: measured too early, it spills over it.
    @MainActor
    private func assertOverTheTray(_ identifier: String, line: UInt = #line) {
        let tray = element("nativeMap.player"), panel = element(identifier)
        let deadline = Date().addingTimeInterval(3)
        while panel.frame.maxY > tray.frame.minY, Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertLessThanOrEqual(panel.frame.maxY, tray.frame.minY, line: line)
    }

    /// What opens under the panel pushes it up to the controls, which go then.
    @MainActor
    func testAReportPanelPushedUpIsClearOfTheControls() async throws {
        _ = try await launchForReports(link: "?latLonZ=48.14,11.9,9")
        let button = element("nativeMap.report"), share = app.buttons["map.share.button"]
        let radar = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Isen")).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        XCTAssertTrue(radar.waitForExistence(timeout: 20))
        button.tap()
        let close = app.buttons["nativeMap.report.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(share.isHittable, "room for both")
        radar.tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 10))
        XCTAssertTrue(close.isHittable)
        screenshot("ground report, pushed up")
        close.tap()
        XCTAssertTrue(share.waitForExistence(timeout: 5))
    }

    /// What was not sent says why, and goes out again with one tap.
    @MainActor
    func testAGroundReportThatWasNotSentSaysWhy() async throws {
        let server = try await launchForReports()
        let button = element("nativeMap.report")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let problem = element("nativeMap.report.problem")
        for (how, words) in [("limited", "Next one in: 5 minutes"), ("refused", "could not be verified"), ("failed", "could not be sent")] {
            _ = try await URLSession.shared.data(from: server.appendingPathComponent("ground-reports/\(how)"))
            let again = app.buttons["nativeMap.report.retry"]
            if again.exists { again.tap() } else { app.buttons["nativeMap.report.rain"].tap() }
            let said = NSPredicate(format: "label CONTAINS %@", words)
            XCTAssertTrue(app.staticTexts.matching(said).firstMatch.waitForExistence(timeout: 10), "\(how): \(problem.label)")
            screenshot("ground report, \(how)")
        }
        _ = try await URLSession.shared.data(from: server.appendingPathComponent("ground-reports/ok"))
        app.buttons["nativeMap.report.retry"].tap()
        XCTAssertTrue(app.staticTexts["You and the radar agree."].waitForExistence(timeout: 10))
    }

    /// Others' reports as areas with a symbol each; a tap says what was
    /// reported there, and the switch puts them away.
    @MainActor
    func testReportsFromPeopleAreAreasOnTheMap() async throws {
        _ = try await launchForReports()
        let hail = element("nativeMap.reports.hail")
        XCTAssertTrue(hail.waitForExistence(timeout: 15))
        XCTAssertTrue(hail.label.contains("Hail, 2 cm, Reports: 3"), hail.label)
        screenshot("reports from people")
        hail.tap()
        XCTAssertTrue(element("nativeMap.report.said.hail").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.report.said.rain").label.contains("Reports: 2"))
        assertOverTheTray("nativeMap.report.card")
        screenshot("reports from people, an area's card")
        // One panel in the dock at a time.
        element("nativeMap.report").tap()
        XCTAssertTrue(app.buttons["nativeMap.report.rain"].waitForExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.report.said.hail").exists)
        element("nativeMap.flashBang").tap()
        XCTAssertTrue(app.buttons["nativeMap.report.rain"].waitForNonExistence(timeout: 5))
        element("nativeMap.flashBang").tap()

        openLayers()
        let toggle = app.switches["nativeMap.layers.reports"].firstMatch
        for _ in 0 ..< 4 where !toggle.isHittable { element("nativeMap.layers").swipeUp() }
        toggle.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(toggle) { $0 == "0" })
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(hail.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.report").exists, "Reporting stays")
    }

    /// Neither in production, nor in a past window.
    @MainActor
    func testGroundReportsAreLiveAndExperimentalOnly() async throws {
        let server = try await launchForReports(production: true)
        XCTAssertFalse(element("nativeMap.report").exists)
        XCTAssertFalse(element("nativeMap.reports.hail").exists)
        openLayers()
        XCTAssertFalse(app.switches["nativeMap.layers.reports"].exists)
        let asked = try await reportRequests(server, "GET")
        XCTAssertEqual(asked.count, 0, "Not even asked for")
        _ = try await launchForReports(link: "?\(Self.pinnedWindow)&latLonZ=48.14,11.58,9")
        XCTAssertFalse(element("nativeMap.report").exists)
        XCTAssertFalse(element("nativeMap.reports.hail").exists)
        XCTAssertTrue(element("nativeMap.flashBang").exists)
    }

    /// Back to Production with an area's card or the panel open: the areas,
    /// the button and what was open go, and nothing more is asked for.
    @MainActor
    func testGroundReportsGoWithTheMode() async throws {
        let server = try await launchForReports()
        let hail = element("nativeMap.reports.hail"), button = element("nativeMap.report")
        let card = element("nativeMap.report.card"), rain = app.buttons["nativeMap.report.rain"]
        XCTAssertTrue(hail.waitForExistence(timeout: 15))
        hail.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        selectMode("Production")
        for (name, part) in [("area", hail), ("card", card), ("button", button)] {
            XCTAssertTrue(part.waitForNonExistence(timeout: 10), "The \(name) is gone")
        }
        let before = try await reportRequests(server, "GET").count
        // Longer than the layer waits before it asks again on coming back.
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(3))
        app.activate()
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(hail.exists)
        let after = try await reportRequests(server, "GET").count
        XCTAssertEqual(after, before, "Not asked for in Production")

        selectMode("Experimental Features")
        XCTAssertTrue(hail.waitForExistence(timeout: 15))
        XCTAssertFalse(card.exists)
        button.tap()
        XCTAssertTrue(rain.waitForExistence(timeout: 5))
        selectMode("Production")
        XCTAssertTrue(rain.waitForNonExistence(timeout: 10), "The panel is gone")
        XCTAssertFalse(button.exists)
        XCTAssertFalse(hail.exists)
        screenshot("ground reports, gone in production")
    }

    /// A backend with ground reports switched off answers 404: the map has no
    /// areas and works on, and an answer given says it was not sent.
    @MainActor
    func testABackendWithoutGroundReports() async throws {
        let server = try await launchForReports(answering: "absent")
        let button = element("nativeMap.report")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        let asked = try await reportRequests(server, "GET").count
        XCTAssertGreaterThan(asked, 0)
        XCTAssertFalse(element("nativeMap.reports.hail").exists)
        button.tap()
        app.buttons["nativeMap.report.rain"].tap()
        let said = NSPredicate(format: "label CONTAINS %@", "could not be sent")
        XCTAssertTrue(app.staticTexts.matching(said).firstMatch.waitForExistence(timeout: 10))
        screenshot("ground report, a backend without them")
        button.tap()
        XCTAssertTrue(app.buttons["nativeMap.report.retry"].waitForNonExistence(timeout: 5))
        _ = try await URLSession.shared.data(from: server.appendingPathComponent("ground-reports/ok"))
    }

    func testFlashToBangCountsTheThunder() {
        app.launchEnvironment["MC_USER_LOCATION"] = "48.14,11.58"
        launch(link: "?latLonZ=48.14,11.58,9")
        waitForSeries()
        let button = element("nativeMap.flashBang")
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        let target = element("nativeMap.flashBang.target")
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertEqual(target.label, "Flash")
        target.tap()
        XCTAssertEqual(target.label, "Thunder?")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        screenshot("flash to bang, counting")
        target.tap()
        // About a kilometre for three seconds, and inside striking range.
        let result = element("nativeMap.flashBang.result")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'About ' AND label ENDSWITH ' km away'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Lightning can reach you here: get indoors now."].firstMatch.exists)
        XCTAssertEqual(target.label, "Flash")
        screenshot("flash to bang, counted")
        button.tap()
        XCTAssertTrue(element("nativeMap.flashBang.panel").waitForNonExistence(timeout: 5))
    }

    func testFlashToBangMatchesAStrike() {
        app.launchEnvironment["MC_USER_LOCATION"] = "48.14,11.58"
        // A strike 2 km west, half a second before the flash, in the feed 2 s later.
        app.launchEnvironment["MC_FLASH_BANG_STRIKE"] = "2000,270"
        launch(link: "?latLonZ=48.14,11.58,10")
        waitForSeries()
        element("nativeMap.flashBang").tap()
        let target = element("nativeMap.flashBang.target")
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        // 2 km is 5.8 s of sound; the taps take a little of it.
        RunLoop.current.run(until: Date().addingTimeInterval(5.5))
        target.tap()
        XCTAssertTrue(element("nativeMap.flashBang.ring").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2.0 km W"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["270°"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Strike at ' AND label ENDSWITH ', close match'")).firstMatch.exists)
        screenshot("flash to bang, matched")
        element("nativeMap.flashBang.show").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        screenshot("flash to bang, matched strike in view")
        // A new flash puts the old strike away.
        target.tap()
        XCTAssertTrue(element("nativeMap.flashBang.ring").waitForNonExistence(timeout: 5))
    }

    /// On staging: flash to bang is an experimental feature, which production hides.
    func testFlashToBangOnTheLightningMap() {
        app.launchEnvironment["MC_USER_LOCATION"] = "44.0,3.5"
        launch(link: "?latLonZ=44,3.5,8")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.lightning").tap()
        XCTAssertTrue(element("nativeMap.lightningChart").waitForExistence(timeout: 10))
        element("nativeMap.flashBang").tap()
        XCTAssertTrue(element("nativeMap.flashBang.panel").waitForExistence(timeout: 5))
        screenshot("flash to bang on the lightning map")
        element("nativeMap.flashBang.target").tap()
        RunLoop.current.run(until: Date().addingTimeInterval(9))
        element("nativeMap.flashBang.target").tap()
        XCTAssertTrue(element("nativeMap.flashBang.result").waitForExistence(timeout: 5))
        // The search runs 20 s past the thunder; a live strike may match.
        RunLoop.current.run(until: Date().addingTimeInterval(22))
        screenshot("flash to bang on the lightning map, searched")
    }

    func testLightningHistogramHidesAndATapBringsItBack() {
        launch(link: "?latLonZ=44,3.5,6")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.lightning").tap()
        let chart = element("nativeMap.lightningChart")
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        chart.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(chart.waitForNonExistence(timeout: 5))
        // A tap on the map, as in core.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
    }

    /// The clouds map: by kind until the heights are picked, each with its
    /// legend, and among the maps in the layer switcher.
    func testCloudsMapIsColouredByKindOrHeight() {
        launch(link: "?latLonZ=48.5,10.0,4.5&layer=clouds")
        let tray = element("nativeMap.otherTray")
        XCTAssertTrue(tray.waitForExistence(timeout: 20), "The clouds map")
        XCTAssertTrue(element("nativeMap.clouds.typeLegend").waitForExistence(timeout: 5), "Coloured by kind first")
        XCTAssertTrue(element("nativeMap.lastUpdated").waitForExistence(timeout: 30), "A picture has landed")
        screenshot("clouds by type")
        tray.buttons["Height"].firstMatch.tap()
        let heights = element("nativeMap.columnLegend")
        XCTAssertTrue(heights.waitForExistence(timeout: 5), "The heights' legend")
        XCTAssertTrue(heights.label.contains("16 km"), "Said: \(heights.label)")
        XCTAssertFalse(element("nativeMap.clouds.typeLegend").exists)
        screenshot("clouds by height")
        // Among the maps in the layer switcher, and chosen there.
        openLayers()
        XCTAssertTrue(element("nativeMap.layers.map.clouds").waitForExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.layers.map.clouds").isSelected)
    }

    func testPrecipitationTypesMapSaysHowOld() {
        launch()
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.precipTypes").tap()
        XCTAssertTrue(element("nativeMap.otherTray").waitForExistence(timeout: 10))
        XCTAssertTrue(element("nativeMap.lastUpdated").waitForExistence(timeout: 20))
        screenshot("precipitation types")
    }

    /// The lightning, precipitation types and clouds maps: each with its legend, no
    /// point menu (core's is the radar's), and the layer switcher goes back
    /// to the radar and its player.
    func testOtherMapsKeepTheirLegendAndGoBackToTheRadar() {
        for (layer, legend) in [("lightning", "Minutes"), ("precipTypes", "Rain"), ("clouds", "Veil")] {
            launch(link: "?latLonZ=48.14,11.58,7&layer=\(layer)")
            let tray = element("nativeMap.otherTray")
            XCTAssertTrue(tray.waitForExistence(timeout: 20), layer)
            XCTAssertTrue(tray.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", legend)).firstMatch.waitForExistence(timeout: 5),
                          "\(layer)'s legend")
            hold(0.5, 0.4)
            XCTAssertFalse(element("nativeMap.point.menu").waitForExistence(timeout: 3), "\(layer): no point menu")
            XCTAssertTrue(tray.exists, "\(layer): still its map")
            openLayers()
            element("nativeMap.layers.map.radar").tap()
            if element("nativeMap.layers.close").exists { element("nativeMap.layers.close").tap() }
            XCTAssertTrue(tray.waitForNonExistence(timeout: 10), "\(layer): back to the radar")
            XCTAssertTrue(playButton.waitForExistence(timeout: 10))
            app.terminate()
        }
    }

    func testThreeDMapAndItsModes() {
        launch(link: "?latLonZ=44,3.5,7")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.cells3d").tap()
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 10))
        let shells = element("nativeMap.3d.mode.shells")
        XCTAssertTrue(shells.waitForExistence(timeout: 5))
        shells.tap()
        XCTAssertTrue(shells.isSelected)
        element("nativeMap.3d.mode.peel").tap()
        XCTAssertTrue(element("nativeMap.3d.slider").waitForExistence(timeout: 5))
        sleep(5)
        screenshot("3D map")
        // Back to the flat map.
        openLayers()
        element("nativeMap.layers.map.radar").tap()
        XCTAssertTrue(element("nativeMap.3d").waitForNonExistence(timeout: 10))
        XCTAssertTrue(playButton.waitForExistence(timeout: 5))
    }

    /// meteoair's tile brings its page up over the map, in the app's web
    /// view, and the page's way back leads to the native map again.
    func testMeteoairOpensOverTheMapAndGoesBack() {
        launch(link: "?latLonZ=48.14,11.58,7")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.meteoair").tap()
        let back = app.webViews.links["Back to meteocool"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 40), "meteoair's page")
        XCTAssertFalse(playButton.exists, "The map is out of reach under it")
        screenshot("meteoair")
        back.tap()
        XCTAssertTrue(playButton.waitForExistence(timeout: 15), "Back on the native map")
        XCTAssertTrue(app.buttons["map.layers"].isHittable, "With the app's buttons")
        XCTAssertFalse(back.exists)
    }

    /// How the storms are drawn (core's `StylePicker`): the cloud, until the
    /// glow is picked beside the scan's picker; the layer switcher's group
    /// says the same and picks it too. Kept across launches.
    func testThreeDStyleIsPickedOnTheMapAndKept() {
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d&pitch=50")
        let style = element("nativeMap.3d.style")
        XCTAssertTrue(style.waitForExistence(timeout: 20))
        XCTAssertEqual(style.label, "Storm style: Cloud")
        sleep(5)
        screenshot("3D storms as a cloud")
        style.tap()
        let glow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Glow'")).firstMatch
        XCTAssertTrue(glow.waitForExistence(timeout: 5), "The menu names each style")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cloud'")).firstMatch.exists)
        // Shells are Studio's style; the map's view mode of that name is another button.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shells' AND NOT (identifier BEGINSWITH 'nativeMap.3d.mode.')")).firstMatch.exists,
                       "Not on the map")
        glow.tap()
        XCTAssertTrue(waitForValue(style, timeout: 5) { _ in style.label == "Storm style: Glow" }, style.label)
        sleep(4)
        screenshot("3D storms as glow")
        openLayers()
        let glowRow = element("nativeMap.layers.style.glow")
        for _ in 0 ..< 4 where !glowRow.isHittable { element("nativeMap.layers").swipeUp() }
        XCTAssertTrue(glowRow.isSelected, "Settings has the map's style")
        XCTAssertFalse(element("nativeMap.layers.style.cloud").isSelected)
        element("nativeMap.layers.close").tap()
        // Kept for the next visit.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        XCTAssertTrue(style.waitForExistence(timeout: 20))
        XCTAssertEqual(style.label, "Storm style: Glow")
        // The switcher's group picks it back.
        openLayers()
        let cloudRow = element("nativeMap.layers.style.cloud")
        for _ in 0 ..< 4 where !cloudRow.isHittable { element("nativeMap.layers").swipeUp() }
        cloudRow.tap()
        XCTAssertTrue(cloudRow.isSelected)
        element("nativeMap.layers.close").tap()
        XCTAssertEqual(style.label, "Storm style: Cloud")
    }

    /// A link's `style=` is for the visit; core's shells, off its map, are not taken.
    func testLinkedStyleHoldsForTheVisitOnly() {
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d&style=glow")
        let style = element("nativeMap.3d.style")
        XCTAssertTrue(style.waitForExistence(timeout: 20))
        XCTAssertEqual(style.label, "Storm style: Glow", "As linked")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launchEnvironment["MC_NATIVE_MAP_LINK"] = "?latLonZ=44,3.5,7&layer=cells3d&style=shells"
        app.launch()
        XCTAssertTrue(style.waitForExistence(timeout: 20))
        XCTAssertEqual(style.label, "Storm style: Cloud", "The reader's own; the link's shells are not on the map")
    }

    /// The satellite basemap (core's `layers/satellite.ts`): offered in
    /// Settings with the others, and Apple's imagery under the radar and
    /// under the 3D map's storms.
    func testSatelliteBasemapUnderBothMaps() {
        launch(link: "?latLonZ=44,3.5,7")
        waitForSeries()
        app.buttons["map.settings"].tap()
        let row = app.staticTexts["Base Map Layer"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0 ..< 6 where !row.isHittable { app.tables.firstMatch.swipeUp() }
        row.tap()
        let matchSystem = app.switches["Match System"]
        XCTAssertTrue(matchSystem.waitForExistence(timeout: 5))
        if matchSystem.value as? String == "1" { matchSystem.tap() }
        let table = app.tables["settings.options"]
        let satellite = table.staticTexts["Satellite"]
        for _ in 0 ..< 4 where !satellite.isHittable { table.swipeUp() }
        satellite.tap()
        XCTAssertTrue(table.cells.containing(.staticText, identifier: "Satellite").firstMatch.isSelected)
        app.buttons["picker.save"].tap()
        XCTAssertTrue(app.staticTexts["Satellite"].waitForExistence(timeout: 5), "Settings names it")
        app.buttons["Done"].firstMatch.tap()
        waitForSeries()
        sleep(4)
        screenshot("satellite basemap")
        openLayers()
        element("nativeMap.layers.map.cells3d").tap()
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 10))
        sleep(10)
        screenshot("satellite under the 3D map")
    }

    func testThreeDEveryModeItsSliderNorthAndDetails() throws {
        let core = try XCTUnwrap(pinnedCores().first, "Staging lists the pinned window's storm cores")
        launch(link: "?latLonZ=\(core.lat),\(core.lon),7&layer=cells3d", pinned: true)
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        // Every way to look into the storms, in the tray's order; the ones
        // with a slider show it and move with it.
        let slid: Set<String> = ["peel", "slice", "turn", "floor"]
        for mode in ["live", "peel", "shells", "slice", "turn", "shaft", "tops", "floor"] {
            let button = app.buttons["nativeMap.3d.mode.\(mode)"].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5), mode)
            for _ in 0 ..< 3 where !button.isHittable { app.scrollViews.containing(.button, identifier: "nativeMap.3d.mode.live").firstMatch.swipeLeft() }
            button.tap()
            XCTAssertTrue(button.isSelected, mode)
            let slider = app.sliders["nativeMap.3d.slider"].firstMatch
            if slid.contains(mode) {
                XCTAssertTrue(slider.waitForExistence(timeout: 5), mode)
                let before = slider.value as? String
                slider.adjust(toNormalizedSliderPosition: 0.9)
                XCTAssertNotEqual(slider.value as? String, before, "\(mode) slider moves")
            } else {
                XCTAssertFalse(slider.exists, mode)
            }
        }
        screenshot("3D floor")
        app.scrollViews.containing(.button, identifier: "nativeMap.3d.mode.live").firstMatch.swipeRight()
        // North up and looking straight down, then a storm picked by its
        // label and its details opened.
        element("nativeMap.3d.north").tap()
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("0,0,") }, "North up, straight down: \(canvas.value as? String ?? "")")
        let labels = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ar.storm.'"))
        XCTAssertTrue(labels.firstMatch.waitForExistence(timeout: 30), "Labelled storms")
        let screen = app.windows.firstMatch.frame
        let label = try XCTUnwrap((0 ..< labels.count).map { labels.element(boundBy: $0) }.first { label in
            label.isHittable && label.frame.midY > screen.height * 0.2 && label.frame.midY < screen.height * 0.7
        }, "A label in view")
        label.tap()
        let details = element("nativeMap.3d.details")
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 20))
        element("nativeMap.storm.close").tap()
        // Closed: the storm is let go of on the map too.
        XCTAssertTrue(details.waitForNonExistence(timeout: 5))
    }

    func testEveryLayerSwitchTurnsOffAndOn() {
        launch(link: "?latLonZ=44,3.5,7")
        waitForSeries()
        openLayers()
        // The stations and the mesocyclones switch only from the map.
        XCTAssertFalse(app.switches["nativeMap.layers.stations"].exists)
        XCTAssertFalse(app.switches["nativeMap.layers.mesocyclones"].exists)
        // Nor the lightning, which the storm key switches.
        XCTAssertFalse(app.switches["nativeMap.layers.lightning"].exists)
        for layer in ["storms", "sites", "motion", "reports", "fromStart", "cells3d", "terrain3d"] {
            let toggle = app.switches["nativeMap.layers.\(layer)"].firstMatch
            for _ in 0 ..< 4 where !toggle.isHittable { element("nativeMap.layers").swipeUp() }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), layer)
            let before = toggle.value as? String
            // Each tap once the sheet has settled from the last: a layer
            // turning on or off redraws it.
            toggle.switches.firstMatch.tap()
            XCTAssertTrue(waitForValue(toggle, timeout: 20) { $0 != before }, "\(layer) switches")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            toggle.switches.firstMatch.tap()
            XCTAssertTrue(waitForValue(toggle, timeout: 20) { $0 == before }, "\(layer) switches back")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(element("nativeMap.layers").waitForNonExistence(timeout: 5))
        XCTAssertTrue(map.exists)
    }

    func testRadarColorMapRepaintsBothMaps() {
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d")
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        app.buttons["map.settings"].tap()
        let row = app.staticTexts["Radar Color Map"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let homeyer = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Homeyer'")).firstMatch
        XCTAssertTrue(homeyer.waitForExistence(timeout: 5))
        homeyer.tap()
        // Confirmed, and settings closed: the 3D map and the flat one still up.
        app.navigationBars.buttons.element(boundBy: app.navigationBars.buttons.count - 1).tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 10))
        sleep(3)
        screenshot("3D in Homeyer")
        openLayers()
        element("nativeMap.layers.map.radar").tap()
        XCTAssertTrue(element("nativeMap.3d").waitForNonExistence(timeout: 10))
        XCTAssertTrue(playButton.waitForExistence(timeout: 5))
    }

    func testThreeDScanPickerAndGuide() {
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d")
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        // The guide: what the marks mean, how to move.
        element("nativeMap.3d.guideButton").tap()
        XCTAssertTrue(element("nativeMap.3d.guide").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Storm clouds"].exists)
        XCTAssertTrue(app.staticTexts["Cut open"].exists)
        // KONRAD3D's cells are off until turned on: nothing of theirs to explain.
        XCTAssertFalse(element("nativeMap.3d.guide.cells").exists)
        element("nativeMap.3d.guide.close").tap()
        XCTAssertTrue(element("nativeMap.3d.guide").waitForNonExistence(timeout: 5))
        // An earlier scan: shown with its time, or a note that it has nothing.
        let picker = element("nativeMap.3d.scan")
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        XCTAssertEqual(picker.label, "Storms: latest scan")
        picker.tap()
        // "Latest" with the newest scan's time, each earlier one with how far behind it is.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label MATCHES '^Latest.*[0-9]{2}:[0-9]{2}'")).firstMatch.waitForExistence(timeout: 5))
        let earlier = app.buttons.matching(NSPredicate(format: "label MATCHES '^[0-9]{2}:[0-9]{2}.*-[0-9]+[hm].*'")).element(boundBy: 2)
        XCTAssertTrue(earlier.waitForExistence(timeout: 5))
        let picked = String(earlier.label.prefix(5))
        earlier.tap()
        let note = element("nativeMap.3d.scanNote")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            picker.label.hasSuffix("not live") || note.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 60), .completed)
        screenshot("3D earlier scan")
        // The flat map's way back to now is not the 3D map's.
        XCTAssertFalse(element("nativeMap.backToNow").exists)
        // Back to the newest; the one shown is checked in the menu.
        picker.tap()
        screenshot("3D scan menu")
        if picker.label.hasSuffix("not live") {
            // Any row of that time, checked: the menu's face says the time
            // too (the rows may have moved on a scan since the tap).
            let shown = picker.label.range(of: #"\d{2}:\d{2}"#, options: .regularExpression).map { String(picker.label[$0]) } ?? picked
            let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", shown))
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
            let checked = rows.matching(NSPredicate(format: "selected == true")).firstMatch
            XCTAssertTrue(checked.waitForExistence(timeout: 15),
                          "The scan on the map is checked: \(rows.allElementsBoundByIndex.map { "\($0.label) \($0.isSelected)" }), \(picker.label)")
        }
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Latest'")).firstMatch.tap()
        expectation(for: NSPredicate(format: "label == 'Storms: latest scan'"), evaluatedWith: picker)
        waitForExpectations(timeout: 10)
    }

    /// A 3D link's `t` is its earlier scan; a `compare` link opens the model
    /// comparison for that point.
    func testLinkedEarlierScanAndComparison() {
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmm'Z'"
        let earlier = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 300).rounded(.down) * 300 - 30 * 60)
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d&t=\(utc.string(from: earlier))")
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        let picker = element("nativeMap.3d.scan")
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        let note = element("nativeMap.3d.scanNote")
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            picker.label.hasSuffix("not live") || note.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 60), .completed, "The link's scan: \(picker.label)")
        screenshot("linked 3D scan")
        app.terminate()
        launch(link: "?latLonZ=48.14,11.58,8&compare=48.14,11.58")
        XCTAssertTrue(element("nativeMap.compare").waitForExistence(timeout: 30), "The model comparison")
        element("nativeMap.compare.close").tap()
        XCTAssertTrue(element("nativeMap.compare").waitForNonExistence(timeout: 5))
    }

    /// A tap on a storm in 3D opens its panel at once, as a click does in core.
    func testThreeDTapOnAStormOpensIt() throws {
        let details = element("nativeMap.storm.details")
        let opened = try onPinnedCore { core -> Bool? in
            launch(link: "?latLonZ=\(core.lat),\(core.lon),9&layer=cells3d&pitch=0", pinned: true)
            let canvas = element("nativeMap.3d.canvas")
            XCTAssertTrue(canvas.waitForExistence(timeout: 20))
            let labels = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ar.storm.'"))
            XCTAssertTrue(labels.firstMatch.waitForExistence(timeout: 30), "Storms drawn")
            // Looking straight down on the strongest core: it is under the
            // middle of the screen, a little beside its label.
            let spots = [CGVector(dx: 0.5, dy: 0.42), CGVector(dx: 0.5, dy: 0.48), CGVector(dx: 0.45, dy: 0.45), CGVector(dx: 0.55, dy: 0.45)]
            for spot in spots where !details.exists {
                canvas.coordinate(withNormalizedOffset: spot).tap()
                _ = details.waitForExistence(timeout: 6)
            }
            return details.exists ? true : nil
        }
        XCTAssertEqual(opened, true, "The storm's panel")
        screenshot("3D storm tapped")
        element("nativeMap.storm.close").tap()
        XCTAssertTrue(details.waitForNonExistence(timeout: 5))
    }

    func testThreeDMapPansAndTurnsUnderTheFinger() {
        // Over open ground, north of southern France's storms (the tags have their
        // own test).
        launch(link: "?latLonZ=47.5,-0.5,7&layer=cells3d&pitch=40&bearing=0")
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("40,0,") })
        func centre() -> (Double, Double) {
            let parts = (canvas.value as? String ?? "").split(separator: ",").compactMap { Double($0) }
            return parts.count >= 4 ? (parts[2], parts[3]) : (0, 0)
        }
        // A drag to the left moves the ground with it: the view goes east.
        let before = centre()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)))
        XCTAssertTrue(waitForValue(canvas) { _ in centre().1 > before.1 + 0.05 }, "Panned east: \(canvas.value ?? "")")
        // Two fingers turn it; a quick synthesized turn can go unrecognised
        // under load, so a slower one, a few times at most.
        for _ in 0 ..< 3 where (canvas.value as? String ?? "").hasPrefix("40,0,") {
            canvas.rotate(1.4, withVelocity: 0.4)
            _ = waitForValue(canvas, timeout: 3) { !$0.hasPrefix("40,0,") }
        }
        XCTAssertFalse((canvas.value as? String ?? "").hasPrefix("40,0,"), "Turned: \(canvas.value ?? "")")
    }

    /// A drag or a turn that starts on a storm's tag moves the map; only a
    /// tap picks the storm.
    func testThreeDMapMovesUnderAStormTag() throws {
        let canvas = element("nativeMap.3d.canvas")
        let labels = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'ar.storm.'"))
        // The tags settle as the storms load, nearest first: waited for.
        // `margin` keeps one clear of the controls; the drag below carries its
        // tag towards the edge, so the steps after it take one nearer it.
        func tagNearTheMiddle(margin: CGFloat = 0.2) -> XCUIElement? {
            let screen = app.windows.firstMatch.frame
            var tag: XCUIElement?
            for _ in 0 ..< 15 where tag == nil {
                tag = (0 ..< labels.count).map { labels.element(boundBy: $0) }.first { label in
                    label.isHittable && label.frame.midY > screen.height * 0.2 && label.frame.midY < screen.height * 0.7
                        && label.frame.midX > screen.width * margin && label.frame.midX < screen.width * (1 - margin)
                }
                if tag == nil { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            }
            return tag
        }
        func tagInView() throws -> XCUIElement { try XCTUnwrap(tagNearTheMiddle(margin: 0.08), "A tag in view") }
        _ = try XCTUnwrap(onPinnedCore { core -> XCUIElement? in
            launch(link: "?latLonZ=\(core.lat),\(core.lon),8&layer=cells3d&pitch=40&bearing=0", pinned: true)
            XCTAssertTrue(canvas.waitForExistence(timeout: 20))
            XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("40,0,") })
            XCTAssertTrue(labels.firstMatch.waitForExistence(timeout: 30), "Labelled storms")
            return tagNearTheMiddle()
        }, "A tag near the middle")
        func centre() -> (Double, Double) {
            let parts = (canvas.value as? String ?? "").split(separator: ",").compactMap { Double($0) }
            return parts.count >= 4 ? (parts[2], parts[3]) : (0, 0)
        }
        let details = element("nativeMap.3d.details")
        // Dragged from the tag to the left: the view goes east, nothing opens.
        let before = centre()
        let screen = app.windows.firstMatch.frame
        let tag = try XCTUnwrap(tagNearTheMiddle(), "A tag near the middle")
        tag.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: tag.frame.midY / screen.height)))
        XCTAssertTrue(waitForValue(canvas) { _ in centre().1 > before.1 + 0.05 }, "Panned east: \(canvas.value ?? "")")
        XCTAssertFalse(details.waitForExistence(timeout: 2), "A drag picks no storm")
        XCTAssertFalse(element("nativeMap.storm.details").exists)
        // Two fingers on a tag turn the map.
        for _ in 0 ..< 3 where (canvas.value as? String ?? "").hasPrefix("40,0,") {
            try tagInView().rotate(1.4, withVelocity: 0.4)
            _ = waitForValue(canvas, timeout: 3) { !$0.hasPrefix("40,0,") }
        }
        XCTAssertFalse((canvas.value as? String ?? "").hasPrefix("40,0,"), "Turned: \(canvas.value ?? "")")
        XCTAssertFalse(details.exists, "A turn picks no storm")
        // A tap on a tag still picks its storm.
        try tagInView().tap()
        XCTAssertTrue(details.waitForExistence(timeout: 5), "A tap picks the storm")
    }

    /// Tilting takes two fingers moving together, which a test cannot do;
    /// the button beside the compass is its onscreen alternative.
    func testThreeDTiltButtonTiltsAndFlattens() {
        launch(link: "?latLonZ=47.5,-0.5,7&layer=cells3d&pitch=0&bearing=30")
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("0,30,") })
        let tilt = element("nativeMap.3d.tilt")
        XCTAssertTrue(tilt.waitForExistence(timeout: 5))
        XCTAssertEqual(tilt.label, "Tilt")
        tilt.tap()
        // Tilted, still facing the same way.
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("55,30,") }, "Tilted: \(canvas.value ?? "")")
        XCTAssertTrue(waitForLabel(tilt) { $0 == "Look Straight Down" }, tilt.label)
        screenshot("3D tilted by its button")
        tilt.tap()
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("0,30,") }, "Straight down: \(canvas.value ?? "")")
        XCTAssertTrue(waitForLabel(tilt) { $0 == "Tilt" }, tilt.label)
    }

    func testThreeDMapSaysWhenItHasNoStorms() {
        // The data service out of reach: the 3D map says so instead of
        // showing an empty sky.
        app.launchEnvironment["MC_TEST_API_URL"] = "http://127.0.0.1:9"
        launch(link: "?latLonZ=48.14,11.58,8&layer=cells3d")
        XCTAssertTrue(element("nativeMap.3d.canvas").waitForExistence(timeout: 20))
        let status = element("nativeMap.3d.status")
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        XCTAssertTrue(waitForLabel(status, timeout: 30) { $0.contains("Storms unavailable") }, "Said: \(status.label)")
        screenshot("3D storms unavailable")
    }

    /// Not a check: the layer switcher's pictures (the `LayerPreview` images
    /// in the asset catalogue), the pinned window's strongest storm on each map. On
    /// request, on the iPad: `TEST_RUNNER_CAPTURE_LAYER_PREVIEWS=1` (or a
    /// list of layers) `TEST_RUNNER_SHOT_DIR=…`.
    func testCaptureLayerPreviews() throws {
        guard let wanted = ProcessInfo.processInfo.environment["CAPTURE_LAYER_PREVIEWS"] else { throw XCTSkip("Captured on request") }
        let core = try XCTUnwrap(pinnedCores().first, "Staging lists the pinned window's storm cores")
        let here = "\(core.lat),\(core.lon)"
        // The pinned window's storms; the types of precipitation are live
        // only, over central Europe.
        let maps = [("radar", "?latLonZ=\(here),8", true), ("cells3d", "?latLonZ=\(here),8&pitch=55&bearing=-25", true),
                    ("precipTypes", "?latLonZ=54.9,11.2,7.5", false), ("lightning", "?latLonZ=\(here),8.5", true),
                    ("clouds", "?latLonZ=45.5,8.5,5.5", false)]
        for (layer, link, pinned) in maps where wanted == "1" || wanted.split(separator: ",").contains(Substring(layer)) {
            launch(link: link + "&layer=\(layer)", pinned: pinned)
            RunLoop.current.run(until: Date().addingTimeInterval(15))
            screenshot("layer \(layer)")
            app.terminate()
        }
    }

    /// The ground under the storms, close in and tilted, for a look at how sharp it is.
    func testThreeDGroundCloseIn() {
        launch(link: "?latLonZ=43.6,3.9,9&layer=cells3d&pitch=60&bearing=20")
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("60,20") })
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        screenshot("3D ground")
    }

    func testThreeDLinkOpensTheThreeDMap() {
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d&pitch=30&bearing=-135")
        XCTAssertTrue(element("nativeMap.3d").waitForExistence(timeout: 20))
        XCTAssertTrue(element("nativeMap.3d.north").exists)
        // Opened by a link, not a detour: nothing to go back to.
        XCTAssertFalse(app.buttons["nativeMap.3d.back"].exists)
        // Tilted and turned as the link says.
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("30,-135") }, "The link's camera: \(canvas.value as? String ?? "")")
    }

    func testStormAndPointShareTheirLinks() {
        // A storm's share disc in its panel.
        let code = "2026102012009999999999"
        app.launchEnvironment["MC_CELL_FIXTURE"] = Self.cellFixture(code: code)
        launch(link: "?latLonZ=48.14,11.56,9&cell=\(code)")
        XCTAssertTrue(element("nativeMap.storm.details").waitForExistence(timeout: 30))
        element("nativeMap.storm.share").tap()
        let sheet = app.otherElements.matching(NSPredicate(format: "identifier IN %@", ["map.share", "ActivityListView"])).firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The storm's share sheet")
        screenshot("storm share")
        // Put away as a sheet is, by pulling it down: from its header on
        // iOS 18, where it sits lower than on iOS 26.
        let window = app.windows.firstMatch, header = app.buttons["header.closeButton"]
        let edge = header.exists ? min(0.9, header.frame.midY / window.frame.height) : 0.45
        let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge))
        top.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.0)))
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        element("nativeMap.storm.close").tap()
        // A place's, from the hold menu, once the storm's panel has gone.
        XCTAssertTrue(element("nativeMap.storm.details").waitForNonExistence(timeout: 5))
        hold(0.5, 0.3)
        let share = element("nativeMap.point.share")
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The place's share sheet")
        screenshot("point share")
    }

    func testLocateButtonCentresOnTheUser() {
        // Berlin, held whatever the simulator's own position is.
        app.resetAuthorizationStatus(for: .location)
        app.launchEnvironment["MC_USER_LOCATION"] = "52.520,13.405"
        // And the simulator's own, so Core Location has a fix to deliver; a
        // phone has a real one, and the held position stands in for it.
        #if targetEnvironment(simulator)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 52.520, longitude: 13.405))
        #endif
        // The system's question, answered when it comes up.
        addUIInterruptionMonitor(withDescription: "Location") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        launch(link: "?latLonZ=48.14,11.58,8")
        waitForSeries()
        let view = element("nativeMap.view")
        XCTAssertTrue(view.waitForExistence(timeout: 10))
        app.buttons["map.location"].tap()
        // The monitor runs on the next interaction with the app.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 5) { allow.tap() } else { app.tap() }
        let deadline = Date().addingTimeInterval(20)
        func centre() -> (Double, Double)? {
            let parts = (view.value as? String)?.split(separator: ",").compactMap { Double($0) } ?? []
            return parts.count >= 2 ? (parts[0], parts[1]) : nil
        }
        while Date() < deadline, !(centre().map { abs($0.0 - 52.52) < 0.3 && abs($0.1 - 13.405) < 0.3 } ?? false) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let at = centre()
        XCTAssertNotNil(at)
        XCTAssertEqual(at?.0 ?? 0, 52.52, accuracy: 0.3, "Centred on the user, not still on Munich")
        XCTAssertEqual(at?.1 ?? 0, 13.405, accuracy: 0.3)
        screenshot("located")
        // Leaves no permission behind: the tests after it see no position.
        app.resetAuthorizationStatus(for: .location)
    }

    // MARK: - The app around it

    func testLocateButtonFliesTheThreeDMapToTheUser() {
        // Berlin, held, while the 3D map looks at the south of France.
        app.resetAuthorizationStatus(for: .location)
        app.launchEnvironment["MC_USER_LOCATION"] = "52.520,13.405"
        #if targetEnvironment(simulator)
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 52.520, longitude: 13.405))
        #endif
        addUIInterruptionMonitor(withDescription: "Location") { alert in
            for label in ["Allow While Using App", "Allow Once", "Allow"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        launch(link: "?latLonZ=44,3.5,7&layer=cells3d&pitch=40")
        let canvas = element("nativeMap.3d.canvas")
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("40,") }, "The link's tilt: \(canvas.value ?? "")")
        app.buttons["map.location"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 5) { allow.tap() } else { app.tap() }
        // Over the reader, still tilted as it was; their dot on the ground.
        func camera() -> [Double] { (canvas.value as? String)?.split(separator: ",").compactMap { Double($0) } ?? [] }
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !(camera().count >= 4 && abs(camera()[2] - 52.52) < 0.3 && abs(camera()[3] - 13.405) < 0.3) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        let at = camera()
        XCTAssertGreaterThanOrEqual(at.count, 4, "\(canvas.value ?? "")")
        XCTAssertEqual(at.count >= 4 ? at[2] : 0, 52.52, accuracy: 0.3, "Over the user, not still over France")
        XCTAssertEqual(at.count >= 4 ? at[3] : 0, 13.405, accuracy: 0.3)
        XCTAssertEqual(at.first ?? 0, 40, accuracy: 1, "As tilted as before")
        XCTAssertTrue(element("nativeMap.3d.location").waitForExistence(timeout: 10), "The reader's dot")
        screenshot("3D map located")
        app.resetAuthorizationStatus(for: .location)
    }

    func testShareSendsALinkToTheView() {
        launch()
        waitForSeries()
        app.buttons["map.share.button"].tap()
        // The app names its sheet; newer systems show their own list in its place.
        let sheet = app.otherElements.matching(NSPredicate(format: "identifier IN %@", ["map.share", "ActivityListView"])).firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 30))
        // The link's card beside it, a picture of its own: the sheet offers
        // what only a picture can do, among the first actions.
        let picture = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["Save Image", "Assign to Contact"])).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 10), "The card as a picture of its own")
        // Time for the card to come in as the sheet's preview.
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        screenshot("share sheet")
    }

    func testSettingsSwitchBringsTheWebMapBack() {
        launch()
        waitForSeries()
        app.buttons["map.settings"].tap()
        let toggle = app.switches["Native Map (Beta)"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        // The knob itself: on an iPad's form sheet a tap on the row's middle
        // can miss it. Once more if the first tap did not take.
        let knob = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        knob.tap()
        if !waitForValue(toggle, timeout: 3, { $0 == "0" }) { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap() }
        XCTAssertTrue(waitForValue(toggle) { $0 == "0" })
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(map.exists)
    }

    // MARK: - Experimental features and the logo

    /// Picks a mode under Settings, About, Mode, and goes back to the map.
    private func selectMode(_ mode: String, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["map.settings"].tap()
        let row = app.staticTexts["Mode"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0 ..< 6 where !row.isHittable { app.tables.firstMatch.swipeUp() }
        row.tap()
        let option = app.tables["settings.options"].staticTexts[mode]
        XCTAssertTrue(option.waitForExistence(timeout: 5), file: file, line: line)
        option.tap()
        app.buttons["picker.save"].tap()
        XCTAssertTrue(app.staticTexts[mode].waitForExistence(timeout: 5), file: file, line: line)
        app.buttons["Done"].firstMatch.tap()
    }

    /// The logbook, the bell, AR, ground reports and flash to bang only in Experimental Features:
    /// hidden in production, there as soon as the mode is picked, with no
    /// restart, and gone again on the way back. The bell is beside the
    /// logo, the logbook sits under it, and the status pill keeps clear of
    /// both.
    func testExperimentalFeaturesComeAndGoWithTheMode() {
        app.launchEnvironment["MC_USER_LOCATION"] = "48.14,11.58"
        launch(link: "?latLonZ=48.14,11.58,9", production: true)
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let logo = element("map.logo"), bell = app.buttons["map.alerts"], log = app.buttons["map.stormLog"]
        let ar = app.buttons["map.ar"], flash = element("nativeMap.flashBang"), report = element("nativeMap.report"), pill = element("nativeMap.pill")
        XCTAssertTrue(logo.waitForExistence(timeout: 10))
        XCTAssertTrue(pill.waitForExistence(timeout: 15))

        func check(experimental: Bool, file: StaticString = #filePath, line: UInt = #line) {
            for (name, control) in [("logbook", log), ("bell", bell), ("AR", ar), ("flash to bang", flash), ("ground reports", report)] {
                let settled = experimental ? control.waitForExistence(timeout: 10) : control.waitForNonExistence(timeout: 10)
                XCTAssertTrue(settled, "\(name) \(experimental ? "shown" : "hidden")", file: file, line: line)
            }
            if experimental {
                XCTAssertTrue(bell.isHittable, file: file, line: line)
                XCTAssertLessThan(bell.frame.minX - logo.frame.maxX, 20, "The bell beside the logo", file: file, line: line)
                XCTAssertGreaterThan(log.frame.minY, logo.frame.maxY, "The logbook under the logo", file: file, line: line)
                XCTAssertLessThan(log.frame.minX, logo.frame.midX, "The logbook in the logo's column", file: file, line: line)
                XCTAssertGreaterThanOrEqual(report.frame.minY, log.frame.maxY, "The ground report under the logbook", file: file, line: line)
                XCTAssertGreaterThanOrEqual(flash.frame.minY, report.frame.maxY, "Flash to bang under that", file: file, line: line)
                XCTAssertFalse(log.frame.intersects(pill.frame), "The logbook clear of the pill", file: file, line: line)
            }
            XCTAssertGreaterThanOrEqual(pill.frame.minX, (experimental ? bell : logo).frame.maxX, "The pill keeps clear of the row", file: file, line: line)
        }

        check(experimental: false)
        screenshot("production, no experimental features")
        selectMode("Experimental Features")
        check(experimental: true)
        screenshot("experimental features")
        // Off until turned on: the logbook opens the log's opt-in first.
        log.tap()
        XCTAssertTrue(app.staticTexts["Your Area, Not Your Address"].waitForExistence(timeout: 10), "The logbook opens the storm log")
        app.buttons["Not Now"].tap()
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        selectMode("Production")
        check(experimental: false)
    }

    private var confetti: XCUIElement { element("map.confetti") }

    /// One tap on the logo goes back to the radar at once, with no confetti;
    /// three quick ones throw it, over controls that keep working, and it
    /// clears itself away.
    func testLogoGoesBackToTheRadarAndThreeTapsThrowConfetti() {
        launch(link: "?latLonZ=44,3.5,6")
        waitForSeries()
        openLayers()
        element("nativeMap.layers.map.lightning").tap()
        let chart = element("nativeMap.lightningChart")
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        let logo = element("map.logo")
        logo.tap()
        XCTAssertTrue(chart.waitForNonExistence(timeout: 3), "One tap goes back to the radar")
        XCTAssertTrue(playButton.waitForExistence(timeout: 5))
        XCTAssertFalse(confetti.exists, "One tap throws no confetti")

        logo.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        XCTAssertTrue(confetti.waitForExistence(timeout: 3), "Three taps throw confetti")
        XCTAssertEqual(confetti.value as? String, "burst")
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        screenshot("confetti")
        // It takes no touches: the controls under it still work.
        app.buttons["map.settings"].tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5), "Settings opens through the confetti")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(confetti.waitForNonExistence(timeout: 8), "The confetti clears itself away")
    }

    /// Under Reduce Motion the confetti lies still and fades.
    func testLogoConfettiUnderReduceMotion() {
        launch(link: "?latLonZ=48.14,11.58,8", arguments: ["--reduce-motion"])
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let logo = element("map.logo")
        XCTAssertTrue(logo.waitForExistence(timeout: 10))
        logo.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        XCTAssertTrue(confetti.waitForExistence(timeout: 3))
        XCTAssertEqual(confetti.value as? String, "still")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        screenshot("confetti under reduce motion")
        XCTAssertTrue(confetti.waitForNonExistence(timeout: 5), "The still pieces fade away")
    }

    // MARK: - Site mode

    /// The radars' marks, on unless turned off in the layers panel (`layerSites`).
    private func turnOnRadarSites() {
        openLayers()
        let sites = app.switches["nativeMap.layers.sites"].firstMatch
        XCTAssertTrue(sites.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 where !sites.isHittable { element("nativeMap.layers").swipeUp() }
        XCTAssertEqual(sites.value as? String, "1", "On by default")
        element("nativeMap.layers.close").tap()
    }

    /// The tray's menu of what to show (reflectivity, velocity, …).
    private var quantityPicker: XCUIElement { element("nativeMap.site.quantity") }

    /// Whether the tray's menu shows `name` as chosen.
    private func showsQuantity(_ name: String) -> Bool {
        (quantityPicker.value as? String) == name || quantityPicker.label.hasSuffix(name)
    }

    /// Picks `name` from the tray's menu of what to show.
    private func chooseQuantity(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(quantityPicker.waitForExistence(timeout: 10), "What to show", file: file, line: line)
        quantityPicker.tap()
        let option = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", name, "nativeMap.site.quantity")).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), name, file: file, line: line)
        option.tap()
        // The menu gone first: iOS 18 drops a tap while it closes.
        XCTAssertTrue(option.waitForNonExistence(timeout: 5), file: file, line: line)
    }

    /// Opens a radar from its mark, and waits for its sweep to be drawn.
    @discardableResult
    private func openSite(_ code: String, name: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let mark = element("nativeMap.site.\(code)")
        XCTAssertTrue(mark.waitForExistence(timeout: 20), "\(name)'s mark", file: file, line: line)
        mark.tap()
        let tray = element("nativeMap.site")
        if !tray.waitForExistence(timeout: 5) { screenshot("\(code) did not open") }
        XCTAssertTrue(tray.waitForExistence(timeout: 5), "The radar's tray", file: file, line: line)
        XCTAssertEqual(tray.label, "\(name) radar", file: file, line: line)
        let status = element("nativeMap.site.status")
        XCTAssertTrue(status.waitForExistence(timeout: 20), file: file, line: line)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !status.label.hasPrefix("Scanned") { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        XCTAssertTrue(status.label.range(of: #"^Scanned \d\d?:\d\d:\d\d"#, options: .regularExpression) != nil,
                      "Says when it was scanned: \(status.label)", file: file, line: line)
        return tray
    }

    func testRadarMarksAreOnUntilTurnedOff() {
        launch(link: "?latLonZ=50.2,9.2,7.4")
        waitForSeries()
        XCTAssertTrue(element("nativeMap.site.deoft").waitForExistence(timeout: 20), "On by default")
        openLayers()
        let sites = app.switches["nativeMap.layers.sites"].firstMatch
        for _ in 0 ..< 4 where !sites.isHittable { element("nativeMap.layers").swipeUp() }
        sites.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(sites) { $0 == "0" })
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(element("nativeMap.site.deoft").waitForNonExistence(timeout: 6), "Turned off")
    }

    /// A link to a radar opens it, what is drawn of it and its tilt; the map
    /// shares it back.
    func testRadarLinkOpensItsSweep() {
        launch(link: "?radar=deoft&sweep=velocity&tilt=1.5")
        waitForSeries()
        let tray = element("nativeMap.site")
        XCTAssertTrue(tray.waitForExistence(timeout: 20), "The linked radar")
        XCTAssertEqual(tray.label, "Offenthal radar")
        XCTAssertTrue(waitFor(timeout: 10) { self.showsQuantity("Velocity") }, "The linked sweep: \(self.quantityPicker.value ?? "")")
        let tilt = element("nativeMap.site.tilt")
        XCTAssertTrue(waitForValue(tilt) { $0.hasPrefix("1.5° ") }, "The linked tilt: \(tilt.value ?? "")")
        // The radar's reach in view: its mark on screen.
        XCTAssertTrue(element("nativeMap.site.deoft").waitForExistence(timeout: 20))
    }

    func testTheTraysInfoOpensTheRadarsPage() {
        launch(link: "?radar=deoft")
        waitForSeries()
        let about = element("nativeMap.site.info")
        XCTAssertTrue(about.waitForExistence(timeout: 20), "The open radar's \"i\"")
        XCTAssertEqual(about.label, "About this radar")
        about.tap()
        let page = element("nativeMap.radarInfo")
        XCTAssertTrue(page.waitForExistence(timeout: 10), "The radar's page")
        XCTAssertTrue(app.navigationBars["Offenthal radar"].firstMatch.waitForExistence(timeout: 5))
        // Its photo, from the web map's origin, credited and licensed.
        let photo = element("nativeMap.radarInfo.photo")
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        XCTAssertEqual(photo.label, "The Offenthal radar")
        let credit = element("nativeMap.radarInfo.credit")
        XCTAssertTrue(credit.waitForExistence(timeout: 5))
        XCTAssertTrue(credit.label.hasPrefix("Photo: Stefan Oemisch, "), credit.label)
        // The facts: the operator, the band, and the network's own numbers.
        let facts = element("nativeMap.radarInfo.facts")
        XCTAssertTrue(facts.waitForExistence(timeout: 5))
        // A row is one element at the accessibility sizes, two otherwise,
        // and may be further down there.
        func fact(_ text: String) -> Bool {
            let row = facts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            for _ in 0 ..< 3 where !row.exists { page.swipeUp() }
            return row.exists
        }
        XCTAssertTrue(fact("Operator") && fact("DWD"), "The operator's row")
        XCTAssertTrue(fact("C band · dual polarisation"))
        XCTAssertTrue(fact("246 m above sea level"))
        XCTAssertTrue(element("nativeMap.radarInfo.text").exists)
        screenshot("radar page")
        // The sources and the way on to how every radar works, further down.
        let explain = element("nativeMap.radarInfo.explain")
        if !explain.isHittable { page.swipeUp() }
        let sources = element("nativeMap.radarInfo.sources")
        XCTAssertTrue(sources.waitForExistence(timeout: 5))
        // Named by publisher, ending with where the photo was published.
        XCTAssertTrue(sources.links["DWD"].exists)
        XCTAssertTrue(sources.links["Photo (Wikimedia Commons)"].exists)
        XCTAssertTrue(explain.waitForExistence(timeout: 5))
        // A tap while the page still glides from the swipe only stops it.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        explain.tap()
        if !element("nativeMap.explainer").waitForExistence(timeout: 3), page.exists { explain.tap() }
        XCTAssertTrue(element("nativeMap.explainer").waitForExistence(timeout: 10), "How the radar works")
        XCTAssertFalse(page.exists)
        element("nativeMap.explainer.close").tap()
        // The radar stays open under it.
        XCTAssertTrue(element("nativeMap.site").waitForExistence(timeout: 10))
    }

    func testRadarMarkOpensItsSweepWithItsTiltsAndClosesBackToTheTimeline() {
        launch(link: "?latLonZ=50.2,9.2,7.4")
        waitForSeries()
        turnOnRadarSites()
        let tray = openSite("deoft", name: "Offenthal")
        // The timeline stays, on the steps the radar has a sweep for; the
        // product pill names the radar.
        XCTAssertTrue(timeline.exists)
        XCTAssertTrue(playButton.exists)
        XCTAssertTrue(element("nativeMap.productPill").label.contains("Offenthal"))
        XCTAssertTrue(element("nativeMap.site.deoft").isSelected, "The open radar's mark")
        // Its tilts, each with how high its beam is 100 km out.
        let tilt = element("nativeMap.site.tilt")
        XCTAssertTrue(tilt.waitForExistence(timeout: 5))
        XCTAssertTrue((tilt.value as? String ?? "").hasPrefix("0.5° · "), "The lowest tilt: \(tilt.value ?? "")")
        screenshot("site reflectivity")

        // Velocity is offered, the site publishing it, with its own legend.
        chooseQuantity("Velocity")
        XCTAssertTrue(waitFor(timeout: 5) { self.showsQuantity("Velocity") }, "Velocity: \(self.quantityPicker.value ?? "")")
        XCTAssertTrue(element("nativeMap.site.legend").waitForExistence(timeout: 10))
        XCTAssertFalse(element("nativeMap.legend").exists)
        // DWD's velocity is not dealiased by the server: the tray says so.
        let note = element("nativeMap.site.note")
        XCTAssertTrue(note.waitForExistence(timeout: 15))
        screenshot("site velocity")
        // Another tilt, kept across the change of quantity.
        tilt.tap()
        let tilts = app.buttons.matching(NSPredicate(format: "label MATCHES %@", #"^\d+\.\d° · \d+\.\d km$"#))
        XCTAssertTrue(tilts.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(tilts.count, 5, "DWD scans a volume of tilts")
        tilts.element(boundBy: 1).tap()
        XCTAssertTrue(waitForValue(tilt) { !$0.hasPrefix("0.5° ") }, "Another tilt")
        // The menu gone first: iOS 18 drops a tap while it closes.
        XCTAssertTrue(tilts.firstMatch.waitForNonExistence(timeout: 5))
        // Storm-relative needs a storm to take the motion of.
        chooseQuantity("Storm-relative")
        XCTAssertTrue(waitForLabel(note) { $0.hasPrefix("Select a storm") })
        // Or set by hand: a speed on the stepper, a heading on the dial.
        let motion = element("nativeMap.site.motion")
        XCTAssertTrue(motion.waitForExistence(timeout: 5))
        motion.tap()
        let speed = element("nativeMap.site.motion.speed")
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 { speed.buttons["nativeMap.site.motion.speed-Increment"].tap() }
        XCTAssertTrue(waitForValue(motion) { $0.contains("manual") && $0.contains("20 km/h") }, "Set by hand: \(motion.value ?? "")")
        let dial = element("nativeMap.site.motion.dial")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitForValue(motion) { $0.hasSuffix(" E") }, "Going east: \(motion.value ?? "")")
        XCTAssertTrue(waitForLabel(note) { !$0.hasPrefix("Select a storm") }, "Something to take out now: \(note.label)")
        screenshot("site storm-relative by hand")

        element("nativeMap.site.close").tap()
        XCTAssertTrue(tray.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element("nativeMap.legend").waitForExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.productPill").label.contains("Offenthal"))
    }

    func testHoldInsideAnOpenRadarReadsItsBin() {
        launch(link: "?latLonZ=50.0,8.71,8.6")
        waitForSeries()
        turnOnRadarSites()
        openSite("deoft", name: "Offenthal")
        hold(0.72, 0.42)
        XCTAssertTrue(element("nativeMap.point.menu").waitForExistence(timeout: 5))
        let reading = element("nativeMap.point.siteReading")
        XCTAssertTrue(reading.waitForExistence(timeout: 5), "The menu reads the bin")
        XCTAssertTrue(reading.label.range(of: #"° · \d+\.\d km · beam \d+\.\d km$"#, options: .regularExpression) != nil,
                      "Where the bin is: \(reading.label)")
        screenshot("site reading")
    }

    /// Borkum's sweep reaches 180 km; out at sea 400 km north of it there is
    /// no other radar and seldom a storm.
    func testTapPastAnOpenRadarsReachClosesIt() {
        launch(link: "?latLonZ=53.56413,6.74832,6.4")
        waitForSeries()
        turnOnRadarSites()
        let tray = openSite("deasb", name: "Borkum")
        // In points from the radar's mark, the same distances on every
        // screen: at zoom 6.4 about 0.9 pt a kilometre.
        let mark = element("nativeMap.site.deasb")
        let radar = mark.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Inside its reach, some 65 km east: still open, even where the tap
        // lands on a live storm and its panel puts the tray away.
        radar.withOffset(CGVector(dx: 60, dy: 0)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(mark.isSelected, "Still open")
        let closeStorm = app.buttons["nativeMap.storm.close"].firstMatch
        if !tray.exists, closeStorm.exists { closeStorm.tap() }
        // Some 330 km north, at sea.
        radar.withOffset(CGVector(dx: -60, dy: -300)).tap()
        XCTAssertTrue(tray.waitForNonExistence(timeout: 5))
        XCTAssertFalse(mark.isSelected)
        XCTAssertTrue(timeline.waitForExistence(timeout: 5))
    }

    func testTurningRadarSitesOffClosesTheOpenRadar() {
        launch(link: "?latLonZ=50.2,9.2,7.4")
        waitForSeries()
        turnOnRadarSites()
        let tray = openSite("deoft", name: "Offenthal")
        openLayers()
        let sites = app.switches["nativeMap.layers.sites"].firstMatch
        for _ in 0 ..< 4 where !sites.isHittable { element("nativeMap.layers").swipeUp() }
        sites.switches.firstMatch.tap()
        XCTAssertTrue(waitForValue(sites) { $0 == "0" })
        element("nativeMap.layers.close").tap()
        XCTAssertTrue(tray.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element("nativeMap.site.deoft").exists)
    }

    /// Polls `condition` until it holds or `timeout` passes.
    private func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func waitForLabel(_ element: XCUIElement, timeout: TimeInterval = 10, _ matches: (String) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, matches(element.label) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return false
    }
}
