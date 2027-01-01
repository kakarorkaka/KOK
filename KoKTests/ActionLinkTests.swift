import Foundation
import XCTest

@MainActor
final class ActionLinkTests: XCTestCase {
    func testValidatedTrimsAndPreservesInput() throws {
        XCTAssertEqual(
            try ActionLink.validated(" \n\thttps://example.com/a/b?x=1%2F2#frag\t "),
            "https://example.com/a/b?x=1%2F2#frag"
        )
        XCTAssertEqual(
            try ActionLink.validated("HTTPS://例子.example.com/路径?键=值#片段"),
            "HTTPS://例子.example.com/路径?键=值#片段"
        )
        XCTAssertEqual(
            try ActionLink.validated("http://localhost:8080/health"),
            "http://localhost:8080/health"
        )
        XCTAssertEqual(
            try ActionLink.validated("https://[::1]:8443/path"),
            "https://[::1]:8443/path"
        )
    }

    func testValidatedRejectsInvalidInputs() {
        assertInvalid("")
        assertInvalid("   \n\t ")
        assertInvalid("example.com/path")
        assertInvalid("ftp://example.com/file")
        assertInvalid("javascript:alert(1)")
        assertInvalid("https:///path")
        assertInvalid("https://")
        assertInvalid("https://example.com/a b")
        assertInvalid("https://example.com/a\nb")
        assertInvalid("https://user:pass@example.com/path")
        assertInvalid("https://user@example.com/path")
        assertInvalid("https://example.com:abc/path")
        assertInvalid("https://example.com:70000/path")
        assertInvalid("https://example.com/%ZZ")
    }

    func testCleanedRemovesTrackingParametersAndPreservesQueryDetails() throws {
        let input = "https://example.com/search?q=%E4%B8%AD%E6%96%87&UTM_source=news&ref=home&a=1&a=2&fbclid=abc%2B123&GCLID=xyz&msclkid=1#section?utm_source=fragment"
        let expected = "https://example.com/search?q=%E4%B8%AD%E6%96%87&ref=home&a=1&a=2#section?utm_source=fragment"

        XCTAssertEqual(try ActionLink.cleaned(input), expected)
    }

    func testCleanedMatchesCaseInsensitiveAndPercentEncodedKeys() throws {
        let input = "https://example.com/p?%75tm_source=1&fb%63lid=2&%66%62%63%6C%69%64=3&utm%5Fmedium=4&UTM%5FCampaign=5&g%63lid=6&mscl%6Bid=7&keep=ok&keep=ok"

        XCTAssertEqual(
            try ActionLink.cleaned(input),
            "https://example.com/p?keep=ok&keep=ok"
        )
    }

    func testCleanedPreservesBusinessParametersEncodingAndValues() throws {
        let input = "https://example.com/p?q=hello+world&ref=friend&return=%2Fhome&tag=a%26b&tag=a%26b&empty=&flag"

        XCTAssertEqual(try ActionLink.cleaned(input), input)
    }

    func testCleanedRemovesOnlyKeyMatchesNotValuesOrFragments() throws {
        let input = "https://example.com/p?next=utm_source&myutm_source=1&utm=2&mscl%6Did=7&fbclid_suffix=3&utm_source=4&ref=5#utm_source=fragment"
        let expected = "https://example.com/p?next=utm_source&myutm_source=1&utm=2&mscl%6Did=7&fbclid_suffix=3&ref=5#utm_source=fragment"

        XCTAssertEqual(try ActionLink.cleaned(input), expected)
    }

    func testCleanedRemovesQueryDelimiterWhenAllParametersAreTracking() throws {
        XCTAssertEqual(
            try ActionLink.cleaned("https://example.com/p?utm_source=x&fbclid=y#top"),
            "https://example.com/p#top"
        )
        XCTAssertEqual(
            try ActionLink.cleaned("https://example.com/p?gclid=x"),
            "https://example.com/p"
        )
        XCTAssertEqual(
            try ActionLink.cleaned("https://example.com/p?utm_source#top"),
            "https://example.com/p#top"
        )
    }

    func testCleanedLeavesURLsWithoutTrackingParametersUntouched() throws {
        XCTAssertEqual(
            try ActionLink.cleaned("https://example.com/p?b=2&a=1#frag"),
            "https://example.com/p?b=2&a=1#frag"
        )
        XCTAssertEqual(
            try ActionLink.cleaned("https://example.com/p?"),
            "https://example.com/p?"
        )
    }

    func testCleanedRejectsInvalidURL() {
        XCTAssertThrowsError(try ActionLink.cleaned("https://example.com/a b?utm_source=1"))
    }

    private func assertInvalid(
        _ input: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try ActionLink.validated(input), file: file, line: line) { error in
            XCTAssertTrue(error is LocalizedError, file: file, line: line)
            XCTAssertFalse(error.localizedDescription.isEmpty, file: file, line: line)
        }
    }
}
