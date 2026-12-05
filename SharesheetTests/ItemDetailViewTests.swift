import Foundation
import Testing
@testable import Sharesheet

@Suite struct ItemDetailViewTests {
    @Test func onlyHTTPAddressesBecomeLinks() {
        #expect(ItemDetailView.webURL("https://example.com/x") == URL(string: "https://example.com/x"))
        #expect(ItemDetailView.webURL("  HTTP://example.com/x\n") != nil)
        #expect(ItemDetailView.webURL("file:///etc/passwd") == nil)
        #expect(ItemDetailView.webURL("javascript:alert(1)") == nil)
        #expect(ItemDetailView.webURL("BCD\n002\nSCT\nEUR12.50") == nil)
        #expect(ItemDetailView.webURL("//example.com/x") == nil)
        #expect(ItemDetailView.webURL("") == nil)
    }
}
