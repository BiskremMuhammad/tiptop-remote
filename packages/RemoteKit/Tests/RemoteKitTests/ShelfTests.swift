import RemoteKit
import Testing

struct ShelfTests {
    @Test func whatWasUsedLastStays() {
        let shelf = Shelf<String, Int, String>(2)
        shelf.put("one", for: 1, of: "a"); shelf.put("two", for: 2, of: "a")
        #expect(shelf[1] == "one")
        shelf.put("three", for: 3, of: nil)
        #expect(shelf[2] == nil && shelf[1] == "one" && shelf[3] == "three")
        shelf.put("another", for: 1, of: "a")
        #expect(shelf[1] == "another" && shelf[3] == "three")
    }

    /// The wallpaper was turned off, or its computer removed, while it was being drawn.
    @Test func nothingOfOneThatIsGoneStaysOrComesBack() {
        let shelf = Shelf<String, Int, String>(4)
        shelf.put("large", for: 1, of: "gone"); shelf.put("small", for: 2, of: "gone")
        shelf.put("other", for: 3, of: "stays"); shelf.put("off", for: 4, of: nil)
        shelf.forget("gone")
        #expect(shelf[1] == nil && shelf[2] == nil && shelf[3] == "other" && shelf[4] == "off")
        #expect(!shelf.put("drawn meanwhile", for: 1, of: "gone") && shelf[1] == nil)
        #expect(shelf.put("new", for: 1, of: "back again") && shelf[1] == "new")
    }
}
