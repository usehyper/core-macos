import Testing
@testable import CoreIsland

struct MediaPlaybackDuckerTests {
    @Test("parses an observed restoration receipt")
    func parsesRestoredReceipt() {
        let receipt = MediaDuckingRestoreReceipt(scriptResult: "restored|61")
        #expect(receipt?.disposition == "restored")
        #expect(receipt?.observedVolume == 61)
    }

    @Test("preserves a user-adjusted volume receipt")
    func parsesPreservedReceipt() {
        let receipt = MediaDuckingRestoreReceipt(scriptResult: "preserved|44")
        #expect(receipt?.disposition == "preserved")
        #expect(receipt?.observedVolume == 44)
    }

    @Test("accepts unavailable only without an invented volume")
    func parsesUnavailableReceipt() {
        let receipt = MediaDuckingRestoreReceipt(scriptResult: "unavailable|")
        #expect(receipt?.disposition == "unavailable")
        #expect(receipt?.observedVolume == nil)
        #expect(MediaDuckingRestoreReceipt(scriptResult: "unavailable|50") == nil)
    }

    @Test("rejects malformed or out-of-range receipts")
    func rejectsMalformedReceipts() {
        #expect(MediaDuckingRestoreReceipt(scriptResult: "restored|101") == nil)
        #expect(MediaDuckingRestoreReceipt(scriptResult: "restored") == nil)
        #expect(MediaDuckingRestoreReceipt(scriptResult: "changed|20") == nil)
    }
}
