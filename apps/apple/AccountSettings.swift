import PhotosUI
import RemoteKit
import SwiftUI
import UniformTypeIdentifiers

/// You, your devices, and leaving. The first page of Settings.
struct AccountPage: View {
    let account: AccountService
    let viewer: ViewerService
    /// The card in front says what went wrong.
    let signingIn: Bool
    let signIn: () -> Void
    @State private var asking: Question?
    private enum Question: Identifiable, Equatable {
        case signOut, delete, remove(AccountService.Device), takeOff(AccountService.Way)
        var id: String { switch self { case .signOut: "out"; case .delete: "delete"; case .remove(let device): device.id; case .takeOff(let way): way.id } }
    }

    var body: some View {
        VStack(spacing: 22) {
            if account.phase == .active {
                PersonHeader(account: account)
                if let trouble = account.problem ?? (account.isConnected ? nil : offline) {
                    Text(trouble).font(.system(size: Theme.small)).foregroundStyle(Theme.accent).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Panel("Your devices") {
                    ForEach(account.devices) { device in
                        if device != account.devices.first { Line() }
                        DeviceRow(device: device, look: device.platform.canBeOpened ? viewer.look(of: device) : nil, screen: viewer.pictures.on(device.id, device.platform.system),
                                  rename: { name in Task { await account.rename(device: device.id, to: name) } }, remove: { asking = .remove(device) })
                    }
                }
                if let ways = account.ways, !ways.isEmpty {
                    Panel("Ways to sign in") {
                        ForEach(ways) { way in
                            VStack(spacing: 0) {
                                if way != ways.first { Line() }
                                WayRow(way: way, isWorking: account.takingOff == way.id, isOff: account.takingOff != nil) { asking = .takeOff(way) }
                            }
                            .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
                Beside(spacing: 8) {
                    Button("Sign out") { asking = account.isOnlyDevice ? .delete : .signOut }.buttonStyle(QuietButton()).comesIntoView()
                    Button("Delete account…") { asking = .delete }.buttonStyle(QuietButton()).comesIntoView()
                }
            } else {
                Panel {
                    VStack(spacing: 6) {
                        Avatar(photo: nil, name: nil, size: 72).padding(.bottom, 8)
                        Text("Not signed in").font(.system(size: Theme.text(20), weight: .semibold))
                        Text((signingIn ? nil : account.problem) ?? "Sign in on each of your devices.\nThey find each other by themselves.").foregroundStyle(Theme.soft).multilineTextAlignment(.center).padding(.bottom, 12)
                        Button("Sign in", action: signIn).buttonStyle(MainButton()).comesIntoView()
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
            }
        }
        .animation(Theme.quick, value: account.ways)
        // Each time the page opens, and when somebody signs in on it.
        .task(id: account.phase == .active) { await account.loadWays() }
        .asksIfSure(title, $asking) { question in
            switch question {
            case .signOut: Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            case .delete: Button("Delete account", role: .destructive) { Task { await account.deleteAccount() } }
            case .remove(let device): Button("Remove", role: .destructive) { Task { await account.remove(device) } }
            case .takeOff(let way): Button("Take off", role: .destructive) {
                Task {
                    await account.takeOff(way)
                    if account.phase == .active, account.problem == nil, account.ways?.contains(where: { $0.id == way.id && $0.role == .none }) == true { AccessibilityNotification.Announcement("\(way.name) is off your account").post() }
                }
            }
            }
        } note: { question in
            switch question {
            case .signOut: Text("This \(ThisDevice.name) and your other devices stop finding each other.")
            case .delete: Text(account.isOnlyDevice ? "This is your only device, so signing out deletes your account." : "Your devices will no longer find each other. This can’t be undone.")
            case .remove: Text("It stops working with your other devices right away.")
            case .takeOff: Text("Devices added with it stay. Remove any you don’t know. From now on, sign in with \(account.ways?.first { $0.role == .maker }?.name ?? "the other one") on every device.")
            }
        }
    }

    /// A server that goes quiet could be hiding that a device was removed, so this says since when.
    private var offline: String {
        guard let checked = account.lastChecked else { return "Offline. Your devices still work on this network." }
        return "Offline. Your devices were last checked " + checked.formatted(.relative(presentation: .named)) + "."
    }
    private var title: String {
        // The signed name too: a wrong one here could make someone remove the wrong device.
        switch asking { case .signOut: "Sign out of Tiptop on this \(ThisDevice.name)?"; case .delete: "Delete your Tiptop account?"; case .remove(let device): "Remove \(device.fullName)?"; case .takeOff(let way): "Take \(way.name) off your account?"; case nil: "" }
    }
}

struct RecoveryRow: View {
    let account: AccountService
    @State private var busy = false
    var body: some View {
        Row("Recovery code", account.needsRecoveryCode ? "You haven’t saved one yet" : "For when you lose all your devices") {
            Button(account.needsRecoveryCode ? "Get one" : "New code") { busy = true; Task { await account.newRecoveryCode(); busy = false } }.buttonStyle(LinkButton(inRow: true)).disabled(busy)
        }
    }
}

/// Whether the system tells its owner about a new device. The switch is the system's, so that there is only one.
struct NoticesRow: View {
    let notices: Notices
    private var isOn: Bool { notices.permission == .allowed }
    var body: some View {
        Row("New device requests", isOn ? "Tiptop tells you on this \(ThisDevice.name)" : "You only see them in Tiptop") {
            Button(isOn ? "Change…" : "Allow…") { notices.change() }.buttonStyle(LinkButton(inRow: true))
        }
    }
}

// MARK: You

/// The picture, or the first letters of the name.
struct Avatar: View {
    let photo: Data?, name: String?, size: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(Theme.fill)
            if let image = photo.flatMap(Self.image) { Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill() }
            else if let letters { Text(letters).font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(Theme.accent) }
            else { Image(systemName: "person.fill").font(.system(size: size * 0.4)).foregroundStyle(Theme.soft) }
        }
        .frame(width: size, height: size).clipShape(.circle).overlay { Circle().strokeBorder(Theme.line) }
    }
    private var letters: String? {
        let words = (name ?? "").split(separator: " ").compactMap(\.first)
        return words.isEmpty ? nil : (words.count > 1 ? [words[0], words[words.count - 1]] : [words[0]]).map { String($0).uppercased() }.joined()
    }
    private static func image(_ data: Data) -> CGImage? { CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
}

private struct PersonHeader: View {
    let account: AccountService
    @State private var editing = false
    @State private var picking = false
    #if os(iOS)
    @State private var picked: PhotosPickerItem?
    #endif

    var body: some View {
        VStack(spacing: 4) {
            Menu {
                Button("Choose a photo…") { picking = true }
                if account.photo != nil { Button("Remove photo", role: .destructive) { Task { await account.setPhoto(nil) } } }
            } label: {
                Avatar(photo: account.photo, name: account.name, size: 88)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill").font(.system(size: 11)).foregroundStyle(Theme.buttonText).frame(width: 28, height: 28).background(Theme.button, in: .circle)
                            .overlay { Circle().strokeBorder(Theme.base, lineWidth: 2) }
                    }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Your photo").comesIntoView()
            EditableName(account.name ?? "", "Change your name", size: Theme.text(24), isTitle: true, placeholder: "Add your name", editing: $editing) { name in Task { await account.rename(name) } }.comesIntoView().padding(.top, 10)
            if let email = account.person { Text(email).font(.system(size: Theme.small)).foregroundStyle(Theme.soft).textSelection(.enabled) }
        }
        #if os(macOS)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.image]) { result in
            guard let file = try? result.get() else { return }
            Task {
                let picture = await Task.detached { try? Data(contentsOf: file) }.value
                await account.setPhoto(picture ?? Data())
            }
        }
        #else
        .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await account.setPhoto(try? await item.loadTransferable(type: Data.self) ?? Data()) }
        }
        #endif
    }
}

// MARK: A way to sign in

private struct WayRow: View {
    let way: AccountService.Way, isWorking: Bool, isOff: Bool
    let takeOff: () -> Void
    @State private var isLong = false
    var body: some View {
        HStack(spacing: 14) {
            if let logo = SignInButton.Way(rawValue: way.id) { SignInButton.Logo(way: logo, isPlain: way.role == .none).frame(width: 24).accessibilityHidden(true) }
            Row(way.name, note) {
                if way.role == .joined {
                    Button("Take off", action: takeOff).buttonStyle(LinkButton(inRow: true)).disabled(isOff).opacity(isLong ? 0 : 1).accessibilityLabel("Take \(way.name) off")
                        .overlay { if isLong { ProgressView().controlSize(.small) } }
                }
            }
        }
        .foregroundStyle(way.role == .none ? Theme.soft : Theme.text)
        .task(id: isWorking) {
            guard isWorking else { return isLong = false }
            if (try? await Task.sleep(for: .seconds(1))) != nil { isLong = true }
        }
    }
    private var note: String { switch way.role { case .maker: "Made this account"; case .joined: ""; case .none: "Not on this account" } }
}

// MARK: A device

private struct DeviceRow: View {
    let device: AccountService.Device, look: DeviceLook?, screen: OnScreen
    let rename: (String) -> Void, remove: () -> Void
    @State private var editing = false

    var body: some View {
        HStack(spacing: 14) {
            // The words need all the room there is.
            if !Theme.isHuge { Group {
                if let look, let image = DeviceArt.thumbnail(look) { LitDevice(image: image, look: look, screen: screen, size: .small) }
                else { Image(systemName: device.platform == .ios ? "iphone" : device.platform == .android ? "smartphone" : "desktopcomputer").font(.system(size: 24, weight: .light)).foregroundStyle(Theme.soft) }
            }
            .frame(width: 56, height: 45).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                EditableName(device.name, "Rename \(device.name)", size: Theme.body, isTitle: false, editing: $editing, save: rename).comesIntoView()
                HStack(spacing: 6) {
                    if device.isOnline, !device.isThis { Circle().fill(Color(hex: 0x6FA36B)).frame(width: 7, height: 7) }
                    Text(status).font(.system(size: Theme.small)).foregroundStyle(Theme.soft).lineLimit(Theme.lines(1))
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Rename") { editing = true }
                if !device.isThis { Button("Remove…", role: .destructive, action: remove) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.soft).frame(width: max(32, Theme.tap), height: max(32, Theme.tap)).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(device.name)").comesIntoView()
        }
        .padding(.vertical, Theme.isLarge ? 10 : 0).frame(minHeight: 70)
    }

    private var status: String {
        if device.isThis { return "This \(ThisDevice.name)" }
        if device.isOnline { return "Online" }
        return device.lastSeen.map { "Seen " + $0.formatted(.relative(presentation: .named)) } ?? "Signed out"
    }
}
