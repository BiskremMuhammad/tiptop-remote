import RemoteKit
import SwiftUI

// What the settings pages are made of.

struct Line: View { var body: some View { Theme.line.frame(height: 1) } }

/// Settings that belong together.
struct Panel<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String = "", @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty { Text(title).font(.system(size: Theme.small, weight: .medium)).foregroundStyle(Theme.soft).padding(.leading, 18).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) { content }.padding(.horizontal, 18).background(Theme.panel, in: .rect(cornerRadius: 18)).overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line) }
        }
    }
}

/// A few words side by side; one is chosen.
struct Choice<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var chosen: Value
    /// As wide as there is room, all the same.
    var isWide = false
    init(_ options: [(Value, String)], _ chosen: Binding<Value>, isWide: Bool = false) { self.options = options; _chosen = chosen; self.isWide = isWide }
    var body: some View {
        Beside(spacing: 0, below: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { chosen = value } label: {
                    Text(name).font(.system(size: isWide ? Theme.body : Theme.small, weight: isWide ? .medium : .regular)).foregroundStyle(value == chosen ? Theme.text : Theme.soft).padding(.horizontal, options.count > 3 ? 11 : 16).frame(minHeight: isWide ? 38 : Theme.choiceHeight).frame(maxWidth: isWide || Theme.isHuge ? .infinity : nil)
                        .background(value == chosen ? Theme.raised : .clear, in: .rect(cornerRadius: 10)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(value == chosen ? .isSelected : []).comesIntoView()
            }
        }
        .padding(isWide ? 4 : 3).background(Theme.fill, in: .rect(cornerRadius: isWide ? 14 : 13)).fixedSize(horizontal: !isWide, vertical: true)
    }
}

struct Row<Control: View>: View {
    let title: String, note: String, isProblem: Bool
    let control: Control
    init(_ title: String, _ note: String = "", isProblem: Bool = false, @ViewBuilder control: () -> Control) { self.title = title; self.note = note; self.isProblem = isProblem; self.control = control() }
    var body: some View {
        Beside(spacing: 24, alignment: .leading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if !note.isEmpty { Text(note).font(.system(size: Theme.small)).foregroundStyle(isProblem ? Theme.accent : Theme.soft).fixedSize(horizontal: false, vertical: true) }
            }
            if !Theme.isHuge { Spacer(minLength: 0) }
            control.comesIntoView()
        }
        .padding(.vertical, 10).frame(maxWidth: Theme.isHuge ? .infinity : nil, minHeight: note.isEmpty ? 54 : 66, alignment: .leading)
    }
}

struct Switch: View {
    let label: String
    @Binding var on: Bool
    init(_ label: String, _ on: Binding<Bool>) { self.label = label; _on = on }
    var body: some View { Toggle(label, isOn: $on).labelsHidden().toggleStyle(.switch).tint(Theme.accent) }
}

/// The words and the switch are one thing for VoiceOver.
struct SwitchRow: View {
    let title: String, note: String
    @Binding var on: Bool
    init(_ title: String, _ note: String = "", _ on: Binding<Bool>) { self.title = title; self.note = note; _on = on }
    var body: some View {
        Row(title, note) { Switch(title, $on) }.accessibilityRepresentation { Toggle(title, isOn: $on).accessibilityHint(note) }
    }
}

// MARK: PIN

struct PINRow: View {
    enum Step: Equatable { case idle, new, again(String) }
    let pin: PINStore, viewer: ViewerService
    /// The owner said yes, and is typing.
    @State private var change: PINChange?
    @State private var step = Step.idle
    @State private var note = ""

    var body: some View {
        VStack(spacing: 0) {
            Row("Your PIN", note.isEmpty ? (pin.isSet ? "One PIN for all your devices, if \(Biometric.name) can’t be used" : "Not set. Use it when \(Biometric.name) can’t be used") : note) {
                if step == .idle { Button(pin.isSet ? "Change" : "Set") { Task { await start() } }.buttonStyle(LinkButton(inRow: true)) }
                else { Button("Cancel", action: goBack).buttonStyle(LinkButton(inRow: true)) }
            }
            switch step {
            case .idle: EmptyView()
            case .new: field("New PIN, 6 numbers") { step = .again($0) }.id(1)
            case .again(let first): field("Type it again") { finish(first, $0) }.id(2)
            }
        }
        .onDisappear(perform: goBack)
        .task(id: change?.until) {
            guard let until = change?.until, (try? await Task.sleep(until: until, clock: .continuous)) != nil else { return }
            goBack()
        }
    }

    private func field(_ title: String, _ next: @escaping (String) -> Void) -> some View {
        VStack(spacing: 8) { Text(title).font(.system(size: Theme.small)).foregroundStyle(Theme.soft); PINField(label: title, done: next) }.padding(.bottom, 18)
    }

    /// Someone at an unlocked device must not be able to give themselves a PIN.
    private func start() async {
        note = ""
        do { change = try await viewer.changePIN() } catch IdentityError.cancelled { return } catch { note = error.localizedDescription; return }
        step = .new
    }

    /// As if nobody had pressed the button. Also when the time is up.
    private func goBack() {
        change?.cancel()
        (change, step, note) = (nil, .idle, "")
    }

    private func finish(_ first: String, _ second: String) {
        guard first == second else { note = "Those didn’t match. Try again."; step = .new; return }
        do {
            guard try change?.finish(first) == true else { return goBack() }
            note = "Saved. Each computer gets it the next time you open it with \(Biometric.name)."
        } catch { note = error.localizedDescription }
        (change, step) = (nil, .idle)
    }
}

extension EnvironmentValues {
    /// Of the page around it. Only the Mac's Settings sets it.
    @Entry var focusScroll: ScrollViewProxy?
}

extension View {
    /// When the Tab key comes to this outside of the visible part, the page scrolls there. The Mac doesn't do that by itself.
    /// What stands in a `Row` or a `Choice` has it already.
    func comesIntoView() -> some View {
        #if os(macOS)
        modifier(ComesIntoView())
        #else
        self
        #endif
    }
}
#if os(macOS)
private struct ComesIntoView: ViewModifier {
    @Environment(\.focusScroll) private var page
    @FocusState private var focused: Bool
    @Namespace private var place
    @ViewBuilder func body(content: Content) -> some View {
        if let page {
            // With room for the ring around it.
            content.focused($focused).padding(12).id(place).padding(-12)
                .onChange(of: focused) { if focused { page.scrollTo(place) } }
        } else { content }
    }
}
#endif
