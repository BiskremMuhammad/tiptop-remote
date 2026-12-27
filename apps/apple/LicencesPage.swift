import SwiftUI

/// What the app has inside that others wrote, and their licences. The file is made by licences/licences.py.
struct LicencesPage: View {
    private struct Piece: Identifiable { let id: Int, text: String, isName: Bool }
    let file: URL
    let done: () -> Void
    @State private var pieces: [Piece] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text("Licences").font(.system(size: Theme.title, weight: .semibold)).accessibilityAddTraits(.isHeader).padding(.bottom, 12)
                ForEach(pieces) { piece in
                    Text(piece.text).font(.system(size: piece.isName ? Theme.body : Theme.small, weight: piece.isName ? .semibold : .regular)).foregroundStyle(piece.isName ? Theme.text : Theme.soft)
                        .padding(.top, piece.isName ? 12 : 0).textSelection(.enabled).accessibilityAddTraits(piece.isName ? .isHeader : [])
                }
            }
            .frame(maxWidth: 560, alignment: .leading).padding(.horizontal, 24).padding(.top, 56).padding(.bottom, 32).frame(maxWidth: .infinity)
        }
        .background(Backdrop())
        .overlay(alignment: .topTrailing) { DoneButton(action: done) }
        .accessibilityAction(.escape, done)
        .task { pieces = await Task.detached { Self.read(file) }.value }
    }

    /// Paragraph by paragraph. A line that begins with @@ names what the licence after it is for.
    nonisolated private static func read(_ file: URL) -> [Piece] {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return text.components(separatedBy: "\n\n").flatMap { part -> [(String, Bool)] in
            let lines = part.trimmingCharacters(in: .newlines).split(separator: "\n", maxSplits: 1).map(String.init)
            guard let first = lines.first else { return [] }
            guard first.hasPrefix("@@ ") else { return [(lines.joined(separator: "\n"), false)] }
            return [(String(first.dropFirst(3)), true)] + lines.dropFirst().map { ($0, false) }
        }.enumerated().map { Piece(id: $0.offset, text: $0.element.0, isName: $0.element.1) }
    }
}
