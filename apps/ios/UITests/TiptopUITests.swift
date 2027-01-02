import XCTest
import notify

/// Real touches and keys. The first tests use the demo's own computers. The others need a computer that listens on this Mac and logs
/// what it gets: run them with TEST_RUNNER_TIPTOP_HOST=<port>.
final class TiptopUITests: XCTestCase {
    private let app = XCUIApplication()
    private var screen: XCUIElement { app.descendants(matching: .any)["screen"].firstMatch }

    override func setUp() { continueAfterFailure = false }

    /// TEST_RUNNER_TIPTOP_SIZE=AccessibilityXXXL runs any of these tests with the system's largest text.
    private var size = ProcessInfo.processInfo.environment["TIPTOP_SIZE"]
    /// TEST_RUNNER_TIPTOP_LOOK=dark, without changing the simulator.
    private var look = ProcessInfo.processInfo.environment["TIPTOP_LOOK"]

    private func start(_ environment: [String: String], small: Bool = false) {
        // The app remembers the list from one test to the next.
        app.launchEnvironment = ["TIPTOP_LIST": "0"].merging(environment) { $1 }
        app.launchArguments = (size.map { ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + $0] } ?? []) + (look.map { ["-appearance", $0] } ?? []) + (small ? ["-smallControls", "YES"] : [])
        app.launch()
    }
    private func press(_ button: String) {
        XCTAssert(app.buttons[button].waitForExistence(timeout: 30), button)
        if button == "Leave" {
            // While the picture comes, the way out fades and the bar takes its place. Both have this button, but only for that moment.
            let all = app.buttons.matching(NSPredicate(format: "label == 'Leave'"))
            for _ in 0..<20 where all.count > 1 { usleep(250_000) }
            XCTAssertEqual(all.count, 1, "The way out goes away")
        }
        app.buttons[button].tap()
    }
    /// The name stands between marks that nobody sees, for names in another direction of writing.
    private static func noLongerPaired(_ name: String) -> String { "\u{2068}\(name)\u{2069} is no longer paired. Pair it again." }
    /// The page for opening a computer names it. The one for the app itself says "Enter your PIN".
    private var pinTitle: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'PIN to open '")).firstMatch }
    private func noLongerPaired(_ name: String) -> XCUIElement { app.staticTexts[Self.noLongerPaired(name)] }
    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
    /// Never waits for the app to settle: the picture always moves.
    private func at(_ x: Double, _ y: Double) -> XCUICoordinate { screen.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    func testOpenAndLeave() {
        start(["TIPTOP_DEMO": "1"])
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        press("Leave")
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
    }

    /// Signing in on the first page, and what to do when there is no computer yet.
    func testFirstStart() {
        start(["TIPTOP_DEMO": "empty", "TIPTOP_ACCOUNT": "signin", "TIPTOP_FIRST": "welcome"])
        XCTAssert(app.staticTexts["Your desktops at your fingertips"].waitForExistence(timeout: 30))
        XCTAssert(app.buttons["Continue with Apple"].isHittable && app.buttons["Continue with Google"].isHittable)
        XCTAssertFalse(app.buttons["Settings"].exists)
        sleep(1)
        picture("welcome")
        press("Not now")
        XCTAssert(app.buttons["Sign in"].waitForExistence(timeout: 5) && app.buttons["Settings"].exists)
        start(["TIPTOP_DEMO": "empty", "TIPTOP_ACCOUNT": "devices", "TIPTOP_FIRST": "welcome"])
        XCTAssert(app.staticTexts["Now your computer"].waitForExistence(timeout: 30))
        sleep(1)
        picture("no-computer")
        press("Send link")
        XCTAssert(app.otherElements["ActivityListView"].waitForExistence(timeout: 15))
        picture("send-link")
    }

    /// The words are measured first, and then the picture goes, as there is no room for it. A page that isn't drawn again after a change shows here, too.
    func testFirstPageWithLargestText() {
        let only = size
        defer { size = only }
        size = "AccessibilityXXXL"
        for n in 1...5 {
            start(["TIPTOP_DEMO": "empty", "TIPTOP_ACCOUNT": "signin", "TIPTOP_FIRST": "welcome"])
            for name in ["Continue with Apple", "Continue with Google"] {
                let button = app.buttons[name]
                XCTAssert(button.waitForExistence(timeout: 30), "\(name), start \(n)")
                sleep(1)
                XCTAssert(button.isHittable && app.frame.contains(button.frame), "\(name) is all there, start \(n)")
            }
            app.terminate()
        }
    }

    /// Every step of adding a device, on both sides.
    func testAddingADevice() {
        for (scene, title, buttons) in [("waiting", "Open Tiptop on your other device", ["I don’t have my other devices", "Cancel"]), ("code", "Same code there?", ["Yes, same code", "No", "Cancel"]), ("agreed", "Now say yes there", ["No", "Cancel"]),
                                        ("ended", "Not added", ["Ask again", "I don’t have my other devices", "Cancel"]), ("unsure", "Not finished yet", ["Ask again", "Cancel"]), ("request", "Is this new iPhone yours?", ["Yes, it’s mine", "No"]), ("approve", "Does New iPhone show this code?", ["Yes, add it", "No"])] {
            start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": scene])
            let words = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", title, title.replacingOccurrences(of: "New iPhone", with: "\u{2068}New iPhone\u{2069}"))).firstMatch
            XCTAssert(words.waitForExistence(timeout: 30), scene)
            // The page has to be all there.
            sleep(1)
            for button in buttons { XCTAssert(app.buttons[button].isHittable, "\(scene): \(button)") }
            XCTAssertFalse(app.buttons["MacBook Air"].isHittable, "\(scene): the computers behind it can't be reached")
            picture("adding-\(scene)")
        }
        start(["TIPTOP_DEMO": "empty", "TIPTOP_ACCOUNT": "ended"])
        press("I don’t have my other devices")
        XCTAssert(app.staticTexts["Enter your recovery code"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Continue"].isEnabled)
        sleep(1)
        picture("adding-recovery")
        press("Back")
        XCTAssert(app.staticTexts["Not added"].waitForExistence(timeout: 10))
    }

    /// While a computer is open, what is pressed for a question of this device doesn't reach it, nothing stays down there, and afterwards the keys are its own again.
    func testKeysBehindAPage() throws {
        let heard = URL(filePath: "/tmp/tiptop-heard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: heard) }
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices", "TIPTOP_HEARD": heard.path])
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        press("Keyboard")
        if app.buttons["Continue"].waitForExistence(timeout: 3) { app.buttons["Continue"].tap() }
        XCTAssert(app.buttons["Hide keyboard"].waitForExistence(timeout: 5))
        app.typeKey("a", modifierFlags: [])
        app.typeKey("p", modifierFlags: [])
        XCTAssert(app.staticTexts["Is this new iPhone yours?"].waitForExistence(timeout: 10))
        sleep(1)
        picture("page-while-open")
        for key in ["a", "\r", XCUIKeyboardKey.escape.rawValue] { app.typeKey(key, modifierFlags: []) }
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Nothing can be typed")
        press("No")
        XCTAssert(app.buttons["Hide keyboard"].waitForExistence(timeout: 5))
        sleep(1)
        picture("after-the-page")
        app.typeKey("a", modifierFlags: [])
        sleep(1)
        let all = try String(contentsOf: heard, encoding: .utf8).split(separator: "\n").map(String.init)
        // 4 is A and 19 is P, which may be let go just before the page is there.
        XCTAssertEqual(all.filter { $0 != "19 up" }, ["4 down", "4 up", "19 down", "all up", "4 down", "4 up"])
    }

    /// VoiceOver doesn't find the list behind an open computer, and finds it again afterwards.
    func testNothingBehindAnOpenComputer() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        press("Home server")
        XCTAssert(screen.waitForExistence(timeout: 30))
        sleep(3)
        XCTAssertFalse(app.buttons["MacBook Air"].exists)
        press("Leave")
        XCTAssert(app.buttons["MacBook Air"].waitForExistence(timeout: 10))
    }

    /// It says what it waits for, and what went wrong stands in place of the state, with a button that tries again.
    func testNoAnswer() {
        start(["TIPTOP_DEMO": "silent"])
        press("Open")
        XCTAssert(app.staticTexts["Connecting…"].waitForExistence(timeout: 5))
        picture("connecting")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' to open '")).firstMatch.exists, "Nothing asks yet")
        XCTAssert(app.staticTexts["Didn’t answer. Is it awake?"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["Ready"].exists)
        sleep(1)
        picture("no-answer")
        // It belongs to this computer only.
        app.swipeLeft()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 5) && app.staticTexts["Ready"].exists)
        app.swipeRight()
        press("Try again")
        XCTAssert(app.staticTexts["Connecting…"].waitForExistence(timeout: 5))
        press("Cancel")
        XCTAssert(app.staticTexts["Ready"].waitForExistence(timeout: 5) && app.buttons["Open"].exists, "Called off, there is nothing to say")
    }

    /// A tap on the computer itself opens it, and asks as the button does. The air around it, a swipe and a name being typed don't.
    func testOpeningOnThePicture() {
        start(["TIPTOP_DEMO": "pin"])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        sleep(2)
        let open = app.buttons["Open"], asks = pinTitle, laptop = above("MacBook Air", 0.45, 0.35)
        // Right of its lid and above its keyboard: inside the picture, but not on the laptop.
        above("MacBook Air", 0.82, 0.5).tap()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "In the air of its picture")
        laptop.press(forDuration: 0.05, thenDragTo: place(0.05, 0.4))
        XCTAssert(app.buttons["Studio Mac"].waitForExistence(timeout: 5))
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "Swiped")
        XCTAssert(open.exists)
        laptop.press(forDuration: 0.05, thenDragTo: place(0.9, 0.4))
        press("MacBook Air")
        XCTAssert(app.textFields.firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssert(app.textFields.firstMatch.isHittable)
        picture("renaming")
        XCTAssertFalse(open.exists && open.isHittable, "The button is away while the name is typed")
        place(0.45, 0.3).tap()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "While renaming")
        app.textFields.firstMatch.typeText("\n")
        XCTAssert(open.waitForExistence(timeout: 5))
        sleep(1)
        laptop.tap()
        XCTAssert(asks.waitForExistence(timeout: 30))
        sleep(1)
        picture("pin")
        for digit in "246810" { app.buttons[String(digit)].tap() }
        XCTAssert(screen.waitForExistence(timeout: 30))
    }
    /// The list of computers: one tap opens a row and asks as always, one that is away doesn't open, and everything is reachable from the row.
    func testList() {
        start(["TIPTOP_DEMO": "pin", "TIPTOP_COMPUTERS": "8"])
        let list = app.buttons["Show as list"], carousel = app.buttons["Show as carousel"], asks = pinTitle
        XCTAssert(list.waitForExistence(timeout: 30) || carousel.exists)
        if carousel.exists { carousel.tap(); XCTAssert(app.buttons["Open"].waitForExistence(timeout: 5)) }
        list.tap()
        let air = app.buttons["MacBook Air"], away = app.buttons["Studio Mac"]
        XCTAssert(air.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Change look"].exists)
        XCTAssertFalse(app.buttons["Open"].exists)
        sleep(2)
        picture("list")
        away.tap()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "One that is away")
        air.swipeUp()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "Scrolled")
        air.swipeDown()
        sleep(1)
        air.tap()
        XCTAssert(asks.waitForExistence(timeout: 30))
        sleep(1)
        picture("list-opening")
        press("Cancel")
        XCTAssert(air.waitForExistence(timeout: 10))
        sleep(2)

        // The choice stays, also when the app starts again.
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "stays"])
        XCTAssert(air.waitForExistence(timeout: 30))
        sleep(2)
        air.press(forDuration: 1.2)
        XCTAssert(app.buttons["Rename"].waitForExistence(timeout: 5))
        picture("list-menu")
        press("Rename")
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        sleep(1)
        picture("list-rename")
        field.typeText(" 2\n")
        let named = app.buttons["MacBook Air 2"]
        XCTAssert(named.waitForExistence(timeout: 5))
        // The three dots at the end of the row.
        named.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -28, dy: 0)).tap()
        press("Change look")
        XCTAssert(app.buttons["Slim"].waitForExistence(timeout: 5))
        sleep(1)
        picture("list-look")
        press("Done")
        XCTAssert(named.waitForExistence(timeout: 5))
        named.tap()
        XCTAssert(screen.waitForExistence(timeout: 30))
        press("Leave")
        XCTAssert(named.waitForExistence(timeout: 20))
        sleep(2)
        picture("list-after")
        carousel.tap()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 5))
        sleep(1)
        picture("list-carousel")
    }

    /// The fades at the top and the bottom, and the plate under a row that is held.
    func testListEdges() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "24"])
        let list = app.buttons["Show as list"], carousel = app.buttons["Show as carousel"], air = app.buttons["MacBook Air"], last = app.buttons["Attic Mac 3"]
        XCTAssert(app.buttons["Settings"].waitForExistence(timeout: 30))
        if list.exists { list.tap() }
        XCTAssert(air.waitForExistence(timeout: 10))
        sleep(2)
        let from = place(0.6, 0.6), before = air.frame.minY
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -50)), withVelocity: 60, thenHoldForDuration: 0.6)
        sleep(1)
        print("under scrolled by", before - air.frame.minY)
        picture("list-scrolled")
        for _ in 0..<8 { app.swipeUp(velocity: .fast) }
        sleep(1)
        print("under free below the last row", app.frame.maxY - last.frame.maxY)
        XCTAssertGreaterThanOrEqual(app.frame.maxY - last.frame.maxY, 47)
        picture("list-end")
        for _ in 0..<8 { app.swipeDown(velocity: .fast) }
        sleep(1)
        air.press(forDuration: 1.2)
        XCTAssert(app.buttons["Rename"].waitForExistence(timeout: 5))
        picture("list-held")
        place(0.5, 0.95).tap()
        sleep(1)
        XCTAssertFalse(app.buttons["Rename"].exists)
        carousel.tap()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 5))
    }

    /// For a film of the change between the two views, and of opening from a row. TEST_RUNNER_TIPTOP_COMPUTERS says how many there are.
    func testListGlide() throws {
        let given = ProcessInfo.processInfo.environment
        guard let devices = given["TIPTOP_DEVICES"] else { throw XCTSkip("Without TIPTOP_DEVICES") }
        var environment = ["TIPTOP_DEMO": "1", "TIPTOP_WALLPAPERS": given["TIPTOP_WALLPAPERS"] ?? "1", "TIPTOP_DEVICES": devices]
        environment["TIPTOP_COMPUTERS"] = given["TIPTOP_COMPUTERS"]
        start(environment)
        let list = app.buttons["Show as list"], carousel = app.buttons["Show as carousel"], air = app.buttons["MacBook Air"]
        XCTAssert(app.buttons["Settings"].waitForExistence(timeout: 30))
        XCTAssert(list.waitForExistence(timeout: 5))
        // Quickly through all of them and back.
        for _ in 0..<7 { place(0.85, 0.4).press(forDuration: 0.01, thenDragTo: place(0.1, 0.4), withVelocity: .fast, thenHoldForDuration: 0) }
        for _ in 0..<7 { place(0.15, 0.4).press(forDuration: 0.01, thenDragTo: place(0.9, 0.4), withVelocity: .fast, thenHoldForDuration: 0) }
        sleep(3)
        for _ in 0..<2 {
            list.tap()
            sleep(2)
            carousel.tap()
            sleep(2)
        }
        list.tap()
        sleep(2)
        // Again before it has arrived.
        carousel.tap(); list.tap()
        sleep(2)
        air.tap()
        XCTAssert(screen.waitForExistence(timeout: 30))
        sleep(2)
        press("Leave")
        XCTAssert(air.waitForExistence(timeout: 20))
        sleep(2)
        carousel.tap()
        sleep(2)
    }

    /// On every size, upright and on its side: rows that don't touch, a long name that ends before the dots, and the last row above the keyboard while it gets a new name.
    /// TEST_RUNNER_TIPTOP_SIDE=1 turns the device, TEST_RUNNER_TIPTOP_COMPUTERS says how many there are; the last one has to be paired, as with 7.
    func testListRoom() {
        let given = ProcessInfo.processInfo.environment, side = given["TIPTOP_SIDE"] != nil, count = given["TIPTOP_COMPUTERS"] ?? "7"
        XCUIDevice.shared.orientation = side ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        var environment = ["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": count]
        if let devices = given["TIPTOP_DEVICES"] { environment["TIPTOP_DEVICES"] = devices; environment["TIPTOP_WALLPAPERS"] = given["TIPTOP_WALLPAPERS"] ?? "1" }
        start(environment)
        let list = app.buttons["Show as list"], server = app.buttons["Home server"], last = app.buttons["Workshop PC"], title = side ? "side" : "room"
        XCTAssert(app.buttons["Settings"].waitForExistence(timeout: 30))
        if list.exists { list.tap() }
        XCTAssert(server.waitForExistence(timeout: 10))
        sleep(2)
        let names = ["Home server", "MacBook Air", "MacBook Pro", "Office PC", "Studio Mac", "Travel laptop", "Workshop PC"]
        let frames = names.map { app.buttons[$0].frame }
        print("under", title, app.frame.size, "rows", frames.map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" })
        XCTAssertGreaterThanOrEqual(frames[0].minY, app.buttons["Settings"].frame.maxY - 1, "Clear of the buttons at the top")
        for (one, next) in zip(frames, frames.dropFirst()) { XCTAssertEqual(one.maxY, next.minY, accuracy: 1) }
        for one in frames { XCTAssert(one.minX >= 0 && one.maxX <= app.frame.width && one.width <= 640.5 && one.height >= 95.5, "\(one)") }
        picture("list-\(title)")
        for _ in 0..<4 where !last.isHittable || last.frame.maxY > app.frame.maxY - 16 { app.swipeUp() }
        sleep(1)
        XCTAssertGreaterThanOrEqual(app.frame.maxY - last.frame.maxY, 15)
        last.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -28, dy: 0)).tap()
        press("Rename")
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 5))
        sleep(2)
        let keys = app.keyboards.firstMatch
        print("under", title, "field", field.frame, "keyboard", keys.exists ? keys.frame : .zero)
        XCTAssert(field.isHittable)
        // Its frame begins at the letters. The bar above them, with suggestions or shortcuts, is up to 55 high.
        if keys.exists { XCTAssertLessThanOrEqual(field.frame.maxY + 8, keys.frame.minY - 55, "Above the keyboard") }
        picture("list-\(title)-typing")
        field.typeText(" on the long table by the window, second floor\n")
        let long = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Workshop PC on'")).firstMatch
        XCTAssert(long.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertLessThanOrEqual(long.frame.width, frames[0].width + 0.5)
        XCTAssertLessThanOrEqual(long.frame.height, frames[0].height + 0.5, "A long name stays on one line")
        picture("list-\(title)-long")
    }

    /// The computer that was pressed is the one that opens, and pressing a second one at the same moment does nothing.
    func testPressedOneOpens() throws {
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        let one = "MacBook Air", other = "MacBook Pro"
        let asks = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' to open '")).firstMatch
        XCTAssert(app.buttons[one].waitForExistence(timeout: 30))
        sleep(2)
        for (first, second) in [(one, other), (other, one), (one, other)] {
            try Fingers.tap([app.buttons[first], app.buttons[second]])
            try opensWhatItNames(asks, one: [first, second])
        }
        // Called off, the next one asks again.
        start(["TIPTOP_DEMO": "pin", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        let pin = pinTitle
        XCTAssert(app.buttons[one].waitForExistence(timeout: 30))
        sleep(2)
        app.buttons[one].tap()
        XCTAssert(pin.waitForExistence(timeout: 30))
        press("Cancel")
        XCTAssert(app.buttons[other].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons[other].tap()
        XCTAssert(pin.waitForExistence(timeout: 30), "It asks again")
        for digit in "246810" { app.buttons[String(digit)].tap() }
        XCTAssertEqual(opened(), [other])
    }

    /// The name in the bar above the picture of the open computer.
    private func opened() -> [String] {
        XCTAssert(app.buttons["Keyboard"].waitForExistence(timeout: 30))
        sleep(1)
        return app.staticTexts.allElementsBoundByIndex.filter { $0.frame.maxY < 100 && $0.frame.height > 0 }.map(\.label).filter { $0.hasPrefix("MacBook") }
    }

    /// It asks, names the computer, and that one opens. Then back home.
    private func opensWhatItNames(_ asks: XCUIElement, one of: [String]) throws {
        XCTAssert(asks.waitForExistence(timeout: 10), "It asks")
        let question = asks.label
        let name = try XCTUnwrap(of.first { question.hasSuffix(" to open \u{2068}\($0)\u{2069}") }, question)
        XCTAssertEqual(opened(), [name], question)
        press("Leave")
        XCTAssert(app.buttons["MacBook Air"].waitForExistence(timeout: 20))
        sleep(2)
    }

    /// Scrolled to its end, the list is where it was after a computer was open.
    func testListStaysWhereItWas() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "7", "TIPTOP_LIST": "1"])
        let last = app.buttons["Workshop PC"]
        XCTAssert(last.waitForExistence(timeout: 30))
        sleep(2)
        for _ in 0..<3 { app.swipeUp(); sleep(1) }
        let before = last.frame
        XCTAssertLessThanOrEqual(before.maxY, app.frame.maxY - 16)
        last.tap()
        press("Leave")
        XCTAssert(last.waitForExistence(timeout: 20))
        sleep(3)
        XCTAssertEqual(before.minY, last.frame.minY, accuracy: 1)
    }

    /// A message takes the place of the state, and another tap tries again.
    func testListMessage() {
        start(["TIPTOP_DEMO": "forgotten", "TIPTOP_COMPUTERS": "3"])
        let list = app.buttons["Show as list"], air = app.buttons["MacBook Air"]
        XCTAssert(app.buttons["Settings"].waitForExistence(timeout: 30))
        if list.exists { list.tap() }
        XCTAssert(air.waitForExistence(timeout: 5))
        sleep(2)
        let next = app.buttons["MacBook Pro"], before = air.frame.height
        air.tap()
        sleep(4)
        let message = air.value as? String ?? ""
        print("under message", message, before, air.frame, next.exists ? next.frame : .zero)
        XCTAssertEqual(message, Self.noLongerPaired("MacBook Air"), "The message is in its row")
        picture("list-message")
        app.buttons["Show as carousel"].tap()
        XCTAssert(app.buttons["Pair"].waitForExistence(timeout: 5) || app.buttons["Open"].exists)
    }

    /// The computer goes from the list right after it couldn't be opened. What happened is still said, and every row can be reached.
    func testListMessageOfOneThatIsGone() {
        start(["TIPTOP_DEMO": "leaves", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        let air = app.buttons["MacBook Air"], message = app.buttons[Self.noLongerPaired("MacBook Air")]
        XCTAssert(air.waitForExistence(timeout: 30))
        sleep(2)
        air.tap()
        XCTAssert(air.waitForNonExistence(timeout: 20), "It goes from the list")
        XCTAssert(message.waitForExistence(timeout: 5), "What happened is still said")
        sleep(1)
        picture("list-message-gone")
        XCTAssert(app.frame.contains(message.frame), "\(message.frame)")
        app.swipeUp(velocity: .fast)
        sleep(1)
        let last = app.buttons.allElementsBoundByIndex.filter { $0.frame.height > 80 }.map(\.frame.maxY).max() ?? 0
        picture("list-message-gone-end")
        XCTAssertLessThan(last, message.frame.minY, "The last row stands clear of it")
        message.tap()
        XCTAssert(message.waitForNonExistence(timeout: 3), "A press takes it away")
    }

    /// A message that doesn't say itself which computer it is about has the name above it, and goes by itself after 10 seconds.
    func testListMessageGoesByItself() {
        start(["TIPTOP_DEMO": "leaves", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        let attic = app.buttons["Attic Mac"], message = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Attic Mac' AND label CONTAINS 'said no'")).firstMatch
        XCTAssert(attic.waitForExistence(timeout: 30))
        app.swipeUp(velocity: .fast)
        sleep(2)
        attic.tap()
        XCTAssert(attic.waitForNonExistence(timeout: 20), "It goes from the list")
        XCTAssert(message.waitForExistence(timeout: 5), "What happened is still said")
        let began = Date.now
        sleep(1)
        picture("list-message-name")
        XCTAssert(message.waitForNonExistence(timeout: 15), "It goes by itself")
        XCTAssertGreaterThan(Date.now.timeIntervalSince(began), 8)
    }

    /// The row of a computer that is away opens nothing. Held, it looks like any other, and its menu works.
    func testHoldingOneThatIsAway() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_COMPUTERS": "8", "TIPTOP_LIST": "1"])
        let away = app.buttons["Studio Mac"], near = app.buttons["Office PC"]
        XCTAssert(away.waitForExistence(timeout: 30))
        sleep(3)
        XCTAssert(near.isEnabled && !away.isEnabled, "VoiceOver says that it isn't available")
        XCTAssertEqual(away.value as? String, "Not on this network")
        for one in [near, away] {
            if one.frame.maxY > app.frame.maxY - 60 { app.swipeUp(); sleep(1) }
            one.press(forDuration: 1.2)
            sleep(1)
            picture("held-\(one == away ? "away" : "near")")
            XCTAssert(app.buttons["Change look"].isHittable)
            place(0.5, 0.95).tap()
            sleep(2)
        }
        near.tap()
        XCTAssert(screen.waitForExistence(timeout: 30), "A tap after the menu opens as before")
        press("Leave")
        XCTAssert(away.waitForExistence(timeout: 20))
        sleep(2)
        near.press(forDuration: 1.2)
        XCTAssert(app.buttons["Change look"].waitForExistence(timeout: 5), "Its menu comes again after it was open")
        XCTAssertFalse(screen.exists)
        place(0.5, 0.95).tap()
        sleep(2)
        away.tap()
        sleep(2)
        XCTAssert(away.exists && app.buttons["Settings"].exists, "Nothing opens")
        away.press(forDuration: 1.2)
        press("Rename")
        XCTAssert(app.textFields.firstMatch.waitForExistence(timeout: 5))
    }

    private func place(_ x: Double, _ y: Double) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
    /// Above the name of the computer in front, in widths of the screen: the computer stands there at the same place on every phone.
    private func above(_ name: String, _ x: Double, _ up: Double) -> XCUICoordinate {
        let name = app.buttons[name].frame, width = app.frame.width
        return place(0, 0).withOffset(CGVector(dx: x * width, dy: name.minY - up * width))
    }

    /// Its words belong to the switch, so the middle of it isn't where one can press.
    /// Pressed as long as a finger does, and once more if that didn't move it. Measured: on a busy Mac touches reach the simulator late, and then
    /// the system's switch gets one now and then and doesn't move, before PR 77 too. Only for switches: nothing else here gets a second try.
    private func flip(_ one: XCUIElement) {
        let before = one.value as? String
        func moves() -> Bool {
            one.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).press(forDuration: 0.1)
            for _ in 0..<20 where one.value as? String == before { usleep(100_000) }
            return one.value as? String != before
        }
        if moves() { return }
        print("switch: first touch lost")
        XCTAssert(moves(), "The switch moves")
    }

    /// The computers send their wallpapers, as real ones do, and each has its switch. It needs pictures with black screens: TEST_RUNNER_TIPTOP_DEVICES is their folder.
    func testRealWallpapers() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_WALLPAPERS": ProcessInfo.processInfo.environment["TIPTOP_WALLPAPERS"] ?? "1"])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        sleep(4)
        picture("wallpaper-mac")
        press("Change look")
        let one = app.switches["Real wallpaper"], all = app.switches["Real wallpapers"]
        XCTAssert(one.waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches.count, 1)
        sleep(2)
        picture("wallpaper-look")
        flip(one)
        sleep(2)
        XCTAssertEqual(one.value as? String, "0")
        picture("wallpaper-off")
        press("Done")
        press("Settings")
        XCTAssert(all.waitForExistence(timeout: 5))
        for _ in 0..<4 where !all.isHittable { app.swipeUp() }
        picture("wallpaper-settings")
        flip(all)
        press("Done")
        press("Change look")
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Off in Settings'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(one.exists)
        sleep(1)
        picture("wallpaper-off-for-all")
        press("Done")
        press("Settings")
        for _ in 0..<4 where !all.isHittable { app.swipeUp() }
        flip(all)
        press("Done")
        sleep(1)
        app.swipeLeft()
        sleep(4)
        picture("wallpaper-windows")
        press("Open")
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
        press("Leave")
        sleep(2)
        picture("wallpaper-after")
    }

    /// Two quick taps open it once. Behind another page the picture does nothing.
    func testPicturePressedTwiceAndBehindPages() {
        start(["TIPTOP_DEMO": "pin"])
        let open = app.buttons["Open"], asks = pinTitle
        XCTAssert(open.waitForExistence(timeout: 30))
        sleep(2)
        press("Change look")
        sleep(1)
        place(0.45, 0.3).tap()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "Choosing a look")
        press("Done")
        press("Settings")
        sleep(1)
        place(0.45, 0.35).tap()
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "In Settings")
        press("Done")
        XCTAssert(open.waitForExistence(timeout: 5))
        sleep(1)
        above("MacBook Air", 0.45, 0.35).doubleTap()
        XCTAssert(asks.waitForExistence(timeout: 30))
        press("Cancel")
        XCTAssert(open.waitForExistence(timeout: 10))
        XCTAssertFalse(asks.waitForExistence(timeout: 2), "Asked a second time")
    }

    /// Where the button signs in, the picture does too.
    func testSigningInOnThePicture() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "signin"])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        sleep(2)
        for _ in 1...2 { place(0.9, 0.4).press(forDuration: 0.05, thenDragTo: place(0.1, 0.4)); sleep(1) }
        XCTAssert(app.buttons["Pair without an account"].waitForExistence(timeout: 5))
        place(0.5, 0.4).tap()
        XCTAssert(app.buttons["Continue with Google"].waitForExistence(timeout: 10))
    }

    func testPIN() {
        start(["TIPTOP_DEMO": "pin"])
        press("Open")
        XCTAssert(pinTitle.waitForExistence(timeout: 30))
        for digit in "111111" { app.buttons[String(digit)].tap() }
        XCTAssert(app.staticTexts["Wrong PIN. 4 tries left."].waitForExistence(timeout: 20))
        for digit in "246810" { app.buttons[String(digit)].tap() }
        XCTAssert(screen.waitForExistence(timeout: 30))
    }

    /// The shapes that differ most, at rest and facing you: each stands on its shadow and leaves the words below it alone.
    func testShapes() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let shapes = ["classic", "curved", "desk", "slate", "tent"], looks = "tower-classic,desktop-curved,desktop-desk,laptop-slate,laptop-tent"
        start(["TIPTOP_DEMO": "pin", "TIPTOP_WALLPAPERS": "1", "TIPTOP_LOOKS": looks])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        sleep(6)
        for (i, name) in shapes.enumerated() {
            if i > 0 { app.swipeLeft(); sleep(1) }
            picture("shape-\(name)-rest")
            press("Open")
            XCTAssert(app.staticTexts["PIN to open \u{2068}\(name.capitalized)\u{2069}"].waitForExistence(timeout: 30))
            sleep(1)
            picture("shape-\(name)-turned")
            press("Cancel")
            XCTAssert(app.buttons["Open"].waitForExistence(timeout: 10))
            sleep(1)
        }
        press("Change look")
        sleep(1)
        picture("shape-look")
        XCUIDevice.shared.orientation = .landscapeLeft
        start(["TIPTOP_DEMO": "1", "TIPTOP_WALLPAPERS": "1", "TIPTOP_LIST": "1"])
        XCTAssert(app.buttons["Tower Mac"].waitForExistence(timeout: 30))
        sleep(4)
        picture("shape-list-side")
        app.buttons["Tower Mac"].tap()
        XCTAssert(app.buttons["Yes, pair"].waitForExistence(timeout: 30))
        sleep(1)
        picture("shape-card-side")
        press("No")
    }

    /// Three of the system's text sizes. Whatever is needed to decide is there and can be pressed, also at the largest one.
    func testTextSize() {
        let sizes = [("normal", "L"), ("large", "XXXL"), ("largest", "AccessibilityXXXL")], only = size
        defer { size = only; XCUIDevice.shared.orientation = .portrait }
        for (name, one) in sizes where only == nil || only == one {
            size = one
            func open(_ environment: [String: String]) {
                app.terminate()
                start(environment.merging(["TIPTOP_WALLPAPERS": "1"]) { $1 })
            }
            func canPress(_ buttons: String...) { for button in buttons { XCTAssert(app.buttons[button].isHittable, "\(button), \(name)") } }
            open(["TIPTOP_DEMO": "pin", "TIPTOP_ACCOUNT": "devices"])
            XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
            sleep(3)
            picture("size-\(name)-home")
            canPress("Open", "Settings", "Change look")
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            picture("size-\(name)-side")
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
            press("Open")
            XCTAssert(pinTitle.waitForExistence(timeout: 30))
            for digit in "111111" { app.buttons[String(digit)].tap() }
            XCTAssert(app.staticTexts["Wrong PIN. 4 tries left."].waitForExistence(timeout: 20))
            sleep(1)
            picture("size-\(name)-pin")
            canPress("1", "0", "Cancel")
            press("Cancel")
            press("Change look")
            sleep(1)
            picture("size-\(name)-look")
            canPress("Done")
            press("Settings")
            sleep(1)
            picture("size-\(name)-settings-1")
            for page in 2...4 { app.swipeUp(); sleep(1); picture("size-\(name)-settings-\(page)") }
            canPress("Done")
            press("Done")
            press("Help")
            sleep(1)
            picture("size-\(name)-help-1")
            app.swipeUp(); sleep(1); picture("size-\(name)-help-2")
            canPress("Done", "Privacy")
            open(["TIPTOP_DEMO": "1", "TIPTOP_LIST": "1"])
            XCTAssert(app.buttons["Tower Mac"].waitForExistence(timeout: 30))
            sleep(3)
            picture("size-\(name)-list")
            // Below the edge with large text.
            for _ in 0..<8 where !app.buttons["Tower Mac"].isHittable { app.swipeUp(velocity: .slow); sleep(1) }
            app.buttons["Tower Mac"].tap()
            XCTAssert(app.buttons["Yes, pair"].waitForExistence(timeout: 30))
            sleep(1)
            picture("size-\(name)-card")
            canPress("Yes, pair", "No")
            press("No")
        }
    }

    /// Every part of the controls, and a press beside them or on the tips closes them.
    func testControls() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (side, turned) in [("upright", UIDeviceOrientation.portrait), ("side", .landscapeLeft)] {
            XCUIDevice.shared.orientation = turned
            start(["TIPTOP_DEMO": "1", "TIPTOP_TIPS": "1"])
            press("Open")
            let begin = app.buttons["Tap anywhere to start"]
            XCTAssert(begin.waitForExistence(timeout: 30))
            sleep(1)
            picture("tips-\(side)")
            XCTAssert(begin.isHittable)
            at(0.5, 0.97).tap()
            XCTAssert(begin.waitForNonExistence(timeout: 5), "A press anywhere starts")
            // Right in the middle, as a finger does.
            app.buttons["Controls"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            for name in ["Send files, to MacBook Air", "Get files, from MacBook Air", "Keyboard", "Tips"] { XCTAssert(app.buttons[name].waitForExistence(timeout: 5), name) }
            sleep(1)
            picture("controls-\(side)")
            press("Get files, from MacBook Air")
            XCTAssert(app.staticTexts["Now hold a file, then tap Copy"].waitForExistence(timeout: 5))
            picture("how-to-\(side)")
            press("Close")
            press("Controls")
            press("Tips")
            XCTAssert(begin.waitForExistence(timeout: 5))
            at(0.5, 0.97).tap()
            press("Controls")
            let tips = app.buttons["Tips"]
            XCTAssert(tips.waitForExistence(timeout: 5))
            at(0.5, 0.97).tap()
            XCTAssert(tips.waitForNonExistence(timeout: 5), "A press beside them closes them")
            app.terminate()
        }
    }

    /// Pictures of the mouse on glass. What it sends is tested in RemoteKit.
    func testMouseOnGlass() {
        defer { XCUIDevice.shared.orientation = .portrait }
        start(["TIPTOP_DEMO": "1", "TIPTOP_TIPS": "1"])
        press("Open")
        let begin = app.buttons["Tap anywhere to start"]
        XCTAssert(begin.waitForExistence(timeout: 30))
        begin.tap()
        press("Controls")
        press("Mouse")
        XCTAssert(app.staticTexts["Your finger moves the pointer"].waitForExistence(timeout: 5))
        sleep(1)
        picture("mouse-controls-upright")
        at(0.5, 0.97).tap()
        XCTAssert(app.staticTexts["Tap with two"].waitForExistence(timeout: 5), "Its tips come the first time")
        sleep(1)
        picture("mouse-tips-upright")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        picture("mouse-tips-side")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        begin.tap()
        press("Controls")
        for _ in 0..<4 { app.buttons["plus"].firstMatch.exists ? app.buttons["plus"].firstMatch.tap() : app.otherElements["Zoom"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap() }
        at(0.5, 0.97).tap()
        sleep(1)
        picture("mouse-zoomed")
        at(0.3, 0.6).press(forDuration: 0.05, thenDragTo: at(0.6, 0.6))
        picture("mouse-moved")
        // The picture glides to its end, and all of the arrow stays in sight.
        for _ in 0..<2 { at(0.1, 0.6).press(forDuration: 0.05, thenDragTo: at(0.95, 0.7), withVelocity: .fast, thenHoldForDuration: 0.4) }
        picture("mouse-edge")
        press("Controls")
        press("Touch")
        XCTAssert(app.staticTexts["Tap where you want to click"].waitForExistence(timeout: 5))
        app.terminate()
    }

    /// One round button instead of the bar: pictures, and that dragging it opens nothing.
    func testSmallControls() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (side, turned) in [("upright", UIDeviceOrientation.portrait), ("side", .landscapeLeft)] {
            XCUIDevice.shared.orientation = turned
            start(["TIPTOP_DEMO": "1", "TIPTOP_TIPS": "1"], small: true)
            press("Open")
            let begin = app.buttons["Tap anywhere to start"], round = app.buttons["Controls"], keyboard = app.buttons["Keyboard"]
            XCTAssert(begin.waitForExistence(timeout: 30))
            sleep(1)
            picture("small-tips-\(side)")
            begin.tap()
            XCTAssert(begin.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Leave"].exists, "The bar is gone")
            sleep(1)
            picture("small-\(side)")
            let middle = round.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), before = round.frame.midX
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: side == "side" ? 300 : 90, dy: 30)))
            XCTAssert(round.frame.midX > before + 50, "It goes along")
            XCTAssertFalse(keyboard.exists, "Dragging opens nothing")
            sleep(1)
            picture("small-moved-\(side)")
            round.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssert(keyboard.waitForExistence(timeout: 5))
            sleep(1)
            picture("small-controls-\(side)")
            press("Get files, from MacBook Air")
            sleep(1)
            picture("small-how-to-\(side)")
            press("Close")
            round.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            press("Leave")
            XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
            app.terminate()
        }
    }

    /// On an upright phone it stands below the name, and the bar stays as high as it was.
    func testSlowConnection() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LATE": "400"])
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        XCTAssert(app.staticTexts["Slow connection"].waitForExistence(timeout: 30))
        sleep(1)
        picture("slow-connection")
        XCTAssert(app.buttons["Leave"].isHittable && app.buttons["Keyboard"].isHittable)
    }

    /// The card with the code says both names when they differ, and its buttons are there also on its side. A long name fits above the keys.
    func testNamesOnTheQuestions() {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (side, turned) in [("upright", UIDeviceOrientation.portrait), ("side", .landscapeLeft)] {
            XCUIDevice.shared.orientation = turned
            let picked = "Grandmother workshop, downstairs computer, \u{645}\u{643}\u{62A}\u{628}"
            start(["TIPTOP_DEMO": "pin", "TIPTOP_LIST": "1", "TIPTOP_ANNOUNCED": picked])
            XCTAssert(app.buttons[picked].waitForExistence(timeout: 30))
            sleep(2)
            app.buttons[picked].tap()
            XCTAssert(app.staticTexts["You picked \u{2068}\(picked)\u{2069}. It will be saved as \u{2068}Tower Mac\u{2069}."].waitForExistence(timeout: 30))
            sleep(1)
            picture("names-card-\(side)")
            let yes = app.buttons["Yes, pair"], window = app.windows.firstMatch.frame, names = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'You picked'")).firstMatch
            if size != nil {
                XCTAssertFalse(yes.isHittable, "Not before both names, \(side)")
                var pulls = 0
                while !yes.isHittable, pulls < 20 {
                    XCTAssertFalse(app.buttons["No"].isHittable, "Below the yes")
                    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                    from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)), withVelocity: .slow, thenHoldForDuration: 0.3)
                    pulls += 1
                }
                XCTAssert(names.frame.maxY < yes.frame.minY && names.frame.maxY < window.maxY, "Both names are passed, \(side)")
                picture("names-card-\(side)-yes")
                for _ in 0..<6 where !app.buttons["No"].isHittable { app.swipeUp(velocity: .slow) }
                sleep(1)
                picture("names-card-\(side)-end")
            }
            XCTAssert(yes.isHittable && app.buttons["No"].isHittable)
            press("No")
            XCTAssert(app.buttons["MacBook Air"].waitForExistence(timeout: 20))
            sleep(1)
            app.buttons["MacBook Air"].press(forDuration: 1.2)
            press("Rename")
            XCTAssert(app.textFields.firstMatch.waitForExistence(timeout: 5))
            sleep(1)
            app.textFields.firstMatch.typeText(" on the desk upstairs by the window\n")
            sleep(2)
            app.buttons["MacBook Air on the desk upstairs by the window"].tap()
            XCTAssert(pinTitle.waitForExistence(timeout: 30))
            for digit in "111111" { app.buttons[String(digit)].tap() }
            XCTAssert(app.staticTexts["Wrong PIN. 4 tries left."].waitForExistence(timeout: 20))
            sleep(1)
            picture("names-pin-\(side)")
            XCTAssert(app.buttons["0"].isHittable && app.buttons["Cancel"].isHittable)
            press("Cancel")
        }
    }

    /// Nothing of the app can be reached before the owner was there: not at the start, and not after leaving it.
    func testLock() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "cancel"])
        let unlock = app.buttons["Unlock"], open = app.buttons["Open"]
        func typePIN(_ pin: String) { for digit in pin { app.buttons[String(digit)].tap() } }
        XCTAssert(unlock.waitForExistence(timeout: 30))
        sleep(2)
        XCTAssertFalse(open.exists || app.buttons["MacBook Air"].exists, "Behind the lock")
        picture("locked")
        press("Use PIN")
        XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 5))
        sleep(1)
        picture("lock-pin")
        typePIN("111111")
        XCTAssert(app.staticTexts["Wrong PIN. 4 tries left."].waitForExistence(timeout: 20))
        typePIN("246810")
        XCTAssert(open.waitForExistence(timeout: 20))
        XCTAssertFalse(unlock.exists)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(unlock.waitForExistence(timeout: 20))
        XCTAssertFalse(open.exists, "Locked again")
        press("Use PIN")
        for left in ["4 tries", "3 tries", "2 tries", "1 try"] {
            typePIN("111111")
            XCTAssert(app.staticTexts["Wrong PIN. \(left) left."].waitForExistence(timeout: 20))
        }
        typePIN("111111")
        XCTAssert(unlock.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Use PIN"].exists, "The PIN is used up")
        XCTAssert(app.staticTexts["Too many wrong PINs."].exists)
        sleep(1)
        picture("lock-used-up")
    }

    /// The weekly report: its question, the switch, and the last one.
    func testWeeklyReport() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices", "TIPTOP_REPORT": "ask"])
        XCTAssert(app.staticTexts["Help make Tiptop better"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Settings"].exists && app.buttons["Settings"].isHittable, "Nothing behind it can be reached")
        sleep(2)
        picture("report-question")
        press("Share")
        XCTAssert(app.staticTexts["Help make Tiptop better"].waitForNonExistence(timeout: 5))
        press("Settings")
        let on = app.switches["Share how Tiptop works for you"]
        XCTAssert(on.waitForExistence(timeout: 10))
        XCTAssertEqual(on.value as? String, "1")
        XCTAssert(app.staticTexts["Nothing sent yet."].exists)
        on.switches.firstMatch.exists ? on.switches.firstMatch.tap() : on.tap()
        XCTAssert(app.staticTexts["Nothing sent yet."].waitForNonExistence(timeout: 5))
        sleep(1)
        picture("report-off")
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices", "TIPTOP_REPORT": "sent"])
        press("Settings")
        let last = app.buttons["See the last report"]
        XCTAssert(last.waitForExistence(timeout: 10))
        if !last.isHittable { app.swipeUp() }
        sleep(1)
        picture("report-sent")
        last.tap()
        XCTAssert(app.staticTexts["The last report"].waitForExistence(timeout: 5))
        sleep(1)
        picture("report-last")
        press("Back")
        XCTAssert(last.waitForExistence(timeout: 5))
    }

    /// Leaving the app for a moment doesn't end the session, and the question waits for its end.
    func testTheQuestionWaitsForTheEnd() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes", "TIPTOP_REPORT": "third"])
        let question = app.staticTexts["Help make Tiptop better"]
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssert(screen.waitForExistence(timeout: 20))
        XCTAssertFalse(question.waitForExistence(timeout: 12), "Never over an open computer")
        press("Leave")
        XCTAssert(question.waitForExistence(timeout: 10))
        press("Don’t share")
        XCTAssert(question.waitForNonExistence(timeout: 5))
    }

    /// The computer closed while the app was away.
    func testTheQuestionIsNotTheFirstThingOnComingBack() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes", "TIPTOP_REPORT": "third", "TIPTOP_STAYS": "2"])
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        sleep(3)
        XCUIDevice.shared.press(.home)
        sleep(6)
        app.activate()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        let question = app.staticTexts["Help make Tiptop better"]
        XCTAssertFalse(question.waitForExistence(timeout: 5))
        XCTAssert(question.waitForExistence(timeout: 20))
    }

    func testUnlocking() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes"])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        press("MacBook Air")
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 10))
        field.typeText(" at home")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(field.waitForExistence(timeout: 20))
        XCTAssertEqual(field.value as? String, "MacBook Air at home", "What was typed is still there")
    }

    /// The system never shows its question.
    func testAQuestionThatNeverComes() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "never"])
        press("Use PIN")
        XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 10))
        for digit in "246810" { app.buttons[String(digit)].tap() }
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
    }

    /// Keys of a connected keyboard belong to the lock while it is there, not to the name behind it.
    func testKeyboardOnTheLock() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "cancel"])
        func unlock() {
            press("Use PIN")
            XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 10))
            for digit in "246810" { app.buttons[String(digit)].tap() }
        }
        unlock()
        press("MacBook Air")
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 10))
        field.typeText(" at home")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(app.buttons["Unlock"].waitForExistence(timeout: 20))
        app.typeKey("x", modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(app.buttons["Use PIN"].waitForExistence(timeout: 20))
        sleep(2)
        unlock()
        XCTAssert(field.waitForExistence(timeout: 20), "It is still being typed")
        XCTAssertEqual(field.value as? String, "MacBook Air at home")
    }

    /// Everything on the lock takes 20 times as long here, so this leaves while the icon glides and the keys fade in.
    func testLeavingWhileTheIconGlides() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "cancel", "TIPTOP_SLOW": "20"])
        press("Use PIN")
        if hasHomeButton {
            XCUIDevice.shared.press(.home)
            sleep(2)
        } else {
            openSwitcher()
            picture("switcher-glide")
            XCTAssertFalse(app.staticTexts["Enter your PIN"].exists || app.buttons["Unlock"].exists, "Covered at once")
        }
        app.activate()
        XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 20) || app.buttons["Unlock"].waitForExistence(timeout: 20))
    }

    func testNoPasscode() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "nopasscode"])
        XCTAssert(app.staticTexts["Tiptop can’t start"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Open"].exists)
        picture("no-passcode")
    }

    // MARK: The lock and the system. For these the simulator pretends to have Face ID or Touch ID.

    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var hasHomeButton: Bool { app.frame.height < 700 }

    private func enroll() {
        var token: Int32 = 0
        notify_register_check("com.apple.BiometricKit.enrollmentChanged", &token)
        notify_set_state(token, 1)
        notify_post("com.apple.BiometricKit.enrollmentChanged")
    }
    private func ownerLooks() { notify_post(hasHomeButton ? "com.apple.BiometricKit_Sim.fingerTouch.match" : "com.apple.BiometricKit_Sim.pearl.match") }
    /// On a busy Mac the system's question can come later than the owner looks. Then they look again, and the log says so: one look has to be enough
    /// for one question, so more than one on a calm Mac means that something asked twice.
    private func ownerLooks(until there: XCUIElement) -> Bool {
        for look in 1...3 {
            ownerLooks()
            if there.waitForExistence(timeout: 10) { return true }
            print("under load: looked \(look) times")
        }
        return false
    }
    private func pull(_ x: Double, from: Double, to: Double) {
        system.coordinate(withNormalizedOffset: CGVector(dx: x, dy: from)).press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: x, dy: to)))
    }

    private func openSwitcher() {
        system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.999))
            .press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)), withVelocity: .slow, thenHoldForDuration: 1)
        sleep(2)
    }
    /// The switcher straight from the app, and again after leaving it, when it shows the picture that the system took.
    private func lookAtSwitcher(_ name: String, inBetween: () -> Void = {}) {
        // With a Home button the test can't press fast enough: it only leaves. There, look at what iOS saves in Library/SplashBoard/Snapshots.
        if !hasHomeButton {
            openSwitcher()
            picture("switcher-\(name)")
            app.activate()
            sleep(2)
            inBetween()
        }
        XCUIDevice.shared.press(.home)
        sleep(3)
        if !hasHomeButton { openSwitcher(); picture("switcher-\(name)-left") }
        app.activate()
    }

    /// Look at its pictures: no computer, no name, no screen in any of them.
    func testSwitcher() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes"])
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        lookAtSwitcher("home")
        press("MacBook Air")
        XCTAssert(app.textFields.firstMatch.waitForExistence(timeout: 20))
        sleep(1)
        lookAtSwitcher("keyboard") {
            let key = app.keys["s"]
            XCTAssert(key.waitForExistence(timeout: 10), "The keyboard is back")
            // It slides in.
            var place = CGRect.null
            for _ in 1...20 where key.frame != place { place = key.frame; usleep(300_000) }
            XCTAssert(key.isHittable, "The keyboard stands still")
            app.keys["s"].tap()
            XCTAssertEqual(app.textFields.firstMatch.value as? String, "MacBook Airs", "Typing goes on")
            picture("typing-goes-on")
        }
        XCTAssert(app.textFields.firstMatch.waitForExistence(timeout: 20))
        XCTAssert(app.keys["s"].waitForExistence(timeout: 10))
        app.keys["s"].tap()
        app.textFields.firstMatch.typeText("\n")
        XCTAssert(app.buttons[hasHomeButton ? "MacBook Airs" : "MacBook Airss"].waitForExistence(timeout: 10), "Also after the lock")
        press("Open")
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
        press("Keyboard")
        XCTAssert(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        lookAtSwitcher("session") {
            XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 10), "Only covered: the computer stays open")
            sleep(1)
            XCTAssertFalse(app.keys["s"].exists, "The keyboard is closed, not half open")
            press("Keyboard")
            XCTAssert(app.keys["s"].waitForExistence(timeout: 10) && app.keys["s"].isHittable, "And opens again")
            sleep(1)
            picture("session-goes-on")
        }
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 20), "Back in time, the computer is still there")
        XCTAssertFalse(app.keys["s"].exists, "Without the keyboard")
    }

    func testSwitcherOnThePINPages() {
        start(["TIPTOP_DEMO": "pin", "TIPTOP_LOCK": "yes"])
        press("Open")
        XCTAssert(pinTitle.waitForExistence(timeout: 30))
        lookAtSwitcher("computer-pin")
        app.terminate()
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "cancel"])
        press("Use PIN")
        XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 30))
        lookAtSwitcher("lock-pin")
        XCTAssert(app.buttons["Unlock"].waitForExistence(timeout: 20))
    }

    func testSwitcherDuringFaceID() {
        enroll()
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes", "TIPTOP_ASKS": "1"])
        press("Open")
        sleep(3)
        picture("asks-to-open")
        lookAtSwitcher("asks-to-open")
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30))
        XCTAssertFalse(screen.exists)
        app.terminate()
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "real"])
        sleep(4)
        picture("asks-to-unlock")
        lookAtSwitcher("asks-to-unlock")
        sleep(3)
        XCTAssertFalse(app.buttons["Open"].exists)
        ownerLooks()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20), "It asked again after coming back")
    }

    /// The system's own question: once to unlock, once for each opening, and nothing on its own in between.
    func testAskingForReal() {
        enroll()
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "real", "TIPTOP_ASKS": "1"])
        sleep(4)
        XCTAssertFalse(app.buttons["Open"].exists)
        XCTAssert(ownerLooks(until: app.buttons["Open"]))
        for time in 1...2 {
            press("Open")
            sleep(4)
            XCTAssertFalse(app.buttons["Leave"].exists, "It asks, time \(time)")
            XCTAssert(ownerLooks(until: app.buttons["Leave"]))
            press("Leave")
        }
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        // What only lies over the app for a moment doesn't lock it.
        for (name, x) in hasHomeButton ? [("notifications", 0.3)] : [("control-centre", 0.95), ("notifications", 0.3)] {
            pull(x, from: 0.001, to: 0.7)
            sleep(2)
            picture("under-\(name)")
            if hasHomeButton { XCUIDevice.shared.press(.home) } else { pull(0.5, from: 0.999, to: 0.3) }
            sleep(3)
            picture("after-\(name)")
            // iOS counts the page with the notifications as leaving, and then it asks once. Control Centre isn't leaving.
            let isAway = !app.buttons["Open"].exists
            XCTAssertFalse(isAway && name == "control-centre")
            XCTAssert(isAway ? ownerLooks(until: app.buttons["Open"]) : app.buttons["Open"].waitForExistence(timeout: 20), "after \(name)")
            sleep(4)
            XCTAssert(app.buttons["Open"].exists, "It doesn't ask again")
        }
    }

    /// Its name on the home screen is where you change it.
    func testRenaming() {
        start(["TIPTOP_DEMO": "1"])
        press("MacBook Air")
        let field = app.textFields.firstMatch
        XCTAssert(field.waitForExistence(timeout: 10))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 11) + "Kitchen\n")
        XCTAssert(app.buttons["Kitchen"].waitForExistence(timeout: 10))
        picture("renamed")
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        press("Leave")
    }

    func testSettings() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices"])
        press("Settings")
        XCTAssert(app.buttons["Alex Morgan"].waitForExistence(timeout: 10))
        picture("account")
        app.swipeUp()
        press("Dark")
        XCTAssert(app.staticTexts["Recovery code"].waitForExistence(timeout: 10))
        picture("more")
        press("Done")
        press("Switch to light theme")
        XCTAssert(app.buttons["Switch to dark theme"].waitForExistence(timeout: 10))
        picture("home")
        app.terminate()
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "signin"])
        press("Settings")
        press("Sign in")
        XCTAssert(app.buttons["Continue with Google"].waitForExistence(timeout: 10))
        picture("signin")
        // The demo has no server.
        press("Continue with Google")
        let trouble = app.staticTexts["Can’t reach the Tiptop server. Check your internet connection."]
        XCTAssert(trouble.waitForExistence(timeout: 30))
        XCTAssertEqual(app.staticTexts.matching(identifier: trouble.label).count, 1, "Only on the card, not on the page behind it too")
        picture("signin-trouble")
    }

    /// The way to Help and back. Nothing here leaves the app: that would ask other people's servers on every run.
    func testHelp() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices"])
        XCTAssert(app.buttons["Help"].waitForExistence(timeout: 30))
        XCTAssertLessThan(app.buttons["Help"].frame.maxX, app.buttons["Settings"].frame.minX + 1, "Before Settings")
        press("Help")
        XCTAssert(app.staticTexts["Your desktops at your fingertips"].waitForExistence(timeout: 10))
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Version '")).firstMatch.exists)
        XCTAssertEqual(app.buttons["Contact support"].value as? String, "WhatsApp")
        XCTAssert(app.buttons["Privacy"].isHittable)
        XCTAssert(app.buttons["Developer"].isHittable)
        XCTAssertEqual(app.buttons["Developer"].value as? String, "biskremer")
        XCTAssertFalse(app.buttons["Settings"].isHittable)
        sleep(1)
        picture("help")
        press("Done")
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 10))
        // The first page asks one thing.
        app.terminate()
        start(["TIPTOP_DEMO": "empty", "TIPTOP_ACCOUNT": "signin", "TIPTOP_FIRST": "welcome"])
        XCTAssert(app.buttons["Not now"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Help"].exists)
    }

    /// Settings and Help scroll below "Done", never under it, also with the largest text. At rest everything stands where it is drawn.
    func testPagesScrollBelowDone() {
        for largest in [false, true] {
            if largest { size = "AccessibilityXXXL" }
            for (page, first, above) in [("Settings", "Settings", 52.0), ("Help", "Tiptop Remote", nil as Double?)] {
                start(["TIPTOP_DEMO": "1", "TIPTOP_ACCOUNT": "devices"])
                press(page)
                let done = app.buttons["Done"], title = app.staticTexts[first].firstMatch, name = page.lowercased() + (largest ? "-largest" : "")
                XCTAssert(title.waitForExistence(timeout: 10) && done.waitForExistence(timeout: 10))
                sleep(1)
                let bar = done.frame, rest = title.frame
                XCTAssertGreaterThanOrEqual(rest.minY, bar.maxY, "\(name): not on top of each other")
                if !largest, let above { XCTAssertEqual(rest.minY - bar.minY, above, accuracy: 1, name) }
                picture(name + "-rest")
                app.swipeUp()
                sleep(1)
                XCTAssertEqual(done.frame, bar, "\(name): it keeps its place")
                XCTAssert(done.isHittable, name)
                if title.exists, title.frame.minY < bar.maxY { XCTAssertFalse(title.frame.midY < bar.maxY && title.isHittable, "\(name): nothing is left under it") }
                picture(name + "-scrolled")
                press("Done")
                XCTAssert(app.buttons["Settings"].waitForExistence(timeout: 10))
                app.terminate()
            }
        }
    }

    func testRemovingOneThatIsGone() {
        start(["TIPTOP_DEMO": "gone"])
        XCTAssert(app.buttons["Old Mac"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Open"].isEnabled)
        place(0.45, 0.4).tap()
        XCTAssertFalse(app.buttons["Cancel"].waitForExistence(timeout: 2), "It is away, so its picture does nothing")
        picture("gone")
        press("Remove")
        XCTAssert(app.staticTexts["To open it again, pair with it again."].waitForExistence(timeout: 10))
        picture("asks")
        app.buttons.matching(identifier: "Remove").allElementsBoundByIndex.last!.tap()
        XCTAssert(app.staticTexts["No computers yet"].waitForExistence(timeout: 10))
    }

    /// It says that it doesn't know this phone any more: then pairing is one tap away.
    func testPairingAgain() {
        start(["TIPTOP_DEMO": "forgotten"])
        press("Open")
        XCTAssert(noLongerPaired("MacBook Air").waitForExistence(timeout: 30))
        picture("forgotten")
        XCTAssert(app.buttons["Pair"].waitForExistence(timeout: 10))
        press("Pair")
        press("Yes, pair")
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
    }

    /// The most text there can be under a computer: both ways to connect, and why it needs one.
    func testPairingAgainSignedOut() {
        start(["TIPTOP_DEMO": "forgotten", "TIPTOP_ACCOUNT": "signin"])
        press("Open")
        let why = noLongerPaired("MacBook Air"), signIn = app.buttons["Sign in"], pair = app.buttons["Pair without an account"]
        XCTAssert(why.waitForExistence(timeout: 30))
        XCTAssert(pair.waitForExistence(timeout: 10))
        sleep(2)
        picture("signed-out")
        XCTAssertGreaterThanOrEqual(why.frame.minY, app.staticTexts["MacBook Air"].frame.maxY, "Below the name")
        XCTAssertLessThan(why.frame.height, 48, "Two lines at most")
        XCTAssertGreaterThanOrEqual(signIn.frame.minY, why.frame.maxY)
        XCTAssertGreaterThanOrEqual(pair.frame.minY, signIn.frame.maxY)
        XCTAssertLessThan(pair.frame.maxY, app.frame.maxY - 16)
    }

    /// Leaving the app closes the computer, and coming back asks again.
    func testBackgroundCloses() {
        start(["TIPTOP_DEMO": "1"])
        press("Open")
        XCTAssert(app.buttons["Leave"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        XCTAssertFalse(screen.exists)
    }

    /// Back in time: the lock asks once, and the same computer is there.
    func testBackInTime() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes"])
        press("Open")
        XCTAssert(app.buttons["Keyboard"].waitForExistence(timeout: 30))
        sleep(2)
        picture("stays-before")
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssert(app.buttons["Keyboard"].waitForExistence(timeout: 10))
        sleep(2)
        XCTAssert(screen.exists)
        XCTAssertFalse(app.buttons["Open"].exists)
        picture("stays-after")
        press("Leave")
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
    }

    /// The computer never saw this PIN, so it opens the app and nothing else.
    func testBackWithThePIN() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "cancel"])
        func unlock() {
            press("Use PIN")
            XCTAssert(app.staticTexts["Enter your PIN"].waitForExistence(timeout: 10))
            for digit in "246810" { app.buttons[String(digit)].tap() }
        }
        unlock()
        press("Open")
        XCTAssert(app.buttons["Keyboard"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssert(app.buttons["Use PIN"].waitForExistence(timeout: 20))
        XCTAssertFalse(screen.exists, "Behind the lock")
        picture("stays-locked")
        unlock()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        XCTAssertFalse(screen.exists)
    }

    /// Too late: it is closed, and opening asks again.
    func testBackTooLate() {
        start(["TIPTOP_DEMO": "1", "TIPTOP_LOCK": "yes", "TIPTOP_STAYS": "3"])
        press("Open")
        XCTAssert(app.buttons["Keyboard"].waitForExistence(timeout: 30))
        XCUIDevice.shared.press(.home)
        sleep(5)
        app.activate()
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 20))
        XCTAssertFalse(screen.exists)
        picture("stays-too-late")
    }

    /// Saves what was copied there, then sends a photo and stops nothing. The simulator comes with a few photos.
    func testFiles() throws {
        let copied = FileManager.default.temporaryDirectory.appending(path: "Holiday plan.txt")
        try Data("sun".utf8).write(to: copied)
        start(["TIPTOP_DEMO": "1", "TIPTOP_COPIED": copied.path])
        press("Open")
        XCTAssert(screen.waitForExistence(timeout: 30))
        sleep(2)
        press("Save “Holiday plan.txt”")
        XCTAssert(app.staticTexts["“Holiday plan.txt” is in the Files app"].waitForExistence(timeout: 20))
        picture("saved")
        press("Controls")
        press("Send files, to MacBook Air")
        XCTAssert(app.buttons["Photos"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The keyboard stays away")
        picture("menu")
        press("Photos")
        let photos = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'"))
        XCTAssert(photos.firstMatch.waitForExistence(timeout: 60))
        photos.element(boundBy: 0).tap()
        photos.element(boundBy: 1).tap()
        picture("picker")
        press("Add")
        XCTAssert(app.staticTexts["2 items are in Downloads on MacBook Air"].waitForExistence(timeout: 60))
        picture("sent")
        press("Leave")
    }

    /// Two devices, one account: a computer that signs in later shows up here by itself. Needs a development server in
    /// TEST_RUNNER_TIPTOP_SERVER, and a computer named Studio that signs in to it once this phone has.
    func testAccount() throws {
        guard let server = ProcessInfo.processInfo.environment["TIPTOP_SERVER"] else { throw XCTSkip("needs TIPTOP_SERVER") }
        let phone = ["TIPTOP_COPY": UUID().uuidString, "TIPTOP_SERVER": server]
        start(phone)
        // The first start opens the page for it by itself.
        press("Continue with a test account")
        XCTAssert(app.buttons["I saved it"].waitForExistence(timeout: 30))
        picture("saved")
        press("I saved it")
        XCTAssert(app.buttons["Yes, it’s mine"].waitForExistence(timeout: 120))
        picture("request")
        press("Yes, it’s mine")
        XCTAssert(app.buttons["Yes, add it"].waitForExistence(timeout: 30))
        picture("codes")
        press("Yes, add it")
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 60))
        XCTAssert(app.buttons["Studio"].exists)
        picture("found")
        app.terminate()
        start(phone)
        XCTAssert(app.buttons["Open"].waitForExistence(timeout: 30), "Still there after a restart")
        press("Settings")
        XCTAssert(app.staticTexts["Your devices"].waitForExistence(timeout: 20))
        picture("list")
    }

    /// Another keyboard than the English one, and what it types goes as it is. The test computer writes it down.
    func testArabicKeyboard() throws {
        app.launchArguments = ["-AppleKeyboards", "(\"ar@sw=Arabic\")", "-AppleKeyboardsExpanded", "1"]
        try openTestComputer()
        press("Keyboard")
        if app.buttons["Continue"].waitForExistence(timeout: 3) { app.buttons["Continue"].tap() }
        XCTAssert(app.keys["م"].waitForExistence(timeout: 10))
        for letter in ["م", "ر", "ح", "ب", "ا"] { app.keys[letter].tap() }
        picture("arabic")
    }

    private func openTestComputer() throws {
        guard let port = ProcessInfo.processInfo.environment["TIPTOP_HOST"] else { throw XCTSkip("needs TIPTOP_HOST") }
        start(["TIPTOP_DEMO": "1", "TIPTOP_HOST": port])
        press("Pair")
        XCTAssert(app.buttons["Yes, pair"].waitForExistence(timeout: 30))
        picture("code")
        press("Yes, pair")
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
        press("Keyboard")
        // iOS explains sliding over the letters the first time.
        if app.buttons["Continue"].waitForExistence(timeout: 3) { app.buttons["Continue"].tap() }
        XCTAssert(app.keys["c"].waitForExistence(timeout: 10))
        picture("typing")
        press("Escape")
        press("Command")
        picture("command")
        app.keys["c"].tap()
        app.keys["h"].tap()
        app.keys["i"].tap()
        app.keys["delete"].tap()
        press("Hide keyboard")
        press("Leave")
    }

    func testMouse() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("only an iPad has a pointer") }
        try openTestComputer()
        at(0.6, 0.5).rightClick()
        at(0.5, 0.5).scroll(byDeltaX: 0, deltaY: -60)
        at(0.4, 0.5).hover()
        at(0.3, 0.5).hover()
        press("Leave")
    }

    /// Copy in another app here, paste there. In the simulator only the paste button hands over the text: iOS gives ⌘V nothing.
    func testPaste() throws {
        UIPasteboard.general.string = "from another app"
        try openTestComputer()
        screen.typeKey("b", modifierFlags: [])
        screen.typeKey("v", modifierFlags: .command)
        sleep(2)
        picture("pasted")
        press("Keyboard")
        if app.buttons["Continue"].waitForExistence(timeout: 3) { app.buttons["Continue"].tap() }
        press("Paste")
        sleep(2)
        picture("paste-button")
        press("Leave")
    }

    /// Everything a connected keyboard types goes to the computer, also what this app could use itself.
    func testConnectedKeyboard() throws {
        try openTestComputer()
        for key in "bacvwnzfpts,1" { screen.typeKey(String(key), modifierFlags: .command) }
        screen.typeKey(.leftArrow, modifierFlags: .option)
        screen.typeKey(.escape, modifierFlags: [])
        screen.typeKey("x", modifierFlags: [.control, .shift])
        press("Leave")
    }
}

