import SwiftUI

/// Where the app leads to in the browser. Nothing is ever added to these: no version, no device, no account.
enum Web {
    static let support = URL(string: "https://wa.me/201550799688")!
    static let privacy = URL(string: "https://tiptop.biskremer.com/privacy")!
}

/// Which version this is, and where to turn.
struct HelpPage<Version: View>: View {
    let done: () -> Void
    @ViewBuilder let version: Version
    #if os(macOS)
    private let edge: CGFloat = 24
    #else
    private let edge: CGFloat = 16
    #endif

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 4) {
                    Image("Icon").resizable().interpolation(.high).frame(width: 72, height: 72).padding(.bottom, 4).accessibilityHidden(true)
                    Text("Tiptop Remote").font(.system(size: Theme.heading, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("Your desktops at your fingertips").font(.system(size: Theme.small)).foregroundStyle(Theme.soft)
                }
                .multilineTextAlignment(.center)
                Panel { version }
                Panel {
                    WayRow("Contact support", "WhatsApp", says: "Opens WhatsApp", to: Web.support)
                    Line()
                    WayRow("Privacy", says: "Opens in your browser", to: Web.privacy)
                    Line()
                    Row("Developer") { Text("biskremer").font(.system(size: Theme.small)).foregroundStyle(Theme.soft) }.accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: 560).padding(.horizontal, edge).padding(.top, 56).padding(.bottom, 32).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop())
        .overlay(alignment: .topTrailing) { way }
        .accessibilityAction(.escape, done)
    }

    private var way: some View {
        #if os(macOS)
        Button("Done", action: done).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction).padding(.trailing, 12).padding(.top, 8).ignoresSafeArea()
        #else
        Button("Done", action: done).buttonStyle(QuietButton(inBar: true)).keyboardShortcut(.cancelAction).padding(.trailing, 6)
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

/// A row that leads out of the app. All of it can be pressed.
private struct WayRow: View {
    let title: String, end: String, says: String, address: URL
    @Environment(\.openURL) private var open
    init(_ title: String, _ end: String = "", says: String, to address: URL) { self.title = title; self.end = end; self.says = says; self.address = address }

    var body: some View {
        Button { open(address) } label: {
            Row(title) {
                HStack(spacing: 12) {
                    if !end.isEmpty { Text(end).font(.system(size: Theme.small)) }
                    // This one turns round from right to left.
                    Image(systemName: "arrow.up.forward").font(.system(size: Theme.small))
                }
                .foregroundStyle(Theme.soft)
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButton()).accessibilityLabel(title).accessibilityValue(end).accessibilityHint(says)
    }
}

private struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.6 : 1) }
}

/// The way there, in the top row.
struct HelpButton: View {
    let action: () -> Void
    #if os(macOS)
    private static let size: CGFloat = 18
    #else
    private static let size: CGFloat = 20
    #endif

    var body: some View {
        Button(action: action) {
            // As wide as the buttons beside it.
            Image(systemName: "questionmark.circle").resizable().aspectRatio(contentMode: .fit).fontWeight(.regular).frame(width: Self.size, height: Self.size).padding(.horizontal, (18 - Self.size) / 2)
        }
        .help("Help").accessibilityLabel("Help")
    }
}
