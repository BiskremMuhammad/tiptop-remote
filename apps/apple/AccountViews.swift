import RemoteKit
import SwiftUI

/// Everything about the account that needs an answer now, one card at a time, over whatever is on screen.
struct AccountCards: View {
    @Bindable var account: AccountService
    @Binding var signingIn: Bool
    /// Something is up, so nothing behind it hears a key.
    @Binding var isUp: Bool
    var notices: Notices?
    /// The home page is there, and nothing else is going on.
    var isAtHome = false
    @State private var recovering = false
    @State private var codeCanWait = false

    var body: some View {
        ZStack {
            if let code = account.recoveryCode { RecoveryCodeCard(code: code) { account.recoveryCodeSaved() } }
            else if let request = account.request { RequestPage(account: account, request: request).id(request.id) }
            else if case .waiting(let code) = account.phase {
                if recovering { RecoverPage(account: account) { recover(false) } } else { WaitingPage(account: account, code: code) { recover(true) } }
            }
            else if signingIn, account.phase != .active { SignInCard(account: account) { account.stopAsking(); signingIn = false; account.problem = nil } }
            else if let notices, let card = notices.card { AfterTapCard(card: card) { notices.endTap() } }
            else if account.needsRecoveryCode, !codeCanWait { UnsavedCodeCard(account: account) { codeCanWait = true } }
            else if let notices, offers { OfferCard(notices: notices) }
        }
        .onChange(of: shows, initial: true) { isUp = $1 }
        .animation(Theme.settle, value: account.phase).animation(Theme.settle, value: account.request).animation(Theme.settle, value: signingIn)
        .animation(Theme.settle, value: account.recoveryCode).animation(Theme.settle, value: recovering).animation(Theme.settle, value: codeCanWait)
        .animation(Theme.settle, value: notices?.card).animation(Theme.settle, value: offers)
        .onChange(of: account.phase) { _, now in
            if now == .active { signingIn = false }
            // However a sign-in ends, the next one starts from its first card.
            if case .waiting = now {} else { recovering = false }
        }
    }

    /// Last of all, and never over something that is being opened.
    private var offers: Bool { isAtHome && notices?.offersNow == true }

    private var shows: Bool {
        if case .waiting = account.phase { return true }
        return account.recoveryCode != nil || account.request != nil || signingIn && account.phase != .active || account.needsRecoveryCode && !codeCanWait || notices?.card != nil || offers
    }

    /// What went wrong on one of these pages has nothing to say on the other.
    private func recover(_ now: Bool) { account.problem = nil; recovering = now }
}

/// One step of adding a device, in place of everything else.
private struct StepPage<Content: View>: View {
    /// Leaves all of it, and signs out.
    var cancel: (() -> Void)?
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Backdrop().contentShape(.rect).onTapGesture {}.ignoresSafeArea()
            QuestionPage { content }
        }
        .overlay(alignment: .topTrailing) {
            if let cancel {
                #if os(macOS)
                Button("Cancel", action: cancel).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
                #else
                Button("Cancel", action: cancel).buttonStyle(QuietButton(inBar: true)).keyboardShortcut(.cancelAction).padding(.trailing, 6)
                #endif
            }
        }
        .accessibilityAddTraits(.isModal).transition(.opacity)
    }
}

/// A question in the middle of the window. The rest waits.
struct Card<Content: View>: View {
    let title: String, note: String
    let content: Content
    init(_ title: String, _ note: String = "", @ViewBuilder content: () -> Content) { self.title = title; self.note = note; self.content = content() }
    var body: some View {
        CardFrame {
            VStack(spacing: 14) {
                CardWords(title: title, note: note)
                content
            }
            .scrollsWhenLarge()
        }
    }
}

private struct CardWords: View {
    let title: String, note: String
    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: Theme.text(20), weight: .semibold)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty { Balanced { Text(note).foregroundStyle(Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) } }
        }
    }
}

