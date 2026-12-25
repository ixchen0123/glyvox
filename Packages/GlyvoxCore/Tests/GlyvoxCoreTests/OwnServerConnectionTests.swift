import XCTest
@testable import GlyvoxCore

/// AD-367: iOS says "offline" when Glyvox may not use the local network. Nothing connects here.
final class OwnServerConnectionTests: XCTestCase {
    func testLocalAddressesAreToldFromTheInternet() {
        for host in ["192.168.1.20", "10.0.0.4", "172.16.0.1", "172.31.255.1", "169.254.3.4", "studio.local", "Studio.local.", "studio", "[fe80::1]", "fd12:3456::1"] {
            XCTAssertTrue(OwnServerConnection.isOnLocalNetwork(host), host)
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.1.1", "local.example.com", "134744072", "0x08080808", "010.8.8.8", "100.64.0.1", "localhost", "127.0.0.1", "::1", "2001:db8::1", ""] {
            XCTAssertFalse(OwnServerConnection.isOnLocalNetwork(host), host)
        }
    }

    /// iOS lets plain http through to every numeric address, so Glyvox has to refuse the public ones.
    func testPlainHTTPStaysOnTheLocalNetwork() {
        for address in ["http://8.8.8.8:1234/v1", "HTTP://8.8.8.8/v1", "http://example.com/v1", "http://100.64.0.1:1234", "http://[2001:db8::1]:1234/v1", "http://134744072/v1"] {
            XCTAssertTrue(OwnServerConnection.needsHTTPS(address), address)
        }
        for address in ["https://8.8.8.8/v1", "https://example.com", "http://192.168.1.20:1234/v1", "http://studio.local/v1", "http://[fe80::1]/v1", "http://localhost:1234/v1", "http://[::1]/v1", "", "studio"] {
            XCTAssertFalse(OwnServerConnection.needsHTTPS(address), address)
        }
    }

    func testOnlyTheErrorsThatMeanItAreExplained() {
        func said(_ code: URLError.Code, _ address: String, _ kind: LLMProviderKind = .openAICompatible) -> String? {
            OwnServerConnection.explanation(URLError(code), for: LLMConfig(kind: kind, baseURL: address))
        }
        let near = "http://192.168.1.20:1234/v1", far = "http://example.com/v1"
        XCTAssertEqual(said(.notConnectedToInternet, near), "Can’t reach your server. In iPhone Settings → Privacy & Security → Local Network, turn on Glyvox. Then check that the iPhone is on the server’s network.")
        XCTAssertNil(said(.notConnectedToInternet, far), "Out on the internet it is only offline")
        XCTAssertNil(said(.cannotConnectToHost, near), "The network let it through; the server did not answer")
        XCTAssertNil(said(.notConnectedToInternet, near, .openAI), "A provider with its own address")
        XCTAssertEqual(said(.appTransportSecurityRequiresSecureConnection, far), "iPhone allows http addresses only on your local network. For this server, use an https address.")
        XCTAssertNil(OwnServerConnection.explanation(RefinerError.timeout, for: LLMConfig(kind: .openAICompatible, baseURL: near)))
    }
}
