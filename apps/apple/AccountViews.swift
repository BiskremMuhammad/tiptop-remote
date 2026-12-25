import RemoteKit
import SwiftUI

/// Everything about the account that needs an answer now, one card at a time, over whatever is on screen.
struct AccountCards: View {
    @Bindable var account: AccountService
    @Binding var signingIn: Bool
    @State private var recovering = false
    /// The code that the person said is the same on both. A new request has another one.
    @State private var matched: String?
    @State private var codeCanWait = false

    var body: some View {
        ZStack {
            if let code = account.recoveryCode { RecoveryCodeCard(code: code) { account.recoveryCodeSaved() } }
            else if let request = account.request { RequestCard(account: account, request: request).id(request.id) }
            else if case .waiting(let code) = account.phase {
                if recovering { RecoverCard(account: account) { recover(false) } } else { WaitingCard(account: account, code: code, matched: $matched) { recover(true) } }
            }
            else if signingIn, account.phase != .active { SignInCard(account: account) { account.stopAsking(); signingIn = false; account.problem = nil } }
            else if account.needsRecoveryCode, !codeCanWait { UnsavedCodeCard(account: account) { codeCanWait = true } }
        }
        .animation(Theme.settle, value: account.phase).animation(Theme.settle, value: account.request).animation(Theme.settle, value: signingIn)
        .animation(Theme.settle, value: account.recoveryCode).animation(Theme.settle, value: recovering).animation(Theme.settle, value: codeCanWait)
        .onChange(of: account.phase) { _, now in
            if now == .active { signingIn = false }
            // However a sign-in ends, the next one starts from its first card.
            if case .waiting = now {} else { recovering = false; matched = nil }
        }
    }

    /// What went wrong on one of these cards has nothing to say on the other.
    private func recover(_ now: Bool) { account.problem = nil; recovering = now }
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
        }
    }
}

private struct CardWords: View {
    let title: String, note: String
    var body: some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 20, weight: .semibold)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty { Text(note).foregroundStyle(Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// For something that scrolls: no higher than what is in it.
private struct AsHighAsItsContent: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: whole.width, height: min(whole.height, proposal.height ?? .infinity))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct CardFrame<Content: View>: View {
    var widest: CGFloat = 400, edge = Theme.cardPadding
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Theme.base.opacity(0.7).ignoresSafeArea().contentShape(.rect).onTapGesture {}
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
        Text("\(code.prefix(3)) \(code.suffix(3))").font(.system(size: 44, weight: .semibold, design: .monospaced)).padding(.vertical, 8)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

/// Both screens show a code, and the person says whether they are the same.
struct PairingCard: View {
    /// The numbers for a phone on its side are those of the card on Android.
    @Environment(\.verticalSizeClass) private var height
    /// How high the words are, and how much of that there is room for.
    @State private var all: CGFloat = 0
    @State private var shown: CGFloat = 0
    let title: String, code: String
    var note = ""
    let no: String, yes: String
    let answer: (Bool) -> Void
    var body: some View {
        if height == .compact {
            CardFrame(widest: 640, edge: 18) { HStack(spacing: 26) { words.frame(maxWidth: .infinity); VStack(spacing: 6) { held }.frame(maxWidth: .infinity) } }
        } else {
            CardFrame { VStack(spacing: 14) { words; held } }
        }
    }

    /// When long names need more room than there is, only this scrolls. The code and the buttons are always there.
    private var words: some View {
        AsHighAsItsContent {
            ScrollView { CardWords(title: title, note: note).frame(maxWidth: .infinity).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { all = $0 } }
                .contentMargins(.bottom, hasMore ? 24 : 0, for: .scrollContent).scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                // Fades out where there is more below. Sizes are rounded, so a point too little is none.
                .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: hasMore ? 24 : 0) } }
        }
    }
    private var hasMore: Bool { all - shown > 1 }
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
            VStack(spacing: 10) {
                if account.phase == .working { ProgressView().controlSize(.small).frame(height: 44) }
                else {
                    if AccountSetup.apple { way(.apple) { SignIn.apple() } }
                    if let client = AccountSetup.google { way(.google) { SignIn.google(client: client) } }
                    if AccountSetup.test { way(.test) { SignIn.test(name: "test@example.com") } }
                }
            }
            .padding(.top, 6)
            Button("Not now", action: close).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
    }

    private func way(_ way: SignInButton.Way, _ provider: @escaping @MainActor () -> AccountService.Provider) -> some View {
        SignInButton(way: way) { Task { await account.signIn(provider()) } }
    }
}

