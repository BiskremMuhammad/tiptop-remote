import Foundation
import Testing
@testable import RemoteKit

/// What stands on the other computer after these.
private struct Paper {
    var stretch = TypedStretch(), text = "", acts: [TypedStretch.Act] = []
    init(_ before: String = "") { text = before }
    mutating func take(_ new: [TypedStretch.Act]) {
        acts += new
        for act in new { switch act { case .type(let words): text += words; case .delete(let count): text.removeLast(min(count, text.count)) } }
    }
    mutating func type(_ words: String) { for one in words { take(stretch.insert(String(one))) } }
    /// As iOS does: it looks for its last guess before the caret and replaces it.
    mutating func guess(_ words: String, instead last: String, isSpoken: Bool = true) {
        let end = stretch.length, start = end - last.utf16.count
        #expect(stretch.part(start..<end) == last, "iOS finds its last guess")
        take(stretch.replace(start..<end, with: words, isSpoken: isSpoken))
    }
}

struct TypedStretchTests {
    // MARK: Typing, as before

    @Test func typedIsSentAtOnceAndForgottenWithItsWord() {
        var paper = Paper()
        paper.type("hi")
        #expect(paper.acts == [.type("h"), .type("i")] && paper.stretch.seen == TypedStretch.before + "hi")
        paper.type(" ")
        #expect(paper.text == "hi " && paper.stretch.isEmpty && paper.stretch.seen == TypedStretch.before)
        paper.type("a\n")
        #expect(paper.text == "hi a\n" && paper.stretch.isEmpty)
        for sign in [".", ",", "؟", "/", "$"] { paper.type("x" + sign); #expect(paper.stretch.isEmpty, "\(sign)") }
        paper.type(String(repeating: "語", count: 200))
        #expect(paper.stretch.length <= TypedStretch.before.count + TypedStretch.most, "Never much, also without spaces")
    }

    @Test func arabicGoesAsItIsTyped() {
        var paper = Paper()
        for part in ["م", "َ", "ر", "لا"] { paper.take(paper.stretch.insert(part)) }
        #expect(paper.acts == [.type("م"), .type("َ"), .type("ر"), .type("لا")], "A mark joins the letter, and nothing is deleted for it")
    }

    @Test func deleteAlwaysDeletesOne() {
        var paper = Paper("old")
        for _ in 0..<3 { paper.take(paper.stretch.delete()) }
        #expect(paper.text == "" && paper.acts == [.delete(1), .delete(1), .delete(1)])
        #expect(paper.stretch.length == TypedStretch.before.count, "iOS still sees something to delete")
        paper.type("ab")
        paper.take(paper.stretch.delete())
        #expect(paper.text == "a" && paper.stretch.seen.hasSuffix("\na"))
    }

    /// Korean and Vietnamese: the character before is taken away, or replaced, by another.
    @Test func charactersAreBuiltOfTheOneBefore() {
        var paper = Paper()
        paper.type("ㅎ")
        paper.take(paper.stretch.delete()); paper.take(paper.stretch.insert("하"))
        paper.take(paper.stretch.delete()); paper.take(paper.stretch.insert("한"))
        #expect(paper.text == "한")
        paper.guess("핝", instead: "한", isSpoken: false)
        #expect(paper.text == "핝" && !paper.stretch.isSpoken)
    }

    /// Japanese and Chinese: only what was chosen goes out.
    @Test func whatIsNotChosenYetStaysHere() {
        var paper = Paper()
        for guess in ["に", "にほ", "にほん"] { paper.stretch.mark(guess) }
        #expect(paper.acts.isEmpty && paper.stretch.marked == 8..<11)
        paper.take(paper.stretch.delete())
        #expect(paper.acts.isEmpty && paper.stretch.seen.hasSuffix("にほ"))
        paper.take(paper.stretch.insert("日本"))
        #expect(paper.acts == [.type("日本")] && paper.stretch.marked == nil)
        paper.stretch.mark("ご")
        paper.take(paper.stretch.unmark())
        #expect(paper.text == "日本ご")
        paper.stretch.mark("か"); paper.stretch.mark("")
        paper.take(paper.stretch.unmark())
        #expect(paper.text == "日本ご")
    }

    // MARK: Speaking

    @Test func spokenWordsGoOutOnceTheySettle() {
        var paper = Paper("Dear Ann, ")
        paper.guess("I", instead: "")
        paper.guess("Ice", instead: "I")
        paper.guess("I scream", instead: "Ice")
        #expect(paper.acts.isEmpty && paper.stretch.isWaiting)
        paper.take(paper.stretch.settle())
        #expect(paper.acts == [.type("I scream")] && !paper.stretch.isWaiting)
        paper.take(paper.stretch.settle())
        #expect(paper.acts.count == 1, "Once")
        paper.guess("I scream loudly", instead: "I scream")
        paper.take(paper.stretch.settle())
        #expect(paper.acts.last == .type(" loudly"))
        paper.guess("Ice cream loudly", instead: "I scream loudly")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "Dear Ann, Ice cream loudly")
    }

