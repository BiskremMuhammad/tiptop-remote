import RemoteKit
import SwiftUI

/// Everything about the account that needs an answer now, one card at a time, over whatever is on screen.
struct AccountCards: View {
    @Bindable var account: AccountService
    @Binding var signingIn: Bool
    @State private var recovering = false
    @State private var codeCanWait = false

    var body: some View {
        ZStack {
            if let code = account.recoveryCode { RecoveryCodeCard(code: code) { account.recoveryCodeSaved() } }
            else if let request = account.request { RequestCard(account: account, request: request).id(request.id) }
            else if case .waiting(let code) = account.phase {
                if recovering { RecoverCard(account: account) { recovering = false } } else { WaitingCard(account: account, code: code) { recovering = true } }
            }
            else if signingIn, account.phase != .active { SignInCard(account: account) { signingIn = false; account.problem = nil } }
            else if account.needsRecoveryCode, !codeCanWait { UnsavedCodeCard(account: account) { codeCanWait = true } }
        }
        .animation(Theme.settle, value: account.phase).animation(Theme.settle, value: account.request).animation(Theme.settle, value: signingIn)
        .animation(Theme.settle, value: account.recoveryCode).animation(Theme.settle, value: recovering).animation(Theme.settle, value: codeCanWait)
        .onChange(of: account.phase) { _, now in if now == .active { signingIn = false; recovering = false } }
    }
}

/// A question in the middle of the window. The rest waits.
struct Card<Content: View>: View {
    let title: String, note: String
    let content: Content
    init(_ title: String, _ note: String = "", @ViewBuilder content: () -> Content) { self.title = title; self.note = note; self.content = content() }
    var body: some View {
        ZStack {
            Theme.base.opacity(0.7).ignoresSafeArea().contentShape(.rect).onTapGesture {}
            VStack(spacing: 14) {
                Text(title).font(.system(size: 20, weight: .semibold)).multilineTextAlignment(.center)
                if !note.isEmpty { Text(note).foregroundStyle(Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
                content
            }
            .padding(Theme.cardPadding).frame(maxWidth: 400).background(Theme.panel, in: .rect(cornerRadius: 24)).shadow(color: Theme.shadow, radius: 60, y: 24)
            .padding(.horizontal, 16)
        }
        .transition(.opacity)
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
    let title: String, code: String
    var note = ""
    let no: String, yes: String
    let answer: (Bool) -> Void
    var body: some View {
        Card(title, note) {
            CodeText(code: code)
            Button(yes) { answer(true) }.buttonStyle(MainButton())
            Button(no) { answer(false) }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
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
                    if AccountSetup.apple { way("Continue with Apple", icon: "apple.logo") { SignIn.apple() } }
                    if let client = AccountSetup.google { way("Continue with Google", icon: nil) { SignIn.google(client: client) } }
                    if AccountSetup.test { way("Continue with a test account", icon: nil) { SignIn.test(name: "test@example.com") } }
                }
            }
            .padding(.top, 6)
            Button("Not now", action: close).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
        }
    }

    private func way(_ title: String, icon: String?, _ provider: @escaping @MainActor () -> AccountService.Provider) -> some View {
        Button { Task { await account.signIn(provider()) } } label: {
            HStack(spacing: 8) { if let icon { Image(systemName: icon) }; Text(title) }.frame(width: 240)
        }
        .buttonStyle(MainButton())
    }
}

/// This Mac is new on the account.
private struct WaitingCard: View {
    let account: AccountService
    let code: String?
    let recover: () -> Void
    @State private var matched = false
    /// For the owner's biometric.
    @State private var asking = false

