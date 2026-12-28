import Foundation
import XCTest

@MainActor
final class ServiceRecoveryTests: XCTestCase {
    func testStableCodesDoNotDependOnLocalizedMessages() {
        let cases: [(String, APIProblem, Bool)] = [
            ("HTTP 402", .insufficientBalance, true),
            ("HTTP 456", .insufficientBalance, true),
            ("HTTP 401", .invalidKey, false),
            ("HTTP 429: kok_credits_exceeded", .builtinCreditsExceeded, true),
            ("HTTP 429: kok_quota_exceeded", .builtinQuotaExceeded, true),
            ("HTTP 503: kok_upstream_busy", .rateLimited, false),
            ("HTTP 503: kok_upstream_unavailable", .builtinUnavailable, true),
            ("HTTP 504: kok_upstream_timeout", .timeout, false),
            ("HTTP 502: kok_empty_response", .emptyResponse, false),
            ("HTTP 503: request id 400401404", .serviceUnavailable, false)
        ]
        for (detail, expected, switchService) in cases {
            XCTAssertEqual(APIProblem(detail: detail), expected, detail)
            let failure = ServiceError.apiError("KoK", detail)
            XCTAssertEqual(failure.suggestsSwitchingService, switchService, detail)
        }
    }

    func testNeverShowsProviderEchoInErrorOrStoredSummary() {
        for status in [401, 402, 429, 500, 503] {
            let error = ServiceError.apiError("Example", "HTTP \(status): PRIVATE_INPUT")
            XCTAssertFalse(error.localizedDescription.contains("PRIVATE_INPUT"))
            XCTAssertFalse(ServiceError.safeSummary(for: error).contains("PRIVATE_INPUT"))
            XCTAssertFalse(ServiceError.safeSummary(for: error).contains("Example"))
        }
        XCTAssertTrue(ServiceError.safeSummary(for: URLError(.timedOut)).contains("超时"))
        XCTAssertTrue(ServiceError.safeSummary(for: URLError(.notConnectedToInternet)).contains("网络"))
    }

    func testEmptyOrErrorBodyWithSuccessfulHTTPStatus() {
        for data in [Data(), Data(" \r\n\t".utf8)] {
            XCTAssertThrowsError(try LLMClient.checkResponseBody(data, engine: "Example")) { error in
                guard case .emptyResponse = error as? ServiceError else { return XCTFail("Unexpected error") }
            }
        }
        let data = Data(#"{"error":{"code":"insufficient_quota"}}"#.utf8)
        XCTAssertThrowsError(try LLMClient.checkResponseBody(data, engine: "Example")) { error in
            XCTAssertEqual((error as? ServiceError)?.suggestsSwitchingService, true)
        }
        XCTAssertNoThrow(try LLMClient.checkResponseBody(Data(#"{"error":null}"#.utf8), engine: "Example"))
    }

    func testDoNotReplayRequestsThatMayAlreadyHaveBeenBilled() {
        XCTAssertTrue(LLMClient.isStaleConnectionError(URLError(.cannotConnectToHost)))
        XCTAssertFalse(LLMClient.isStaleConnectionError(URLError(.timedOut)))
        XCTAssertFalse(LLMClient.isStaleConnectionError(URLError(.networkConnectionLost)))
        for status in [401, 402, 429, 502, 503, 504] {
            let error = ServiceError.apiError("Example", "HTTP \(status): stream not supported")
            XCTAssertFalse(LLMClient.streamUnsupported(error))
            XCTAssertFalse(LLMClient.isStaleConnectionError(error))
        }
        XCTAssertFalse(LLMClient.streamUnsupported(ServiceError.apiError("Example", "HTTP 400: invalid model")))
        XCTAssertTrue(LLMClient.streamUnsupported(ServiceError.apiError("Example", "HTTP 400: stream not supported")))
    }
}
