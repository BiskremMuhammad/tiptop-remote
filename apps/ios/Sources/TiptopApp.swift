import SwiftUI

@main
struct TiptopApp: App {
    @State private var start = Result { try AppModel() }

    var body: some Scene {
        WindowGroup {
            switch start {
            case .success(let model): MainView(model: model)
            case .failure(let error): CannotStart(error: error) { start = Result { try AppModel() } }
            }
        }
    }
}

private struct CannotStart: View {
    let error: Error
    let again: () -> Void
    var body: some View {
        ZStack {
            Backdrop()
            VStack(spacing: 14) {
                Text("Tiptop can’t start").font(.system(size: 28, weight: .semibold))
                Text(error.localizedDescription).foregroundStyle(Theme.soft).multilineTextAlignment(.center)
                Button("Try again", action: again).buttonStyle(MainButton()).padding(.top, 8)
            }
            .padding(24)
        }
        .foregroundStyle(Theme.text).font(.system(size: Theme.body))
    }
}

struct MainView: View {
    enum Page { case home, look, settings }
    let model: AppModel
    @Environment(\.scenePhase) private var phase
    @AppStorage("appearance") private var appearance = "auto"
    @State private var page = Page.home
    @State private var signingIn = false

    var body: some View {
        ZStack {
            Backdrop()
            HomeView(viewer: model.viewer, account: model.account, page: $page) { signingIn = true }
                .opacity(page == .settings ? 0 : 1).allowsHitTesting(page != .settings).accessibilityHidden(page == .settings)
            if page == .settings {
                SettingsView(model: model, signIn: { signingIn = true }) { page = .home }.transition(.opacity.combined(with: .scale(scale: 1.015)))
            }
            if let check = model.viewer.codeCheck {
                PairingCard(title: "Does \(check.hostName) show this code?", code: check.code, no: "No", yes: "Yes, pair") { model.viewer.answerCode($0) }
            }
            if let account = model.account { AccountCards(account: account, signingIn: $signingIn) }
            // The app switcher keeps a picture of the app. The other computer's screen must not be in it.
            if phase != .active, model.viewer.session != nil { Backdrop().transition(.identity) }
        }
        .animation(.easeOut(duration: 0.3), value: page)
        .animation(Theme.settle, value: model.viewer.codeCheck?.code)
        .foregroundStyle(Theme.text)
        .font(.system(size: Theme.body))
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
        .onChange(of: phase) { _, now in
            switch now {
            case .background: model.wentAway()
            case .active: model.cameBack()
            default: break   // the Face ID prompt and Control Center also make the app inactive
            }
        }
    }
}