    var body: some View {
        Group {
            if let code, !matched {
                Card("Does your other device show this code?") {
                    Problem(text: account.problem)
                    CodeText(code: code)
                    Button("Yes, they match") {
                        asking = true
                        Task { matched = await account.codesMatch(); asking = false }
                    }
                    .buttonStyle(MainButton()).disabled(asking)
                    Button("No, cancel") { account.cancelJoining() }.buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
                }
            } else {
                Card(matched ? "Now approve it there" : "One more step", matched ? "This screen goes on by itself." : "Open Tiptop on a device you already use. It will ask if this \(ThisDevice.name) is yours.") {
                    Problem(text: account.problem)
                    ProgressView().controlSize(.small).padding(.vertical, 10)
                    if !matched { Button("I don’t have my other devices", action: recover).buttonStyle(LinkButton()) }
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
                .autocorrectionDisabled().focused($focused).padding(.horizontal, 12).frame(height: 44).background(Theme.fill, in: .rect(cornerRadius: 14))
                .accessibilityLabel("Recovery code")
            Button("Continue") {
                guard let code else { return }
                busy = true
                Task { await account.recover(with: code); busy = false }
            }
            .buttonStyle(MainButton()).disabled(code == nil || busy).keyboardShortcut(.defaultAction)
            Button("Back", action: back).buttonStyle(LinkButton()).keyboardShortcut(.cancelAction)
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

// MARK: Settings

struct AccountRows: View {
    let account: AccountService
    let signIn: () -> Void
    @State private var asking: Question?
    private enum Question: Identifiable, Equatable {
        case signOut, delete, remove(AccountService.Device)
        var id: String { switch self { case .signOut: "out"; case .delete: "delete"; case .remove(let device): device.id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            if account.phase == .active {
                Row(account.person ?? "Your account", account.problem ?? (account.isConnected ? "Signed in" : offline)) {
                    Button("Sign out") { asking = account.isOnlyDevice ? .delete : .signOut }.buttonStyle(LinkButton())
                }
                ForEach(account.devices) { device in
                    SmallRow(device.name, status(device), device.isThis ? nil : "Remove") { asking = .remove(device) }
                }
                SmallRow("Recovery code", account.needsRecoveryCode ? "Not saved yet" : "", "Make a new one") { Task { await account.newRecoveryCode() } }
                if !account.isOnlyDevice { SmallRow("", "", "Delete account…") { asking = .delete } }
            } else {
                Row("Account", account.problem ?? "Sign in and your devices find each other") { Button("Sign in", action: signIn).buttonStyle(LinkButton()) }
            }
        }
        .padding(.bottom, account.phase == .active ? 10 : 0)
        .confirmationDialog(title, isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } }, presenting: asking) { question in
            switch question {
            case .signOut: Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            case .delete: Button("Delete account", role: .destructive) { Task { await account.deleteAccount() } }
            case .remove(let device): Button("Remove", role: .destructive) { Task { await account.remove(device) } }
            }
        } message: { question in
            switch question {
            case .signOut: Text("This \(ThisDevice.name) and your other devices stop finding each other.")
            case .delete: Text(account.isOnlyDevice ? "This is your only device, so signing out deletes your account." : "Your devices will no longer find each other. This can’t be undone.")
            case .remove: Text("It stops working with your other devices right away.")
            }
        }
    }

    /// A server that goes quiet could be hiding that a device was removed, so this says since when.
    private var offline: String {
        guard let checked = account.lastChecked else { return "Offline. Your devices still work on this network" }
        return "Offline. Your devices were last checked " + checked.formatted(.relative(presentation: .named))
    }

    private var title: String {
        switch asking { case .signOut: "Sign out of Tiptop on this \(ThisDevice.name)?"; case .delete: "Delete your Tiptop account?"; case .remove(let device): "Remove \(device.name)?"; case nil: "" }
    }
    private func status(_ device: AccountService.Device) -> String {
        if device.isThis { return "This \(ThisDevice.name)" }
        if device.isOnline { return "Online" }
        return device.lastSeen.map { "Seen " + $0.formatted(.relative(presentation: .named)) } ?? ""
    }
}
