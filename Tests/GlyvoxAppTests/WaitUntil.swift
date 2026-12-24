import XCTest

struct WaitTimedOut: Error { let what: String }

/// Waits for something the test started, however busy this Mac is. The limit only ends a test that
/// would otherwise hang, so it is far longer than any wait needs and says nothing about speed (AD-355).
/// The core tests have their own copy, since each bundle compiles its own files.
func waitUntil(_ what: String = "the condition on this line", file: StaticString = #filePath, line: UInt = #line,
               isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(20)
    while try await !condition() {
        guard ContinuousClock.now < end else {
            XCTFail("Still waiting after 20 seconds: \(what)", file: file, line: line)
            throw WaitTimedOut(what: what)
        }
        try await Task.sleep(for: .milliseconds(1))
    }
}