    /// The last thing iOS does: it takes its guess away and writes all of it again.
    @Test func theEndWritesItAllAgainAndNothingIsDoubled() {
        var paper = Paper()
        paper.guess("hello world", instead: "")
        paper.take(paper.stretch.settle())
        paper.guess("", instead: "hello world")
        paper.take(paper.stretch.insert("Hello world."))
        #expect(paper.acts.count == 1)
        paper.take(paper.stretch.settle())
        #expect(paper.text == "Hello world.")
    }

    /// When iOS doesn't say that it is dictation: the first word goes out like a typed one, and is still corrected.
    @Test func speechIsNoticedByItself() {
        var paper = Paper()
        paper.take(paper.stretch.insert("Ice"))
        paper.guess("I scream", instead: "Ice", isSpoken: false)
        #expect(paper.stretch.isSpoken && paper.text == "Ice")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "I scream")
    }

    @Test func aSpokenNewLineIsAReturnOnlyWhenItSettled() {
        var paper = Paper()
        paper.guess("See you new", instead: "")
        paper.guess("See you\n", instead: "See you new")
        #expect(paper.acts.isEmpty)
        paper.guess("See you newly", instead: "See you\n")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "See you newly", "A guess never pressed Return")
        paper.guess("See you\n", instead: "See you newly")
        paper.take(paper.stretch.settle())
        paper.guess("See you.\nBye", instead: "See you\n")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "See you\nBye", "The message is gone, so only what follows is written")
        #expect(paper.acts.filter { if case .type(let words) = $0 { words.contains("\n") } else { false } }.count == 1)
    }

    /// A click may have moved the caret. Nothing is deleted there, and iOS writing all of it again at the end doesn't double it.
    @Test func afterAKeyOrClickWhatWasSaidStays() {
        var paper = Paper()
        paper.guess("one two", instead: "")
        paper.take(paper.stretch.interrupt())
        #expect(paper.text == "one two", "What was said comes before the click")
        paper.guess("One, two three", instead: "one two")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "one two three")
        paper.guess("", instead: "One, two three")
        paper.take(paper.stretch.insert("One, two, three."))
        paper.take(paper.stretch.settle())
        #expect(!paper.acts.contains(.delete(7)) && paper.text.hasPrefix("one two") && paper.text.components(separatedBy: "two").count == 2)
        // Typing has nothing to keep then.
        var typed = Paper()
        typed.type("ab")
        #expect(typed.stretch.interrupt().isEmpty && typed.stretch.isEmpty)
    }

    @Test func charactersOfSeveralPartsAreNotDeleted() {
        var paper = Paper()
        paper.guess("مَرحبا بك", instead: "")
        paper.take(paper.stretch.settle())
        paper.guess("مرحبا بك يا صديقي", instead: "مَرحبا بك")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "مَرحبا بك يا صديقي")
        #expect(!paper.acts.contains { if case .delete = $0 { true } else { false } })
    }

    @Test func deletingWhileSpeaking() {
        var paper = Paper()
        paper.guess("one two", instead: "")
        paper.take(paper.stretch.delete())
        #expect(paper.acts.isEmpty, "It isn't there yet")
        paper.take(paper.stretch.settle())
        #expect(paper.text == "one tw")
        paper.take(paper.stretch.delete())
        #expect(paper.text == "one t")
    }

    /// Whatever iOS guesses, and whenever it settles: at the end it is there once.
    @Test func manyGuessesEndAsTheLast() {
        var random = Pretend(state: 11)
        let words = ["I", "ice", "scream", "cream", "مرحبا", "日本", "é", "🙂", "two", "too"]
        for _ in 0..<300 {
            var paper = Paper("Before "), last = ""
            for _ in 0..<12 {
                let next = (0..<Int(random.next() % 6)).map { _ in words[Int(random.next() % 10)] }.joined(separator: " ")
                paper.guess(next, instead: last)
                last = next
                if random.next() % 3 == 0 { paper.take(paper.stretch.settle()) }
            }
            paper.take(paper.stretch.settle())
            #expect(paper.text == "Before " + last)
        }
    }

    // MARK: What must never happen

    /// iOS holds on to old places. What stands before the stretch is never touched, and nothing falls over.
    @Test func placesOutsideAreHarmless() {
        var paper = Paper()
        paper.take(paper.stretch.replace(0..<3, with: ""))
        paper.take(paper.stretch.replace(-5..<400, with: "a"))
        #expect(paper.text == "a" && paper.stretch.seen == TypedStretch.before + "a")
        #expect(paper.stretch.part(-3..<900) == paper.stretch.seen)
        paper.take(paper.stretch.insert("🙂"))
        _ = paper.stretch.replace(9..<10, with: "")
        #expect(paper.stretch.seen.hasPrefix(TypedStretch.before))
    }

    /// Forgotten is a new one: nothing of the old is in it, so nothing of it can go anywhere.
    @Test func forgottenIsGone() {
        var paper = Paper()
        paper.guess("my secret plan", instead: "")
        paper.stretch = TypedStretch()
        #expect(paper.stretch.isEmpty && !paper.stretch.isWaiting && paper.stretch.settle().isEmpty && paper.stretch.interrupt().isEmpty)
        #expect(!String(reflecting: paper.stretch).contains("secret"))
    }
}

