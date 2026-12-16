import Foundation
import Testing
@testable import TFKManagerCore

struct ConnectionOriginTests {
    @Test func addsDefaultPort() throws {
        #expect(try ConnectionOrigin.normalize(" https://opnsense.example.org ").absoluteString == "https://opnsense.example.org:81")
    }

    @Test func preservesExplicitPort() throws {
        #expect(try ConnectionOrigin.normalize("https://10.0.0.1:8443").absoluteString == "https://10.0.0.1:8443")
    }

    @Test func rejectsPlainHTTP() {
        #expect(throws: ConnectionOriginError.httpsRequired) {
            try ConnectionOrigin.normalize("http://opnsense.example.org")
        }
    }

    @Test func rejectsPathsAndCredentials() {
        #expect(throws: ConnectionOriginError.originOnly) {
            try ConnectionOrigin.normalize("https://user:password@opnsense.example.org/ui")
        }
    }
}
