import Foundation

/// What an on-screen keyboard is writing right now, and what of it the other computer already has.
///
/// A phone's keyboard wants to see the text it writes. Dictation replaces its guesses with better ones, and some languages build a character out of the
/// one before. So the stretch being written is kept, only in memory, and only until it is done: a typed one until its word ends, a spoken one until
/// the dictation ends.
///
/// Spoken words go out when nothing changed for `calm`, and only then a spoken new line is a Return. When iOS changes words that went out already,
/// they are deleted and typed again. Nothing is sent twice.
public struct TypedStretch: Sendable {
    public enum Act: Equatable, Sendable { case type(String), delete(Int) }

    /// How long spoken words must stay the same before they go out.
    public static let calm = 0.7
    /// How long a spoken stretch is kept after dictation ended: its last correction comes a little later.
    public static let rest = 10.0
    /// And when nobody says that it ended.
    public static let longest = 60.0
    /// How long a typed word is kept when nobody goes on typing.
    public static let pause = 30.0
    /// Shown before the stretch. With nothing there iOS stops a delete key that is held. The start of a line, so nothing is built onto it.
    public static let before = String(repeating: "\n", count: 8)
    /// Of a typed stretch without spaces, and of a spoken one. There the oldest go first.
    static let most = 60, mostSpoken = 2000
    /// So many at the end of a spoken one can still be corrected. If the other computer changed something itself, no more than that goes wrong.
    static let mostLoose = 500

    /// What was written, with what isn't chosen yet at its end.
    private var text = ""
    /// Not chosen yet, as when typing Japanese. In UTF-16 units, as iOS counts.
    private var open = 0
    /// The first part of `text` that is dealt with, and never changes on the other computer again: after it came a Return, a key or a click.
    private var fixed = ""
    /// What went out after that. This can still be corrected.
    private var loose = ""
    /// iOS selects some characters at the end, deletes them and writes the first of them again, as in Korean and Vietnamese.
    private var selection = 0
    /// Of what it deleted that way, this never went away: it can't be changed any more, or was only shown. Written again, it isn't sent again.
    private var back = ""
    public private(set) var isSpoken = false

    public init() {}

    /// What iOS gets to see. The caret is always at its end.
    public var seen: String { Self.before + text }
    public var length: Int { seen.utf16.count }
    public var marked: Range<Int>? { open > 0 ? length - open..<length : nil }
    /// Only at the end: the real caret is on the other computer. And only whole characters, never half a flag.
    public var selected: Range<Int> { length - selection..<length }
    public mutating func select(_ range: Range<Int>) {
        let all = seen, end = all.utf16.count
        guard !range.isEmpty, range.upperBound == end, let start = all.indices.last(where: { $0.utf16Offset(in: all) <= range.lowerBound }) else { selection = 0; return }
        selection = end - start.utf16Offset(in: all)
    }
    public func part(_ range: Range<Int>) -> String {
        let all = seen as NSString, range = range.clamped(to: 0..<all.length)
        return all.substring(with: NSRange(range))
    }
    public var isEmpty: Bool { text.isEmpty && !isSpoken }
    /// There are words that didn't go out yet, or changed.
    public var isWaiting: Bool { isSpoken && Self.rest(of: chosen, after: fixed) != loose }

    // MARK: Writing

    /// `isSpoken`: dictation is on. It may not say so. Several words at once can only come from it.
    public mutating func insert(_ new: String, isSpoken spoken: Bool = false) -> [Act] {
        let gone = selection > 0 && open == 0 ? delete(isSpoken: spoken) : []
        selection = 0
        if !back.isEmpty {
            let again = back
            back = ""
            if again.hasPrefix(new) { back = String(again.dropFirst(new.count)); return gone }
            if new.hasPrefix(again) { return gone + insert(String(new.dropFirst(again.count)), isSpoken: spoken) }
        }
        return gone + write(new, isSpoken: spoken)
    }
    private mutating func write(_ new: String, isSpoken spoken: Bool) -> [Act] {
        let wasChosen = open == 0
        chooseInstead(new)
        if spoken || Self.isSeveralWords(new) { isSpoken = true }
        if isSpoken { return [] }
        // Exactly what was typed, also a mark that joins the character before it.
        let acts: [Act] = wasChosen ? new.isEmpty ? [] : [.type(new)] : send()
        (fixed, loose) = ("", text)
        if text.count > Self.most || new.count == 1 && new.allSatisfy({ $0.isWhitespace || $0.isPunctuation || $0.isSymbol }) { self = TypedStretch() }
        return acts
    }