/// Makes a text as narrow as it can be without another line, so that its last line isn't one lost word.
private struct Balanced: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(proposal)
        guard let wide = proposal.width, wide.isFinite, wide > 0 else { return full }
        var least = full.width / 2, most = full.width
        while most - least > 1 {
            let middle = (least + most) / 2
            if text.sizeThatFits(.init(width: middle, height: nil)).height > full.height + 0.5 { least = middle } else { most = middle }
        }
        return CGSize(width: most.rounded(.up), height: full.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

private struct CardFrame<Content: View>: View {
    var widest: CGFloat = 400, edge = Theme.cardPadding
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Theme.base.opacity(0.7).contentShape(.rect).onTapGesture {}.ignoresSafeArea()
            content
            .padding(.horizontal, Theme.cardPadding).padding(.vertical, edge).frame(maxWidth: widest).background(Theme.panel, in: .rect(cornerRadius: 24)).shadow(color: Theme.shadow, radius: 60, y: 24)
            .padding(.horizontal, 16)
        }
        .transition(.opacity)
    }
}

/// Below the title of the page for the PIN. Said at once by itself, because a screen reader is on the field then.
struct WrongPIN: View {
    let question: PINQuestion
    private var words: String? { if case .wrong(let left) = question { NameWords.wrong(left) } else { nil } }
    var body: some View {
        ZStack { if let words { Text(words).font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.center) } }
            .onChange(of: words, initial: true) { if let words { AccessibilityNotification.Announcement(words).post() } }
    }
}

