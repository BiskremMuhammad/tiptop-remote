import Foundation

/// Where files from another computer go.
enum Inbox {
    static var folder: URL {
        #if DEBUG
        if let folder = SecondCopy.ifAsked?.folder.appending(path: "Downloads", directoryHint: .isDirectory) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        #endif
        return .downloadsDirectory
    }
}