/// This Mac is new on the account.
private struct WaitingCard: View {
    let account: AccountService
    let code: String?
    @Binding var matched: String?
    let recover: () -> Void
    /// For the owner's biometric.
    @State private var asking = false

    private var isMatched: Bool { code != nil && matched == code }

    var body: some View {
        Group {
            if let code, !isMatched {
                Card("Does your other device show this code?") {
                    Problem(text: account.problem)
                    CodeText(code: code)
                    Button("Yes, they match") {
                        asking = true
                        Task { if await account.codesMatch() { matched = code }; asking = false }
                    }
                    .buttonStyle(MainButton()).disabled(asking)
                    // Whoever has a lost device can say yes there as often as they like.
                    Button("I don’t have my other devices", action: recover).buttonStyle(LinkButton()).disabled(asking)
                    Button("No, cancel") { account.cancelJoining() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                }
            } else if account.requestEnded {
                Card("Not added", [account.endReason, "Your recovery code still works."].compactMap(\.self).joined(separator: " ")) {
                    Button("I don’t have my other devices", action: recover).buttonStyle(LinkButton())
                    Button("Ask again") { account.cancelJoining() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                }
            } else {
                Card(isMatched ? "Now approve it there" : "One more step", isMatched ? "This screen goes on by itself." : "Open Tiptop on a device you already use. It will ask if this \(ThisDevice.name) is yours.") {
                    Problem(text: account.problem)
                    ProgressView().controlSize(.small).padding(.vertical, 10)
                    Button("I don’t have my other devices", action: recover).buttonStyle(LinkButton())
                    Button("Cancel") { account.cancelJoining() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                }
            }
        }
    }
}

/// Every other device is lost.
private struct RecoverCard: View {
    let account: AccountService
    let back: () -> Void
    @State private var typed = ""
    @State private var busy = false
    @FocusState private var focused: Bool
    private var code: RecoveryCode? { RecoveryCode(typed: typed) }

    var body: some View {
        Card("Enter your recovery code", "This \(ThisDevice.name) becomes your only device. The others are removed, and you get a new code.") {
            Problem(text: account.problem)
            TextField("XXXXX-XXXXX-XXXXX-XXXXX-XXXXX", text: $typed).textFieldStyle(.plain).font(.system(size: 14, design: .monospaced)).multilineTextAlignment(.center)
                #if os(iOS)
                .textInputAutocapitalization(.characters).keyboardType(.asciiCapable).submitLabel(.done)
                #endif
                .autocorrectionDisabled().focused($focused).typingGoesOn($focused).padding(.horizontal, 12).frame(height: 44).background(Theme.fill, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Recovery code").disabled(busy)
            if busy {
                ProgressView().controlSize(.small).frame(height: 44)
                // Their own question has its own way out.
                Button("Cancel") { account.cancelJoining() }.buttonStyle(LinkButton()).disabled(account.isOwnerAsked).keyboardShortcut(.cancelAction)
            } else {
                Button("Continue") {
                    guard let code else { return }
                    busy = true
                    Task { await account.recover(with: code); busy = false; focused = true }
                }
                .buttonStyle(MainButton()).disabled(code == nil).keyboardShortcut(.defaultAction)
                Button("Back", action: back).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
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
                Text(code.groups.prefix(3).joined(separator: "  "))
                Text(code.groups.suffix(2).joined(separator: "  "))
            }
            .font(.system(size: 21, weight: .semibold, design: .monospaced)).padding(.vertical, 10)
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

/// Another device is new, and this one can let it in.
private struct RequestCard: View {
    let account: AccountService
    let request: AccountService.Request
    @State private var busy = false

    private var kind: String {
        switch request.platform { case "ios": "an iPhone"; case "android": "an Android device"; case "windows": "a Windows PC"; case "linux": "a Linux PC"; case "mac": "a Mac"; default: "a device" }
    }

    var body: some View {
        if let code = request.code {
            Card("Does \(request.name ?? "it") show this code?", "Approve only if both codes are the same.") {
                Problem(text: account.problem)
                CodeText(code: code)
                Button("Approve") { busy = true; Task { await account.approve(); busy = false } }.buttonStyle(MainButton()).disabled(busy)
                Button("No, they’re different") { account.decline() }.buttonStyle(LinkButton())
            }
        } else {
            Card("Are you adding \(kind)?", "Someone signed in to your account there. If it isn’t you, say no.") {
                Problem(text: account.problem)
                Button("Yes, it’s me") { busy = true; Task { await account.look(at: request.id); busy = false } }.buttonStyle(MainButton()).disabled(busy)
                Button("No, it’s not me") { account.decline() }.buttonStyle(LinkButton())
            }
        }
    }
}
