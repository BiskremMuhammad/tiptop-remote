import RemoteKit
import SwiftUI

/// Below the computer that opens: what happens right now, and the ways out. The words are at the same place in every step.
struct OpeningStep<Sign: View, Ways: View>: View {
    let words: String
    @ViewBuilder let sign: Sign
    @ViewBuilder let ways: Ways
    var body: some View {
        VStack(spacing: 0) {
            sign.frame(height: 52)
                #if os(macOS)
                // The fingerprint fills more of its place there.
                .padding(.bottom, 8)
                #endif
            Text(words).fontWeight(.semibold).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) { ways }.padding(.top, 8)
        }
    }
}

/// Most computers answer before anybody has to read anything, so for a second it shows nothing. Esc works at once.
struct OpeningWait: View {
    let stage: Opening.Stage
    let cancel: () -> Void
    @State private var shows = false
    private var words: String { stage == .theirYes ? "Now say yes there" : "Connecting…" }

    var body: some View {
        OpeningStep(words: words) { ProgressView().controlSize(.small) } ways: { Button("Cancel", action: cancel).keyboardShortcut(.cancelAction) }
            .opacity(shows ? 1 : 0)
            .task { if (try? await Task.sleep(for: .seconds(1))) != nil { withAnimation(.easeOut(duration: 0.25)) { shows = true } } }
            .onChange(of: shows ? words : nil) { _, now in if let now { AccessibilityNotification.Announcement(now).post() } }
    }
}

/// A message that has no computer to stand with. It goes by itself once it was there to be read. Whoever listens may need longer.
struct LooseMessage: View {
    let viewer: ViewerService, problem: ViewerService.Problem
    /// Whether it can be seen.
    let canGo: Bool
    let size: CGFloat
    @Environment(\.accessibilityVoiceOverEnabled) private var speaks
    private struct Reading: Equatable { let words: String, canGo: Bool }

    var body: some View {
        Button { viewer.forgetProblem() } label: {
            VStack(spacing: 3) {
                // As in a row: the name, and what happened below it.
                if let name = problem.name { Text(name).fontWeight(.semibold).foregroundStyle(Theme.text).lineLimit(Theme.lines(1)) }
                Text(problem.words).foregroundStyle(Theme.accent).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: size)).multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 12).background(Theme.panel, in: .rect(cornerRadius: Theme.corner.group)).contentShape(.rect(cornerRadius: Theme.corner.group))
        }
        .buttonStyle(.plain).shadow(color: Theme.shadow, radius: 18, y: 8)
        .frame(maxWidth: 420).transition(.opacity)
        .task(id: Reading(words: problem.words, canGo: canGo && !speaks)) {
            guard canGo, !speaks, (try? await Task.sleep(for: .seconds(10))) != nil else { return }
            viewer.forgetProblem()
        }
    }
}

extension View {
    /// VoiceOver reads by itself why a computer didn't open. A moment later than it shows: the page changes right then, and what VoiceOver says about
    /// that would cut it off.
    func saysProblems(of viewer: ViewerService) -> some View {
        task(id: viewer.spokenProblem) {
            guard let problem = viewer.spokenProblem, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            var words = AttributedString(problem)
            words.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(words).post()
        }
    }
}

/// Below the name on the stage: "Ready", or in its place what went wrong.
struct StageState: View {
    let device: ViewerService.Device, account: AccountService?, problem: ViewerService.Problem?
    var body: some View {
        Text(problem?.words ?? device.state(account)).foregroundStyle(problem == nil ? Theme.soft : Theme.accent).multilineTextAlignment(.center)
            .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
    }
}
