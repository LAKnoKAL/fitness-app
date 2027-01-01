import Testing
import TrackerDomain
@testable import Tracker

/// Money on the screens about the server.
@MainActor
@Suite struct CloudTextTests {
    private let display = Display(preferences: Preferences())
    private func plain(_ text: String) -> String { text.replacing("\u{00A0}", with: " ") }

    @Test func anUpperLimitIsNeverRoundedDown() {
        #expect(plain(CloudText.atMost("0.0083708", display: display)) == "0,009 $")
        #expect(plain(CloudText.atMost("0.008", display: display)) == "0,008 $")
        #expect(plain(CloudText.atMost("1.231", display: display)) == "1,24 $")
    }

    @Test func aLittleMoneyIsNotNothing() {
        #expect(plain(CloudText.spent("0.000426", display: display)) == "< 0,001 $")
        #expect(plain(CloudText.spent(0, display: display)) == "0 $")
        #expect(plain(CloudText.spent("0.0304", display: display)) == "0,03 $")
        #expect(plain(CloudText.dollars("0.5", display: display)) == "0,50 $")
        #expect(plain(CloudText.dollars("0.125", display: display)) == "0,125 $")
    }
}
