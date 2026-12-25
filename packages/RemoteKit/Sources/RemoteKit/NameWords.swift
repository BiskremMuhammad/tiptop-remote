import Foundation

/// What is said about one computer by its name. The same words in all four apps.
public enum NameWords {
    public static func pin(_ name: String) -> String { "PIN to open \(marked(name))" }
    public static func biometric(_ name: String) -> String { "\(Biometric.name) to open \(marked(name))" }
    public static func gone(_ name: String) -> String { "\(marked(name)) is no longer paired. Pair it again." }
    public static func wrong(_ left: Int) -> String { left == 1 ? "Wrong PIN. 1 try left." : "Wrong PIN. \(left) tries left." }

    public static func code(_ name: String) -> String { "Does \(marked(name)) show this code?" }

    /// `picked`: the name on the page. `saved`: the one the computer gives over the encrypted connection. Empty when they are the same.
    public static func picked(_ picked: String, _ saved: String) -> String {
        isSame(picked, saved) ? "" : "You picked \(marked(picked)). It will be saved as \(marked(saved))."
    }

    /// A name may be announced with spaces for its dots. Only for comparing: what is shown and saved keeps them. Swift itself takes the same
    /// letters written in two ways for the same.
    static func isSame(_ one: String, _ other: String) -> Bool {
        func plain(_ name: String) -> String { name.asDeviceName.replacingOccurrences(of: ".", with: " ").trimmingCharacters(in: .whitespaces) }
        return plain(one) == plain(other)
    }

    /// Between marks that keep a name in another direction of writing from turning the words around it.
    private static func marked(_ name: String) -> String { "\u{2068}\(name)\u{2069}" }
}
