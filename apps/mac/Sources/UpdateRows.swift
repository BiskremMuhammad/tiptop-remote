import SwiftUI

/// Which version this is, and everything about a new one. Copies that don't update themselves only show the version.
struct UpdateRows: View {
    let updates: Updates?

    var body: some View {
        if let updates {
            UpdateRow(updates: updates)
            Line()
            SwitchRow("Update automatically", "When nobody uses this Mac", Binding { updates.isAutomatic } set: { updates.isAutomatic = $0 })
            if updates.isTester {
                Line()
                Row("You get test versions") { Button("Stop", action: updates.stopTesting).buttonStyle(LinkButton(inRow: true)) }
            }
        } else { VersionRow() }
    }
}

struct UpdateRow: View {
    let updates: Updates

    private var note: String { updates.isWaiting ? "Waits until nobody is connected" : Self.words(updates.state) }
    /// Also in the menu, while a computer is open.
    static func words(_ state: Updates.State) -> String {
        switch state {
        case .quiet: ""
        case .checking: "Checking…"
        case .upToDate: "Up to date"
        case .found(let new): "\(new) is here"
        case .downloading(let new, let percent): percent.map { "Downloading \(new), \($0)%" } ?? "Downloading \(new)"
        case .preparing(let new): "Preparing \(new)…"
        case .ready(let new): "\(new) is ready"
        case .tooOld(let new): "\(new) needs a newer macOS"
        case .offline: "No internet"
        case .failed: "The update didn’t work"
        case .unsafe: "The update wasn’t safe, so Tiptop left it out"
        case .misplaced: "Move Tiptop to Applications first"
        }
    }
    /// Said once for each state, and not for each percent.
    private var said: String { if case .downloading(let new, _) = updates.state { "Downloading \(new)" } else { note } }
    private var isProblem: Bool { !updates.isWaiting && [.offline, .failed, .unsafe, .misplaced].contains(updates.state) }

    var body: some View {
        Row(VersionRow.words, note, isProblem: isProblem) { control }
            .textSelection(.enabled)
            .onChange(of: said) { if !$1.isEmpty { AccessibilityNotification.Announcement($1).post() } }
    }

    @ViewBuilder private var control: some View {
        if updates.isWaiting { spinner } else {
            switch updates.state {
            case .checking, .preparing: spinner
            case .tooOld: EmptyView()
            case .quiet, .upToDate: button("Check for updates", updates.press)
            case .found: button("Update", updates.press)
            case .downloading: button("Cancel", updates.cancel)
            case .ready: button("Restart Tiptop", updates.press)
            case .offline, .failed, .unsafe, .misplaced: button("Try again", updates.press)
            }
        }
    }
    private var spinner: some View { ProgressView().controlSize(.small).padding(.trailing, 10).accessibilityHidden(true) }
    private func button(_ words: String, _ action: @escaping () -> Void) -> some View { Button(words, action: action).buttonStyle(LinkButton(inRow: true)) }
}

/// Over the page that says why Tiptop can't start: a version that doesn't work can still be replaced.
struct UpdateCard: View {
    let updates: Updates
    var body: some View {
        UpdateRow(updates: updates).padding(.horizontal, 18).frame(width: 400).background(Theme.panel, in: .rect(cornerRadius: Theme.corner.card))
            .shadow(color: Theme.shadow, radius: 45, y: 20).foregroundStyle(Theme.text).font(.system(size: Theme.body)).padding(24)
    }
}
