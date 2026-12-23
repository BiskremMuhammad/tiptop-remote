import XCTest

/// Real touches and keys. The first tests use the demo's own computers. The others need a computer that listens on this Mac and logs
/// what it gets: run them with TEST_RUNNER_TIPTOP_HOST=<port>.
final class TiptopUITests: XCTestCase {
    private let app = XCUIApplication()
    private var screen: XCUIElement { app.descendants(matching: .any)["screen"].firstMatch }

    override func setUp() { continueAfterFailure = false }

    private func start(_ environment: [String: String]) {
        app.launchEnvironment = environment
        app.launch()
    }
    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
    /// Never waits for the app to settle: the picture always moves.
    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { screen.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    func testOpenAndLeave() {
        start(["TIPTOP_DEMO": "1"])
        app.buttons["Open"].tap()
        XCTAssert(screen.waitForExistence(timeout: 30))
        app.buttons["Leave"].tap()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
    }

    func testPIN() {
        start(["TIPTOP_DEMO": "pin"])
        app.buttons["Open"].tap()
        XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 30))
        for digit in "111111" { app.buttons[String(digit)].tap() }
        XCTAssert(app.staticTexts["Wrong PIN. 4 tries left."].waitForExistence(timeout: 20))
        for digit in "246810" { app.buttons[String(digit)].tap() }
        XCTAssert(screen.waitForExistence(timeout: 30))
    }

    /// Leaving the app closes the computer, and coming back asks again.
    func testBackgroundCloses() {
        start(["TIPTOP_DEMO": "1"])
        app.buttons["Open"].tap()
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        XCTAssertFalse(screen.exists)
    }

    private func openTestComputer() throws {
        guard let port = ProcessInfo.processInfo.environment["TIPTOP_HOST"] else { throw XCTSkip("needs TIPTOP_HOST") }
        start(["TIPTOP_DEMO": "1", "TIPTOP_HOST": port])
        app.buttons["Pair"].tap()
        XCTAssert(app.buttons["Yes, pair"].waitForExistence(timeout: 30))
        picture("code")
        app.buttons["Yes, pair"].tap()
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
        sleep(2)
    }

    func testHands() throws {
        try openTestComputer()
        picture("open")
        at(0.5, 0.5).tap()
        at(0.25, 0.5).doubleTap()
        at(0.75, 0.5).press(forDuration: 1)
        at(0.3, 0.45).press(forDuration: 0.05, thenDragTo: at(0.7, 0.55))
        screen.pinch(withScale: 2.5, velocity: 2)
        picture("zoomed")
        at(0.5, 0.5).tap()
        app.buttons["Keyboard"].tap()
        sleep(1)
        picture("typing")
        app.buttons["Escape"].tap()
        app.buttons["Command"].tap()
        picture("command")
        app.keys["c"].tap()
        app.keys["h"].tap()
        app.keys["i"].tap()
        app.keys["delete"].tap()
        app.buttons["Hide keyboard"].tap()
        app.buttons["Leave"].tap()
    }

    func testMouseAndKeyboard() throws {
        try openTestComputer()
        at(0.4, 0.5).hover()
        at(0.6, 0.5).rightClick()
        at(0.5, 0.5).scroll(byDeltaX: 0, deltaY: -60)
        for key in ["a", "c", "v", "w", "q", "n", "z", "f", "p", ",", "h", "m", "t"] where key != "h" { screen.typeKey(key, modifierFlags: .command) }
        screen.typeKey(.leftArrow, modifierFlags: .option)
        screen.typeKey(.escape, modifierFlags: [])
        screen.typeKey("x", modifierFlags: [.control, .shift])
        picture("keys")
        app.buttons["Leave"].tap()
    }
}
