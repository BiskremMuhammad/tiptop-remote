import RemoteKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            DevicesSection(viewer: model.viewer)
            Divider()
            ThisMacSection(host: model.host)
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            // macOS doesn't announce permission changes.
            while !Task.isCancelled {
                model.host.refreshPermissions()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

private struct DevicesSection: View {
    let viewer: ViewerService
    @State private var address = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open a Device").font(.title2.bold())
            if viewer.devices.isEmpty {
                Text("No devices found on this network. On the other Mac, open RemoteDesk and turn on “Let my devices open this Mac”.")
                    .foregroundStyle(.secondary)
            }
            ForEach(viewer.devices) { device in row(device) }

            if let check = viewer.codeCheck {
                CodeCard(title: "Does \(check.hostName) show this code?", code: check.code) {
                    Button("No, Cancel") { viewer.answerCode(false) }
                    Button("Yes, Pair") { viewer.answerCode(true) }.buttonStyle(.borderedProminent)
                }
            }
            if let problem = viewer.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField("Or type an address, like 192.168.1.20", text: $address).onSubmit(openAddress)
                Button("Open", action: openAddress).disabled(trimmed.isEmpty || viewer.opening != nil)
            }
        }
    }

    private var trimmed: String { address.trimmingCharacters(in: .whitespaces) }
    private func openAddress() { if !trimmed.isEmpty { viewer.open(address: trimmed) } }

    private func row(_ device: ViewerService.Device) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(device.endpoint == nil ? .tertiary : .primary)
            VStack(alignment: .leading) {
                Text(device.name).font(.headline).lineLimit(1)
                Text(device.isPaired ? (device.endpoint == nil ? "Not on this network" : "Ready") : "New").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if viewer.opening == device.id {
                ProgressView().controlSize(.small)
            } else {
                Button(device.isPaired ? "Open" : "Pair", systemImage: device.isPaired ? "touchid" : "link") { viewer.open(device) }
                    .disabled(device.endpoint == nil || viewer.opening != nil)
            }
        }
        .contextMenu { if device.isPaired { Button("Remove \(device.name)", role: .destructive) { viewer.remove(device) } } }
    }
}

private struct ThisMacSection: View {
    let host: HostService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This Mac").font(.title2.bold())
            Toggle("Let my devices open this Mac", isOn: Binding { host.isOn } set: { host.setOn($0) }).toggleStyle(.switch)
            if let problem = host.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }

            if host.isOn {
                if !host.canCapture { permission("Allow screen recording, so your devices can see this Mac.", host.askForCapture) }
                if !host.canControl { permission("Allow control, so your devices can use the mouse and keyboard here.", host.askForControl) }

                if let name = host.viewerName {
                    HStack {
                        Label("\(name) is viewing this Mac", systemImage: "eye.fill").foregroundStyle(.red)
                        Spacer()
                        Button("Disconnect") { host.disconnectViewer() }
                    }
                }
                ForEach(host.devices) { device in
                    HStack {
                        Label(device.name, systemImage: "checkmark.shield").lineLimit(1)
                        Spacer()
                        Button("Remove", role: .destructive) { host.remove(device) }
                    }
                }
                if let request = host.request {
                    CodeCard(title: "Let \(request.deviceName) open this Mac? Allow only if it shows this code.", code: request.code) {
                        Button("Don't Allow") { host.reply(false) }
                        Button("Allow") { host.reply(true) }.buttonStyle(.borderedProminent)
                    }
                } else if host.isPairing {
                    HStack {
                        Text("Now click Pair on your other device.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { host.closePairing() }
                    }
                } else {
                    Button("Add a Device") { host.openPairing() }
                }
            }
        }
    }

    private func permission(_ text: String, _ action: @escaping () -> Void) -> some View {
        HStack {
            Label(text, systemImage: "hand.raised.fill").fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Allow…", action: action)
        }
    }
}

private struct CodeCard<Buttons: View>: View {
    let title: String
    let code: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text("\(code.prefix(3)) \(code.suffix(3))").font(.system(size: 34, weight: .semibold, design: .monospaced)).textSelection(.enabled)
            HStack { Spacer(); buttons }
        }
        .padding(14)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))
    }
}