/// Several fingers at the same moment. XCUITest can do it, but only shows it to Objective-C.
private enum Fingers {
    static func tap(_ elements: [XCUIElement]) throws {
        let points = elements.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        let path = try XCTUnwrap(NSClassFromString("XCPointerEventPath") as? NSObject.Type), record = try XCTUnwrap(NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type)
        func alloc(_ type: NSObject.Type) throws -> NSObject { try XCTUnwrap(type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject) }
        typealias Named = @convention(c) (NSObject, Selector, NSString, Int) -> NSObject
        typealias Touch = @convention(c) (NSObject, Selector, CGPoint, Double) -> NSObject
        typealias Lift = @convention(c) (NSObject, Selector, Double) -> Void
        let named = NSSelectorFromString("initWithName:interfaceOrientation:"), touch = NSSelectorFromString("initForTouchAtPoint:offset:"), lift = NSSelectorFromString("liftUpAtOffset:")
        let event = unsafeBitCast(record.instanceMethod(for: named), to: Named.self)(try alloc(record), named, "tap", 1)
        for point in points {
            let finger = unsafeBitCast(path.instanceMethod(for: touch), to: Touch.self)(try alloc(path), touch, point, 0)
            unsafeBitCast(path.instanceMethod(for: lift), to: Lift.self)(finger, lift, 0.08)
            event.perform(NSSelectorFromString("addPointerEventPath:"), with: finger)
        }
        var failure: NSError?
        typealias Play = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>) -> Bool
        let play = NSSelectorFromString("synthesizeWithError:")
        let done = unsafeBitCast(record.instanceMethod(for: play), to: Play.self)(event, play, &failure)
        XCTAssert(done, failure?.localizedDescription ?? "The fingers didn't press")
    }
}
