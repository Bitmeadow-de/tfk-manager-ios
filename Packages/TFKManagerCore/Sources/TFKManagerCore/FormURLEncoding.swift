import Foundation

/// `application/x-www-form-urlencoded` bodies with strict RFC 3986 percent encoding.
///
/// `URLComponents`/`URLQueryItem` leave `+` unescaped, which PHP form decoding turns into a
/// space; that breaks passwords and CSRF tokens containing `+`.
public enum FormURLEncoding {
    public static func encode(_ fields: [String: String]) -> String {
        fields
            .sorted { $0.key < $1.key }
            .map { escape($0.key) + "=" + escape($0.value) }
            .joined(separator: "&")
    }

    public static func escape(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}
