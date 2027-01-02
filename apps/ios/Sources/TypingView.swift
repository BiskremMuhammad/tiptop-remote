import RemoteKit
import UIKit

/// Brings up the on-screen keyboard. Nothing is corrected or suggested, and nothing typed is kept longer than `TypedStretch` says.
///
/// It is a whole text input, because the keyboard's microphone needs one: iOS replaces the words it guessed, and drops them where it can't.
final class TypingView: UIView, UITextInput, UIScribbleInteractionDelegate, ClosesKeyboard {
    weak var keys: KeySender?
    private var field = TypingField()
    private var stretch: TypedStretch { field.stretch }
    private var round: Int { field.round }
    private var timer: Timer?
    private var isSending = false

    // MARK: The keyboard comes and goes

    /// The screen gets the keys back, for a connected keyboard.
    func closeKeyboard() { forget(); superview?.becomeFirstResponder() }

    override var canBecomeFirstResponder: Bool { true }
    @discardableResult override func becomeFirstResponder() -> Bool {
        guard !isFirstResponder else { return true }
        guard super.becomeFirstResponder() else { return false }
        field.open()
        if !isDictating { keyboard = textInputMode }
        return true
    }
    @discardableResult override func resignFirstResponder() -> Bool {
        forget()
        field.close()
        guard super.resignFirstResponder() else { if isFirstResponder { field.open() }; return false }
        return true
    }

    /// The app is being left. What iOS still brings of the dictation must not come afterwards, so the keyboard goes too. Whether it went.
    func leave() -> Bool {
        guard stretch.isSpoken || isDictating && isFirstResponder else { forget(); return false }
        closeKeyboard()
        return true
    }
    /// Whatever didn't go out yet never does.
    func forget() { tellIfGone { $0.forget(); return [] } }
    /// A key or a click that isn't text. The words before it go first.
    func interrupt() { if !isSending, !stretch.isEmpty { tellIfGone { $0.interrupt(mayWrite: mayWrite) } } }

    // MARK: Writing

    private var mayWrite: Bool { keys?.isCovered == false && UIApplication.shared.applicationState == .active }
    /// What iOS calls the keyboard while its microphone listens.
    private var isDictating: Bool { textInputMode?.primaryLanguage == "dictation" }
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func write(isKey: Bool = false, _ change: (inout TypedStretch, Bool) -> [TypedStretch.Act]) {
        send(field.write(at: now, mayWrite: mayWrite, isDictating: isDictating, isKey: isKey, change))
        // Nobody touches anything while they speak.
        if stretch.isSpoken { IdleClose.touched() }
        watch()
    }
    private func watch() {
        guard field.needsLook else { timer?.invalidate(); timer = nil; return }
        let pause = stretch.isSpoken ? 0.1 : 1
        guard timer?.timeInterval != pause else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: pause, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }
    private func look() { tellIfGone { $0.look(at: now, mayWrite: mayWrite, isDictating: isDictating) } }
    /// iOS has to hear when its text changes without it.
    private func tellIfGone(_ change: (inout TypingField) -> [TypedStretch.Act]) {
        var next = field
        let acts = change(&next), isGone = next.round != field.round
        if isGone { inputDelegate?.textWillChange(self) }
        field = next
        if isGone { inputDelegate?.textDidChange(self) }
        send(acts)
        watch()
    }