    /// In `seen`. What stands before the stretch can't be replaced.
    public mutating func replace(_ range: Range<Int>, with new: String, isSpoken spoken: Bool = false) -> [Act] {
        let start = Self.before.utf16.count, shown = part(range.clamped(to: 0..<start)), range = range.clamped(to: start..<length)
        let new = new.hasPrefix(shown) ? String(new.dropFirst(shown.count)) : new
        letGo()
        if range.isEmpty, range.lowerBound == length { return insert(new, isSpoken: spoken) }
        text = (seen as NSString).replacingCharacters(in: NSRange(range), with: new)
        text = String(decoding: Array(text.utf16.dropFirst(start)), as: UTF16.self)
        open = 0
        if spoken || Self.isSeveralWords(new) { isSpoken = true }
        return isSpoken ? [] : send()
    }

    /// The delete key always deletes one, also where nothing is known. A spoken "delete that" comes the same way, letter by letter. It only takes what
    /// can still be corrected: the caret may be somewhere else by now.
    public mutating func delete(isSpoken spoken: Bool = false) -> [Act] {
        if open > 0 {
            var guess = part(length - open..<length)
            guess.removeLast()
            mark(guess)
            return []
        }
        if selection > 0 { return deleteSelected(isSpoken: spoken) }
        back = ""
        let isWaiting = isWaiting
        if isSpoken, spoken || isWaiting {
            if !Self.rest(of: text, after: fixed).isEmpty { text.removeLast() }
            return []
        }
        if !text.isEmpty { text.removeLast() }
        if loose.isEmpty { fixed = text } else { loose.removeLast() }
        return [.delete(1)]
    }

    private mutating func deleteSelected(isSpoken spoken: Bool) -> [Act] {
        let own = Self.rest(of: text, after: fixed), mine = min(selection, own.utf16.count), old = part(selected), wasWaiting = isWaiting
        selection = 0
        // Nothing of it is known to be there still. The key deletes one all the same.
        if mine == 0 {
            let acts = delete(isSpoken: spoken)
            back = String(old.dropLast())
            return acts
        }
        let less = String(decoding: text.utf16.dropLast(mine), as: UTF16.self), count = max(0, text.count - less.count)
        text = less
        back = String(decoding: old.utf16.dropLast(mine), as: UTF16.self)
        if isSpoken, spoken || wasWaiting { return [] }
        loose.removeLast(min(count, loose.count))
        return [.delete(count)]
    }
    /// What iOS writes again comes at once. Later it is a key of its own.
    mutating func forgetBack() { back = "" }
    private mutating func letGo() { back = ""; selection = 0 }

    /// Not chosen yet: seen here, and nowhere else.
    public mutating func mark(_ new: String) { letGo(); chooseInstead(new); open = new.utf16.count }
    public mutating func unmark() -> [Act] { open = 0; return isSpoken ? [] : send() }

