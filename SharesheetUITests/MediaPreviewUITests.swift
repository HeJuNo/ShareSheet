import XCTest

/// Repro for the media viewer: after a swipe the pages must stay centred.
@MainActor
final class MediaPreviewUITests: XCTestCase {
    func testSwipingMediaPages() throws {
        let app = try openDetail()

        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        sleep(2)
        shot("page-1")
        XCTAssertCentered(app.images["Media 1 of 3"].firstMatch, in: app)

        app.swipeLeft()
        sleep(1)
        shot("page-2")
        XCTAssertCentered(app.images["Media 2 of 3"].firstMatch, in: app)

        app.swipeLeft()
        sleep(1)
        shot("page-3")
        XCTAssertCentered(app.images["Media 3 of 3"].firstMatch, in: app)

        app.swipeRight()
        sleep(1)
        shot("page-2-back")
        XCTAssertCentered(app.images["Media 2 of 3"].firstMatch, in: app)
    }

    func testOpensAtTappedMedia() throws {
        let app = try openDetail()

        let thumb = app.buttons["Media 3 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        sleep(2)
        shot("opened-at-page-3")
        XCTAssertCentered(app.images["Media 3 of 3"].firstMatch, in: app)
    }

    func testSharesCurrentMediaFromViewer() throws {
        let app = try openDetail()

        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let share = app.buttons["Share current media"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10), app.debugDescription)
        share.tap()

        assertShareSheet(in: app)
        shot("share-current-media")
    }

