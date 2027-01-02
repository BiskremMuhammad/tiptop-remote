import Foundation

/// How well Tiptop worked on this device in one week, as packages/protocol/NOTE.md has it. It names nobody. People read "report".
/// That a picture got less sharp can't be known here, so that field is never there.
public struct WeeklyNote: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case mac, windows, ios, android }
    public enum Version: String, Codable, Sendable { case newest, before, older, unknown }
    public enum Picture: String, Codable, Sendable, CaseIterable {
        case under1, to2 = "1to2", to5 = "2to5", over5
        init(seconds: Double) { self = seconds < 1 ? .under1 : seconds < 2 ? .to2 : seconds < 5 ? .to5 : .over5 }
    }
    public enum Line: String, Codable, Sendable { case home, internet, both }
    public enum Reason: String, Codable, Sendable, CaseIterable { case noAnswer, line, notAllowed, noPicture, pin, version, other }
    public enum Use: String, Codable, Sendable, CaseIterable { case clipboard, files, secondDisplay, keyMapping, dictation, zoom }

    public var note = 1
    public var week: String
    public var kind: Kind
    public var app: Version
    public var opened = 0, worked = 0, lost = 0
    /// All seven, by the names of `Reason`.
    public var failed: [String: Int]
    public var picture: Picture?
    public var minutes = 0, days = 0
    public var line: Line?
    public var computers: [String: Bool]
    /// Only what this app can tell.
    public var used: [String: Bool]
    public var firstNote: Bool, firstInBlock: Bool

    /// What is missing stays missing: never null.
    public var json: Data {
        get throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(self)
        }
    }

    /// Nil: it isn't counted. Without a `default`, so that a new case has to get its place.
    public static func reason(_ problem: OpeningProblem) -> Reason? {
        switch problem {
        case .noAnswer, .notRunning: .noAnswer
        case .noInternet, .endedTooSoon: .line
        // Before the first picture. After it they are `lost`.
        case .ended, .stoppedAnswering: .line
        case .saidNo, .notSignedInThere: .notAllowed
        case .noPicture, .pictureNotAllowed: .noPicture
        case .pinChanged, .noPINThere, .pinLocked, .cannotAsk: .pin
        case .otherVersion: .version
        case .tooManyTries, .notProved, .otherOne, .keyRefused, .tookTooLong, .broken, .ownKey, .notSaved, .failed: .other
        case .otherAnswered, .alreadyKnown, .notAdding, .unused: nil
        }
    }
}

/// Whole weeks in UTC, Monday to Sunday. 0 is the first one that there are reports for.
enum NoteWeek {
    static let length = 7 * 24 * 60 * 60.0
    /// Monday 4 January 2027.
    private static let first = 1_799_020_800.0

    static func number(_ date: Date) -> Int { Int(((date.timeIntervalSince1970 - first) / length).rounded(.down)) }
    static func start(_ week: Int) -> Date { Date(timeIntervalSince1970: first + Double(week) * length) }
    /// 0 to 6. Never sent, only how many there were.
    static func day(_ date: Date) -> Int { Int(date.timeIntervalSince(start(number(date))) / (24 * 60 * 60)) }
    /// Four weeks.
    static func block(_ week: Int) -> Int { Int((Double(week) / 4).rounded(.down)) }
    static func name(_ week: Int) -> String { start(week).formatted(.iso8601.year().month().day()) }
}

/// What is counted in one week. Stays on this device until the report is made from it.
struct NoteCount: Codable, Equatable {
    /// After so many openings nothing more is counted.
    static let most = 100
    static let mostMinutes = 3000

    var opened = 0, worked = 0, lost = 0
    var failed: [String: Int] = [:], pictures: [String: Int] = [:]
    var seconds = 0.0
    var days: Set<Int> = []
    var home = 0, internet = 0
    var computers: Set<String> = [], used: Set<String> = []

    /// The one with the most openings. If two have the same number, the slower one.
    private var picture: WeeklyNote.Picture? {
        var best: (WeeklyNote.Picture, Int)?
        for one in WeeklyNote.Picture.allCases { if let many = pictures[one.rawValue], many > 0, many >= best?.1 ?? 0 { best = (one, many) } }
        return best?.0
    }
    private var line: WeeklyNote.Line? { home + internet == 0 ? nil : home > internet ? .home : home < internet ? .internet : .both }

