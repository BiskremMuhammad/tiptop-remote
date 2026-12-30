import Foundation

/// What an on-screen keyboard is writing right now, and what of it the other computer already has.
///
/// A phone's keyboard wants to see the text it writes. Dictation replaces its guesses with better ones, and some languages build a character out of the
/// one before. So the stretch being written is kept, only in memory, and only until it is done: a typed one until its word ends, a spoken one until
/// the dictation ends.
///
/// Spoken words go out when nothing changed for `calm`, and only then a spoken new line is a Return. When iOS changes words that went out already,
/// they are deleted and typed again. Nothing is ever sent twice.
public struct TypedStretch: Sendable {
    public enum Act: Equatable, Sendable { case type(String), delete(Int) }

    /// How long spoken words must stay the same before they go out.
    public static let calm = 0.7
    /// How long a spoken stretch is kept after dictation ended: its last correction comes a little later.
    public static let rest = 2.0
    /// And when nobody says that it ended.
    public static let longest = 60.0
    /// Shown before the stretch. With nothing there iOS stops a delete key that is held. The start of a line, so nothing is built onto it.
    public static let before = String(repeating: "\n", count: 8)
    /// Of a typed stretch without spaces.
    static let most = 60

    /// What was written, with what isn't chosen yet at its end.
    private var text = ""
    /// Not chosen yet, as when typing Japanese. In UTF-16 units, as iOS counts.
    private var open = 0
    /// What the other computer has of `text`.
    private var sent = ""
    /// The first part of `sent`, which can't be taken back: after it came a Return, a key or a click.
    private var fixed = ""
    public private(set) var isSpoken = false

    public init() {}

    /// What iOS gets to see. The caret is always at its end.
    public var seen: String { Self.before + text }
    public var length: Int { seen.utf16.count }
    public var marked: Range<Int>? { open > 0 ? length - open..<length : nil }
    public func part(_ range: Range<Int>) -> String {
        let all = seen as NSString, range = range.clamped(to: 0..<all.length)
        return all.substring(with: NSRange(range))
    }
    public var isEmpty: Bool { text.isEmpty && sent.isEmpty && !isSpoken }
    /// There are words that didn't go out yet, or changed.
    public var isWaiting: Bool { isSpoken && chosen != sent }

    // MARK: Writing

    /// `isSpoken`: dictation is on. It may not say so. Several words at once can only come from it.
    public mutating func insert(_ new: String, isSpoken spoken: Bool = false) -> [Act] {
        let wasChosen = open == 0
        chooseInstead(new)
        if spoken || Self.isSeveralWords(new) { isSpoken = true }
        if isSpoken { return [] }
        // Exactly what was typed, also a mark that joins the character before it.
        let acts: [Act] = wasChosen ? new.isEmpty ? [] : [.type(new)] : send()
        sent = text
        if text.count > Self.most || new.count == 1 && new.allSatisfy({ $0.isWhitespace || $0.isPunctuation || $0.isSymbol }) { self = TypedStretch() }
        return acts
    }

    /// In `seen`. What stands before the stretch can't be replaced.
    public mutating func replace(_ range: Range<Int>, with new: String, isSpoken spoken: Bool = false) -> [Act] {
        let start = Self.before.utf16.count, range = range.clamped(to: start..<length)
        if range.isEmpty, range.lowerBound == length { return insert(new, isSpoken: spoken) }
        text = (seen as NSString).replacingCharacters(in: NSRange(range), with: new)
        text = String(decoding: Array(text.utf16.dropFirst(start)), as: UTF16.self)
        open = 0
        if spoken || Self.isSeveralWords(new) { isSpoken = true }
        return isSpoken ? [] : send()
    }

    /// The delete key. It always deletes one, also where nothing is known.
    public mutating func delete() -> [Act] {
        if open > 0 {
            var guess = part(length - open..<length)
            guess.removeLast()
            mark(guess)
            return []
        }
        let isSame = text == sent
        if !text.isEmpty { text.removeLast() }
        // Spoken, and not there yet.
        guard isSame else { return [] }
        sent = text
        if !sent.hasPrefix(fixed) { fixed = sent }
        return [.delete(1)]
    }

    /// Not chosen yet: seen here, and nowhere else.
    public mutating func mark(_ new: String) { chooseInstead(new); open = new.utf16.count }
    public mutating func unmark() -> [Act] { open = 0; return isSpoken ? [] : send() }

    private var chosen: String { String(decoding: text.utf16.dropLast(open), as: UTF16.self) }
    private mutating func chooseInstead(_ new: String) { text = chosen + new; open = 0 }
    private static func isSeveralWords(_ text: String) -> Bool { text.split(whereSeparator: \.isWhitespace).count > 1 }

