import XCTest
import UIKit
import CoreLocation

final class meteocoolUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-test-reset", "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-environment", "staging"]
        app.launch()
    }

    private func tap(_ title: String) {
        let button = app.buttons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 15), "Missing button: \(title)")
        button.tap()
    }

    /// Declines the location prompt. The location page has no skip button (App Review 5.1.1(iv)).
    private func completeOnboardingWithoutPermissions() {
        tap("Continue")
        tap("Continue") // location
        denySystemPrompt()
        tap("Not Now") // notifications are optional
    }

    /// The location prompt again, whatever an earlier test answered. The
    /// notifications' answer cannot be reset this way: `scripts/test.sh`
    /// installs the app afresh for each run, and runs the tests that allow
    /// them last, on an install of their own.
    private func askLocationAfresh() {
        app.resetAuthorizationStatus(for: .location)
        app.launch()
    }

    /// A simulator that already answered the prompt shows none.
    private func denySystemPrompt(timeout: TimeInterval = 3) {
        let alert = SpringboardHelper.springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: timeout) else { return }
        alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch.tap()
    }

    /// A location for the simulator, which has none after an erase: a rain
    /// alert registration is posted only with one.
    private func simulateLocation() {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 48.15, longitude: 11.58))
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPickerSelectionKeepsRowGeometry() {
        verifyPickerSelectionGeometry()
    }

    func testPickerSelectionWithLargeText() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        verifyPickerSelectionGeometry()
    }

    @MainActor
    func testSavedPickerChoicesReachWebViewAndSurviveRelaunch() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchEnvironment = ["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        XCTAssertTrue(app.webViews.staticTexts["mapBaseLayer=system;radarColorMapping=classic"].waitForExistence(timeout: 15))
        tap("map.settings")
        for (title, choice) in [("Base Map Layer", "OpenStreetMap"), ("Radar Color Map", "Homeyer (Color Vision Deficiency)")] {
            app.staticTexts[title].tap()
            if title == "Base Map Layer" { setMatchSystem(false) }
            app.tables["settings.options"].staticTexts[choice].tap()
            tap("picker.save")
        }
        tap("Done")
        let expected = "mapBaseLayer=osm;radarColorMapping=homeyer"
        XCTAssertTrue(app.webViews.staticTexts[expected].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        XCTAssertTrue(app.webViews.staticTexts[expected].waitForExistence(timeout: 15))
        tap("map.settings")
        for (title, saved, cancelled) in [("Base Map Layer", "OpenStreetMap", "Dark"),
                                         ("Radar Color Map", "Homeyer (Color Vision Deficiency)", "Lang")] {
            app.staticTexts[title].tap()
            let table = app.tables["settings.options"]
            for cell in table.cells.allElementsBoundByIndex {
                XCTAssertEqual(try hasVisibleCheckmark(cell), cell.staticTexts[saved].exists)
            }
            table.staticTexts[cancelled].tap()
            tap("Cancel")
        }
        tap("Done")
        XCTAssertTrue(app.webViews.staticTexts[expected].waitForExistence(timeout: 5), "Cancel must not change the map's settings")
    }

    // Detects the checkmark from rendered pixels, not from the cell's selected trait.
    // UIKit can change accessory visibility after the data source configures the cell.
    private func hasVisibleCheckmark(_ cell: XCUIElement) throws -> Bool {
        let image = try XCTUnwrap(cell.screenshot().image.cgImage)
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var bluePixels = 0
        for y in 0..<height {
            for x in (width * 3 / 4)..<width {
                let offset = (y * width + x) * 4
                let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
                if blue > 150 && blue > red + 60 && green > red + 30 { bluePixels += 1 }
            }
        }
        return bluePixels > 5
    }

    /// Match System is a switch above the basemaps; they can be picked only
    /// while it is off.
    private func setMatchSystem(_ on: Bool) {
        let toggle = app.switches["Match System"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if (toggle.value as? String == "1") != on { toggle.tap() }
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0")
    }

    /// While Match System is on, the basemaps are greyed out and a tap on one
    /// changes nothing; turning it off brings back the last one picked.
    func testMatchSystemDisablesBasemaps() {
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        app.staticTexts["Base Map Layer"].tap()
        setMatchSystem(true)
        let table = app.tables["settings.options"]
        let dark = table.cells.containing(.staticText, identifier: "Dark").firstMatch
        XCTAssertFalse(dark.isEnabled, "Basemaps are disabled while Match System is on")
        dark.tap()
        XCTAssertFalse(dark.isSelected)
        XCTAssertEqual(app.switches["Match System"].value as? String, "1")
        setMatchSystem(false)
        XCTAssertTrue(dark.isEnabled)
        dark.tap()
        XCTAssertTrue(dark.isSelected)
        tap("picker.save")
        XCTAssertTrue(app.staticTexts["Dark"].waitForExistence(timeout: 5))
        app.staticTexts["Base Map Layer"].tap()
        setMatchSystem(true)
        tap("picker.save")
        XCTAssertTrue(app.staticTexts["Match System"].waitForExistence(timeout: 5))
    }

    private func verifyPickerSelectionGeometry() {
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        for (title, options) in [
            ("Base Map Layer", ["Light", "Dark", "OpenStreetMap", "CyclOSM (Biking)", "Satellite"]),
            ("Radar Color Map", ["Classic", "NWS Reflectivity", "PyArt StepSeq", "Homeyer (Color Vision Deficiency)", "Lang"])
        ] {
            app.staticTexts[title].tap()
            XCTAssertTrue(app.staticTexts[options[0]].waitForExistence(timeout: 5))
            if title == "Base Map Layer" { setMatchSystem(false) }
            let table = app.tables["settings.options"]
            var previousIndex = 0
            for index in Array(0..<options.count) + Array((0..<options.count).reversed()) {
                let label = table.staticTexts[options[index]]
                // Short drags towards the row: at the largest sizes a swipe can
                // carry a small sheet past it.
                for _ in 0..<12 {
                    if label.isHittable { break }
                    // Towards it from the options on screen: an offscreen row's
                    // frame is an estimate, at the largest sizes a stale one.
                    let shown = options.indices.filter { table.staticTexts[options[$0]].isHittable }
                    let up = shown.isEmpty ? index >= previousIndex : shown.allSatisfy { $0 < index }
                    // Drags inside what is on screen: the table runs below it.
                    let window = app.windows.firstMatch
                    let screen = window.frame.intersection(table.frame)
                    func point(_ y: CGFloat) -> XCUICoordinate {
                        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: (screen.minY + screen.height * y) / window.frame.height))
                    }
                    point(up ? 0.7 : 0.3).press(forDuration: 0.05, thenDragTo: point(up ? 0.35 : 0.65))
                }
                XCTAssertTrue(label.isHittable, options[index])
                // Measures only the rows visible right before each selection.
                // Tables create offscreen rows on demand, so offscreen frames are estimates.
                let visible = options.compactMap { option -> (String, CGFloat, CGSize)? in
                    let cell = table.cells.containing(.staticText, identifier: option).firstMatch
                    guard cell.exists else { return nil }
                    return (option, cell.frame.height, table.staticTexts[option].frame.size)
                }
                label.tap()
                XCTAssertTrue(table.cells.containing(.staticText, identifier: options[index]).firstMatch.isSelected,
                              "The tapped option must be checked")
                for (option, height, textSize) in visible {
                    let cell = table.cells.containing(.staticText, identifier: option).firstMatch
                    guard cell.exists else { continue }
                    XCTAssertEqual(cell.frame.height, height, accuracy: 0.5, "\(title): \(option) resized")
                    let size = table.staticTexts[option].frame.size
                    XCTAssertEqual(size.width, textSize.width, accuracy: 0.5, "\(option) text width changed")
                    XCTAssertEqual(size.height, textSize.height, accuracy: 0.5, "\(option) text reflowed")
                    if cell.frame.minY >= app.buttons["picker.save"].frame.maxY &&
                        cell.frame.maxY <= min(table.frame.maxY, app.frame.maxY) {
                        XCTAssertEqual(try? hasVisibleCheckmark(cell), option == options[index],
                                       "\(title): \(option) rendered the wrong checkmark state")
                        XCTAssertEqual(cell.isSelected, option == options[index])
                    }
                }
                previousIndex = index
            }
            screenshot("\(title) after selecting every option")
            tap("picker.save")
            let settings = app.tables.element(boundBy: app.tables.count - 1)
            XCTAssertTrue(settings.staticTexts[options[0]].waitForExistence(timeout: 5))
            settings.staticTexts[title].tap()
            let picker = app.tables["settings.options"]
            let lastOption = picker.staticTexts[options.last!]
            for _ in 0..<8 {
                if lastOption.isHittable { break }
                picker.swipeUp()
            }
            XCTAssertTrue(lastOption.isHittable)
            lastOption.tap()
            let firstOption = picker.staticTexts[options[0]]
            for _ in 0..<8 {
                if firstOption.isHittable { break }
                picker.swipeDown()
            }
            XCTAssertTrue(firstOption.isHittable)
            XCTAssertFalse(picker.cells.containing(.staticText, identifier: options[0]).firstMatch.isSelected,
                           "An offscreen old choice must be unchecked when it returns")
            for _ in 0..<8 {
                if lastOption.isHittable { break }
                picker.swipeUp()
            }
            XCTAssertTrue(lastOption.isHittable)
            XCTAssertTrue(picker.cells.containing(.staticText, identifier: options.last!).firstMatch.isSelected)
            tap("Cancel")
            XCTAssertTrue(settings.staticTexts[options[0]].waitForExistence(timeout: 5), "Cancel must preserve the saved choice")
        }
    }

    func testSettingsRowAlignment() {
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        screenshot("Settings alignment")
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let table = app.tables.firstMatch
        let label = table.staticTexts["Enable Notifications"]
        let toggle = table.switches["Enable Notifications"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let cell = table.cells.containing(.switch, identifier: "Enable Notifications").firstMatch
        XCTAssertGreaterThan(label.frame.minX, cell.frame.minX + 8)
        XCTAssertLessThanOrEqual(label.frame.maxX + 8, toggle.frame.minX)
        XCTAssertLessThan(toggle.frame.maxX, cell.frame.maxX)
        XCTAssertLessThan(cell.frame.maxX - toggle.frame.maxX, 32)
        XCTAssertEqual(label.frame.midY, toggle.frame.midY, accuracy: 2)
    }

    @MainActor
    func testLocalPlaybackLayout() async throws {
        let page = URL(string: "http://127.0.0.1:18765/ios.html")!
        guard let (data, _) = try? await URLSession.shared.data(from: page),
              String(data: data, encoding: .utf8)?.contains("/src/entrypoints/ios.ts") == true else {
            throw XCTSkip("Start core with npm run dev -- --host 127.0.0.1 --port 18765")
        }
        app.terminate()
        app.launchEnvironment = ["MC_TEST_API_URL": "http://127.0.0.1:18765/", "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        let expand = app.buttons["Playback Controls"]
        XCTAssertTrue(expand.waitForExistence(timeout: 45))
        screenshot("Local collapsed playback")
        let bottomGap = app.frame.maxY - expand.frame.maxY
        XCTAssertGreaterThanOrEqual(bottomGap, 12)
        XCTAssertLessThanOrEqual(bottomGap, 48, "Collapsed controls should sit close to the bottom edge")
        expand.tap()
        XCTAssertTrue(app.buttons["Collapse playback controls"].waitForExistence(timeout: 10))
        let status = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'updated'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 30))
        screenshot("Local expanded playback")
        XCTAssertEqual(status.frame.midX, app.webViews.firstMatch.frame.midX, accuracy: 14)
        // The app supports rotation on iPad; iPhone is portrait-only.
        if app.frame.width > 600 {
            XCUIDevice.shared.orientation = .landscapeLeft
            defer { XCUIDevice.shared.orientation = .portrait }
            let rotated = expectation(for: NSPredicate { _, _ in self.app.frame.width > self.app.frame.height }, evaluatedWith: app)
            await fulfillment(of: [rotated], timeout: 5)
            screenshot("Local expanded playback landscape")
            XCTAssertEqual(status.frame.midX, app.webViews.firstMatch.frame.midX, accuracy: 14)
        }
        tap("Collapse playback controls")
    }

    /// Data Licenses, under the control column on the web map, lists the
    /// data sources and the open-source licences, which no longer clutter
    /// Settings. Each licence opens its full text: the notices MIT and BSD
    /// ask to reproduce.
    func testLicencesShowTheirText() {
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        let settings = app.tables.firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        for _ in 0..<15 { settings.swipeUp() }
        XCTAssertFalse(settings.staticTexts["Open Source Licenses"].exists, "Not in Settings any more")
        XCTAssertFalse(settings.staticTexts["© Deutscher Wetterdienst (DWD)"].exists, "Not in Settings any more")
        app.buttons["Done"].firstMatch.tap()

        let dataLicences = app.descendants(matching: .any)["map.dataLicences"].firstMatch
        XCTAssertTrue(dataLicences.waitForExistence(timeout: 15), "Data Licenses under the control column")
        dataLicences.tap()
        let sheet = app.tables["dataLicences"]
        XCTAssertTrue(sheet.staticTexts["© Deutscher Wetterdienst (DWD)"].waitForExistence(timeout: 5))
        let link = sheet.staticTexts["Open Source Licenses"]
        for _ in 0..<10 where !link.isHittable { sheet.swipeUp() }
        link.tap()
        let licences = app.tables["licences"]
        XCTAssertTrue(licences.staticTexts["Web Map Libraries"].waitForExistence(timeout: 5))
        XCTAssertTrue(licences.staticTexts["meteocool"].exists, "The app's own licence is listed")
        licences.staticTexts["SwiftFSM"].tap()
        let text = app.textViews["licence.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue((text.value as? String ?? "").contains("Copyright (c) 2016 Vishal V. Shekkar"))
    }

    /// Relaunches against the loopback recorder and allows location and
    /// notifications during onboarding, which registers this device for rain
    /// alerts. Needs a simulator that was never asked: erase it first.
    private func onboardGrantingPermissions(recorder: String = "http://127.0.0.1:18765/") {
        app.terminate()
        app.launchEnvironment["MC_TEST_API_URL"] = recorder
        simulateLocation()
        app.launch()
        addUIInterruptionMonitor(withDescription: "Grant system permission") { alert in
            for title in ["Allow While Using App", "Change to Always Allow", "Allow"] {
                if alert.buttons[title].exists { alert.buttons[title].tap(); return true }
            }
            return false
        }
        tap("Continue")
        tap("Continue") // location
        app.tap()
        tap("Tell Me Before It Rains!")
        app.tap()
        app.tap()
    }

    private func openNotificationSliderSettings() {
        app.terminate()
        app.launchArguments += ["-pushNotification", "YES"]
        app.launchEnvironment["MC_TEST_API_URL"] = "http://127.0.0.1:18765/"
        app.launchEnvironment["MC_TEST_MAP"] = "1"
        app.launch()
        completeOnboardingWithoutPermissions()
        tap("map.settings")
    }

    func testNotificationSliderTrackTaps() throws {
        app.launchArguments += ["-AppleInterfaceStyle", "Light"]
        openNotificationSliderSettings()
        for (title, values, ticks, selected) in [("Intensity Threshold", ["Drizzle", "Rain", "Heavy rain"], 5, 2),
                                                 ("Notification Timeframe", ["5 min", "20 min", "45 min"], 9, 3)] {
            let slider = app.sliders[title]
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            let cell = app.tables.cells.containing(.slider, identifier: title).firstMatch
            // Alternate ends so every tap starts away from the thumb.
            for (position, expected, step) in [(0.95, values[2], ticks - 1), (0.05, values[0], 0),
                                                (Double(selected) / Double(ticks - 1), values[1], selected)] {
                slider.coordinate(withNormalizedOffset: CGVector(dx: position, dy: 0.5)).tap()
                XCTAssertEqual(slider.value as? String, expected)
                XCTAssertTrue(cell.staticTexts[expected].exists)
                try assertSliderPixels(slider, step: step, ticks: ticks)
            }
        }
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        tap("map.settings")
        XCTAssertEqual(app.sliders["Intensity Threshold"].value as? String, "Rain")
        XCTAssertEqual(app.sliders["Notification Timeframe"].value as? String, "20 min")
        try assertSliderPixels(app.sliders["Intensity Threshold"], step: 2, ticks: 5)
        try assertSliderPixels(app.sliders["Notification Timeframe"], step: 3, ticks: 9)
        screenshot("Notification slider track taps persisted")
    }

    // Accessibility values can be correct while UIKit draws the handle and ticks elsewhere.
    private func assertSliderPixels(_ slider: XCUIElement, step: Int, ticks: Int,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let image = try XCTUnwrap(slider.screenshot().image.cgImage, file: file, line: line)
        let width = image.width, height = image.height
        let scale = CGFloat(width) / slider.frame.width
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), file: file, line: line)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var blueRows = [IndexSet](repeating: [], count: width)
        var grayRows = [IndexSet](repeating: [], count: width)
        var trackRows = IndexSet()
        for y in 0..<height {
            var trackPixels = 0
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let r = Int(pixels[offset]), g = Int(pixels[offset + 1]), b = Int(pixels[offset + 2])
                if b > 150 && b > r + 60 && g > r + 30 { blueRows[x].insert(y) }
                if (100...220).contains(r) && max(r, max(g, b)) - min(r, min(g, b)) < 15 { grayRows[x].insert(y) }
                if r < 248 { trackPixels += 1 }
            }
            // Both parts of the track contrast with the white cell, even at either endpoint.
            if trackPixels > width / 2 { trackRows.insert(y) }
        }
        let trackTop = try XCTUnwrap(trackRows.first, "Missing rendered track", file: file, line: line)
        let trackBottom = try XCTUnwrap(trackRows.last, file: file, line: line)
        let trackY = CGFloat(trackTop + trackBottom) / 2
        // The handle is taller than the track, so its columns remain distinguishable from the fill.
        let handle = blueRows.indices.filter { CGFloat(blueRows[$0].count) > 8 * scale }
        let left = try XCTUnwrap(handle.first, "Missing rendered slider handle", file: file, line: line)
        let right = try XCTUnwrap(handle.last, file: file, line: line)
        let middle = blueRows[(left + right) / 2]
        let top = try XCTUnwrap(middle.first, file: file, line: line)
        let bottom = try XCTUnwrap(middle.last, file: file, line: line)
        XCTAssertEqual(CGFloat(top + bottom) / 2, trackY, accuracy: 2 * scale,
                       "\(slider.label) handle is off the track", file: file, line: line)
        let halfHandle = CGFloat(right - left + 1) / 2
        func center(_ index: Int) -> CGFloat {
            halfHandle + (CGFloat(width) - 2 * halfHandle) * CGFloat(index) / CGFloat(ticks - 1)
        }
        XCTAssertEqual(CGFloat(left + right) / 2, center(step), accuracy: 4 * scale,
                       "\(slider.label) handle does not match its selected value", file: file, line: line)
        let inset = Int(3 * scale)
        XCTAssertTrue(blueRows[inset..<max(inset, left)].allSatisfy { CGFloat($0.count) >= 2 * scale },
                      "\(slider.label) fill is disconnected from its handle", file: file, line: line)
        XCTAssertTrue(blueRows[min(width, right + inset)..<width].allSatisfy { CGFloat($0.count) < 2 * scale },
                      "\(slider.label) fill extends past its handle", file: file, line: line)

        if #available(iOS 26.0, *) {
            let dots = visibleTickCenters(grayRows, excluding: (left - inset)...(right + inset), scale: scale)
            let visibleSteps = (0..<ticks).filter { $0 != step }
            XCTAssertEqual(dots.count, visibleSteps.count, "\(slider.label) visible tick count", file: file, line: line)
            guard dots.count == visibleSteps.count else { return }
            for (dot, tick) in zip(dots, visibleSteps) {
                XCTAssertEqual(dot.x, center(tick), accuracy: 2 * scale,
                               "\(slider.label) tick \(tick) is misplaced horizontally", file: file, line: line)
                // Native 3 pt dots on iOS 26 and 27 sit 8.5 pt below the track center.
                XCTAssertEqual(dot.y, trackY + 8.5 * scale, accuracy: 2 * scale,
                               "\(slider.label) tick \(tick) is misplaced vertically", file: file, line: line)
            }
        }
    }

    private func visibleTickCenters(_ gray: [IndexSet], excluding thumbAndShadow: ClosedRange<Int>,
                                    scale: CGFloat) -> [CGPoint] {
        let columns = IndexSet(gray.indices.filter { !thumbAndShadow.contains($0) && !gray[$0].isEmpty })
        let dotSize = (1.5 * scale)...(5 * scale)
        var centers: [CGPoint] = []
        for xs in columns.rangeView where dotSize.contains(CGFloat(xs.count)) {
            let x = CGFloat(xs.lowerBound + xs.upperBound - 1) / 2
            for ys in gray[Int(x)].rangeView where dotSize.contains(CGFloat(ys.count)) {
                centers.append(CGPoint(x: x, y: CGFloat(ys.lowerBound + ys.upperBound - 1) / 2))
            }
        }
        return centers
    }

    @MainActor
    func testNotificationSliderLabelsUpdateDuringDrag() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("requests")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs for screenshots during a held drag") }
        // The recorder screenshots this simulator, not just any booted one.
        func onThisSimulator(_ url: URL) -> URL {
            guard let udid = ProcessInfo.processInfo.environment["SIMULATOR_UDID"] else { return url }
            return url.appending(queryItems: [URLQueryItem(name: "udid", value: udid)])
        }
        func simulatorScreenshot() async throws -> UIImage {
            let (data, _) = try await URLSession.shared.data(from: onThisSimulator(server.appendingPathComponent("slider-screenshot")))
            return try XCTUnwrap(UIImage(data: data))
        }
        openNotificationSliderSettings()
        for (title, initial, final) in [("Intensity Threshold", "Light rain", "Heavy rain"),
                                        ("Notification Timeframe", "15 min", "45 min")] {
            let slider = app.sliders[title]
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            let cell = app.tables.cells.containing(.slider, identifier: title).firstMatch
            let frame = cell.staticTexts[initial].frame
            let screenWidth = app.frame.width
            func labelPixels(_ screenshot: UIImage) throws -> [UInt8] {
                let image = try XCTUnwrap(screenshot.cgImage)
                let scale = CGFloat(image.width) / screenWidth
                let rect = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                                  width: frame.width * scale, height: frame.height * scale).integral
                let crop = try XCTUnwrap(image.cropping(to: rect))
                var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
                try pixels.withUnsafeMutableBytes { buffer in
                    let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: crop.width, height: crop.height,
                        bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                }
                // Compare text silhouettes, independent of PNG encoding and color profiles.
                return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] < 180 ? 1 : 0 }
            }
            func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
                Double(zip(a, b).filter { $0 != $1 }.count) / Double(a.count)
            }
            // Use the same capture path for all three images to avoid
            // XCTest/simctl rendering and color-profile differences.
            let before = try labelPixels(await simulatorScreenshot())
            // Capture while the synthesized finger is held down at the destination.
            let captureURL = onThisSimulator(server.appendingPathComponent("slider-drag-screenshot"))
            let capture = Task.detached {
                let (data, _) = try await URLSession.shared.data(from: captureURL)
                return (data, Date())
            }
            let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            let end = slider.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            start.press(forDuration: 0.5, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 5)
            let released = Date()
            let (data, capturedAt) = try await capture.value
            let during = try XCTUnwrap(UIImage(data: data))
            let attachment = XCTAttachment(image: during)
            attachment.name = "\(title) before finger release"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertLessThan(capturedAt, released.addingTimeInterval(-1), "Capture must finish before finger release")
            let duringPixels = try labelPixels(during)
            let after = try labelPixels(await simulatorScreenshot())
            XCTAssertGreaterThan(difference(duringPixels, before), 0.02, "\(title) label did not update during the drag")
            XCTAssertLessThan(difference(duringPixels, after), 0.01, "\(title) label waited for release")
            XCTAssertEqual(slider.value as? String, final)
        }
    }

    func testNotificationSliderLayout() {
        openNotificationSliderSettings()
        for title in ["Intensity Threshold", "Notification Timeframe"] {
            let slider = app.sliders[title]
            XCTAssertTrue(slider.waitForExistence(timeout: 5))
            let cell = app.tables.cells.containing(.slider, identifier: title).firstMatch
            XCTAssertGreaterThanOrEqual(slider.frame.minX, cell.frame.minX + 8)
            XCTAssertLessThanOrEqual(slider.frame.maxX, cell.frame.maxX - 8)
            XCTAssertGreaterThan(slider.frame.minY, cell.staticTexts[title].frame.maxY)
            slider.adjust(toNormalizedSliderPosition: 1)
        }
        XCTAssertEqual(app.sliders["Notification Timeframe"].value as? String, "45 min")
        screenshot("Notification slider settings")
    }

    func testOnboardingWithoutPermissionsAndSettings() {
        if app.staticTexts["Welcome to meteocool"].waitForExistence(timeout: 5) {
            screenshot("Onboarding")
            completeOnboardingWithoutPermissions()
        }
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 10))
        screenshot("Map")
        let layers = app.buttons["map.layers"]
        XCTAssertTrue(layers.waitForExistence(timeout: 30))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: layers)
        waitForExpectations(timeout: 30)
        layers.tap()
        let radar = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Rain' AND label CONTAINS[c] 'thunder'")).firstMatch
        XCTAssertTrue(radar.waitForExistence(timeout: 10))
        screenshot("Layer switcher")
        radar.tap()
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 10))
        // The player is the radar's bottom tray, open whenever the radar is on screen.
        XCTAssertTrue(app.webViews.buttons["Play"].waitForExistence(timeout: 15), "The radar's player is open")
        screenshot("Web playback")
        tap("map.settings")
        XCTAssertTrue(app.switches["Enable Notifications"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["Enable Notifications"].value as? String, "0")
        screenshot("Settings")

        let base = app.staticTexts["Base Map Layer"]
        XCTAssertTrue(base.exists)
        base.tap()
        XCTAssertTrue(app.staticTexts["Dark"].waitForExistence(timeout: 5))
        screenshot("Basemap settings")
        setMatchSystem(false)
        app.staticTexts["Dark"].tap()
        tap("picker.save")
        XCTAssertTrue(base.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dark"].exists)
        base.tap()
        app.staticTexts["Light"].tap()
        tap("Cancel")
        XCTAssertTrue(base.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dark"].exists, "Cancel must preserve the saved basemap")
        app.staticTexts["Radar Color Map"].tap()
        screenshot("Radar color settings")
        app.staticTexts["NWS Reflectivity"].tap()
        tap("picker.save")
        XCTAssertTrue(app.staticTexts["NWS Reflectivity"].waitForExistence(timeout: 5))
        app.staticTexts["Radar Color Map"].tap()
        app.staticTexts["Lang"].tap()
        tap("Cancel")
        XCTAssertTrue(app.staticTexts["NWS Reflectivity"].waitForExistence(timeout: 5))
        let rotation = app.switches["Two-Finger Map Rotation"]
        rotation.tap()
        XCTAssertEqual(rotation.value as? String, "1")
        let mode = app.staticTexts["Mode"]
        for _ in 0..<4 {
            if mode.isHittable { break }
            app.tables.firstMatch.swipeUp()
        }
        XCTAssertTrue(mode.isHittable, "Mode must be reachable in Settings")
        let selected = app.launchArguments.contains("staging") ? "Experimental Features" : "Production"
        XCTAssertTrue(app.staticTexts[selected].exists, "Mode must name the selected deployment")
        screenshot("Settings lower rows")
        tap("Done")
        screenshot("Dark basemap")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Welcome to meteocool"].exists, "Completed onboarding must not return")
    }

    func testDarkLargeTextAndRotation() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        screenshot("Large text onboarding")
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        screenshot("Large text settings portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1)
        screenshot("Large text settings landscape")
        tap("Done")
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 10))
        screenshot("Landscape map")
        XCUIDevice.shared.orientation = .portrait
    }

    func testProductionMapControls() {
        app.terminate()
        app.launchArguments.removeAll { $0 == "-environment" || $0 == "staging" }
        app.launch()
        testOnboardingWithoutPermissionsAndSettings()
    }

    @MainActor
    func testMapRecoversWithoutUserAction() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/fail")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchEnvironment = ["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        let status = app.staticTexts["map.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15), "A map that keeps failing says it is trying again")
        XCTAssertFalse(app.buttons["map.retry"].exists, "Nothing asks the user to retry")
        XCTAssertFalse(app.buttons["map.layers"].isEnabled)
        tap("map.settings")
        XCTAssertTrue(app.switches["Enable Notifications"].exists)
        tap("Done")
        screenshot("Map failed with native controls")
        _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover"))
        // The backoff tops out at 15 seconds between attempts.
        XCTAssertTrue(app.webViews.staticTexts["Map connection restored"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["map.layers"].isEnabled)
        XCTAssertFalse(status.exists)
    }

    @MainActor
    func testLogoAndModeSwitchWithoutRestart() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        func mapLoads() async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: server.appendingPathComponent("requests"))
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(state["mapLoads"] as? Int)
        }
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchArguments.removeAll { $0 == "-environment" || $0 == "staging" }
        app.launchEnvironment = ["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        XCTAssertTrue(app.webViews.staticTexts["map=satellite"].waitForExistence(timeout: 15))
        tap("map.logo")
        XCTAssertTrue(app.webViews.staticTexts["map=radar"].waitForExistence(timeout: 5), "The logo returns to the radar")

        let loads = try await mapLoads()
        tap("map.settings")
        let mode = app.staticTexts["Mode"]
        for _ in 0..<4 {
            if mode.isHittable { break }
            app.tables.firstMatch.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["Production"].exists)
        mode.tap()
        let options = app.tables["settings.options"]
        XCTAssertTrue(options.staticTexts["Experimental Features"].waitForExistence(timeout: 5))
        screenshot("Mode picker")
        // Production and Experimental Features: the demo is retired (core 6e7bde62).
        XCTAssertEqual(options.cells.count, 2, "Two modes")
        XCTAssertFalse(options.staticTexts["Demo"].exists, "No demo")
        options.staticTexts["Experimental Features"].tap()
        tap("Cancel")
        XCTAssertTrue(app.staticTexts["Production"].waitForExistence(timeout: 5), "Cancel keeps the mode")
        mode.tap()
        options.staticTexts["Experimental Features"].tap()
        tap("picker.save")
        XCTAssertTrue(app.staticTexts["Experimental Features"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists, "Switching needs no restart notice")
        tap("Done")
        XCTAssertTrue(app.webViews.staticTexts["Map connection restored"].waitForExistence(timeout: 15))
        let reloaded = try await mapLoads()
        XCTAssertGreaterThan(reloaded, loads, "Switching the mode reloads the map")

        // Kept across launches, with nothing to warn about.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 5), "No notice at launch")
        tap("map.settings")
        for _ in 0..<4 {
            if mode.isHittable { break }
            app.tables.firstMatch.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["Experimental Features"].exists, "The mode is kept")
    }

    func testDeniedPermissionsRemainUsable() {
        askLocationAfresh()
        XCTAssertTrue(app.staticTexts["Welcome to meteocool"].waitForExistence(timeout: 10), "Run this test on a fresh installation")
        tap("Continue")
        tap("Continue") // location
        denySystemPrompt()
        tap("Tell Me Before It Rains!")
        // The notifications prompt can take several seconds to appear.
        denySystemPrompt(timeout: 15)
        tap("map.location")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        screenshot("Location denied recovery")
        tap("Dismiss")
        tap("map.settings")
        let notifications = app.switches["Enable Notifications"]
        XCTAssertTrue(notifications.waitForExistence(timeout: 5))
        XCTAssertEqual(notifications.value as? String, "0")
        notifications.tap()
        XCTAssertTrue(app.alerts["Check Permissions"].waitForExistence(timeout: 5))
        screenshot("Notifications denied recovery")
        tap("Dismiss")
        XCTAssertEqual(notifications.value as? String, "0")
        tap("Done")
    }

    func testLocationRecoveryFromSystemSettings() {
        askLocationAfresh()
        completeOnboardingWithoutPermissions()
        tap("map.location")
        tap("Change in Settings")
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        // A fresh simulator can open Settings at its root on the first visit.
        if !settings.staticTexts["Location"].waitForExistence(timeout: 3) {
            // On an iPad "Apps" is in the sidebar and titles the page too.
            let apps = settings.staticTexts["Apps"].firstMatch
            for _ in 0..<6 {
                if apps.isHittable { break }
                settings.swipeUp()
            }
            XCTAssertTrue(apps.exists)
            apps.tap()
            let search = settings.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            search.tap()
            search.typeText("meteocool")
            // The app's row, not the search field's text.
            let entry = settings.cells.staticTexts["meteocool"].firstMatch
            XCTAssertTrue(entry.waitForExistence(timeout: 15))
            entry.tap()
        }
        XCTAssertTrue(settings.staticTexts["Location"].waitForExistence(timeout: 10))
        settings.staticTexts["Location"].tap()
        let hierarchy = XCTAttachment(string: settings.debugDescription)
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let grant = settings.staticTexts["While Using the App"]
        XCTAssertTrue(grant.waitForExistence(timeout: 5))
        grant.tap()
        app.activate()
        tap("map.location")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        screenshot("Location restored in system Settings")
    }


    @MainActor
    func testNotificationPreferencesReachAPI() async throws {
        let endpoint = URL(string: "http://127.0.0.1:18765/requests")!
        var reset = URLRequest(url: endpoint)
        reset.httpMethod = "DELETE"
        do { _ = try await URLSession.shared.data(for: reset) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs and use a fresh simulator for permission grants") }
        onboardGrantingPermissions()
        tap("map.settings")
        let timeframe = app.sliders["Notification Timeframe"]
        XCTAssertTrue(timeframe.waitForExistence(timeout: 10))
        _ = try await URLSession.shared.data(for: reset)
        let duringDrag = Task.detached {
            try await Task.sleep(for: .seconds(3))
            return try await URLSession.shared.data(from: endpoint).0
        }
        timeframe.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            .press(forDuration: 0.5, thenDragTo: timeframe.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 5)
        let heldData = try await duringDrag.value
        let heldState = try XCTUnwrap(JSONSerialization.jsonObject(with: heldData) as? [String: Any])
        let heldRequests = heldState["requests"] as? [[String: Any]] ?? []
        XCTAssertFalse(heldRequests.contains { ($0["body"] as? [String: Any])?["ahead"] as? Int == 45 },
                       "Dragging must not submit a setting before finger release")
        var timeframePosts: [[String: Any]] = []
        for _ in 0..<20 {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            timeframePosts = (state["requests"] as? [[String: Any]] ?? []).filter {
                $0["path"] as? String == "/post_location" && ($0["body"] as? [String: Any])?["ahead"] as? Int == 45
            }
            if !timeframePosts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(timeframePosts.count, 1, "Finger release must submit the selected timeframe once")
        app.sliders["Intensity Threshold"].adjust(toNormalizedSliderPosition: 1)
        app.switches["Show Meteorological Details"].tap()
        screenshot("Notification preferences")

        func state() async throws -> [String: Any] {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var latest: [String: Any] = [:]
        for _ in 0..<40 {
            let snapshot = try await state()
            let requests = snapshot["requests"] as? [[String: Any]] ?? []
            latest = requests.last(where: { $0["path"] as? String == "/post_location" })?["body"] as? [String: Any] ?? [:]
            if latest["ahead"] as? Int == 45 && latest["intensity"] as? Int == 41 && latest["withDBZ"] as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(latest["ahead"] as? Int, 45)
        XCTAssertEqual(latest["intensity"] as? Int, 41)
        XCTAssertEqual(latest["withDBZ"] as? Bool, true)
        XCTAssertEqual(latest["lang"] as? String, "en")
        XCTAssertEqual(latest["source"] as? String, "ios")
        XCTAssertEqual(latest["token"] as? String, String(repeating: "a", count: 64))
        XCTAssertNotNil(latest["lat"] as? Double)

        app.switches["Enable Notifications"].tap()
        var removed = false
        for _ in 0..<40 {
            let snapshot = try await state()
            let requests = snapshot["requests"] as? [[String: Any]] ?? []
            removed = snapshot["registered"] as? Bool == false && requests.contains { $0["path"] as? String == "/unregister" }
            if removed { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(removed, "Opt-out must reach the server")
        tap("Done")
        XCUIDevice.shared.press(.home)
        app.activate()
        try await Task.sleep(for: .seconds(1))
        let resumed = try await state()
        XCTAssertEqual(resumed["registered"] as? Bool, false, "Foregrounding must not re-register disabled notifications")
    }

    /// The Live Activity switch reaches the backend: turning it off withdraws
    /// the push-to-start token (`enabled: false`), turning it back on offers it
    /// again. Run `node tests/mobile-api-recorder.mjs` first.
    @MainActor
    func testLiveActivitySettingReachesAPI() async throws {
        let endpoint = URL(string: "http://127.0.0.1:18765/requests")!
        var reset = URLRequest(url: endpoint)
        reset.httpMethod = "DELETE"
        do { _ = try await URLSession.shared.data(for: reset) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        func lastLiveActivity() async throws -> [String: Any]? {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return (state["requests"] as? [[String: Any]] ?? [])
                .last { $0["path"] as? String == "/v3/mobile/live_activity" }?["body"] as? [String: Any]
        }
        func waitForLiveActivity(enabled: Bool) async throws -> [String: Any]? {
            for _ in 0..<40 {
                if let body = try await lastLiveActivity(), body["enabled"] as? Bool == enabled { return body }
                try await Task.sleep(for: .milliseconds(250))
            }
            return nil
        }
        // Its token names the device: notifications must really be allowed.
        onboardGrantingPermissions()
        tap("map.settings")
        let toggle = app.switches["Live Activity During Rain"]
        scrollIntoView(toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "1", "Live Activities are on by default")
        toggle.tap()
        let off = try await waitForLiveActivity(enabled: false)
        XCTAssertNotNil(off, "Turning the Live Activity off must reach the server")
        XCTAssertEqual(off?["token"] as? String, String(repeating: "a", count: 64))
        XCTAssertTrue(off?["startToken"] is NSNull, "A disabled device must not offer a push-to-start token")
        toggle.tap()
        let on = try await waitForLiveActivity(enabled: true)
        XCTAssertNotNil(on, "Turning the Live Activity back on must reach the server")
    }

    /// Mute Alerts in Settings: for a day, unmuted again, then until the
    /// recorder's rain (due in 15 minutes, over within the hour) is over,
    /// which a relaunch keeps. The forecast is for the last location the app
    /// saw, given here. Run `node tests/mobile-api-recorder.mjs` first.
    @MainActor
    func testMuteAlertsMenu() async throws {
        do { _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18765/requests")!) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchArguments += ["-pushNotification", "YES", "-lat", "48.15", "-lon", "11.58"]
        app.launchEnvironment["MC_TEST_API_URL"] = "http://127.0.0.1:18765/"
        app.launchEnvironment["MC_TEST_MAP"] = "1"
        app.launch()
        completeOnboardingWithoutPermissions()
        tap("map.settings")
        let mute = app.buttons["Mute Alerts"]
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        XCTAssertEqual(mute.value as? String, "Off")
        XCTAssertFalse(app.buttons["Unmute"].exists)

        mute.tap()
        tap("For 1 Day")
        XCTAssertTrue(waitUntil { (mute.value as? String)?.hasPrefix("Muted until ") == true },
                      "A day's mute says until when: \(mute.value ?? "")")
        XCTAssertTrue(app.staticTexts[mute.value as? String ?? ""].exists, "The row shows when the alerts come back")
        screenshot("Muted for a day")

        mute.tap()
        XCTAssertTrue(app.buttons["For 1 Day"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["For 1 Day"].isSelected, "The menu ticks the mute in effect")
        screenshot("Mute menu")
        tap("Unmute")
        XCTAssertTrue(waitUntil { mute.value as? String == "Off" }, "Unmuted: \(mute.value ?? "")")

        mute.tap()
        tap("Until the Rain Is Over")
        XCTAssertTrue(waitUntil(timeout: 15) { (mute.value as? String)?.hasPrefix("Muted until the rain is over, about ") == true },
                      "The recorder's rain ends within the hour: \(mute.value ?? "")")
        screenshot("Muted until the rain is over")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--ui-test-reset" }
        app.launch()
        tap("map.settings")
        XCTAssertTrue(mute.waitForExistence(timeout: 10))
        XCTAssertTrue((mute.value as? String)?.hasPrefix("Muted until the rain is over") == true, "The mute survives a relaunch")
    }

    /// A mute reaches the backend as `pausedUntil` on the registration, and
    /// unmuting sends null, which lifts it. Run `node
    /// tests/mobile-api-recorder.mjs` first; needs permission grants, so a
    /// fresh simulator.
    @MainActor
    func testMutedAlertsReachAPI() async throws {
        let endpoint = URL(string: "http://127.0.0.1:18765/requests")!
        var reset = URLRequest(url: endpoint)
        reset.httpMethod = "DELETE"
        do { _ = try await URLSession.shared.data(for: reset) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs and use a fresh simulator for permission grants") }
        onboardGrantingPermissions()
        tap("map.settings")
        let mute = app.buttons["Mute Alerts"]
        XCTAssertTrue(mute.waitForExistence(timeout: 10))

        /// The last registration's `pausedUntil`; nil before one is posted.
        func lastPausedUntil() async throws -> Any? {
            let (data, _) = try await URLSession.shared.data(from: endpoint)
            let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let body = (state["requests"] as? [[String: Any]] ?? [])
                .last { $0["path"] as? String == "/post_location" }?["body"] as? [String: Any]
            return body?["pausedUntil"]
        }
        _ = try await URLSession.shared.data(for: reset)
        mute.tap()
        tap("For 1 Week")
        let week = Date().addingTimeInterval(7 * 86400).timeIntervalSince1970
        var paused: Int?
        for _ in 0..<40 {
            paused = try await lastPausedUntil() as? Int
            if let paused, abs(Double(paused) - week) < 3700 { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let seconds = try XCTUnwrap(paused, "Muting must post pausedUntil")
        XCTAssertEqual(Double(seconds), week, accuracy: 3700, "A week from now, give or take a clock change")

        _ = try await URLSession.shared.data(for: reset)
        mute.tap()
        tap("Unmute")
        var lifted = false
        for _ in 0..<40 {
            lifted = try await lastPausedUntil() is NSNull
            if lifted { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(lifted, "Unmuting must post a null pausedUntil")
    }

    /// The AR storm view's preview, against the recorder's synthetic storm,
    /// boxed as two map tiles: the storm is found and tagged once, every mode
    /// can be chosen, and Open on Map hands the storm's link to the map. Run
    /// `node tests/mobile-api-recorder.mjs` first.
    @MainActor
    func testARPreviewFindsStormAndOpensItOnTheMap() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchEnvironment = ["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        XCTAssertTrue(app.webViews.staticTexts["Map connection restored"].waitForExistence(timeout: 15))
        // Experimental Features, as `setUp` launches: AR is offered.
        tap("map.ar")
        // Closing works, and leaves the map as it was.
        tap("ar.close")
        XCTAssertTrue(app.buttons["map.settings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["ar.close"].exists)
        tap("map.ar")

        // The recorder boxes the storm as two map tiles, as the data service does: one tag,
        // named by the tile holding the peak, none for the other tile.
        let tags = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ar.storm.'"))
        let storm = tags.firstMatch
        XCTAssertTrue(storm.waitForExistence(timeout: 20), "The storm's tag never appeared")
        XCTAssertTrue(storm.identifier.hasPrefix("ar.storm.T10"), storm.identifier)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(tags.count, 1, "One storm, one tag, however many tiles")
        XCTAssertTrue(storm.label.contains("Holzkirchen"), storm.label)
        XCTAssertTrue(storm.label.contains("52 dBZ"), storm.label)
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Storms nearby: 1'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        screenshot("AR preview live")

        for mode in ["peel", "slice", "turn", "track", "floor", "shells", "shaft", "tops", "live"] {
            let button = app.buttons["ar.mode.\(mode)"]
            XCTAssertTrue(button.waitForExistence(timeout: 5), mode)
            scrollIntoView(button)
            XCTAssertTrue(button.isEnabled, "\(mode) is disabled")
            button.tap()
            let needsSlider = ["peel", "slice", "turn", "track", "floor"].contains(mode)
            XCTAssertEqual(app.sliders["ar.slider"].waitForExistence(timeout: needsSlider ? 3 : 0.5), needsSlider, mode)
            screenshot("AR preview \(mode)")
        }

        // The AR view turns to landscape; the map it returns to does not.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil { self.app.windows.firstMatch.frame.width > self.app.windows.firstMatch.frame.height },
                      "The AR view did not turn to landscape")
        screenshot("AR preview landscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil { self.app.windows.firstMatch.frame.width < self.app.windows.firstMatch.frame.height })

        storm.tap()
        let open = app.buttons["ar.openOnMap"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        screenshot("AR preview selected")
        open.tap()
        // The tracked cell wins over its box, as core's deep links settle it.
        let link = app.webViews.staticTexts["link=?layer=cells3d&cell=2026100402050000012345"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), "The map never received the storm's link")
        XCTAssertFalse(app.buttons["ar.close"].exists)
    }

    /// The page's share buttons reach the system share sheet, with a link
    /// back to the map's own host and nothing else.
    @MainActor
    func testPageShareOpensShareSheet() async throws {
        let server = URL(string: "http://127.0.0.1:18765/")!
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        app.terminate()
        app.launchEnvironment = ["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]
        app.launch()
        completeOnboardingWithoutPermissions()
        XCTAssertTrue(app.webViews.staticTexts["share=true"].waitForExistence(timeout: 15),
                      "The page learns before it loads that the app can share")

        // The system's share sheet, as XCTest sees it on iOS 27.
        let sheet = app.otherElements["ActivityListView"]
        app.webViews.buttons["Share elsewhere"].tap()
        XCTAssertFalse(sheet.waitForExistence(timeout: 3), "A link to another host is not shared")

        app.webViews.buttons["Share view"].tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The share sheet never appeared")
        XCTAssertTrue(sheet.cells["Copy"].waitForExistence(timeout: 5), "The link can be copied")
        let header = sheet.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Fixture view · meteocool"))
        XCTAssertTrue(header.firstMatch.waitForExistence(timeout: 5), "The sheet's header names what is shared")
        screenshot("Share sheet")
    }

    /// The bell beside the logo opens the past alerts; a fresh simulator has none.
    @MainActor
    func testPastAlertsOpenFromTheBell() throws {
        app.launchEnvironment["MC_TEST_MAP"] = "1"
        app.launch()
        completeOnboardingWithoutPermissions()
        tap("map.alerts")
        XCTAssertTrue(app.navigationBars["Past Alerts"].waitForExistence(timeout: 10), "The bell opens the past alerts")
        XCTAssertTrue(app.staticTexts["No Alerts Yet"].exists || app.tables["pastAlerts"].exists, "Empty, or the list")
        screenshot("Past alerts")
        app.navigationBars.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["map.alerts"].waitForExistence(timeout: 5), "Back on the map")
    }

    /// Picks a mode under Settings, About, Mode, and goes back to the map.
    private func selectMode(_ mode: String) {
        tap("map.settings")
        let row = app.staticTexts["Mode"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0 ..< 6 where !row.isHittable { app.tables.firstMatch.swipeUp() }
        row.tap()
        let option = app.tables["settings.options"].staticTexts[mode]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        tap("picker.save")
        XCTAssertTrue(app.staticTexts[mode].waitForExistence(timeout: 5))
        tap("Done")
    }

    /// The logbook, the bell and AR on the web map only in Experimental
    /// Features: hidden in production, there as soon as the mode is picked,
    /// with no restart, and gone again on the way back. The bell is beside
    /// the logo, the logbook under it.
    func testExperimentalControlsFollowTheMode() {
        app.terminate()
        app.launchArguments.removeAll { $0 == "-environment" || $0 == "staging" }
        app.launch()
        completeOnboardingWithoutPermissions()
        let logo = app.buttons["map.logo"], bell = app.buttons["map.alerts"]
        let log = app.buttons["map.stormLog"], ar = app.buttons["map.ar"]
        XCTAssertTrue(logo.waitForExistence(timeout: 10))

        func check(experimental: Bool, file: StaticString = #filePath, line: UInt = #line) {
            for (name, control) in [("logbook", log), ("bell", bell), ("AR", ar)] {
                let settled = experimental ? control.waitForExistence(timeout: 5) : control.waitForNonExistence(timeout: 5)
                XCTAssertTrue(settled, "\(name) \(experimental ? "shown" : "hidden")", file: file, line: line)
            }
            if experimental {
                XCTAssertTrue(bell.isHittable, file: file, line: line)
                XCTAssertLessThan(bell.frame.minX - logo.frame.maxX, 20, "The bell beside the logo", file: file, line: line)
                XCTAssertGreaterThan(log.frame.minY, logo.frame.maxY, "The logbook under the logo", file: file, line: line)
            }
        }

        check(experimental: false)
        screenshot("Production map controls")
        selectMode("Experimental Features")
        check(experimental: true)
        screenshot("Experimental map controls")
        selectMode("Production")
        check(experimental: false)
    }

    /// Three quick taps on the logo throw confetti over the map, which takes
    /// no touches and clears itself away.
    func testLogoTripleTapThrowsConfetti() {
        completeOnboardingWithoutPermissions()
        let logo = app.buttons["map.logo"]
        XCTAssertTrue(logo.waitForExistence(timeout: 10))
        let confetti = app.descendants(matching: .any)["map.confetti"].firstMatch
        logo.tap()
        XCTAssertFalse(confetti.waitForExistence(timeout: 1), "One tap throws no confetti")
        // Past the run of taps the single one started.
        Thread.sleep(forTimeInterval: 1.2)
        logo.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        XCTAssertTrue(confetti.waitForExistence(timeout: 3), "Three taps throw confetti")
        screenshot("Confetti over the web map")
        tap("map.settings")
        XCTAssertTrue(app.switches["Enable Notifications"].waitForExistence(timeout: 5), "Settings opens through the confetti")
        tap("Done")
        XCTAssertTrue(confetti.waitForNonExistence(timeout: 8), "The confetti clears itself away")
    }

    /// The storm log from the map, against the recorder's made-up log: off
    /// until turned on, which wipes what the server had; then the list in
    /// the order picked, an entry on its map with what the storm brought, the
    /// share sheet, and wiping it.
    @MainActor
    func testStormLogListsOpensSharesAndDeletes() async throws {
        let server = try await startStormLogRecorder()
        tap("map.stormLog")
        XCTAssertTrue(app.staticTexts["Your Area, Not Your Address"].waitForExistence(timeout: 10), "The first open asks first")
        screenshot("Storm log onboarding")
        tap("Turn On")
        let empty = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No storms yet'")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "Turned on, the log starts empty")
        let afterTurningOn = try await stormLogRequests(server)
        XCTAssertEqual(afterTurningOn, ["DELETE"], "Turning it on wipes what was logged before")

        // A storm passes: the recorder's log is back, as after a wipe a storm would be logged again.
        try await resetRecorder(server)
        app.navigationBars.buttons["Done"].tap()
        tap("map.stormLog")
        let list = app.tables["stormLog"]
        XCTAssertTrue(list.cells.element(boundBy: 2).waitForExistence(timeout: 10), "Once on, the log opens straight away")
        let entry = { (text: String) in list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch }
        XCTAssertTrue(entry("Cabin · 6.8 km away").exists, "A place's entry names the place and how close")
        XCTAssertTrue(entry("Still near").exists, "An entry whose storm is still near says so")
        // A row reads as one element inside its cell: the storm, the place, when and what it brought.
        let row = { (index: Int) in list.cells.element(boundBy: index).descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS ' storm, '")).firstMatch.label }
        let first = { row(0) }
        // The recorder sends the oldest first; the app orders them itself.
        XCTAssertEqual(app.buttons["stormLog.sort"].value as? String, "Most Recent", "The order in use is named above the list")
        XCTAssertEqual([row(0), row(1), row(2)].map { $0.components(separatedBy: ",")[0] },
                       ["Weak storm", "Strong storm", "Moderate storm"], "Still near first, then newest first")
        screenshot("Storm log")

        sortStormLog(by: "Severity")
        XCTAssertTrue(waitUntil { first().hasPrefix("Strong storm") }, "Strongest first: \(first())")
        screenshot("Storm log by severity")
        app.navigationBars.buttons["Done"].tap()
        tap("map.stormLog")
        XCTAssertTrue(list.cells.element(boundBy: 2).waitForExistence(timeout: 10))
        XCTAssertTrue(first().hasPrefix("Strong storm"), "The order is remembered: \(first())")

        list.cells.element(boundBy: 0).tap()
        let detail = app.tables["stormLog.detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.staticTexts["Overhead"].exists)
        XCTAssertTrue(detail.staticTexts["11.3 km"].exists, "The echo top")
        XCTAssertTrue(detail.staticTexts["27"].exists, "The strikes")
        XCTAssertTrue(app.maps.firstMatch.exists, "The track is drawn on a map")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Near here'")).firstMatch
            .waitForExistence(timeout: 5), "The point is an area near here, not a pin")
        screenshot("Storm log entry")

        app.navigationBars.buttons["Share"].tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The share sheet never appeared")
        screenshot("Storm log share sheet")
        // Outside the sheet a tap closes it: above a half-height sheet, below
        // one that opens from the share button at the top.
        let sheetAtTop = sheet.frame.midY < app.windows.firstMatch.frame.midY
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: sheetAtTop ? 0.85 : 0.3)).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !sheet.exists })
        app.navigationBars["Strong storm"].buttons.element(boundBy: 0).tap() // back to the list

        let delete = list.cells.staticTexts["Delete Log"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirm = app.sheets.buttons["Delete Log"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Deleting asks first")
        confirm.tap()
        XCTAssertTrue(empty.waitForExistence(timeout: 10), "An empty log says how storms are logged")
        screenshot("Storm log, empty")
        let afterDeleting = try await stormLogRequests(server)
        XCTAssertEqual(afterDeleting.last, "DELETE")
    }

    /// "Not Now" leaves the log off and asks nothing of the server; turned on
    /// and off again, it is wiped and asks again next time.
    @MainActor
    func testStormLogStaysOffUntilTurnedOnAndTurnsOff() async throws {
        let server = try await startStormLogRecorder()
        tap("map.stormLog")
        tap("Not Now")
        XCTAssertTrue(app.buttons["map.stormLog"].waitForExistence(timeout: 5), "Back on the map")
        let whileOff = try await stormLogRequests(server)
        XCTAssertEqual(whileOff, [], "Off, the log is neither read nor written")

        tap("map.stormLog")
        tap("Turn On")
        XCTAssertTrue(app.tables["stormLog"].exists || app.staticTexts["Storm Log"].waitForExistence(timeout: 10))
        // Empty after the wipe: turning off is offered beside the empty log.
        tap("Turn Off Storm Log")
        let confirm = app.sheets.buttons["Turn Off"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Turning off asks first")
        screenshot("Storm log, turning off")
        confirm.tap()
        XCTAssertTrue(app.buttons["map.stormLog"].waitForExistence(timeout: 10), "Turned off, the log closes")
        let afterTurningOff = try await stormLogRequests(server)
        XCTAssertEqual(afterTurningOff, ["DELETE", "DELETE"], "On wipes, and off wipes again")

        tap("map.stormLog")
        XCTAssertTrue(app.buttons["Turn On"].waitForExistence(timeout: 10), "Off again, it asks again")
    }

    /// The native map, on by default, opens the storm log from beside its logo too.
    @MainActor
    func testStormLogOpensFromTheNativeMap() async throws {
        let server = try await startStormLogRecorder(nativeMap: true)
        tap("map.stormLog")
        tap("Turn On")
        XCTAssertTrue(app.navigationBars["Storm Log"].waitForExistence(timeout: 10), "The log opens over the native map")
        let afterTurningOn = try await stormLogRequests(server)
        XCTAssertEqual(afterTurningOn, ["DELETE"])
        screenshot("Storm log over the native map")
    }

    // MARK: - Storm proximity mode

    private var stormCard: XCUIElement { app.buttons["stormProximity.card"] }

    /// Off, nothing is asked and nothing appears, storm or no storm. "Not
    /// Now" leaves it off, "Turn On" brings the storm's card at once, and
    /// switching it off takes the card away. The first registration is
    /// another test's: `testStormProximitySwitchReachesAPI`.
    @MainActor
    func testStormProximityStaysOffUntilTurnedOn() async throws {
        app.launchArguments += ["-pushNotification", "YES"]
        let server = try await startStormLogRecorder(environment: ["MC_STORM_POLL": "1"])
        try await putStorm(server, .approaching)
        XCTAssertFalse(stormCard.waitForExistence(timeout: 4), "Nothing appears while the mode is off")
        let whileOff = try await stormRequests(server)
        XCTAssertEqual(whileOff, 0, "Off, the backend is not asked")

        tap("map.settings")
        let toggle = stormProximitySwitch()
        XCTAssertEqual(toggle.value as? String, "0", "Off unless turned on")
        toggle.tap()
        let message = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'When a storm is heading for you'")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Turning it on asks first")
        screenshot("Storm proximity onboarding")
        tap("Not Now")
        XCTAssertTrue(waitUntil { toggle.exists && toggle.value as? String == "0" }, "Not Now leaves it off")
        toggle.tap()
        tap("Turn On")
        XCTAssertTrue(waitUntil { toggle.exists && toggle.value as? String == "1" }, "Turned on")
        screenshot("Storm proximity in Settings")
        tap("Done")
        XCTAssertTrue(stormCard.waitForExistence(timeout: 10), "Turned on, the storm's card appears")

        tap("map.settings")
        stormProximitySwitch().tap()
        XCTAssertTrue(waitUntil { toggle.value as? String == "0" }, "It is switched off directly")
        tap("Done")
        XCTAssertTrue(stormCard.waitForNonExistence(timeout: 5), "Turned off, the card goes")
        let afterwards = try await stormRequests(server)
        try await Task.sleep(for: .seconds(3))
        let later = try await stormRequests(server)
        XCTAssertEqual(later, afterwards, "And the backend is asked no more")
    }

    /// The registration carries the mode once it is on, and the storm's Live
    /// Activity tokens are offered; switched off, both are withdrawn. Needs
    /// permissions really granted (`GRANTS` in scripts/test.sh).
    @MainActor
    func testStormProximitySwitchReachesAPI() async throws {
        let server = recorder
        do { try await resetRecorder(server) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs and use a fresh simulator for permission grants") }
        onboardGrantingPermissions(recorder: server.absoluteString)
        let first = try await waitForBody(server, "/post_location") { _ in true }
        XCTAssertEqual(first?["stormProximity"] as? Bool, false, "Off unless turned on")

        tap("map.settings")
        stormProximitySwitch().tap()
        tap("Turn On")
        let on = try await waitForBody(server, "/post_location") { $0["stormProximity"] as? Bool == true }
        XCTAssertNotNil(on, "Turning it on must reach the server at once")
        let offered = try await waitForBody(server, "/v3/mobile/storm_activity") { $0["enabled"] as? Bool == true }
        XCTAssertEqual(offered?["token"] as? String, String(repeating: "a", count: 64), "The storm's Live Activity is offered")

        stormProximitySwitch().tap()
        let off = try await waitForBody(server, "/post_location") { $0["stormProximity"] as? Bool == false }
        XCTAssertNotNil(off, "Turning it off must reach the server at once")
        let withdrawn = try await waitForBody(server, "/v3/mobile/storm_activity") { $0["enabled"] as? Bool == false }
        XCTAssertNotNil(withdrawn, "Its Live Activity is withdrawn")
        XCTAssertTrue(withdrawn?["startToken"] is NSNull && withdrawn?["activityToken"] is NSNull, "\(withdrawn ?? [:])")
    }

    /// Production has none of it, with the mode still turned on from before:
    /// no card, no switch, nothing asked, and a registration that says off.
    /// So it is on the way there, and at a launch there.
    @MainActor
    func testStormProximityIsNotInProduction() async throws {
        let server = recorder
        do { try await resetRecorder(server) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs and use a fresh simulator for permission grants") }
        app.launchArguments += ["-stormProximityEnabled", "YES"]
        app.launchEnvironment["MC_STORM_POLL"] = "1"
        try await putStorm(server, .approaching)
        onboardGrantingPermissions(recorder: server.absoluteString)
        XCTAssertTrue(stormCard.waitForExistence(timeout: 20), "The card, in Experimental Features")
        let on = try await waitForBody(server, "/post_location") { $0["stormProximity"] as? Bool == true }
        XCTAssertNotNil(on)
        let running = try await waitForBody(server, "/v3/mobile/storm_activity") { $0["enabled"] as? Bool == true }
        XCTAssertNotNil(running)

        /// Forgets the requests; the storm goes with them, and is put back.
        func forget() async throws {
            try await resetRecorder(server)
            try await putStorm(server, .approaching)
        }

        /// Nothing of it from here on, whatever the recorder has.
        func expectNothing(_ when: String) async throws {
            XCTAssertTrue(stormCard.waitForNonExistence(timeout: 5), "No card \(when)")
            let off = try await waitForBody(server, "/post_location") { $0["stormProximity"] as? Bool == false }
            XCTAssertNotNil(off, "Registered without it \(when)")
            try await forget()
            XCTAssertFalse(stormCard.waitForExistence(timeout: 4), "Still no card \(when)")
            let asked = try await stormRequests(server)
            XCTAssertEqual(asked, 0, "The backend is not asked \(when)")
            let offered = try await recorded(server).contains {
                $0["path"] as? String == "/v3/mobile/storm_activity" && ($0["body"] as? [String: Any])?["enabled"] as? Bool == true
            }
            XCTAssertFalse(offered, "No activity is offered \(when)")
            tap("map.settings")
            let table = app.tables.firstMatch
            XCTAssertTrue(table.waitForExistence(timeout: 10))
            for _ in 0 ..< 4 {
                XCTAssertFalse(app.switches["Storm Proximity"].exists, "No switch \(when)")
                table.swipeUp(velocity: .slow)
            }
            tap("Done")
        }

        // Everything kept, but no argument that would hold the mode where it is.
        app.terminate()
        app.launchArguments.removeAll { ["--ui-test-reset", "-environment", "staging"].contains($0) }
        try await forget()
        app.launch()
        try await expectNothing("at a launch in Production")
        selectMode("Experimental Features")
        XCTAssertTrue(stormCard.waitForExistence(timeout: 20), "Back where it is offered")
        try await forget()
        selectMode("Production")
        try await expectNothing("after the switch to Production")
    }

    @MainActor
    func testStormCardOverTheWebMap() async throws {
        try await followStorm(nativeMap: false)
    }

    @MainActor
    func testStormCardOverTheNativeMap() async throws {
        try await followStorm(nativeMap: true)
    }

    /// A storm from its approach to its end: the card in each phase, clear of
    /// the map's controls, and its details.
    @MainActor
    private func followStorm(nativeMap: Bool) async throws {
        let map = nativeMap ? "native map" : "web map"
        let server = try await startStormCard(nativeMap: nativeMap)
        XCTAssertFalse(stormCard.waitForExistence(timeout: 3), "No storm, no card")

        try await putStorm(server, .approaching)
        try await expectCard("Storm heading for you", "in 12 minutes", "Expected around")
        for control in ["map.logo", "map.alerts", "map.stormLog", "map.layers", "map.settings", "map.location"] {
            let button = app.buttons[control]
            XCTAssertTrue(button.isHittable, "\(control) is covered")
            XCTAssertFalse(stormCard.frame.intersects(button.frame), "The card is over \(control)")
        }
        screenshot("Storm approaching, \(map)")

        stormCard.tap()
        let details = app.navigationBars["Storm Proximity"]
        XCTAssertTrue(details.waitForExistence(timeout: 5), "A tap opens the details")
        screenshot("Storm details, \(map)")
        // At full height: the list has no rows for what is below its edge.
        app.swipeUp()
        for fact in ["About 9 km away", "Top 11.4 km", "Hail", "Lightning within 10 km, last 10 min: 14"] {
            XCTAssertTrue(app.staticTexts[fact].waitForExistence(timeout: 5), "Missing: \(fact)")
        }
        XCTAssertFalse(app.staticTexts["Lightning can reach you here: get indoors now."].exists, "Strikes alone order nobody indoors")
        let official = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'meteocool is not an official warning service'")).firstMatch
        XCTAssertTrue(official.waitForExistence(timeout: 5), "What it is worth is said")
        screenshot("Storm details, expanded, \(map)")
        // The system's own button, which iOS 27 labels "close".
        details.buttons.matching(NSPredicate(format: "label ==[c] 'close'")).firstMatch.tap()
        XCTAssertTrue(details.waitForNonExistence(timeout: 5))

        try await putStorm(server, .beside)
        try await expectCard("Storm passing nearby", "in 15 minutes", "Passes about 3 km north of you")
        screenshot("Storm passing beside, \(map)")
        try await putStorm(server, .distant)
        try await expectCard("Storm heading for you", "More than 20 minutes away")
        XCTAssertFalse(stormCard.label.contains("in 2"), "No time is made up: \(stormCard.label)")
        screenshot("Storm approaching without a time, \(map)")
        try await putStorm(server, .due)
        try await expectCard("Storm heading for you", "Any minute now")
        screenshot("Storm due, \(map)")
        try await putStorm(server, .overhead)
        try await expectCard("Storm over you", "Lightning can strike anywhere around it")
        screenshot("Storm overhead, \(map)")
        try await putStorm(server, .passing)
        try await expectCard("Storm moving away", "About 4 km north of you now")
        screenshot("Storm moving away, \(map)")
        for (outcome, title) in [("turned_away", "Storm no longer heading for you"), ("died", "The storm has faded"),
                                 ("passed", "The storm has passed")] {
            try await putStorm(server, .ended(outcome, title))
            try await expectCard(title, "Lightning can still strike nearby")
            screenshot("Storm ended, \(outcome), \(map)")
        }
        XCTAssertTrue(stormCard.waitForNonExistence(timeout: 75), "An ended storm's card goes away by itself")
    }

    /// Closed, the card stays away for that storm until it is overhead; an
    /// old answer says that it is old.
    @MainActor
    func testStormCardClosesUntilTheStormIsHere() async throws {
        let server = try await startStormCard(nativeMap: true)
        try await putStorm(server, .approaching)
        XCTAssertTrue(stormCard.waitForExistence(timeout: 10))
        tap("stormProximity.close")
        XCTAssertTrue(stormCard.waitForNonExistence(timeout: 5), "Closed")
        try await putStorm(server, .beside)
        XCTAssertFalse(stormCard.waitForExistence(timeout: 4), "It stays closed for this storm")
        try await putStorm(server, .overhead)
        try await expectCard("Storm over you")
        tap("stormProximity.close")
        XCTAssertTrue(stormCard.waitForNonExistence(timeout: 5))

        try await putStorm(server, nil)
        try await Task.sleep(for: .seconds(3))
        var old = StormFixture.approaching
        old.fields["seen"] = 16 * 60
        try await putStorm(server, old)
        try await expectCard("Storm heading for you", "No recent update")
        screenshot("Storm out of date")
        try await putStorm(server, nil)
        XCTAssertTrue(stormCard.waitForNonExistence(timeout: 10), "No storm any more")
    }

    /// Dark, and at the largest text: the card keeps to its place, and the
    /// details scroll to their end.
    @MainActor
    func testStormCardInDarkAndLargeText() async throws {
        XCUIDevice.shared.appearance = .dark
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        let server = try await startStormCard(nativeMap: true)
        try await putStorm(server, .approaching)
        XCTAssertTrue(stormCard.waitForExistence(timeout: 10))
        screenshot("Storm approaching, dark")
        stormCard.tap()
        XCTAssertTrue(app.navigationBars["Storm Proximity"].waitForExistence(timeout: 5))
        screenshot("Storm details, dark")

        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(stormCard.waitForExistence(timeout: 20))
        for control in ["map.logo", "map.stormLog", "map.layers", "map.settings"] {
            XCTAssertFalse(stormCard.frame.intersects(app.buttons[control].frame), "The card is over \(control)")
        }
        screenshot("Storm approaching, largest text")
        // An iPad turns; a phone's map stays upright.
        XCUIDevice.shared.orientation = .landscapeLeft
        try await Task.sleep(for: .seconds(1))
        screenshot("Storm approaching, largest text, on its side")
        XCUIDevice.shared.orientation = .portrait
        try await Task.sleep(for: .seconds(1))
        stormCard.tap()
        XCTAssertTrue(app.navigationBars["Storm Proximity"].waitForExistence(timeout: 5))
        screenshot("Storm details, largest text")
        let official = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'meteocool is not an official warning service'")).firstMatch
        for _ in 0 ..< 8 where !(official.exists && official.isHittable) { app.swipeUp() }
        XCTAssertTrue(official.isHittable, "The details scroll to their last line")
        screenshot("Storm details, largest text, the end")
    }

    /// A state for the recorder (`/storm-fixture`), its times counted from now.
    private struct StormFixture {
        var fields: [String: Any]

        init(_ phase: String, _ title: String, _ detail: String, over: Bool = true, _ more: [String: Any] = [:]) {
            fields = ["phase": phase, "over": over, "headline": ["title": title, "detail": detail]].merging(more) { $1 }
        }

        static let measured: [String: Any] = ["top": 11.4, "hail": true, "strikes": 14]
        /// Twenty seconds over, so that it reads 12 while a test looks.
        static let approaching = StormFixture("approaching", "Storm heading for you", "Expected around {at:arrival}",
                                              measured.merging(["arrivesIn": 740, "away": 9]) { $1 })
        static let beside = StormFixture("approaching", "Storm passing nearby", "Passes about 3 km north of you around {at:arrival}", over: false,
                                         ["arrivesIn": 920, "away": 12, "km": 3, "side": "n", "strikes": 0])
        static let distant = StormFixture("approaching", "Storm heading for you", "More than 20 minutes away", ["strikes": 0])
        static let due = StormFixture("approaching", "Storm heading for you", "Any minute now", ["arrivesIn": 60, "away": 1, "strikes": 3])
        static let overhead = StormFixture("overhead", "Storm over you", "Lightning can strike anywhere around it",
                                           measured.merging(["away": 0]) { $1 })
        static let passing = StormFixture("passing", "Storm moving away", "About 4 km north of you now", ["away": 4, "side": "n", "strikes": 6])
        static func ended(_ outcome: String, _ title: String) -> StormFixture {
            StormFixture("ended", title, "Lightning can still strike nearby", ["outcome": outcome, "strikes": 1])
        }
    }

    private func putStorm(_ server: URL, _ storm: StormFixture?) async throws {
        var request = URLRequest(url: server.appendingPathComponent("storm-fixture"))
        request.httpMethod = "PUT"
        request.httpBody = try storm.map { try JSONSerialization.data(withJSONObject: $0.fields) } ?? Data("null".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    /// Relaunches with the mode on, asking the recorder every second.
    @MainActor
    private func startStormCard(nativeMap: Bool) async throws -> URL {
        app.launchArguments += ["-pushNotification", "YES", "-stormProximityEnabled", "YES"]
        return try await startStormLogRecorder(nativeMap: nativeMap, environment: ["MC_STORM_POLL": "1"])
    }

    /// Waits for the card to say all of `texts`, as VoiceOver reads it.
    @MainActor
    private func expectCard(_ texts: String..., file: StaticString = #filePath, line: UInt = #line) async throws {
        XCTAssertTrue(stormCard.waitForExistence(timeout: 10), "No card for: \(texts)", file: file, line: line)
        let card = stormCard
        let said = waitUntil(timeout: 10) { card.exists && texts.allSatisfy { card.label.contains($0) } }
        XCTAssertTrue(said, "\(texts) in: \(card.exists ? card.label : "no card")", file: file, line: line)
    }

    /// The mode's switch in Settings, scrolled to.
    private func stormProximitySwitch() -> XCUIElement {
        let toggle = app.switches["Storm Proximity"]
        let table = app.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        for _ in 0 ..< 6 where !(toggle.exists && toggle.isHittable) { table.swipeUp(velocity: .slow) }
        XCTAssertTrue(toggle.exists, "Settings has no Storm Proximity switch")
        return toggle
    }

    private func recorded(_ server: URL) async throws -> [[String: Any]] {
        let (data, _) = try await URLSession.shared.data(from: server.appendingPathComponent("requests"))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["requests"] as? [[String: Any]] ?? []
    }

    /// How often the backend was asked for the storm.
    private func stormRequests(_ server: URL) async throws -> Int {
        try await recorded(server).filter { $0["path"] as? String == "/v3/mobile/storm" }.count
    }

    /// The last body posted to `path`, once it is as wanted.
    private func waitForBody(_ server: URL, _ path: String, _ wanted: ([String: Any]) -> Bool) async throws -> [String: Any]? {
        for _ in 0 ..< 60 {
            let last = try await recorded(server).last { $0["path"] as? String == path }?["body"] as? [String: Any]
            if let last, wanted(last) { return last }
            try await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Relaunches against the loopback recorder, its log full again, past
    /// onboarding: on the web map, or on the native map, which skips it.
    @MainActor
    private func startStormLogRecorder(nativeMap: Bool = false, environment: [String: String] = [:]) async throws -> URL {
        let server = recorder
        do { _ = try await URLSession.shared.data(from: server.appendingPathComponent("map/recover")) }
        catch { throw XCTSkip("Start node tests/mobile-api-recorder.mjs") }
        try await resetRecorder(server)
        app.terminate()
        if nativeMap {
            app.launchArguments.append("--native-map")
            app.launchEnvironment = environment.merging(["MC_TEST_API_URL": server.absoluteString]) { $1 }
            app.launch()
        } else {
            app.launchEnvironment = environment.merging(["MC_TEST_API_URL": server.absoluteString, "MC_TEST_MAP": "1"]) { $1 }
            app.launch()
            completeOnboardingWithoutPermissions()
        }
        return server
    }

    /// Another recorder may hold the usual port: `TEST_RUNNER_MC_RECORDER_PORT` names this one's.
    private var recorder: URL {
        URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["MC_RECORDER_PORT"] ?? "18765")/")!
    }

    private func resetRecorder(_ server: URL) async throws {
        var reset = URLRequest(url: server.appendingPathComponent("requests"))
        reset.httpMethod = "DELETE"
        _ = try await URLSession.shared.data(for: reset)
    }

    /// The methods of the storm log requests the recorder saw, in order.
    private func stormLogRequests(_ server: URL) async throws -> [String] {
        let (data, _) = try await URLSession.shared.data(from: server.appendingPathComponent("requests"))
        let recorded = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["requests"] as? [[String: Any]] ?? []
        return recorded.filter { $0["path"] as? String == "/v4/storm-log" }.compactMap { $0["method"] as? String }
    }

    @MainActor
    private func sortStormLog(by order: String) {
        tap("stormLog.sort")
        tap(order)
        XCTAssertEqual(app.buttons["stormLog.sort"].value as? String, order, "The button names the new order")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// Drags the mode picker until a button in it is wholly on screen.
    /// By frame: `isHittable` throws for a button scrolled right out of view.
    private func scrollIntoView(_ element: XCUIElement) {
        let picker = app.scrollViews.containing(.button, identifier: "ar.mode.live").firstMatch
        let screen = app.windows.firstMatch.frame
        for _ in 0 ..< 10 {
            let frame = element.frame
            if frame.minX >= screen.minX + 4 && frame.maxX <= screen.maxX - 4 { return }
            let start = picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: frame.midX > screen.midX ? -150 : 150, dy: 0))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }
}
