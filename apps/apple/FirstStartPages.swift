import RemoteKit
import SwiftUI

#if DEBUG
extension FirstStartMemory {
    /// TIPTOP_FIRST=welcome, question, permissions, last (only the second permission is missing) or ready begins there. Without it the demo is past all of it.
    static let scene = ProcessInfo.processInfo.environment["TIPTOP_FIRST"]
    convenience init(demo scene: String?) {
        self.init(nil)
        skippedWelcome = scene == nil; wasAsked = scene == nil; isAllowing = scene != nil
    }
}
#endif

/// The first page of all: signing in, without a card in between.
struct WelcomeWords: View {
    let account: AccountService
    var body: some View {
        VStack(spacing: 0) {
            PageTitle("Your desktops at your fingertips")
            if let problem = account.problem { PageNote(problem, isProblem: true) }
            SignInWays(account: account).padding(.top, 18)
        }
    }
}

/// "Not now" on that page, also while Apple's or Google's page is open.
extension FirstStartMemory {
    func skipWelcome(_ account: AccountService?) {
        account?.stopAsking()
        account?.problem = nil
        skippedWelcome = true
    }
}

struct SignInWays: View {
    let account: AccountService
    var body: some View {
        VStack(spacing: 10) {
            ForEach(SignInButton.Way.offered, id: \.self) { way in SignInButton(way: way) { if let provider = way.provider { Task { await account.signIn(provider) } } } }
        }
        // They keep their place while one of them works.
        .opacity(isWorking ? 0 : 1).disabled(isWorking).accessibilityHidden(isWorking)
        .overlay { if isWorking { ProgressView().controlSize(.small) } }
    }
    private var isWorking: Bool { account.phase == .working }
}

struct PageTitle: View {
    let words: String
    init(_ words: String) { self.words = words }
    var body: some View {
        Text(words).font(.system(size: Theme.title, weight: .semibold)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }
}

struct PageNote: View {
    let words: String, isProblem: Bool
    init(_ words: String, isProblem: Bool = false) { self.words = words; self.isProblem = isProblem }
    var body: some View {
        Balanced { Text(words).foregroundStyle(isProblem ? Theme.accent : Theme.soft).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            .frame(maxWidth: 420).padding(.top, 4)
    }
}

/// A page that asks one thing, without a computer above it. It begins at the same place whatever is on it, and scrolls when that is too much.
struct QuestionPage<Content: View>: View {
    @ViewBuilder let content: Content
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    private var isLow: Bool { height == .compact }
    #else
    private let isLow = false
    #endif

    var body: some View {
        GeometryReader { space in
            FromTop(wanted: isLow ? 24 : max(48, space.size.height * 0.23), least: isLow ? 24 : 48) {
                FadingScroll { VStack(spacing: 0) { content }.padding(.horizontal, 24).padding(.bottom, 16) }
            }
        }
    }
}

/// What is in it begins at `wanted`, and higher when it wouldn't fit there. `least` is right below the top bar.
private struct FromTop: Layout {
    let wanted: CGFloat, least: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let whole = subviews[0].sizeThatFits(.init(width: bounds.width, height: nil)).height
        let top = max(least, min(wanted, bounds.height - whole))
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY + top), anchor: .top, proposal: .init(width: bounds.width, height: max(0, bounds.height - top)))
    }
}

/// Where Tiptop is, for the other computer. Sent as it stands here, with nothing after it.
enum TiptopLink {
    static let address = "https://tiptop.biskremer.com", shown = "tiptop.biskremer.com"
}