struct CodeText: View {
    let code: String
    var body: some View {
        Text("\(code.prefix(3)) \(code.suffix(3))").font(.system(size: Theme.code, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.5).padding(.vertical, 8)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

/// Both screens show a code, and the person says whether they are the same.
struct PairingCard: View {
    /// The numbers for a phone on its side are those of the card on Android.
    @Environment(\.verticalSizeClass) private var height
    let title: String, code: String
    var note = ""
    /// The picked and the saved name, when they differ. In place of the note.
    var names = ""
    let no: String, yes: String
    let answer: (Bool) -> Void
    var body: some View {
        if height == .compact {
            CardFrame(widest: 640, edge: 18) { bothNamesFirst { HStack(spacing: 26) { words.frame(maxWidth: .infinity); VStack(spacing: 6) { held }.frame(maxWidth: .infinity) } } }
        } else {
            CardFrame { bothNamesFirst { VStack(spacing: 14) { words; held } } }
        }
    }

    /// When two names that differ don't fit, everything scrolls as one, so that nobody gets to the yes without having passed both.
    @ViewBuilder private func bothNamesFirst(_ card: () -> some View) -> some View {
        if names.isEmpty { card() }
        else {
            ViewThatFits(in: .vertical) {
                card()
                FadingScroll { VStack(spacing: 14) { CardWords(title: title, note: names); held } }
            }
        }
    }

    /// When one long name needs more room than there is, only this scrolls. The code and the buttons are always there.
    private var words: some View {
        FadingScroll { CardWords(title: title, note: names.isEmpty ? note : names) }
    }
    @ViewBuilder private var held: some View {
        CodeText(code: code)
        Button(yes) { answer(true) }.buttonStyle(MainButton())
        Button(no) { answer(false) }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
    }
}

private struct Problem: View {
    let text: String?
    var body: some View { if let text { Text(text).font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) } }
}

private struct SignInCard: View {
    let account: AccountService
    let close: () -> Void

    var body: some View {
        Card("Sign in", "Use the same account on all your devices. They find each other by themselves.") {
            Problem(text: account.problem)
            SignInWays(account: account).padding(.top, 6)
            Button("Not now", action: close).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
    }
}

/// This device is new on the account. The code stays until somebody has said yes or no. Return says neither.
private struct WaitingPage: View {
    let account: AccountService
    let code: String?
    let recover: () -> Void
    /// For the owner's biometric, or a new request.
    @State private var busy = false

    var body: some View {
        StepPage(cancel: { account.cancelJoining() }) {
            if let code {
                PageTitle(account.hasAgreed ? "Now say yes there" : "Same code there?")
                Trouble(account: account)
                CodeText(code: code).padding(.top, 12)
                if account.hasAgreed { ProgressView().controlSize(.small).frame(height: Theme.wayHeight).padding(.top, 8) }
                else {
                    Button("Yes, same code") { busy = true; Task { _ = await account.codesMatch(); busy = false } }.buttonStyle(MainButton()).disabled(busy).padding(.top, 8)
                }
                Button("No") { account.refuse() }.buttonStyle(LinkButton()).disabled(busy).padding(.top, 8)
            } else if account.mayBeListed { Unsure(account: account, busy: $busy)
            } else if account.requestEnded {
                PageTitle("Not added")
                PageNote("You’re still signed in.")
                Trouble(account: account)
                Button("Ask again") { busy = true; Task { await account.askAgain(); busy = false } }.buttonStyle(MainButton()).disabled(busy).padding(.top, 16)
                lost
            } else {
                ProgressView().controlSize(.small).padding(.bottom, 12)
                PageTitle("Open Tiptop on your other device")
                PageNote("It asks if this is you.")
                Trouble(account: account)
                lost
            }
        }
    }

    private var lost: some View { Button("I don’t have my other devices", action: recover).buttonStyle(LinkButton()).disabled(busy).padding(.top, 8) }
}

/// After a no from here, until it is known that this device is off the list. Mostly that takes no time, so for a second it says nothing.
private struct Unsure: View {
    let account: AccountService
    @Binding var busy: Bool
    @State private var shows = false
    var body: some View {
        VStack(spacing: 0) {
            ProgressView().controlSize(.small).padding(.bottom, 12)
            PageTitle("Not finished yet")
            PageNote("This \(ThisDevice.name) may still be on your account. Taking it off.")
            Trouble(account: account)
            Button("Ask again") { busy = true; Task { await account.askAgain(); busy = false } }.buttonStyle(LinkButton()).disabled(busy).padding(.top, 16)
        }
        .opacity(shows ? 1 : 0).allowsHitTesting(shows).accessibilityHidden(!shows)
        .task { if (try? await Task.sleep(for: .seconds(1))) != nil { withAnimation(.easeOut(duration: 0.25)) { shows = true } } }
    }
}

private struct Trouble: View {
    let account: AccountService
    var body: some View { if let problem = account.problem { PageNote(problem, isProblem: true) } }
}

/// Every other device is lost.
private struct RecoverPage: View {
    let account: AccountService
    let back: () -> Void
    @State private var typed = ""
    @State private var busy = false
    @FocusState private var focused: Bool
    private var code: RecoveryCode? { RecoveryCode(typed: typed) }

    var body: some View {
        StepPage {
            PageTitle("Enter your recovery code")
            PageNote("This \(ThisDevice.name) becomes your only device. The others are removed, and you get a new code.")
            Trouble(account: account)
            TextField("XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", text: $typed).textFieldStyle(.plain).font(.system(size: Theme.text(14), design: .monospaced)).multilineTextAlignment(.center)
                #if os(iOS)
                .textInputAutocapitalization(.characters).keyboardType(.asciiCapable).submitLabel(.done)
                #endif
                .autocorrectionDisabled().focused($focused).typingGoesOn($focused).padding(.horizontal, 12).frame(maxWidth: 360, minHeight: Theme.wayHeight).background(Theme.fill, in: .rect(cornerRadius: Theme.corner.field))
                .accessibilityLabel("Recovery code").disabled(busy).padding(.top, 24)
            if busy {
                ProgressView().controlSize(.small).frame(height: Theme.wayHeight).padding(.top, 16)
                // Their own question has its own way out.
                Button("Cancel") { account.cancelJoining() }.buttonStyle(LinkButton()).disabled(account.isOwnerAsked).keyboardShortcut(.cancelAction).padding(.top, 8)
            } else {
                Button("Continue") {
                    guard let code else { return }
                    busy = true
                    Task { await account.recover(with: code); busy = false; focused = true }
                }
                .buttonStyle(MainButton()).disabled(code == nil).keyboardShortcut(.defaultAction).padding(.top, 16)
                Button("Back", action: back).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction).padding(.top, 8)
            }
        }
        .onAppear { focused = true }
    }
}

private struct RecoveryCodeCard: View {
    let code: RecoveryCode
    let saved: () -> Void
    @State private var copied = false

    var body: some View {
        Card("Save your recovery code", "If you ever lose all your devices, this is the only way back in. Keep it somewhere other than this \(ThisDevice.name).") {
            VStack(spacing: 4) {
                if Theme.isLarge { ForEach(Array(code.groups.enumerated()), id: \.offset) { Text($1) } }
                else {
                    Text(code.groups.prefix(3).joined(separator: "  "))
                    Text(code.groups.suffix(2).joined(separator: "  "))
                }
            }
            .font(.system(size: Theme.text(21), weight: .semibold, design: .monospaced)).padding(.vertical, 10)
            .accessibilityElement().accessibilityLabel("Recovery code").accessibilityValue(code.text.map(String.init).joined(separator: " "))
            Button("I saved it", action: saved).buttonStyle(MainButton())
            Button(copied ? "Copied" : "Copy") {
                copySecret(code.text)
                copied = true
            }
            .buttonStyle(LinkButton())
        }
    }
}

/// Nobody saved the code that works now, and it can't be shown again.
private struct UnsavedCodeCard: View {
    let account: AccountService
    let later: () -> Void
    @State private var busy = false

    var body: some View {
        Card("Get a recovery code", "If you ever lose all your devices, this is the only way back in. You haven’t saved one yet.") {
            Problem(text: account.problem)
            Button("Show my code") { busy = true; Task { await account.newRecoveryCode(); busy = false } }.buttonStyle(MainButton()).disabled(busy)
            Button("Later", action: later).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
    }
}

/// Offers notifications, before the system asks. That has a no of its own.
private struct OfferCard: View {
    let notices: Notices
    private let title = "Know when a new device asks"
    private var note: String { "Tiptop can tell you on this \(ThisDevice.name)" + (notices.comeWhenClosed ? ", also when it’s closed." : ".") }
    var body: some View {
        Card(title, note) { Button("Continue") { notices.ask() }.buttonStyle(MainButton()) }.saidAtOnce(title, note)
    }
}

/// Somebody tapped the notification, and there is no request to show.
private struct AfterTapCard: View {
    let card: Notices.Card
    let close: () -> Void
    private var title: String { switch card { case .moment: "One moment"; case .nothing: "Nothing needs you now"; case .offline: "You’re offline" } }
    private var note: String {
        switch card {
        case .moment: ""
        case .nothing: "It was answered on another device, or it ran out."
        case .offline: "If something still needs you, it shows here when you’re back online."
        }
    }
    var body: some View {
        Card(title, note) {
            if card == .moment {
                ProgressView().controlSize(.small)
                Button("Cancel", action: close).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
            } else { Button("OK", action: close).buttonStyle(MainButton()).keyboardShortcut(.defaultAction) }
        }
        .saidAtOnce(title, note)
    }
}

private extension View {
    /// A screen reader is somewhere else when a card appears by itself.
    func saidAtOnce(_ title: String, _ note: String) -> some View {
        accessibilityAddTraits(.isModal).onChange(of: title, initial: true) { AccessibilityNotification.Announcement(note.isEmpty ? title : title + ". " + note).post() }
    }
}

/// Marked secret and kept on this device, so clipboard managers, our own shared clipboard and Apple's leave it alone.
@MainActor private func copySecret(_ text: String) {
    #if os(macOS)
    let board = NSPasteboard.general
    board.prepareForNewContents(with: .currentHostOnly)
    board.setString(text, forType: .string)
    board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
    #else
    UIPasteboard.general.setItems([["public.utf8-plain-text": text, "org.nspasteboard.ConcealedType": ""]], options: [.localOnly: true, .expirationDate: Date.now + 300])
    #endif
}

/// Another device is new, and this one can let it in. Its name stands only in the second question: before that, nothing has proved it.
/// Return never says yes, and the owner's biometric comes after "Yes, add it".
private struct RequestPage: View {
    let account: AccountService
    let request: AccountService.Request
    @State private var busy = false

    private var kind: String {
        switch request.platform { case "ios": "iPhone"; case "android": "Android device"; case "windows": "Windows PC"; case "linux": "Linux PC"; case "mac": "Mac"; default: "device" }
    }

    var body: some View {
        StepPage {
            if let code = request.code {
                PageTitle(NameWords.code(request.name ?? "it"))
                Trouble(account: account)
                CodeText(code: code).padding(.top, 12)
                Button("Yes, add it") { busy = true; Task { await account.approve(); busy = false } }.buttonStyle(MainButton()).disabled(busy).padding(.top, 8)
            } else {
                PageTitle("Is this new \(kind) yours?")
                PageNote("Someone signed in to your account there.")
                Trouble(account: account)
                Button("Yes, it’s mine") { busy = true; Task { await account.look(at: request.id); busy = false } }.buttonStyle(MainButton()).disabled(busy).padding(.top, 16)
            }
            // Once they said yes, the way out is the question of the system. Afterwards it may be on its way already.
            Button("No") { account.decline() }.buttonStyle(LinkButton()).disabled(busy).padding(.top, 8)
        }
    }
}
