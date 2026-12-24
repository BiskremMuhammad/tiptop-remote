import PhotosUI
import SwiftUI

/// Photos or files from this device to the open computer. They land in Downloads there.
struct SendFiles<Label: View>: View {
    let files: SharedFiles
    @ViewBuilder let label: Label
    @State private var choosesFiles = false
    @State private var choosesPhotos = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            // Apple's own pickers: the app only ever gets what the person chose.
            Button("Photos", systemImage: "photo.on.rectangle") { choosesPhotos = true }
            Button("Files", systemImage: "folder") { choosesFiles = true }
        } label: { label }
            .accessibilityLabel("Send")
            .fileImporter(isPresented: $choosesFiles, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { files.lend(urls) }
            }
            .photosPicker(isPresented: $choosesPhotos, selection: $photos, preferredItemEncoding: .current)
            .onChange(of: photos) { _, chosen in
                guard !chosen.isEmpty else { return }
                photos = []
                Task {
                    var urls: [URL] = []
                    for photo in chosen { if let copy = try? await photo.loadTransferable(type: PhotoCopy.self) { urls.append(copy.url) } }
                    if !urls.isEmpty { files.send(urls) }
                }
            }
    }
}

/// Photos hands over a file that is gone a moment later, so this keeps a copy. The system clears the folder.
private struct PhotoCopy: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PhotoCopy($0.file) }
        FileRepresentation(importedContentType: .image) { try PhotoCopy($0.file) }
    }
    private init(_ file: URL) throws {
        let folder = URL.temporaryDirectory.appending(path: "sending-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }
}
