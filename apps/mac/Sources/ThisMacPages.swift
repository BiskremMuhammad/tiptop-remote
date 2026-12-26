import RemoteKit
import SwiftUI

/// Whether the owner's devices may open this Mac. The button does what the switch in Settings does: it asks for the owner, and only then this Mac listens.
struct OpenThisMacWords: View {
    let host: HostService, memory: FirstStartMemory
    @State private var isAsking = false

    var body: some View {
        VStack(spacing: 0) {
            PageTitle("Open this Mac from your devices?")
            if let failure = host.control.failure { PageNote(failure, isProblem: true) } else { PageNote("It asks for you every time.") }
            Button("Turn on") {
                isAsking = true
                memory.isAllowing = true
                Task { await host.setOn(true)?.value; isAsking = false }
            }
            .buttonStyle(MainButton()).disabled(isAsking).padding(.top, 16)
            Button("Not now") { memory.isAllowing = false; memory.wasAsked = true }.buttonStyle(LinkButton()).disabled(isAsking).padding(.top, 8)
        }
    }
}

/// Without these two the others see nothing, or can't do anything.
struct PermissionsPage: View {
    let host: HostService, memory: FirstStartMemory

    var body: some View {
        QuestionPage {
            PageTitle("Allow two things")
            // Recent versions of macOS often leave Tiptop off the list.
            PageNote(host.askedForCapture && !host.canCapture ? "Not in the list? Click + there and choose Tiptop Remote." : "Then your devices can see and use this Mac.")
            VStack(spacing: 0) {
                step("See the screen", isDone: host.canCapture, isNext: !host.canCapture)
                Line()
                step("Use mouse and keyboard", isDone: host.canControl, isNext: host.canCapture && !host.canControl)
            }
            .padding(.horizontal, 16).background(Theme.panel, in: .rect(cornerRadius: Theme.corner.group)).overlay { RoundedRectangle(cornerRadius: Theme.corner.group).strokeBorder(Theme.line) }
            .frame(maxWidth: 360).padding(.top, 24)
            Button("Allow") { host.canCapture ? host.askForControl() : host.askForCapture() }.buttonStyle(MainButton()).padding(.top, 16)
            Button("Later") { memory.isAllowing = false }.buttonStyle(LinkButton()).padding(.top, 8)
        }
        .task { await host.watchPermissions() }
    }

    private func step(_ name: String, isDone: Bool, isNext: Bool) -> some View {
        HStack {
            Text(name).fontWeight(.medium)
            Spacer()
            if isDone { Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent).accessibilityLabel("Allowed") }
            else if isNext { Text("Next").font(.system(size: Theme.small)).foregroundStyle(Theme.soft) }
        }
        .frame(height: 56).accessibilityElement(children: .combine)
    }
}
