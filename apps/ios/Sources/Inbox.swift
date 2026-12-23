import Foundation

/// Where files from a computer go: this app's folder in the Files app.
enum Inbox {
    static let name = "Files, under Tiptop Remote", canShow = false
    static var folder: URL { .documentsDirectory }
    @MainActor static func show(_ places: [URL]) {}
}