    private func send(_ acts: [TypedStretch.Act]) {
        guard let keys, !acts.isEmpty else { return }
        // It goes nowhere, so nothing may count on it later: a correction would delete what somebody wrote before.
        guard keys.mayType?(false) != false else {
            keys.letGo()
            forget()
            // iOS doesn't listen while it writes itself, and would go on with the syllable it still knows.
            return DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                inputDelegate?.textWillChange(self)
                inputDelegate?.textDidChange(self)
            }
        }
        isSending = true
        defer { isSending = false }
        // Spoken words are no shortcut.
        if stretch.isSpoken { keys.letGo(); keys.used?(.dictation) }
        for act in acts {
            switch act {
            case .type(let text): keys.type(text)
            case .delete(let count): for _ in 0..<count { keys.tap(0x2A) }
            }
        }
    }

    let hasText = true   // so the delete key always works
    // A single new line may be a guess of dictation, and it is a Return.
    func insertText(_ text: String) { write(isKey: text.count == 1 && (text != "\n" || !stretch.isSpoken || field.hasEnded)) { $0.insert(text, isSpoken: $1) } }
    func deleteBackward() { write(isKey: true) { $0.delete(isSpoken: $1) } }
    func replace(_ range: UITextRange, withText text: String) {
        guard let range = range as? Range, range.round == round else { return }
        write { $0.replace(range.places, with: text, isSpoken: $1) }
    }
    func setMarkedText(_ text: String?, selectedRange: NSRange) { write { stretch, _ in stretch.mark(text ?? ""); return [] } }
    func unmarkText() { write { stretch, _ in stretch.unmark() } }
    func dictationRecordingDidEnd() { field.dictationEnded(at: now) }
    func dictationRecognitionFailed() { field.dictationEnded(at: now) }

    /// The one that was typed with last. Another one, which may be from another maker, doesn't get to see what was written with it.
    private var keyboard: UITextInputMode?
    @objc private func keyboardChanged() {
        guard isFirstResponder, !isDictating else { return }
        field.dictationEnded(at: now)
        if let keyboard, keyboard != textInputMode { forget() }
        keyboard = textInputMode
    }

    // MARK: What the keyboard asks

    private final class Place: UITextPosition {
        let at: Int, round: Int
        init(_ at: Int, _ round: Int) { (self.at, self.round) = (at, round) }
        override func isEqual(_ other: Any?) -> Bool { (other as? Place).map { $0.at == at && $0.round == round } ?? false }
        override var hash: Int { at }
    }
    private final class Range: UITextRange {
        let places: Swift.Range<Int>, round: Int
        init(_ a: Int, _ b: Int, _ round: Int) { (places, self.round) = (min(a, b)..<max(a, b), round) }
        override var start: UITextPosition { Place(places.lowerBound, round) }
        override var end: UITextPosition { Place(places.upperBound, round) }
        override var isEmpty: Bool { places.isEmpty }
        override func isEqual(_ other: Any?) -> Bool { (other as? Range).map { $0.places == places && $0.round == round } ?? false }
        override var hash: Int { places.hashValue }
    }
    private func at(_ position: UITextPosition) -> Int { min((position as? Place)?.at ?? 0, stretch.length) }

    weak var inputDelegate: UITextInputDelegate?
    private(set) lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var beginningOfDocument: UITextPosition { Place(0, round) }
    var endOfDocument: UITextPosition { Place(stretch.length, round) }
    /// Always up to the end: the real caret is on the other computer.
    var selectedTextRange: UITextRange? {
        get { Range(stretch.selected.lowerBound, stretch.length, round) }
        set { if let range = newValue as? Range, range.round == round { field.select(range.places) } }
    }
    var markedTextRange: UITextRange? { stretch.marked.map { Range($0.lowerBound, $0.upperBound, round) } }
    var markedTextStyle: [NSAttributedString.Key: Any]?

    func text(in range: UITextRange) -> String? { (range as? Range).flatMap { $0.round == round ? stretch.part($0.places) : nil } }
    func textRange(from start: UITextPosition, to end: UITextPosition) -> UITextRange? { Range(at(start), at(end), round) }
    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        let place = at(position) + offset
        return (0...stretch.length).contains(place) ? Place(place, round) : nil
    }
    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        self.position(from: position, offset: direction == .left || direction == .up ? -offset : offset)
    }
    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult { at(position) == at(other) ? .orderedSame : at(position) < at(other) ? .orderedAscending : .orderedDescending }
    func offset(from: UITextPosition, to: UITextPosition) -> Int { at(to) - at(from) }
    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? { direction == .left || direction == .up ? range.start : range.end }
    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        direction == .left || direction == .up ? Range(0, at(position), round) : Range(at(position), stretch.length, round)
    }
    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ direction: NSWritingDirection, for range: UITextRange) {}

    // Nothing of it is ever drawn.
    func firstRect(for range: UITextRange) -> CGRect { .zero }
    func caretRect(for position: UITextPosition) -> CGRect { .zero }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }

    // MARK: Nothing else on this device gets the text

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var undoManager: UndoManager? { nil }
    override var isAccessibilityElement: Bool { get { false } set {} }
    override var accessibilityElementsHidden: Bool { get { true } set {} }
    override var accessibilityValue: String? { get { nil } set {} }
    /// No handwriting with a pencil.
    func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool { false }

    // MARK: As plain as it gets

    var keyboardType = UIKeyboardType.default   // every language
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none
    var spellCheckingType = UITextSpellCheckingType.no
    var smartQuotesType = UITextSmartQuotesType.no
    var smartDashesType = UITextSmartDashesType.no
    var smartInsertDeleteType = UITextSmartInsertDeleteType.no
    var inlinePredictionType = UITextInlinePredictionType.no
    /// No AutoFill.
    var textContentType: UITextContentType! = nil
    @available(iOS 18, *) var writingToolsBehavior: UIWritingToolsBehavior { get { .none } set {} }

    override init(frame: CGRect) {
        super.init(frame: frame)
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        addInteraction(UIScribbleInteraction(delegate: self))
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: UITextInputMode.currentInputModeDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // A connected keyboard sends keys, not text.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { next?.pressesBegan(presses, with: event) }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { next?.pressesEnded(presses, with: event) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { next?.pressesCancelled(presses, with: event) }
}
