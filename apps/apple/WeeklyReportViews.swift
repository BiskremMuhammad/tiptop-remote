import RemoteKit
import SwiftUI

// The weekly report, as people see it. What is in it and when it goes says `WeeklyReport`. The words are the owner's.

private let question = "Help make Tiptop better", wayToMore = "See what we collect and why"

/// Comes once. Both answers look the same, and Esc is "Don’t share".
struct ReportCard: View {
    let report: WeeklyReport
    private let what = "Once a week, this device can tell us how well Tiptop works for you and which parts you use, so we know what to fix first."
    private let never = "Your name, your account, your screen and what you type are never part of it."
    private static let letter: CGFloat = 172

    var body: some View {
        ZStack {
            // Paler than behind other cards, as drawn: the letter stands over the computer.
            Theme.base.opacity(0.88).contentShape(.rect).onTapGesture {}.ignoresSafeArea()
            VStack(spacing: 12) {
                // Half of it stands out of the card.
                Color.clear.frame(height: 56)
                VStack(spacing: 12) {
                    Text(question).font(.system(size: Theme.heading, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Balanced { Text(what).foregroundStyle(Theme.soft) }
                    Balanced { Text(never) }
                }
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).scrollsWhenLarge()
                Beside(spacing: 12) {
                    Button("Don’t share") { report.answer(false) }.keyboardShortcut(.cancelAction)
                    Button("Share") { report.answer(true) }
                }
                .buttonStyle(EvenButton()).padding(.top, 12)
                ReportLink().padding(.top, 4)
            }
            .font(.system(size: Theme.body)).foregroundStyle(Theme.text)
            .padding(Theme.cardPadding).frame(maxWidth: 400)
            .background {
                RoundedRectangle(cornerRadius: Theme.corner.card).fill(Theme.panel)
                    .overlay { EllipticalGradient(colors: [Theme.glow, Theme.glow.opacity(0)], center: .top, startRadiusFraction: 0, endRadiusFraction: 0.6).clipShape(.rect(cornerRadius: Theme.corner.card)) }
                    .overlay { RoundedRectangle(cornerRadius: Theme.corner.card).strokeBorder(Theme.line) }
                    .shadow(color: Theme.shadow, radius: 45, y: 20)
            }
            .overlay(alignment: .top) {
                Image("Letter").resizable().scaledToFit().frame(width: Self.letter).shadow(color: Theme.shadow, radius: 18, y: 8).offset(y: -52).accessibilityHidden(true)
            }
            .padding(.top, 52).padding(.horizontal, 16)
        }
        .accessibilityAddTraits(.isModal).transition(.opacity)
        .onAppear { AccessibilityNotification.Announcement([question, what, never].joined(separator: ". ")).post() }
    }
}

private struct ReportLink: View {
    @Environment(\.openURL) private var open
    var body: some View {
        Button(wayToMore) { open(Web.report) }.buttonStyle(ReportLinkStyle()).accessibilityHint("Opens in your browser").comesIntoView()
    }
}
/// As a `LinkButton`, but it begins where the words above it do.
private struct ReportLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.leading).frame(minHeight: Theme.tap).contentShape(.rect).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// In Settings: the switch, and while it is on, what went out last.
struct ReportRows: View {
    let report: WeeklyReport
    let showLast: () -> Void
    private static let title = "Share how Tiptop works for you", last = "See the last report"
    #if os(iOS)
    /// Right below its title, as the words of every row. What can be pressed stays as high as a finger needs.
    private static let close: CGFloat = -12
    #else
    private static let close: CGFloat = 0
    #endif

    var body: some View {
        VStack(spacing: 0) {
            Beside(spacing: 24, alignment: .leading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.title).fontWeight(.medium)
                    ReportLink().padding(.vertical, Theme.isHuge ? 0 : Self.close)
                }
                if !Theme.isHuge { Spacer(minLength: 0) }
                Switch(Self.title, Binding { report.isOn } set: { report.set($0) }).comesIntoView()
            }
            .padding(.vertical, 10).frame(maxWidth: Theme.isHuge ? .infinity : nil, minHeight: 66, alignment: .leading)
            if report.isOn {
                Line()
                if let sent = report.last { LeadingRow(Self.last, note: "Sent on \(WeeklyNote.day(sent.on))", staysHere: true, action: showLast) }
                else { Row(Self.last, "Nothing sent yet.") { EmptyView() } }
            }
        }
        .animation(Theme.quick, value: report.isOn)
    }
}

/// All of what was sent, in words.
struct LastReportPage: View {
    let sent: WeeklyReport.Sent
    let back: () -> Void
    #if os(macOS)
    private let edge: CGFloat = 24, high: CGFloat = 32
    #else
    private let edge: CGFloat = 16, high: CGFloat = 38
    #endif

    var body: some View {
        ScrollingPage(above: 48, way: "Back", done: back) {
            VStack(spacing: 16) {
                VStack(spacing: 4) {
                    Text("The last report").font(.system(size: Theme.title, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("Sent on \(WeeklyNote.day(sent.on)). This is all of it.").foregroundStyle(Theme.soft)
                }
                .multilineTextAlignment(.center)
                Panel {
                    ForEach(Array(sent.note.rows.enumerated()), id: \.offset) { place, row in
                        if place > 0 { Line() }
                        Beside(spacing: 16, below: 0, alignment: .leading) {
                            Text(row.name)
                            if !Theme.isHuge { Spacer(minLength: 0) }
                            Text(row.value).foregroundStyle(Theme.soft).multilineTextAlignment(Theme.isHuge ? .leading : .trailing)
                        }
                        .padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: high, alignment: .leading).accessibilityElement(children: .combine)
                    }
                }
            }
            .font(.system(size: Theme.body)).frame(maxWidth: 560).padding(.horizontal, edge)
        }
        .accessibilityAction(.escape, back)
    }
}
