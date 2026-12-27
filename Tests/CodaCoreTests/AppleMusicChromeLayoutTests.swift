import Testing
@testable import CodaCore

@Suite("Apple Music style bottom chrome tests")
struct AppleMusicChromeLayoutTests {
    /// The minimized iOS 26 tab bar keeps the selected tab on the left and the
    /// trailing tab on the right; Search must therefore be last so it becomes
    /// the right-hand Liquid Glass orb beside the inline mini player.
    @Test func searchTabIsTrailingInBottomBar() {
        #expect(IOSTab.barItems.count == 3)
        #expect(IOSTab.barItems.first?.tab == .home)
        #expect(IOSTab.barItems.last?.tab == .search)
        #expect(IOSTab.barItems.map(\.tab) == [.home, .library, .search])
    }
}
