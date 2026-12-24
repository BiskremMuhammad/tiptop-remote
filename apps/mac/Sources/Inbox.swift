import AppKit

/// Where files from another computer go.
enum Inbox {
    static let name = "Downloads", canShow = true
    static var folder: URL {
        #if DEBUG
        // Never the real Downloads when trying things out.
        if let folder = SecondCopy.ifAsked?.folder ?? Demo.folder {
            let downloads = folder.appending(path: "Downloads", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            return downloads
        }
        #endif
        return .downloadsDirectory
    }
    @MainActor static func show(_ places: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(places) }
}