    // MARK: Sending

    /// Nothing changed for a while.
    public mutating func settle() -> [Act] { isSpoken ? send() : [] }

    /// A key or a click came in between. What was said before goes first, and from then on it stays as it is: the caret may be anywhere.
    public mutating func interrupt() -> [Act] {
        guard isSpoken else { self = TypedStretch(); return [] }
        let acts = send()
        fixed = sent
        return acts
    }

    private mutating func send() -> [Act] {
        let mayChange = String(sent.dropFirst(fixed.count))
        let now = Self.rest(of: chosen, after: fixed)
        var acts: [Act] = []
        if now.unicodeScalars.starts(with: mayChange.unicodeScalars) {
            let new = String(String.UnicodeScalarView(now.unicodeScalars.dropFirst(mayChange.unicodeScalars.count)))
            if !new.isEmpty { acts = [.type(new)] }
        } else {
            let same = zip(mayChange, now).prefix { $0 == $1 }.count
            let old = mayChange.dropFirst(same), new = now.dropFirst(same)
            // How much one delete takes of a character of several parts isn't the same everywhere. Then it stays, and only what follows is sent.
            if isSpoken, old.contains(where: { $0.unicodeScalars.count > 1 }) { fixed = sent; return send() }
            if !old.isEmpty { acts.append(.delete(old.count)) }
            if !new.isEmpty { acts.append(.type(String(new))) }
        }
        sent = fixed + now
        if let end = sent.lastIndex(where: \.isNewline), sent.distance(from: sent.startIndex, to: end) >= fixed.count { fixed = String(sent[...end]) }
        return acts
    }

    /// Dictation may write what is fixed in another way at its end, with a capital or a comma. Then as many words are left out as there are.
    private static func rest(of text: String, after fixed: String) -> String {
        if text.hasPrefix(fixed) { return String(text.dropFirst(fixed.count)) }
        func isWord(_ place: String.Index, in text: String) -> Bool {
            if text[place].isNewline { return true }
            return !text[place].isWhitespace && (place == text.startIndex || text[text.index(before: place)].isWhitespace)
        }
        var left = fixed.indices.filter { isWord($0, in: fixed) }.count, place = text.startIndex
        while place < text.endIndex {
            if isWord(place, in: text) { if left == 0 { break }; left -= 1 }
            else if left == 0, text[place].isWhitespace, fixed.last?.isWhitespace != true { break }
            place = text.index(after: place)
        }
        return String(text[place...])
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
    private var lastChange = 0.0
    private var hasEnded = false

    public init() {}

    public mutating func open() { forget(); isOpen = true }
    public mutating func close() { forget(); isOpen = false }
    /// Whatever didn't go out yet never does. Whether there was anything.
    @discardableResult public mutating func forget() -> Bool {
        hasEnded = false
        guard !stretch.isEmpty else { return false }
        stretch = TypedStretch()
        round += 1
        return true
    }
    /// iOS says that nobody is listening any more. Its last correction may still come.
    public mutating func dictationEnded() { hasEnded = true }

    /// Has to be asked again and again with `look`, until it is forgotten.
    public var needsLook: Bool { stretch.isSpoken }

    /// `isKey`: one press of a key. Without dictation it isn't kept waiting, also right after somebody spoke.
    public mutating func write(at now: Double, mayWrite: Bool, isDictating: Bool, isKey: Bool = false, _ change: (inout TypedStretch, Bool) -> [TypedStretch.Act]) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        if isDictating { hasEnded = false }
        lastChange = now
        let wasEmpty = stretch.isEmpty
        var acts = change(&stretch, isDictating)
        if isKey, !isDictating { acts += stretch.settle() }
        // Its word ended.
        if stretch.isEmpty, !wasEmpty { round += 1 }
        return acts
    }

    public mutating func look(at now: Double, mayWrite: Bool, isDictating: Bool) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        let quiet = now - lastChange, acts = quiet >= TypedStretch.calm ? stretch.settle() : []
        if quiet >= (hasEnded && !isDictating ? TypedStretch.rest : TypedStretch.longest) { forget() }
        return acts
    }

    /// Before a key, a click, or the keyboard being put away by the person.
    public mutating func interrupt(mayWrite: Bool) -> [TypedStretch.Act] {
        guard isOpen, mayWrite else { forget(); return [] }
        guard stretch.isSpoken else { forget(); return [] }
        return stretch.interrupt()
    }
}
