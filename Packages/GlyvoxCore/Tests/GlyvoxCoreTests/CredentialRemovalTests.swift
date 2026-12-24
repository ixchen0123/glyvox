import XCTest
import Security
@testable import GlyvoxCore

// Excluded from the credential-free allowlist, including synthetic credential fixtures.
final class CredentialRemovalTests: XCTestCase {
    func testCredentialRemovalNeverReadsValuesRemovesEveryAccountAndIsRetryable() throws {
        var removed: [String] = []
        let accounts = ["provider-token", "license.fixture.v1"]
        var saved: [String: [String]] = [:]
        func refill() { saved = ["fixture.current": accounts, "fixture.legacy": accounts] }
        refill()
        var removal = ProviderCredentialRemoval()
        removal.services = ["fixture.current", "fixture.legacy"]
        removal.list = { query in
            XCTAssertNil(query[kSecReturnData as String])
            XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
            let left = saved[query[kSecAttrService as String] as! String] ?? []
            return left.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, left.map { [kSecAttrAccount as String: $0] })
        }
        removal.remove = { query in
            removed.append(query[kSecAttrAccount as String] as! String)
            let service = query[kSecAttrService as String] as! String
            XCTAssertTrue(service.hasPrefix("fixture."))
            saved[service]?.removeAll { $0 == removed.last }
            return errSecSuccess
        }
        try removal.run()
        XCTAssertEqual(removed, ["provider-token", "license.fixture.v1", "provider-token", "license.fixture.v1"])
        refill()
        removal.remove = { _ in errSecInteractionNotAllowed }
        XCTAssertThrowsError(try removal.run())
        // Something else deleted it first.
        removal.remove = { query in
            saved[query[kSecAttrService as String] as! String] = []
            return errSecItemNotFound
        }
        XCTAssertNoThrow(try removal.run())
    }

    /// The answer of the Keychain is not proof: Reset said the keys were gone without looking (AD-346).
    func testKeysAreGoneOnlyWhenTheKeychainNoLongerListsThem() throws {
        var rows: [[String: Any]] = []
        var ignored = 0, calls = 0
        var removal = ProviderCredentialRemoval()
        removal.services = ["fixture.current"]
        removal.list = { _ in rows.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, rows) }
        removal.remove = { query in
            calls += 1
            if ignored > 0 { ignored -= 1; return errSecSuccess }
            let account = query[kSecAttrAccount as String] as? String
            rows.removeAll { account == nil || $0[kSecAttrAccount as String] as? String == account }
            return errSecSuccess
        }
        // (deletions macOS confirms without doing, whether the keys are gone, deletions in all)
        for (count, isGone, total) in [(0, true, 1), (1, true, 2), (2, false, 2)] {
            (rows, ignored, calls) = ([[kSecAttrAccount as String: "provider-token"]], count, 0)
            if isGone { XCTAssertNoThrow(try removal.run()) } else { XCTAssertThrowsError(try removal.run()) }
            XCTAssertEqual(rows.isEmpty, isGone)
            XCTAssertEqual(calls, total)
        }
        XCTAssertNoThrow(try removal.run(), "Retry")
        XCTAssertTrue(rows.isEmpty)
        rows = [[:]]
        XCTAssertNoThrow(try removal.run(), "An item without an account")
        XCTAssertTrue(rows.isEmpty)
    }
}
