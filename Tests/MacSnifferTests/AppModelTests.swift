import Testing
@testable import MacSniffer

@Suite struct AppModelTests {
    @Test func targetBuilds() {
        #expect(Bool(true))
    }
}
