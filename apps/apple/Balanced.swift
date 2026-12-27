import SwiftUI

/// Makes a text as narrow as it can be without another line, so that its last line isn't one lost word.
struct Balanced: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(proposal)
        guard let wide = proposal.width, wide.isFinite, wide > 0 else { return full }
        var least = full.width / 2, most = full.width
        while most - least > 1 {
            let middle = (least + most) / 2
            if text.sizeThatFits(.init(width: middle, height: nil)).height > full.height + 0.5 { least = middle } else { most = middle }
        }
        return CGSize(width: most.rounded(.up), height: full.height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}
