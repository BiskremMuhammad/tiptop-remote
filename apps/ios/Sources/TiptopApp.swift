import RemoteKit
import SwiftUI

@main
struct TiptopApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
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

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken address: Data) { SystemNotices.current?.got(address) }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { SystemNotices.current?.got(nil) }
}

struct MainView: View {
    enum Page { case home, look, settings, help }
    let model: AppModel
    @AppStorage("appearance") private var appearance = "auto"
    @State private var page = Page.home
    @State private var signingIn = false
    @State private var asksAccount = false
    @State private var lock: LockKeeper
    /// The person is back in the app and didn't leave a computer since.
    @State private var isBack = false
    /// Over the computers, instead of them.
    private var isOther: Bool { page == .settings || page == .help }

    init(model: AppModel) {
        self.model = model
        _lock = State(initialValue: LockKeeper(model))
    }

    var body: some View {
        ZStack {
            Backdrop()
            // Nothing of the app exists before the lock lies over it.
            if lock.isUp { app }
        }
        .background(WindowFinder { lock.start(over: $0) })
        .foregroundStyle(Theme.text)
        .font(.system(size: Theme.body))
        .preferredColorScheme(appearance == "light" ? .light : appearance == "dark" ? .dark : nil)
    }

    /// Then nothing on the home page or in an open computer can be reached, also not with a keyboard or VoiceOver.
    private var isBehind: Bool { isOther || model.viewer.codeCheck != nil || asksAccount || asksReport }
    private var asksReport: Bool { model.report?.isAsking == true }
    /// Last of all questions, and only when nothing is open or opens.
    private var mayAskReport: Bool { model.report?.isDue == true && isAtHome && !asksAccount }
    /// Nothing is offered behind the lock, where a screen reader would say it all the same.
    private var isAtHome: Bool { lock.isOpen && page == .home && model.viewer.codeCheck == nil && model.viewer.pressed == nil && model.viewer.opening == nil && model.viewer.session == nil }

    private var app: some View {
        ZStack {
            HomeView(viewer: model.viewer, account: model.account, memory: model.firstStart, isCovered: asksAccount || asksReport, page: $page) { signingIn = true }
                .opacity(isOther ? 0 : 1).allowsHitTesting(!isOther).disabled(isBehind)
                // As one container: without it, `accessibilityHidden(false)` brings back everything that is hidden inside, such as the computers behind an open one.
                .accessibilityElement(children: .contain).accessibilityHidden(isBehind)
                // Its buttons turn pale together with the card that covers them.
                .animation(Theme.settle, value: asksAccount || asksReport)
            if page == .settings {
                SettingsView(model: model, signingIn: signingIn, signIn: { signingIn = true }) { page = .home }.disabled(asksAccount || model.viewer.codeCheck != nil).accessibilityHidden(asksAccount).transition(.opacity.combined(with: .scale(scale: 1.015)))
            }
            if page == .help { HelpPage { page = .home } version: { VersionRow() }.disabled(asksAccount || model.viewer.codeCheck != nil).accessibilityHidden(asksAccount).transition(.opacity.combined(with: .scale(scale: 1.015))) }
            if let report = model.report, report.isAsking { ReportCard(report: report).disabled(asksAccount || model.viewer.codeCheck != nil).accessibilityHidden(asksAccount || model.viewer.codeCheck != nil) }
            if let check = model.viewer.codeCheck {
                PairingCard(title: NameWords.code(check.host), code: check.code, names: NameWords.picked(check.picked, check.host), no: "No", yes: "Yes, pair") { model.viewer.answerCode($0) }.disabled(asksAccount)
            }
            if let account = model.account { AccountCards(account: account, signingIn: $signingIn, isUp: $asksAccount, notices: model.notices, isAtHome: isAtHome && !asksReport) }
        }
        .animation(.easeOut(duration: 0.3), value: page)
        .animation(Theme.settle, value: model.viewer.codeCheck?.code)
        .animation(Theme.settle, value: asksReport)
        // Both at once, because a computer that stayed too long behind the lock closes just before it opens.
        .onChange(of: [lock.isOpen, model.viewer.session != nil]) { old, new in
            if !old[0], new[0] { isBack = true } else if old[1], !new[1], new[0] { isBack = false }
        }
        .task(id: mayAskReport) {
            guard mayAskReport else { return }
            // The way out of the computer is over by then. Whoever just came back wants something else first. And somebody has to see it, because it comes only once.
            try? await Task.sleep(for: .seconds(1))
            if isBack { try? await Task.sleep(for: .seconds(9)) }
            while UIApplication.shared.applicationState != .active, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { model.report?.ask() }
        }
    }
}