/// What security asked of it: only in memory, gone with the dictation and the session, and nothing while something lies over the picture.
struct TypingFieldTests {
    private func speaking(_ words: String, at now: Double = 0) -> TypingField {
        var field = TypingField()
        field.open()
        #expect(field.write(at: now, mayWrite: true, isDictating: true) { $0.insert(words, isSpoken: $1) }.isEmpty)
        return field
    }

    @Test func spokenWordsGoOutAfterACalmMoment() {
        var field = speaking("hello there")
        #expect(field.needsLook && field.look(at: 0.6, mayWrite: true, isDictating: true).isEmpty)
        #expect(field.look(at: 0.8, mayWrite: true, isDictating: true) == [.type("hello there")])
        #expect(field.look(at: 0.9, mayWrite: true, isDictating: true).isEmpty)
        #expect(!field.stretch.isEmpty, "iOS may still correct it")
    }

    /// The last correction comes late and is still right. Then it is gone.
    @Test func itIsGoneSoonAfterTheDictation() {
        var field = speaking("hello there")
        _ = field.look(at: 1, mayWrite: true, isDictating: true)
        field.dictationEnded()
        let start = field.stretch.length - 11, end = field.stretch.length
        #expect(field.write(at: 1.5, mayWrite: true, isDictating: false) { $0.replace(start..<end, with: "Hello there", isSpoken: $1) }.isEmpty)
        #expect(field.look(at: 2.3, mayWrite: true, isDictating: false) == [.delete(11), .type("Hello there")])
        let round = field.round
        #expect(field.look(at: 3.6, mayWrite: true, isDictating: false).isEmpty)
        #expect(field.stretch.isEmpty && !field.needsLook && field.round != round, "And old places mean nothing")
    }

    @Test func itIsGoneAlsoWhenNobodySaysThatItEnded() {
        var field = speaking("hello there")
        _ = field.look(at: 1, mayWrite: true, isDictating: true)
        _ = field.look(at: 59, mayWrite: true, isDictating: true)
        #expect(!field.stretch.isEmpty)
        _ = field.look(at: 61, mayWrite: true, isDictating: true)
        #expect(field.stretch.isEmpty)
    }

    /// A card, the controls, the lock or another app in front: nothing goes out, and nothing comes afterwards.
    @Test func underACardOrTheLockNothingGoesOut() {
        for way in 0..<3 {
            var field = speaking("my secret plan")
            let acts = switch way {
            case 0: field.look(at: 1, mayWrite: false, isDictating: true)
            case 1: field.interrupt(mayWrite: false)
            default: field.write(at: 1, mayWrite: false, isDictating: true) { $0.insert(" and more", isSpoken: $1) }
            }
            #expect(acts.isEmpty && field.stretch.isEmpty && !field.needsLook)
            #expect(field.look(at: 5, mayWrite: true, isDictating: true).isEmpty, "Also not once it is gone")
            #expect(!String(reflecting: field).contains("secret"))
        }
    }

    /// The end of a session, and leaving the app, close it. What iOS still brings then stays out of the next one.
    @Test func nothingComesAlongIntoAnotherSession() {
        var field = speaking("my secret plan")
        field.close()
        #expect(field.stretch.isEmpty && !field.isOpen)
        #expect(field.write(at: 1, mayWrite: true, isDictating: true) { $0.insert("my secret plan", isSpoken: $1) }.isEmpty && field.stretch.isEmpty)
        field.open()
        #expect(field.look(at: 9, mayWrite: true, isDictating: true).isEmpty && field.interrupt(mayWrite: true).isEmpty)
        #expect(field.write(at: 10, mayWrite: true, isDictating: false, isKey: true) { $0.insert("a", isSpoken: $1) } == [.type("a")])
    }

    /// Typing right after speaking isn't kept waiting.
    @Test func aKeyGoesOutAtOnce() {
        var field = speaking("hello there")
        _ = field.look(at: 1, mayWrite: true, isDictating: true)
        #expect(field.write(at: 1.1, mayWrite: true, isDictating: false, isKey: true) { $0.insert("!", isSpoken: $1) } == [.type("!")])
        #expect(field.write(at: 1.2, mayWrite: true, isDictating: false, isKey: true) { stretch, _ in stretch.delete() } == [.delete(1)])
    }

    @Test func placesOfAFinishedWordMeanNothing() {
        var field = TypingField(), rounds = [Int]()
        field.open()
        for key in ["a", "b", " ", "c"] {
            _ = field.write(at: 1, mayWrite: true, isDictating: false, isKey: true) { $0.insert(key, isSpoken: $1) }
            rounds.append(field.round)
        }
        #expect(rounds[0] == rounds[1] && rounds[2] == rounds[1] + 1 && rounds[3] == rounds[2])
    }

    @Test func putAwayByThePersonTheWordsStillGo() {
        var field = speaking("hello there")
        #expect(field.interrupt(mayWrite: true) == [.type("hello there")])
        field.close()
        #expect(field.stretch.isEmpty)
    }
}