    private var chosen: String { String(decoding: text.utf16.dropLast(open), as: UTF16.self) }
    private mutating func chooseInstead(_ new: String) { text = chosen + new; open = 0 }
    private static func isSeveralWords(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).count > 1 }

    // MARK: Sending

    /// Nothing changed for a while.
    public mutating func settle() -> [Act] { isSpoken ? send() : [] }

    /// A key or a click came in between. What was said before goes first, but not a new line that may still be a guess, nor what follows it. From then on
    /// all of it is dealt with: the caret may be anywhere.
    public mutating func interrupt() -> [Act] {
        guard isSpoken else { self = TypedStretch(); return [] }
        let now = Self.rest(of: chosen, after: fixed)
        let acts = change(to: String(now.prefix { !$0.isNewline }))
        (fixed, loose) = (chosen, "")
        return acts
    }

    /// Of a very long one the oldest go. Whether any went.
    mutating func shorten() -> (acts: [Act], isShorter: Bool) {
        guard isSpoken, open == 0, text.count > Self.mostSpoken else { return ([], false) }
        let acts = send(), old = String(text.dropLast(Self.mostSpoken * 3 / 4))
        guard fixed.hasPrefix(old) else { return (acts, false) }
        text = String(text.dropFirst(old.count))
        fixed = String(fixed.dropFirst(old.count))
        return (acts, true)
    }

    private mutating func send() -> [Act] {
        let chosen = chosen, now = Self.rest(of: chosen, after: fixed)
        let acts = change(to: now)
        // As iOS writes it now. Not when it took its guess away or shortened it: what is dealt with stays so until it writes it again.
        let new = Self.without(now, at: chosen)
        if !now.isEmpty || Self.rest(of: fixed, after: new).isEmpty { fixed = new }
        if let end = loose.lastIndex(where: \.isNewline) { fix(through: end) }
        if isSpoken, loose.count > Self.mostLoose {
            let last = loose.index(loose.endIndex, offsetBy: -Self.mostLoose)
            // Between two words, or two characters that stand alone.
            fix(before: loose[last...].indices.first { Self.isWord($0, in: loose) } ?? last)
        }
        return acts
    }
    private mutating func fix(through end: String.Index) { fix(before: loose.index(after: end)) }
    private mutating func fix(before place: String.Index) { fixed += loose[..<place]; loose = String(loose[place...]) }
    private static func without(_ end: String, at text: String) -> String { String(String.UnicodeScalarView(text.unicodeScalars.dropLast(end.unicodeScalars.count))) }

    /// What went out loosely becomes this.
    private mutating func change(to now: String) -> [Act] {
        defer { loose = now }
        if now.unicodeScalars.starts(with: loose.unicodeScalars) {
            let new = String(String.UnicodeScalarView(now.unicodeScalars.dropFirst(loose.unicodeScalars.count)))
            return new.isEmpty ? [] : [.type(new)]
        }
        let same = zip(loose, now).prefix { $0 == $1 }.count
        let old = loose.dropFirst(same), new = now.dropFirst(same)
        // How much one delete takes of a character of several parts isn't the same everywhere. Then it stays, and only what follows is sent.
        if isSpoken, old.contains(where: { $0.unicodeScalars.count > 1 }) {
            let rest = Self.rest(of: now, after: loose)
            return rest.isEmpty ? [] : [.type(rest)]
        }
        return (old.isEmpty ? [] : [.delete(old.count)]) + (new.isEmpty ? [] : [.type(String(new))])
    }

    /// Dictation may write what is dealt with in another way, with a capital or a comma. Then as many new lines are left out as there are, and in the
    /// line after them as many words. With another number of words one can be missing or doubled there. Nothing better is known.
    private static func rest(of text: String, after fixed: String) -> String {
        if text.unicodeScalars.starts(with: fixed.unicodeScalars) { return String(String.UnicodeScalarView(text.unicodeScalars.dropFirst(fixed.unicodeScalars.count))) }
        var place = text.startIndex
        for _ in 0..<fixed.count(where: \.isNewline) {
            guard let end = text[place...].firstIndex(where: \.isNewline) else { return "" }
            place = text.index(after: end)
        }
        let line = String(fixed[(fixed.lastIndex(where: \.isNewline).map { fixed.index(after: $0) } ?? fixed.startIndex)...])
        guard !line.isEmpty else { return String(text[place...]) }
        var left = line.indices.count { isWord($0, in: line) }
        while place < text.endIndex, !text[place].isNewline {
            if isWord(place, in: text) { if left == 0 { break }; left -= 1 }
            else if left == 0, text[place].isWhitespace, line.last?.isWhitespace != true { break }
            place = text.index(after: place)
        }
        return String(text[place...])
    }
    /// Where a word begins. In languages without spaces each character counts as one.
    private static func isWord(_ place: String.Index, in text: String) -> Bool {
        let one = text[place]
        if one.isWhitespace || one.isPunctuation { return false }
        if standsAlone(one) || place == text.startIndex { return true }
        let before = text[text.index(before: place)]
        return before.isWhitespace || standsAlone(before)
    }
    private static func standsAlone(_ character: Character) -> Bool {
        switch character.unicodeScalars.first!.value { case 0x0E00...0x0EFF, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x9FFF, 0x20000...0x3FFFF: true; default: false }
    }
}

