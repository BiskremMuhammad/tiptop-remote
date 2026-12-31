import SwiftUI

/// In Tiptop's menu in the menu bar. While a computer is open it only says that a new version is here, because nothing goes in before the connection ends.
struct UpdateMenu: View {
    let updates: Updates
    let isBusy: Bool
    let showHelp: () -> Void

    var body: some View {
        if updates.isOffered {
            if isBusy { Text(updates.state.words) }
            else if case .ready = updates.state { Button("Restart Tiptop", action: updates.press) }
            else { Button("Update Tiptop", action: showHelp) }
        }
    }
}

extension Updates.State {
    /// In the row on Help too.
    var words: String {
        switch self {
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
}
