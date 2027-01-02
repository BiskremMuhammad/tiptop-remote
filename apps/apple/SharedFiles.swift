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
    /// Photos that are being fetched, maybe from iCloud.
    var preparing = 0
    /// Something else to say about files. Goes away by itself.
    private(set) var note: String?
    /// Files copied over there that can be saved here.
    private(set) var offers = FileOffers()
    /// Files are being held over the picture.
    var isDropping = false
    /// The phone's app is locked: nothing new begins, and nothing is said aloud.
    @ObservationIgnored var isBehindLock = false { didSet { transfers.hold(isBehindLock) } }
    /// Something goes over, either way.
    @ObservationIgnored var moved: (() -> Void)?
    let computer: String
    let transfers: FileTransfers
    @ObservationIgnored private var lastMoved = ContinuousClock.now

    init(channel: SecureChannel, computer: String) {
        self.computer = computer
        let (changes, change) = AsyncStream.makeStream(of: FileProgress.self), (copies, copy) = AsyncStream.makeStream(of: (UInt32, String, Int).self, bufferingPolicy: .bufferingNewest(1))
        transfers = FileTransfers(channel: channel, isHost: false, inbox: Inbox.folder, onCopied: { copy.yield(($0, $2, $1)) }, onChange: { change.yield($0) })
        Task { [weak self] in for await progress in changes { self?.update(progress) } }
        Task { [weak self] in for await (id, name, count) in copies { self?.came(count > 0 ? CopiedFiles(id: id, name: name, count: count) : nil) } }
    }

    func send(_ urls: [URL]) { transfers.send(urls) }
    /// Files the system only lets us read while we ask for it.
    func lend(_ urls: [URL]) {
        let borrowed = urls.filter { $0.startAccessingSecurityScopedResource() }
        transfers.send(urls) { borrowed.forEach { $0.stopAccessingSecurityScopedResource() } }
    }
    /// Copies made only for this, each in a folder of its own.
    func sendCopies(_ urls: [URL]) {
        transfers.send(urls) { urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
    }
    func say(_ text: String) {
        note = text
        Task { try? await Task.sleep(for: .seconds(8)); if note == text { note = nil } }
    }
    func close() { transfers.close() }

    /// Something is really moving. A transfer that hangs doesn't keep the computer open.
    var isBusy: Bool { !moving.isEmpty && ContinuousClock.now - lastMoved < .seconds(60) }

    /// `id`: what the button said. Something else may have been copied since.
    func save(_ id: UInt32) { offers.save(id); transfers.fetch(id) }
    /// Saves what was copied there, or says how to copy something.
    func get() {
        if let now = offers.now { return save(now.id) }
        offers.askHow()
        AccessibilityNotification.Announcement(howTo).post()
    }
    func close(_ line: FileOffers.Line) { offers.close(line) }
    private func came(_ files: CopiedFiles?) {
        offers.came(files)
        guard let line = offers.line, case .save(let files) = line else { return }
        if !isBehindLock { AccessibilityNotification.Announcement(files.saveWords).post() }
        Task { try? await Task.sleep(for: .seconds(8)); offers.close(line) }
    }
    #if os(macOS)
    var howTo: String { "Now copy the files on \(computer)" }
    #else
    var howTo: String { Self.howTo(SessionControls.isMouse) }
    static func howTo(_ isMouse: Bool) -> String { isMouse ? "Now tap a file with two fingers, then Copy" : "Now hold a file, then tap Copy" }
    #endif
    /// Each way by itself.
    var isSending: Bool { preparing > 0 || moving.contains(where: \.isSending) }
    var isSaving: Bool { moving.contains { !$0.isSending } }

    private func update(_ progress: FileProgress) {
        lastMoved = .now
        if case .stopped = progress.state {} else { moved?() }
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

    var isQuiet: Bool { moving.isEmpty && preparing == 0 && ended == nil && note == nil && offers.line == nil }
}

extension CopiedFiles {
    /// "“Report.pdf” and 2 more"
    var words: String { "“\(name)”" + (count > 1 ? " and \(count - 1) more" : "") }
    var saveWords: String { "Save " + words }
}

/// One line about files: what is moving, how it ended, or what can be saved. Nothing when there is nothing to say.
struct FileStatus: View {
    let files: SharedFiles
    #if os(iOS)
    /// It may be changed while the line shows.
    @AppStorage(SessionControls.mouse) private var isMouse = false
    private var howTo: String { SharedFiles.howTo(isMouse) }
    #else
    private var howTo: String { files.howTo }
    #endif

    var body: some View {
        HStack(spacing: 8) {
            if let now = files.moving.first {
                ProgressView(value: now.total > 0 ? Double(now.bytes) / Double(now.total) : 0).progressViewStyle(Ring())
                Text("\(now.isSending ? "Sending" : "Saving") \(what(now))").lineLimit(Theme.lines(1)).truncationMode(.middle)
                cross("Stop") { files.transfers.cancel(now.id) }
            } else if files.preparing > 0 {
                ProgressView().controlSize(.small)
                Text(files.preparing > 1 ? "Getting \(files.preparing) photos ready" : "Getting the photo ready").lineLimit(Theme.lines(1))
            } else if let ended = files.ended {
                switch ended.state {
                case .done(let places):
                    Text("\(what(ended)) \(ended.count > 1 ? "are" : "is") in \(ended.isSending ? "Downloads on \(files.computer)" : Inbox.name)\(without(ended.leftOut))").lineLimit(Theme.lines(1)).truncationMode(.middle)
                    if !places.isEmpty, Inbox.canShow { Button("Show") { Inbox.show(places) }.buttonStyle(LinkButton()) }
                case .stopped(let why): Text("\(what(ended)): \(why.localizedDescription)").foregroundStyle(Theme.accent).lineLimit(Theme.lines(1))
                case .moving: EmptyView()
                }
            } else if let note = files.note {
                Text(note).foregroundStyle(Theme.accent).lineLimit(Theme.lines(1))
            } else if let line = files.offers.line {
                switch line {
                case .howTo:
                    Text(howTo).lineLimit(Theme.lines(1)).truncationMode(.middle)
                    cross("Close") { files.close(line) }
                case .save(let copied):
                    Button { files.save(copied.id) } label: { Label(copied.saveWords, systemImage: "square.and.arrow.down").fontWeight(.semibold).lineLimit(Theme.lines(1)).truncationMode(.middle) }
                        .buttonStyle(LinkButton())
                        #if os(macOS)
                        // The words in the middle of the bar. The arrow hangs a little lower.
                        .offset(y: -1)
                        #endif
                }
            }
        }
        .font(.system(size: Theme.small)).foregroundStyle(Theme.text)
        .animation(.easeOut(duration: 0.2), value: files.moving.first?.id).animation(.easeOut(duration: 0.2), value: files.ended).animation(.easeOut(duration: 0.2), value: files.offers.line)
    }

    private func cross(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(minWidth: 22, minHeight: max(22, Theme.tap)).contentShape(.rect) }
            .buttonStyle(.plain).foregroundStyle(Theme.soft).accessibilityLabel(name)
    }
    private func without(_ links: Int) -> String { links > 1 ? ", without \(links) links inside" : links == 1 ? ", without a link inside" : "" }
    private func what(_ progress: FileProgress) -> String { progress.count > 1 ? "\(progress.count) items" : "“\(progress.name)”" }

    private struct Ring: ProgressViewStyle {
        func makeBody(configuration: Configuration) -> some View {
            Circle().stroke(Theme.line, lineWidth: 2.5)
                .overlay { Circle().trim(from: 0, to: configuration.fractionCompleted ?? 0).stroke(Theme.accent, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
                .frame(width: 14, height: 14)
        }
    }
}
