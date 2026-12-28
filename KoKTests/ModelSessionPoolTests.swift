import XCTest
import Foundation

private nonisolated final class HeldResponse: URLProtocol {
    static let started = DispatchSemaphore(value: 0)
    static let release = DispatchSemaphore(value: 0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.started.signal()
        DispatchQueue.global().async {
            guard Self.release.wait(timeout: .now() + 5) == .success else { return }
            let response = URLResponse(url: self.request.url!, mimeType: nil, expectedContentLength: 2, textEncodingName: nil)
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data("ok".utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

final class ModelSessionPoolTests: XCTestCase {
    func testRotationKeepsUnrelatedInflightTaskAlive() {
        let pool = ModelSessionPool {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [HeldResponse.self]
            return URLSession(configuration: config)
        }
        let prior = pool.current
        let complete = expectation(description: "unrelated request completed")
        prior.dataTask(with: URL(string: "https://fixture.invalid/")!) { data, _, error in
            XCTAssertNil(error)
            XCTAssertEqual(data, Data("ok".utf8))
            complete.fulfill()
        }.resume()
        XCTAssertEqual(HeldResponse.started.wait(timeout: .now() + 3), .success)
        pool.rotate()
        XCTAssertFalse(prior === pool.current)
        HeldResponse.release.signal()
        wait(for: [complete], timeout: 5)
        pool.current.finishTasksAndInvalidate()
    }
}