/// The field below the on-screen keyboard: when what is written may go out, and when it is forgotten.
///
/// `mayWrite` is no while a card, the controls or the lock lie over the picture, and while the app isn't in front. Then nothing goes out, nothing is
/// taken in, and what waited is gone for good. Times are in seconds of any steady clock.
public struct TypingField: Sendable {
    public private(set) var stretch = TypedStretch()
    /// Places in a stretch that is gone mean nothing any more. Each new stretch has another number.
    public private(set) var round = 0
    /// Only while it has the keyboard. What iOS still brings after that goes nowhere.
    public private(set) var isOpen = false
    private var lastChange = 0.0, lastWrite = 0.0
    private var ended: Double?
    /// Dictation is over, and only its last correction is waited for.
    public var hasEnded: Bool { ended != nil }

    public init() {}

    public mutating func open() { forget(); isOpen = true }
    public mutating func close() { forget(); isOpen = false }
    /// Whatever didn't go out yet never does. Whether there was anything.
    @discardableResult public mutating func forget() -> Bool {
        ended = nil
        // Also what iOS selected where nothing is written.
        guard !stretch.isEmpty else { stretch = TypedStretch(); return false }
        stretch = TypedStretch()
        round += 1
        return true
    }
    /// iOS says that nobody is listening any more. Its last correction may still come.
    public mutating func dictationEnded(at now: Double) { if stretch.isSpoken, ended == nil { ended = now } }

    /// Has to be asked again and again with `look`, until it is forgotten.
    public var needsLook: Bool { !stretch.isEmpty }
    public mutating func select(_ range: Range<Int>) { stretch.select(range) }

    /// `isKey`: one press of a key. Without dictation it isn't kept waiting, also right after somebody spoke.
    public mutating func write(at now: Double, mayWrite: Bool, isDictating: Bool, isKey: Bool = false, _ change: (inout TypedStretch, Bool) -> [TypedStretch.Act]) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        if isDictating { ended = nil }
        // Typing on doesn't keep what was spoken.
        if !isKey || isDictating || !stretch.isSpoken { lastChange = now }
        let wasEmpty = stretch.isEmpty
        if now - lastWrite > 0.05 { stretch.forgetBack() }
        lastWrite = now
        var acts = change(&stretch, isDictating)
        if isKey, !isDictating { acts += stretch.settle() }
        let shorter = stretch.shorten()
        // Its word ended, or its places moved.
        if stretch.isEmpty && !wasEmpty || shorter.isShorter { round += 1 }
        return acts + shorter.acts
    }

    public mutating func look(at now: Double, mayWrite: Bool, isDictating: Bool) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        let quiet = now - lastChange, acts = quiet >= TypedStretch.calm ? stretch.settle() : []
        let isOver = if !stretch.isSpoken { quiet >= TypedStretch.pause } else if let ended, !isDictating { now - max(ended, lastChange) >= TypedStretch.rest } else { quiet >= TypedStretch.longest }
        if isOver { forget() }
        return acts
    }

    /// Before a key, a click, or the keyboard being put away by the person.
    public mutating func interrupt(mayWrite: Bool) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        guard stretch.isSpoken else { forget(); return [] }
        return stretch.interrupt()
    }
}
