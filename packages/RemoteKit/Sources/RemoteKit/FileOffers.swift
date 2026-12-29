import Foundation

/// Files that were copied on the open computer and can be saved here.
public struct CopiedFiles: Equatable, Sendable {
    /// The first file or folder, and how many there are.
    public let id: UInt32, name: String, count: Int
    public init(id: UInt32, name: String, count: Int) { self.id = id; self.name = name; self.count = count }
}

/// What to say about files on the open computer, and when. The same on every platform.
public struct FileOffers: Equatable, Sendable {
    public enum Line: Equatable, Sendable {
        /// How to copy something over there. Until that happened, or the person closes it.
        case howTo
        /// Goes by itself after a while. The offer stays.
        case save(CopiedFiles)
    }
    public private(set) var now: CopiedFiles?
    /// Nobody saved it yet: a dot on the controls.
    public private(set) var isNew = false
    public private(set) var line: Line?
    /// The other computer offers the same files again as soon as they are fetched. That is no news.
    private var saved: CopiedFiles?

    public init() {}

    /// Nil: no files are copied there any more.
    public mutating func came(_ files: CopiedFiles?) {
        now = files
        guard let files else { saved = nil; isNew = false; if line != .howTo { line = nil }; return }
        if let saved, saved.name == files.name, saved.count == files.count { isNew = false; line = nil; return }
        saved = nil; isNew = true; line = .save(files)
    }
    /// Somebody wants files, and there are none.
    public mutating func askHow() { if now == nil { line = .howTo } }
    /// The cross, or the time is over. Only what was shown then: something else may stand there now.
    public mutating func close(_ shown: Line) { if line == shown { line = nil } }
    public mutating func save(_ id: UInt32) {
        guard let files = now, files.id == id else { return }
        (saved, now, isNew, line) = (files, nil, false, nil)
    }
}
