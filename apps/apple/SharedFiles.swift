import Foundation
import Observation
import RemoteKit
import SwiftUI

/// Files to and from the open computer, as the person sees them.
@MainActor @Observable
final class SharedFiles {
    /// What is moving now.
    private(set) var moving: [FileProgress] = []
    /// How the last one ended. Goes away by itself.
    private(set) var ended: FileProgress?
    /// Files copied over there that can be saved here.
    private(set) var copied: (name: String, count: Int)?
    /// Files are being held over the picture.
    var isDropping = false
    let computer: String
    let transfers: FileTransfers
    @ObservationIgnored private var borrowed: [URL] = []

    init(channel: SecureChannel, computer: String) {
        self.computer = computer
        let (changes, change) = AsyncStream.makeStream(of: FileProgress.self), (copies, copy) = AsyncStream.makeStream(of: (String, Int).self)
        transfers = FileTransfers(channel: channel, isHost: false, inbox: Inbox.folder, onCopied: { copy.yield(($1, $0)) }, onChange: { change.yield($0) })
        Task { [weak self] in for await progress in changes { self?.update(progress) } }
        Task { [weak self] in for await (name, count) in copies { self?.copied = count > 0 ? (name, count) : nil } }
    }

    func send(_ urls: [URL]) { transfers.send(urls) }
    /// Files the system only lets us read while we ask for it.
    func lend(_ urls: [URL]) {
        borrowed += urls.filter { $0.startAccessingSecurityScopedResource() }
        send(urls)
    }
    func close() {
        transfers.close()
        borrowed.forEach { $0.stopAccessingSecurityScopedResource() }
        borrowed = []
    }

    func save() { copied = nil; transfers.fetch() }

    private func update(_ progress: FileProgress) {
        moving.removeAll { $0.id == progress.id }
        switch progress.state {
        case .moving: moving.append(progress); moving.sort { $0.id < $1.id }
        // Whoever pressed Stop knows.
        case .stopped(.cancelled), .stopped(.disconnected): break
        default:
            ended = progress
            Task { try? await Task.sleep(for: .seconds(8)); if ended == progress { ended = nil } }
        }
    }

    var isQuiet: Bool { moving.isEmpty && ended == nil && copied == nil }
}

/// One line about files: what is moving, how it ended, or what can be saved. Nothing when there is nothing to say.
struct FileStatus: View {
    let files: SharedFiles

    var body: some View {
        HStack(spacing: 8) {
            if let now = files.moving.first {
                ProgressView(value: now.total > 0 ? Double(now.bytes) / Double(now.total) : 0).progressViewStyle(Ring())
                Text("\(now.isSending ? "Sending" : "Saving") \(what(now))").lineLimit(1).truncationMode(.middle)
                Button { files.transfers.cancel(now.id) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(minWidth: 22, minHeight: max(22, Theme.tap)).contentShape(.rect) }
                    .buttonStyle(.plain).foregroundStyle(Theme.soft).accessibilityLabel("Stop")
            } else if let ended = files.ended {
                switch ended.state {
                case .done(let places):
                    Text(ended.isSending ? "\(what(ended)) \(ended.count > 1 ? "are" : "is") in Downloads on \(files.computer)" : "\(what(ended)) \(ended.count > 1 ? "are" : "is") in \(Inbox.name)").lineLimit(1).truncationMode(.middle)
                    if !places.isEmpty, Inbox.canShow { Button("Show") { Inbox.show(places) }.buttonStyle(LinkButton()) }
                case .stopped(let why): Text("\(what(ended)): \(why.localizedDescription)").foregroundStyle(Theme.accent).lineLimit(1)
                case .moving: EmptyView()
                }
            } else if let copied = files.copied {
                Button { files.save() } label: { Label("Save \(copied.count > 1 ? "\(copied.count) copied files" : "“\(copied.name)”") here", systemImage: "arrow.down.circle").lineLimit(1).truncationMode(.middle) }
                    .buttonStyle(LinkButton())
            }
        }
        .font(.system(size: Theme.small)).foregroundStyle(Theme.text)
        .animation(.easeOut(duration: 0.2), value: files.moving.first?.id).animation(.easeOut(duration: 0.2), value: files.ended).animation(.easeOut(duration: 0.2), value: files.copied?.name)
    }

    private func what(_ progress: FileProgress) -> String { progress.count > 1 ? "\(progress.count) items" : "“\(progress.name)”" }

    private struct Ring: ProgressViewStyle {
        func makeBody(configuration: Configuration) -> some View {
            Circle().stroke(Theme.line, lineWidth: 2.5)
                .overlay { Circle().trim(from: 0, to: configuration.fractionCompleted ?? 0).stroke(Theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
                .frame(width: 14, height: 14)
        }
    }
}