    func note(_ week: Int, kind: WeeklyNote.Kind, app: WeeklyNote.Version, tells: [WeeklyNote.Use], firstNote: Bool, firstInBlock: Bool) -> WeeklyNote {
        WeeklyNote(week: NoteWeek.name(week), kind: kind, app: app, opened: opened, worked: worked, lost: lost,
                   failed: Dictionary(uniqueKeysWithValues: WeeklyNote.Reason.allCases.map { ($0.rawValue, failed[$0.rawValue] ?? 0) }),
                   picture: picture, minutes: min(Self.mostMinutes, Int((seconds / 300).rounded()) * 5), days: days.count, line: line,
                   computers: Dictionary(uniqueKeysWithValues: [HostSystem.mac, .windows].map { ($0.rawValue, computers.contains($0.rawValue)) }),
                   used: Dictionary(uniqueKeysWithValues: tells.map { ($0.rawValue, used.contains($0.rawValue)) }),
                   firstNote: firstNote, firstInBlock: firstInBlock && opened > 0)
    }
}

// MARK: For people

extension WeeklyNote {
    public struct Row: Equatable, Sendable { public let name: String, value: String }

    /// All of it, in words. What isn't in the report has no row.
    public var rows: [Row] {
        func times(_ many: Int) -> String { many == 1 ? "1 time" : "\(many) times" }
        func list(_ words: [String], none: String) -> String {
            let all = words.joined(separator: ", ")
            return all.isEmpty ? none : all.prefix(1).uppercased() + all.dropFirst()
        }
        func yes(_ it: Bool) -> String { it ? "Yes" : "No" }
        let why: [(Reason, String)] = [(.noAnswer, "no answer"), (.line, "no internet"), (.notAllowed, "not allowed there"), (.noPicture, "no picture"), (.pin, "PIN or fingerprint"), (.version, "different versions"), (.other, "something else")]
        let uses: [(Use, String)] = [(.clipboard, "clipboard"), (.files, "files"), (.secondDisplay, "second display"), (.keyMapping, "key mapping"), (.dictation, "dictation"), (.zoom, "zoom")]
        let systems = [("mac", "Mac"), ("windows", "Windows")]

        var rows = [Row(name: "Week", value: weekWords), Row(name: "Opened a computer", value: times(opened)), Row(name: "Worked", value: times(worked)),
                    Row(name: "Why others failed", value: list(why.compactMap { reason, words in failed[reason.rawValue].flatMap { $0 > 0 ? "\(words) \($0)" : nil } }, none: "None")),
                    Row(name: "Connection lost", value: times(lost))]
        if let picture { rows.append(Row(name: "Until the picture", value: picture.words)) }
        rows += [Row(name: "Days used", value: "\(days)"), Row(name: "First week in four", value: yes(firstInBlock)), Row(name: "Time connected", value: Self.time(minutes)), Row(name: "This device", value: kind.words),
                 Row(name: "Opened", value: list(systems.filter { computers[$0.0] == true }.map(\.1), none: "None"))]
        if let line { rows.append(Row(name: "Where", value: line.words)) }
        return rows + [Row(name: "Used", value: list(uses.filter { used[$0.0.rawValue] == true }.map(\.1), none: "None")), Row(name: "Version", value: app.words), Row(name: "First report", value: yes(firstNote))]
    }

    private static func time(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        let parts = [hours > 0 ? hours == 1 ? "1 hour" : "\(hours) hours" : nil, rest > 0 || hours == 0 ? "\(rest) minutes" : nil]
        return parts.compactMap { $0 }.joined(separator: " ")
    }

    private var weekWords: String {
        guard let monday = try? Date(week, strategy: .iso8601.year().month().day()) else { return week }
        return Self.day(monday, in: .gmt) + " to " + Self.day(monday.addingTimeInterval(6 * 24 * 60 * 60), in: .gmt)
    }
    /// "4 January", as the rest of the app in English.
    public static func day(_ date: Date, in zone: TimeZone = .current) -> String {
        date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: Calendar(identifier: .gregorian), timeZone: zone).day().month(.wide))
    }
}

private extension WeeklyNote.Picture {
    var words: String { switch self { case .under1: "Under 1 second"; case .to2: "1 to 2 seconds"; case .to5: "2 to 5 seconds"; case .over5: "Over 5 seconds" } }
}
private extension WeeklyNote.Kind {
    var words: String { switch self { case .mac: "Mac"; case .windows: "Windows"; case .ios: "iPhone or iPad"; case .android: "Android" } }
}
private extension WeeklyNote.Line {
    var words: String { switch self { case .home: "Mostly at home"; case .internet: "Mostly over the internet"; case .both: "Both at home and over the internet" } }
}
private extension WeeklyNote.Version {
    var words: String { switch self { case .newest: "Newest"; case .before: "The one before"; case .older: "Older"; case .unknown: "Not known" } }
}
