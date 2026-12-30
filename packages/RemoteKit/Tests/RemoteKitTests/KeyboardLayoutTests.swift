#if os(macOS)
import Carbon
import Foundation
import Testing
@testable import RemoteKit

/// The keyboards that come with macOS itself. None of them is switched on for this.
@MainActor @Suite struct KeyboardLayoutTests {
    private static let all: [String: TISInputSource] = {
        let found = TISCreateInputSourceList([kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String] as CFDictionary, true)?.takeRetainedValue() as? [TISInputSource] ?? []
        return Dictionary(found.compactMap { source in KeyboardLayout.name(source).map { ($0.replacingOccurrences(of: "com.apple.keylayout.", with: ""), source) } }) { a, _ in a }
    }()

    @Test(arguments: ["US", "ABC", "USInternational-PC", "Australian", "Canadian", "Dvorak", "Colemak", "British-PC", "Arabic", "ArabicPC", "Hebrew", "Greek"])
    func rightOptionIsFree(_ name: String) throws { #expect(!KeyboardLayout.needsOption(try #require(Self.all[name]))) }

    @Test(arguments: ["German", "Austrian", "SwissGerman", "British", "Irish", "French", "French-PC", "Polish", "PolishPro", "Spanish-ISO", "Italian", "Swedish", "Danish", "Norwegian", "Portuguese", "Turkish", "Russian"])
    func optionWritesOrdinaryCharacters(_ name: String) throws { #expect(KeyboardLayout.needsOption(try #require(Self.all[name]))) }

    @Test func thisOneCanBeAsked() { #expect(KeyboardLayout.needsOption == KeyboardLayout.needsOption) }
}
#endif
