import Foundation
import Testing
@testable import TFKManagerCore

struct FormURLEncodingTests {
    @Test func escapesPlusAndReservedCharacters() {
        #expect(FormURLEncoding.escape("a+b & c=d%20é") == "a%2Bb%20%26%20c%3Dd%2520%C3%A9")
        #expect(FormURLEncoding.escape("A-z_0.9~") == "A-z_0.9~")
    }

    @Test func encodesFieldsSortedAndSeparated() {
        let body = FormURLEncoding.encode([
            "usernamefld": "test",
            "passwordfld": "p+ss word",
            "csrf": "a&b",
            "login": "1"
        ])
        #expect(body == "csrf=a%26b&login=1&passwordfld=p%2Bss%20word&usernamefld=test")
    }
}
