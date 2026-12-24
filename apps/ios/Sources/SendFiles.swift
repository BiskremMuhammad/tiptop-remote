import PhotosUI
import SwiftUI

/// Photos or files from this device to the open computer. They land in Downloads there.
struct SendFiles<Label: View>: View {
    let files: SharedFiles
    @ViewBuilder let label: Label
    @State private var chooses = false
    @State private var choosesFiles = false
    @State private var choosesPhotos = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        // Not a menu: while the remote screen listens for keys, the system brings up a keyboard with every menu.
        Button { chooses = true } label: { label }
            .accessibilityLabel("Send")
            .confirmationDialog("Send to \(files.computer)", isPresented: $chooses, titleVisibility: .visible) {
                // Apple's own pickers: the app only ever gets what the person chose.
                Button("Photos") { choosesPhotos = true }
                Button("Files") { choosesFiles = true }
            }
            .fileImporter(isPresented: $choosesFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { files.lend(urls) }
            }
            .photosPicker(isPresented: $choosesPhotos, selection: $photos, preferredItemEncoding: .current)
            .onChange(of: photos) { _, chosen in
                guard !chosen.isEmpty else { return }
                photos = []
                Task {
                    var urls: [URL] = []
                    files.preparing += chosen.count
                    for photo in chosen { if let copy = try? await photo.loadTransferable(type: PhotoCopy.self) { urls.append(copy.url) } }
                    files.preparing -= chosen.count
                    let missing = chosen.count - urls.count
                    if missing > 0 { files.say(missing == 1 ? "One photo couldn’t be read, so it wasn’t sent." : "\(missing) photos couldn’t be read, so they weren’t sent.") }
                    files.sendCopies(urls)
                }
            }
    }
}

/// Photos hands over a file that is gone a moment later, so this keeps a copy until it is sent.
struct PhotoCopy: Transferable {
    let url: URL
    private static let folder = URL.temporaryDirectory.appending(path: "sending", directoryHint: .isDirectory)
    /// Call once when the app starts: it may have been quit in the middle.
    static func removeLeftovers() { try? FileManager.default.removeItem(at: folder) }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PhotoCopy($0.file) }
        FileRepresentation(importedContentType: .image) { try PhotoCopy($0.file) }
    }
    private init(_ file: URL) throws {
        let folder = Self.folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }
}