    func testSharesVideoFromViewer() throws {
        let app = try openDetail("Mixed Media")

        let thumb = app.buttons["Media 2 of 5, video"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let share = app.buttons["Share current media"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 15), app.debugDescription)
        share.tap()

        assertShareSheet(in: app)
        let caption = app.otherElements["LP.CaptionBar.TopCaption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 5), app.debugDescription)
        print("SHARE CAPTION:", caption.label)
        XCTAssertEqual(caption.label, "mixed-2")
        shot("share-video")
    }

    func testShareFollowsSwipedPage() throws {
        let app = try openDetail()

        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()
        app.swipeLeft()
        sleep(1)

        let share = app.buttons["Share current media"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10), app.debugDescription)
        share.tap()

        assertShareSheet(in: app)
        let caption = app.otherElements["LP.CaptionBar.TopCaption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 5), app.debugDescription)
        print("SHARE CAPTION:", caption.label)
        XCTAssertEqual(caption.label, "media-test-2")
        shot("share-page-2")
    }

    func testSharesAllMediaFromDetail() throws {
        let app = try openDetail()

        let shareAll = app.buttons["Share all media"].firstMatch
        XCTAssertTrue(shareAll.waitForExistence(timeout: 10), app.debugDescription)
        shareAll.tap()

        assertShareSheet(in: app)
        shot("share-all-media")
    }

    func testPinchZoomsPhoto() throws {
        let app = try openDetail()
        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let image = app.images["Media 1 of 3"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(image.value as? String, "100%")
        image.pinch(withScale: 2, velocity: 1)
        sleep(1)
        print("PHOTO ZOOM:", image.value as? String ?? "nil")
        XCTAssertNotEqual(image.value as? String, "100%")
        image.pinch(withScale: 0.1, velocity: -1)
        sleep(1)
        XCTAssertEqual(image.value as? String, "100%")
        shot("photo-zoom")
    }

    func testZoomedPageDoesNotSwipe() throws {
        let app = try openDetail()
        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let image = app.images["Media 1 of 3"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
        image.pinch(withScale: 2, velocity: 1)
        sleep(1)
        XCTAssertNotEqual(image.value as? String, "100%")

        let before = centerPixels(XCUIScreen.main.screenshot())
        app.swipeLeft()
        sleep(1)
        let after = centerPixels(XCUIScreen.main.screenshot())
        XCTAssertNotNil(before)
        XCTAssertNotEqual(before, after, "the media did not pan while zoomed")
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(
            app.images["Media 2 of 3"].firstMatch.frame.minX, screen.width - 1,
            "the pager moved while zoomed")

        image.pinch(withScale: 0.1, velocity: -1)
        sleep(1)
        XCTAssertEqual(image.value as? String, "100%")
        app.swipeLeft()
        sleep(1)
        XCTAssertCentered(app.images["Media 2 of 3"].firstMatch, in: app)
        shot("zoom-page-lock")
    }

    func testRotationResetsZoom() throws {
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = try openDetail()
        let thumb = app.buttons["Media 1 of 3, image"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let image = app.images["Media 1 of 3"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
        image.pinch(withScale: 2, velocity: 1)
        sleep(1)
        XCTAssertNotEqual(image.value as? String, "100%")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        let rotated = app.images["Media 1 of 3"].firstMatch
        XCTAssertTrue(rotated.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(rotated.value as? String, "100%")
        XCTAssertCentered(rotated, in: app)
        app.swipeLeft()
        sleep(1)
        XCTAssertCentered(app.images["Media 2 of 3"].firstMatch, in: app)
        shot("zoom-rotated")
    }

    func testPinchZoomsVideo() throws {
        let app = try openDetail("Mixed Media")
        let thumb = app.buttons["Media 2 of 5, video"].firstMatch
        XCTAssertTrue(thumb.waitForExistence(timeout: 10), app.debugDescription)
        thumb.tap()

        let video = app.descendants(matching: .any)["Video 2 of 5"].firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(video.value as? String, "100%")
        video.pinch(withScale: 2, velocity: 1)
        sleep(1)
        print("VIDEO ZOOM:", video.value as? String ?? "nil")
        XCTAssertNotEqual(video.value as? String, "100%")
        video.pinch(withScale: 0.1, velocity: -1)
        sleep(1)
        XCTAssertEqual(video.value as? String, "100%")
        shot("video-zoom")
    }

    /// Local probe: the mixed sample (image, video, HEIC, WebP, audio) shows which thumbnails Quick Look cannot make.
    func testMixedMediaThumbnails() throws {
        let app = XCUIApplication()
        app.launch()
        let unsorted = app.staticTexts["Unsorted"].firstMatch
        XCTAssertTrue(unsorted.waitForExistence(timeout: 15), app.debugDescription)
        unsorted.tap()
        let item = app.staticTexts["Mixed Media"].firstMatch
        guard item.waitForExistence(timeout: 10) else { throw XCTSkip("Seed Mixed Media first.") }
        item.tap()

        let first = app.buttons["Media 1 of 5, image"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
        sleep(5)
        shot("mixed-strip-1")
        first.swipeLeft()
        sleep(2)
        shot("mixed-strip-2")
        app.buttons["Media 3 of 5, image"].firstMatch.swipeLeft()
        sleep(2)
        shot("mixed-strip-3")
    }

    /// Local probe with a real Spotify track: load the official preview, open the audio page and play it.
    func testSpotifyPreviewLoadsAndPlays() throws {
        let app = XCUIApplication()
        app.launch()
        let unsorted = app.staticTexts["Unsorted"].firstMatch
        XCTAssertTrue(unsorted.waitForExistence(timeout: 15), app.debugDescription)
        unsorted.tap()
        let item = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS %@", "spotify.com/track", "Jestofunk")).firstMatch
        guard item.waitForExistence(timeout: 10) else { throw XCTSkip("Seed Spotify Test first.") }
        item.tap()

        let load = app.buttons["Load media"].firstMatch
        if load.waitForExistence(timeout: 3) { load.tap() }  // the second run already has the media

        let audio = app.buttons["Media 2 of 2, audio clip"].firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 60), app.debugDescription)
        shot("spotify-loaded")
        audio.tap()

        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        play.tap()
        sleep(2)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists, "the preview player did not start")
        shot("spotify-playing")
    }

    /// The system share sheet: its activity list, or the sheet itself on this iOS.
    private func assertShareSheet(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        if app.otherElements["ActivityListView"].waitForExistence(timeout: 10) { return }
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
    }

    /// A seeded item from the simulator library; skipped where the seed is not present.
    private func openDetail(_ title: String = "Media Test") throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()

        let unsorted = app.staticTexts["Unsorted"].firstMatch
        XCTAssertTrue(unsorted.waitForExistence(timeout: 15), app.debugDescription)
        unsorted.tap()

        let item = app.staticTexts[title].firstMatch
        guard item.waitForExistence(timeout: 10) else {
            throw XCTSkip("Seed SimulatorLibrary/Unsorted/\(title).md with its media files first.")
        }
        item.tap()
        return app
    }

    /// The page must keep the full screen width and start at its left edge after every swipe.
    private func XCTAssertCentered(_ image: XCUIElement, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let screen = app.windows.firstMatch.frame
        print("FRAME:", image.frame, "screen:", screen)
        XCTAssertTrue(image.exists, file: file, line: line)
        XCTAssertEqual(image.frame.minX, 0, accuracy: 1, file: file, line: line)
        XCTAssertEqual(image.frame.width, screen.width, accuracy: 1, file: file, line: line)
    }

    /// Pixel data of the middle third of the screen, away from the status bar and the viewer's overlays.
    private func centerPixels(_ screenshot: XCUIScreenshot) -> Data? {
        guard let cg = screenshot.image.cgImage,
              let cropped = cg.cropping(to: CGRect(x: 0, y: cg.height / 3, width: cg.width, height: cg.height / 3)),
              let data = cropped.dataProvider?.data
        else { return nil }
        return data as Data
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
