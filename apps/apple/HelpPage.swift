import SwiftUI

/// Where the app leads to in the browser. Nothing is ever added to these: no version, no device, no account.
enum Web {
    static let support = URL(string: "https://wa.me/201550799688")!
    static let privacy = URL(string: "https://tiptop.biskremer.com/privacy")!
    /// What the weekly report has in it, and why.
    static let report = URL(string: "https://tiptop-remote.com/privacy#better")!
    static let developer = URL(string: "https://biskremer.com")!
}

/// Which version this is, and where to turn.
struct HelpPage<Version: View>: View {
    let done: () -> Void
    /// What others wrote that is inside the app. Nil where there is nothing.
    var licences: URL?
    @ViewBuilder let version: Version
    @State private var showsLicences = false
    @Environment(\.openURL) private var open
    #if os(macOS)
    private let edge: CGFloat = 24
    #else
    private let edge: CGFloat = 16
    #endif

    var body: some View {
        ZStack {
            page.opacity(showsLicences ? 0 : 1).disabled(showsLicences).accessibilityHidden(showsLicences)
            if showsLicences, let licences { LicencesPage(file: licences) { showsLicences = false }.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.25), value: showsLicences)
    }

    private var page: some View {
        ScrollingPage(done: done) {
            VStack(spacing: 24) {
                VStack(spacing: 4) {
                    Image("Icon").resizable().interpolation(.high).frame(width: 72, height: 72).padding(.bottom, 4).accessibilityHidden(true)
                    Text("Tiptop Remote").font(.system(size: Theme.heading, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("Your desktops at your fingertips").font(.system(size: Theme.small)).foregroundStyle(Theme.soft)
                }
                .multilineTextAlignment(.center)
                Panel { version }
                Panel {
                    LeadingRow("Contact support", "WhatsApp", says: "Opens WhatsApp") { open(Web.support) }
                    Line()
                    LeadingRow("Privacy", says: "Opens in your browser") { open(Web.privacy) }
                    Line()
                    if licences != nil {
                        LeadingRow("Licences", staysHere: true) { showsLicences = true }
                        Line()
                    }
                    LeadingRow("Developer", "biskremer", says: "Opens in your browser") { open(Web.developer) }
                }
            }
            .frame(maxWidth: 560).padding(.horizontal, edge)
        }
        .accessibilityAction(.escape, done)
    }
}

/// A page that scrolls, with "Done" in the top row. On iPhone and iPad it scrolls below that row, never under it, and fades out there.
struct ScrollingPage<Content: View>: View {
    /// From the top of the page to what is on it.
    var above: CGFloat = 56
    /// "Back" on a page of a page.
    var way = "Done"
    let done: () -> Void
    @ViewBuilder let content: Content
    #if os(iOS)
    @State private var gone: CGFloat = 0
    #endif

    var body: some View {
        #if os(macOS)
        scroll(above).background(Backdrop()).overlay(alignment: .topTrailing) { DoneButton(words: way, action: done) }
        #else
        VStack(spacing: 0) {
            DoneButton(words: way, action: done).frame(maxWidth: .infinity, alignment: .trailing)
            // The row is higher with larger text, and then the page begins lower.
            scroll(above - Theme.tap).coordinateSpace(.named("page"))
                // Not at the lower edge, where it goes on to the end of the screen.
                .mask { VStack(spacing: 0) { Fade.top(gone).frame(height: Fade.line); Color.black }.ignoresSafeArea(edges: [.horizontal, .bottom]) }
        }
        .background(Backdrop())
        #endif
    }

    private func scroll(_ above: CGFloat) -> some View {
        #if os(iOS)
        // A row that VoiceOver or a keyboard brings into view stops at the margin, so that is as high as the fade. The page itself begins higher
        // than the margin by what is too much, or everything would stand lower at rest.
        let line = Fade.line, start = above - line
        #else
        let start = above
        #endif
        return ScrollView {
            content.padding(.top, start).padding(.bottom, 32).frame(maxWidth: .infinity)
                #if os(iOS)
                .onGeometryChange(for: CGFloat.self) { Fade.gone($0.frame(in: .named("page")).minY - line, line) } action: { gone = $0 }
                #endif
        }
        #if os(iOS)
        .contentMargins(.top, line, for: .scrollContent)
        #endif
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The way back from a page, at the end of the top row.
private struct DoneButton: View {
    let words: String
    let action: () -> Void
    var body: some View {
        #if os(macOS)
        Button(words, action: action).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
        #else
        Button(words, action: action).buttonStyle(QuietButton(inBar: true)).keyboardShortcut(.cancelAction).padding(.trailing, 6)
        #endif
    }
}

struct VersionRow: View {
    static let words = "Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")"

    var body: some View {
        let row = Row(Self.words) { EmptyView() }.frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        // To copy it into a message to support.
        row.textSelection(.enabled)
        #else
        row
        #endif
    }
}

/// A row that leads somewhere. All of it can be pressed.
struct LeadingRow: View {
    let title: String, note: String, end: String, says: String, staysHere: Bool, action: () -> Void
    init(_ title: String, _ end: String = "", note: String = "", says: String = "", staysHere: Bool = false, action: @escaping () -> Void) { self.title = title; self.note = note; self.end = end; self.says = says; self.staysHere = staysHere; self.action = action }
    #if os(macOS)
    @FocusState private var focused: Bool
    #endif

    var body: some View {
        let button = Button(action: action) { words.contentShape(.rect) }
            .buttonStyle(RowButton()).accessibilityLabel(title).accessibilityValue(end.isEmpty ? note : end).accessibilityHint(says)
        #if os(macOS)
        // Inside the row, so that the group doesn't cut it off.
        button.focused($focused).focusEffectDisabled()
            .overlay { if focused { RoundedRectangle(cornerRadius: Theme.corner.inner).strokeBorder(Theme.accent, lineWidth: 2).padding(.horizontal, -8).padding(.vertical, 4) } }
        #else
        button
        #endif
    }

    /// With the largest text the arrow goes below the words. Alone it stays beside them if there is room.
    @ViewBuilder private var words: some View {
        if Theme.isHuge, end.isEmpty, note.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { Text(title).fontWeight(.medium).lineLimit(1); arrow }.padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                row
            }
        } else { row }
    }
    private var row: some View {
        Row(title, note) { HStack(spacing: 8) { if !end.isEmpty { Text(end).font(.system(size: Theme.small)).foregroundStyle(Theme.soft) }; arrow } }
    }
    /// Out of the app, or to a page in it. Both turn round from right to left.
    private var arrow: some View { Image(systemName: staysHere ? "chevron.forward" : "arrow.up.forward").font(.system(size: Theme.small)).foregroundStyle(Theme.soft) }
}

private struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.6 : 1) }
}

/// The way there, in the top row.
struct HelpButton: View {
    /// An update can be pressed there.
    var hasDot = false
    let action: () -> Void
    #if os(macOS)
    private static let size: CGFloat = 18
    #else
    private static let size: CGFloat = 20
    #endif

    var body: some View {
        Button(action: action) {
            // As wide as the buttons beside it.
            Image(systemName: "questionmark.circle").resizable().aspectRatio(contentMode: .fit).fontWeight(.regular).frame(width: Self.size, height: Self.size)
                .overlay(alignment: .topTrailing) {
                    if hasDot { Circle().fill(Theme.accent).frame(width: 8, height: 8).padding(2).background(Theme.base, in: .circle).offset(x: 5, y: -5).transition(.opacity) }
                }
                .animation(.easeOut(duration: 0.25), value: hasDot).padding(.horizontal, (18 - Self.size) / 2)
        }
        .help("Help").accessibilityLabel(hasDot ? "Help, update waiting" : "Help")
    }
}
