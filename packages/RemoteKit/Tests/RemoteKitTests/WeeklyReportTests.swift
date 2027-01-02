import Foundation
import Network
import Testing
@testable import RemoteKit

/// NOTE.md: what is counted, what goes out and when, and that nothing does without a yes. Nothing here reaches a server.
@MainActor @Suite struct WeeklyReportTests {
    /// A device with a time of its own.
    @MainActor final class Device {
        let name = "tiptop-test-\(UUID().uuidString)"
        let folder: URL, defaults: UserDefaults
        var now = NoteWeek.start(0).addingTimeInterval(3600), clock = 0.0, version = WeeklyNote.Version.newest
        /// What `random` answers, between its two ends.
        var chance = 0.5
        private let box = Box()
        var sent: [WeeklyNote] { get throws { try box.all.map { try JSONDecoder().decode(WeeklyNote.self, from: $0) } } }
        var raw: [Data] { box.all }
        lazy var report = start()

        init() { folder = .temporaryDirectory.appending(path: name); defaults = UserDefaults(suiteName: name)! }
        deinit { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) }

        func start(sends: Bool = true) -> WeeklyReport {
            let box = box, send: @Sendable (Data) async -> Void = { box.add($0) }
            return WeeklyReport(folder: folder, defaults: defaults, kind: .mac, tells: [.clipboard, .files, .secondDisplay, .keyMapping, .zoom], version: { [unowned self] in version }, send: sends ? send : nil,
                                now: { [unowned self] in now }, clock: { [unowned self] in clock }, random: { [unowned self] in $0.lowerBound + ($0.upperBound - $0.lowerBound) * chance })
        }
        func pass(_ seconds: Double) { now += seconds; clock += seconds }
        /// Opens one, stays for `minutes` and leaves.
        func open(_ minutes: Double = 10, wait: Double = 1.5, _ system: HostSystem? = .mac, isDirect: Bool = true, uses: [WeeklyNote.Use] = [], ends: OpeningProblem? = nil) {
            report.begins()
            pass(20)
            report.answered()
            report.letIn(system, isDirect: isDirect)
            pass(wait)
            report.showsPicture()
            uses.forEach(report.uses)
            pass(minutes * 60)
            report.ends(ends)
        }
        func fail(_ problem: OpeningProblem?) { report.begins(); report.ends(problem) }
        /// On to the moment in the week after `week` at which its report goes out.
        func goOut(after week: Int) async throws {
            now = NoteWeek.start(week + 1)
            report.look()
            now = NoteWeek.start(week + 1).addingTimeInterval(24 * 60 * 60 - 60)
            let before = raw.count
            report.look()
            now += 60
            report.look()
            for _ in 0..<200 where raw.count == before { try await Task.sleep(for: .milliseconds(5)) }
        }
        /// The app stays open, and looks once a minute.
        func stay(_ minutes: Int) { for _ in 0..<minutes { pass(60); report.look() } }
        /// Long enough for something that mustn't come.
        func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }
    }
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Data] = []
        var all: [Data] { lock.withLock { list } }
        func add(_ data: Data) { lock.withLock { list.append(data) } }
    }

    // MARK: The question

    @Test func theQuestionComesOnceAfterTheThirdOpening() {
        let device = Device()
        device.fail(.noAnswer); device.fail(nil)
        device.open(); device.open()
        #expect(!device.report.isDue)
        device.report.ask()
        #expect(!device.report.isAsking)
        device.open()
        #expect(device.report.isDue && device.start().isDue)
        device.report.ask()
        #expect(device.report.isAsking && !device.report.isDue && !device.report.isOn)
        // Also when the app ends before there is an answer.
        #expect(!device.start().isDue && !device.start().isOn)
    }

    @Test func aNoIsForGoodAndKeepsNothing() async throws {
        let device = Device()
        for _ in 0..<3 { device.open() }
        #expect(!FileManager.default.fileExists(atPath: device.folder.path))
        device.report.ask()
        device.report.closeQuestion()
        #expect(!device.report.isAsking && !device.report.isOn)
        for _ in 0..<5 { device.open() }
        #expect(!device.report.isDue && !device.start().isDue)
        try await device.goOut(after: 0)
        #expect(device.raw.isEmpty && !FileManager.default.fileExists(atPath: device.folder.path))
        #expect(device.defaults.persistentDomain(forName: device.name)?.keys.sorted() == ["wasAskedToShare"])
    }

    @Test func whoeverTurnsItOnInSettingsIsNotAsked() {
        let device = Device()
        device.report.set(true)
        for _ in 0..<4 { device.open() }
        #expect(device.report.isOn && !device.report.isDue)
        device.report.set(false)
        for _ in 0..<4 { device.open() }
        #expect(!device.report.isDue)
    }

    // MARK: Counting

    @Test func countsFromTheYesOn() async throws {
        let device = Device()
        for _ in 0..<3 { device.open() }
        device.report.ask(); device.report.answer(true)
        device.open(25, uses: [.clipboard, .zoom])
        device.pass(24 * 60 * 60)
        device.open(30, .windows, isDirect: false)
        device.open(30, wait: 0.3, .windows, ends: .stoppedAnswering)
        device.fail(.noAnswer); device.fail(.pinLocked); device.fail(nil)
        device.fail(.unused)
        try await device.goOut(after: 0)
        let note = try #require(try device.sent.first)
        #expect(note == WeeklyNote(week: "2027-01-04", kind: .mac, app: .newest, opened: 5, worked: 3, lost: 1,
                                   failed: ["noAnswer": 1, "line": 0, "notAllowed": 0, "noPicture": 0, "pin": 1, "version": 0, "other": 0], picture: .to2, minutes: 85, days: 2, line: .home,
                                   computers: ["mac": true, "windows": true], used: ["clipboard": true, "files": false, "secondDisplay": false, "keyMapping": false, "zoom": true], firstNote: true, firstInBlock: true))
        #expect(device.report.last?.note == note && device.start().last?.note == note)
    }

    @Test func theTimeBeginsWithTheLastAnswer() async throws {
        let device = Device()
        device.report.set(true)
        device.report.begins()
        // A wrong PIN first.
        device.report.answered(); device.pass(30); device.report.answered(); device.pass(0.5)
        device.report.showsPicture(); device.report.ends(nil)
        try await device.goOut(after: 0)
        #expect(try device.sent.first?.picture == .under1)
    }

    @Test func aTieIsTheSlowerOneAndBoth() {
        let count = NoteCount(opened: 4, worked: 4, pictures: ["under1": 2, "2to5": 2], days: [1], home: 2, internet: 2)
        let note = count.note(0, kind: .mac, app: .unknown, tells: [], firstNote: false, firstInBlock: false)
        #expect(note.picture == .to5 && note.line == .both)
        #expect(WeeklyNote.Picture(seconds: 1) == .to2 && WeeklyNote.Picture(seconds: 2) == .to5 && WeeklyNote.Picture(seconds: 5) == .over5)
    }

    /// The table in NOTE.md. A new case doesn't even compile without a place.
    @Test func everyProblemHasItsPlace() {
        let places: [WeeklyNote.Reason: [OpeningProblem]] = [
            .noAnswer: [.noAnswer, .notRunning], .line: [.noInternet, .endedTooSoon, .ended, .stoppedAnswering], .notAllowed: [.saidNo, .notSignedInThere], .noPicture: [.noPicture, .pictureNotAllowed],
            .pin: [.pinChanged, .noPINThere, .pinLocked, .cannotAsk], .version: [.otherVersion], .other: [.tooManyTries, .notProved, .otherOne, .keyRefused, .tookTooLong, .broken, .ownKey, .notSaved, .failed]]
        for problem in OpeningProblem.allCases { #expect(WeeklyNote.reason(problem) == places.first { $0.value.contains(problem) }?.key) }
        #expect(OpeningProblem.allCases.filter { WeeklyNote.reason($0) == nil } == [.otherAnswered, .alreadyKnown, .notAdding, .unused])
    }

    @Test func lostIsOnlyAfterThePictureAndNeverByClosingItHere() async throws {
        let device = Device()
        device.report.set(true)
        device.open(ends: .ended); device.open(ends: nil); device.open(ends: .unused); device.open(ends: .noPicture)
        device.fail(.ended)
        try await device.goOut(after: 0)
        let note = try #require(try device.sent.first)
        #expect(note.worked == 4 && note.lost == 1 && note.opened == 5 && note.failed["line"] == 1 && note.failed["noPicture"] == 0)
    }

    @Test func stopsAfterAHundredAndBoundsTheTime() async throws {
        let device = Device()
        device.report.set(true)
        for _ in 0..<99 { device.open(31) }
        device.fail(.noAnswer)
        device.open(500, .windows); device.fail(.noAnswer)
        try await device.goOut(after: 0)
        let note = try #require(try device.sent.first)
        #expect(note.opened == 100 && note.worked == 99 && note.failed["noAnswer"] == 1 && note.minutes == 3000 && note.computers["windows"] == false)
    }

    @Test func anOpeningBelongsToTheWeekItBeganIn() async throws {
        let device = Device()
        device.report.set(true)
        device.now = NoteWeek.start(1).addingTimeInterval(-10)
        device.report.begins(); device.pass(20); device.report.showsPicture(); device.pass(600)
        // It still runs when the report goes out. Up to then it counts, and the rest is lost.
        device.clock += 3000
        try await device.goOut(after: 0)
        device.pass(6000)
        device.report.look(); device.report.ends(.ended)
        try await device.goOut(after: 1)
        let notes = try device.sent
        #expect(notes.map(\.worked) == [1, 0] && notes[0].minutes == 60 && notes[0].days == 1 && notes[1].minutes == 0 && notes[1].lost == 0)
    }

    // MARK: Sending

    @Test func aWeekWithoutAnOpeningIsSentTooAndHasNoNulls() async throws {
        let device = Device()
        device.version = .unknown
        device.report.set(true)
        try await device.goOut(after: 0)
        let text = String(decoding: try #require(device.raw.first), as: UTF8.self)
        #expect(text == #"{"app":"unknown","computers":{"mac":false,"windows":false},"days":0,"failed":{"line":0,"noAnswer":0,"noPicture":0,"notAllowed":0,"other":0,"pin":0,"version":0},"firstInBlock":false,"firstNote":true,"kind":"mac","lost":0,"minutes":0,"note":1,"opened":0,"used":{"clipboard":false,"files":false,"keyMapping":false,"secondDisplay":false,"zoom":false},"week":"2027-01-04","worked":0}"#)
    }

    /// With the example that every app is tested with. This one never says `rougher` or `dictation`.
    @Test func hasTheFormOfTheExamples() throws {
        struct Vectors: Decodable { struct One: Decodable { let what, note: String }; struct Week: Decodable { let at: Double; let week: String }; let taken: [One]; let weeks: [Week] }
        let file = URL(filePath: #filePath).appending(path: "../../../../protocol/vectors/note-v1.json").standardized
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: file))
        var wanted = try #require(try JSONSerialization.jsonObject(with: Data(vectors.taken[0].note.utf8)) as? [String: Any])
        wanted["rougher"] = nil
        var used = try #require(wanted["used"] as? [String: Any]); used["dictation"] = nil; wanted["used"] = used
        let count = NoteCount(opened: 9, worked: 7, lost: 1, failed: ["noAnswer": 1, "pin": 1], pictures: ["1to2": 7], seconds: 85 * 60, days: [0, 1, 2, 5], home: 7, computers: ["mac"],
                              used: Set(used.filter { $0.value as? Bool == true }.keys))
        let note = count.note(0, kind: .ios, app: .newest, tells: [.clipboard, .files, .secondDisplay, .keyMapping, .zoom], firstNote: wanted["firstNote"] as? Bool == true, firstInBlock: wanted["firstInBlock"] as? Bool == true)
        #expect(try JSONSerialization.jsonObject(with: note.json) as? NSDictionary == wanted as NSDictionary)
        for week in vectors.weeks { #expect(NoteWeek.name(NoteWeek.number(Date(timeIntervalSince1970: week.at)) - 1) == week.week) }
    }

    @Test func goesOutOnceAtItsMomentAndIsMarkedBefore() async throws {
        let device = Device()
        device.report.set(true)
        device.open()
        device.now = NoteWeek.start(1); device.report.look()
        device.now = NoteWeek.start(1).addingTimeInterval(23 * 60 * 60); device.report.look()
        try await device.settle()
        #expect(device.raw.isEmpty)
        try await device.goOut(after: 0)
        for _ in 0..<5 { device.pass(3600); device.report.look() }
        let again = device.start()
        for _ in 0..<5 { device.pass(3600); again.look() }
        try await device.settle()
        #expect(device.raw.count == 1)
    }

    @Test func withTheAppClosedThenItGoesOutSoonAfterItOpens() async throws {
        let device = Device()
        device.report.set(true)
        device.open()
        device.now = NoteWeek.start(1).addingTimeInterval(5 * 24 * 60 * 60)
        device.report = device.start()
        device.report.look(); device.stay(5)
        try await device.settle()
        #expect(device.raw.isEmpty)
        device.stay(1)
        for _ in 0..<200 where device.raw.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(device.raw.count == 1)
    }

    /// A phone's app is open for a minute or two at a time, and may be stopped in between.
    @Test func openOnlyForMomentsItGoesOutAllTheSame() async throws {
        let device = Device()
        device.report.set(true)
        device.now = NoteWeek.start(1).addingTimeInterval(3 * 24 * 60 * 60)
        // 330 seconds are to wait.
        var rounds = 0
        while device.raw.isEmpty, rounds < 12 {
            if rounds % 2 == 0 { device.report = device.start() } else { device.report.pause(); device.now += 2 * 60 * 60; device.report.resume() }
            device.report.look()
            device.stay(2)
            try await device.settle()
            rounds += 1
        }
        #expect(device.raw.count == 1 && rounds == 3)
    }

    /// Its moment is in a minute, and the app is left.
    private func almost(_ device: Device) {
        device.report.set(true)
        device.now = NoteWeek.start(1); device.report.look()
        device.now = NoteWeek.start(1).addingTimeInterval(24 * 60 * 60 - 60); device.report.look()
    }

    @Test func theMomentPassesWhileSomebodyIsAwayForTwoMinutes() async throws {
        let device = Device()
        almost(device)
        device.report.pause(); device.pass(120); device.report.resume()
        device.report.look(); device.stay(5)
        try await device.settle()
        #expect(device.raw.isEmpty)
        device.stay(1)
        try await device.settle()
        #expect(device.raw.count == 1)
    }

    @Test func aMomentRightAfterComingBackWaitsForAMinute() async throws {
        let device = Device()
        almost(device)
        device.report.pause(); device.pass(50); device.report.resume()
        device.pass(59); device.report.look()
        try await device.settle()
        #expect(device.raw.isEmpty)
        device.pass(1); device.report.look()
        try await device.settle()
        #expect(device.raw.count == 1)
    }

    @Test func withThreeSecondsLeftItWaitsForAMinuteAllTheSame() async throws {
        for isStartedAgain in [false, true] {
            let device = Device()
            device.chance = 3.0 / 540
            device.report.set(true)
            device.now = NoteWeek.start(1).addingTimeInterval(3 * 24 * 60 * 60)
            // 63 seconds, and 60 of them go by.
            device.report.look(); device.stay(1)
            device.report.pause(); device.now += 3600
            if isStartedAgain { device.report = device.start() } else { device.report.resume() }
            device.report.look(); device.pass(59); device.report.look()
            try await device.settle()
            #expect(device.raw.isEmpty)
            device.pass(1); device.report.look()
            try await device.settle()
            #expect(device.raw.count == 1)
        }
    }

    @Test func nothingGoesOutInTheBackground() async throws {
        let device = Device()
        almost(device)
        device.report.begins(); device.report.showsPicture()
        device.report.pause()
        device.stay(30)
        device.report.ends(nil)
        // Nor when the app stood still and nobody said so.
        let other = Device()
        almost(other)
        other.pass(150); other.report.look()
        try await device.settle()
        #expect(device.raw.isEmpty && other.raw.isEmpty)
    }

    @Test func theIPhoneTellsDictation() {
        let note = NoteCount(opened: 1, worked: 1, used: ["dictation"]).note(0, kind: .ios, app: .unknown, tells: WeeklyNote.Use.allCases, firstNote: false, firstInBlock: false)
        #expect(note.used == ["clipboard": false, "files": false, "secondDisplay": false, "keyMapping": false, "dictation": true, "zoom": false])
        #expect(note.rows.contains(.init(name: "Used", value: "Dictation")) && note.rows.contains(.init(name: "This device", value: "iPhone or iPad")))
    }

    @Test func afterTheFollowingWeekItIsThrownAway() async throws {
        let device = Device()
        device.report.set(true)
        device.open()
        device.now = NoteWeek.start(2).addingTimeInterval(60)
        device.report.look()
        try await device.goOut(after: 1)
        #expect(try device.sent.map(\.week) == ["2027-01-11"] && device.sent[0].opened == 0)
    }

    @Test func nothingBeforeTheFirstWeek() async throws {
        let device = Device()
        device.now = NoteWeek.start(0).addingTimeInterval(-3 * 24 * 60 * 60)
        device.report.set(true)
        device.open()
        try await device.goOut(after: -1)
        #expect(device.raw.isEmpty)
        try await device.goOut(after: 0)
        #expect(try device.sent.map(\.opened) == [0])
    }

    @Test func theFirstWeekOfFourIsSaidOnce() async throws {
        let device = Device()
        device.report.set(true)
        for week in 0..<6 {
            device.now = NoteWeek.start(week).addingTimeInterval(4 * 24 * 60 * 60)
            if week != 0 { device.open() }
            try await device.goOut(after: week)
        }
        #expect(try device.sent.map(\.firstInBlock) == [false, true, false, false, true, false])
        #expect(try device.sent.map(\.firstNote) == [true, false, false, false, false, false])
    }

    @Test func switchedOffEverythingIsGoneAndNothingGoesOut() async throws {
        let device = Device()
        device.report.set(true)
        device.open()
        try await device.goOut(after: 0)
        #expect(device.report.last != nil)
        device.report.begins(); device.report.showsPicture()
        device.report.set(false)
        device.report.ends(.ended)
        #expect(device.report.last == nil && !FileManager.default.fileExists(atPath: device.folder.path))
        try await device.goOut(after: 1)
        #expect(device.raw.count == 1)
        // On again, it begins from nothing, and what runs meanwhile isn't counted.
        device.report.set(true)
        #expect(device.report.last == nil)
    }

    @Test func aBackupHasNothingOfItAndBringsNoYesBack() throws {
        let device = Device()
        device.report.set(true)
        device.open()
        #expect(try device.folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // Only the settings came along.
        try FileManager.default.removeItem(at: device.folder)
        let restored = device.start()
        #expect(!restored.isOn && !restored.isDue)
    }

    @Test func aCopyThatNeverSendsSaysSo() async throws {
        let device = Device()
        device.report = device.start(sends: false)
        device.report.set(true)
        device.open()
        device.now = NoteWeek.start(1).addingTimeInterval(3 * 24 * 60 * 60); device.report.look(); device.pass(400); device.report.look()
        #expect(device.report.last == nil)
    }

    // MARK: What people read

    @Test func theLastReportShowsAllOfIt() {
        let count = NoteCount(opened: 12, worked: 9, failed: ["noAnswer": 2, "line": 1], pictures: ["1to2": 9], seconds: 85 * 60, days: [0, 1, 2, 3], home: 9, computers: ["mac"], used: ["clipboard", "zoom"])
        var note = count.note(0, kind: .mac, app: .newest, tells: [.clipboard, .zoom], firstNote: false, firstInBlock: false)
        #expect(note.rows.map { "\($0.name): \($0.value)" } == [
            "Week: 4 January to 10 January", "Opened a computer: 12 times", "Worked: 9 times", "Why others failed: No answer 2, no internet 1", "Connection lost: 0 times", "Until the picture: 1 to 2 seconds",
            "Days used: 4", "First week in four: No", "Time connected: 1 hour 25 minutes", "This device: Mac", "Opened: Mac", "Where: Mostly at home", "Used: Clipboard, zoom", "Version: Newest", "First report: No"])
        note = NoteCount().note(0, kind: .mac, app: .unknown, tells: [], firstNote: true, firstInBlock: false)
        #expect(!note.rows.contains { ["Until the picture", "Where"].contains($0.name) } && note.rows.contains(.init(name: "Time connected", value: "0 minutes")))
    }

    // MARK: On the wire

    /// A listener on this Mac reads what really goes out.
    @Test func theRequestSaysNothingAboutThePerson() async throws {
        let listener = try NWListener(using: .tcp, on: .any), box = Box()
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                if let data { box.add(data) }
                connection.send(content: Data("HTTP/1.1 307 Away\r\nLocation: /elsewhere\r\nSet-Cookie: a=b\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        for _ in 0..<400 where listener.port == nil || listener.port == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let port = try #require(listener.port).rawValue, sender = try #require(ReportSender(server: URL(string: "http://127.0.0.1:\(port)")!))
        await sender.send(Data("{}".utf8))
        try await Task.sleep(for: .milliseconds(200))
        // Once, and not to where the answer points.
        let text = box.all.map { String(decoding: $0, as: UTF8.self) }.joined(), head = text.components(separatedBy: "\r\n\r\n")[0].components(separatedBy: "\r\n")
        #expect(head[0] == "POST /v1/note HTTP/1.1" && text.components(separatedBy: "HTTP/1.1").count == 2)
        let fields = Set(head.dropFirst().map { $0.prefix { $0 != ":" }.lowercased() })
        #expect(fields.isSubset(of: ["host", "content-type", "content-length", "connection", "accept", "accept-encoding", "accept-language", "user-agent"]), "\(head)")
        let values = head.filter { $0.lowercased().hasPrefix("user-agent") || $0.lowercased().hasPrefix("accept-language") }.map { $0.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces) }
        #expect(values.allSatisfy { ["", "*"].contains($0) }, "\(head)")
        #expect(ReportSender(server: URL(string: "http://example.com")!) == nil)
    }
}
