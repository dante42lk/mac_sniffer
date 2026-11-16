import Testing
@testable import SnifferCore

@Suite struct NavigationHistoryTests {
    @Test func historyBackForward() {
        var h = NavigationHistory<Int>()
        h.visit(1); h.visit(2); h.visit(3)
        #expect(h.goBack() == 2)
        #expect(h.goBack() == 1)
        #expect(h.canGoBack == false)
        #expect(h.goForward() == 2)
        h.visit(9)
        #expect(h.canGoForward == false)
        #expect(h.current == 9)
    }
}
