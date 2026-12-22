import CryptoKit
import Foundation
import Security

final class TLSChallengeDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let approvedFingerprint: String?
    private let origin: URL
    private let lock = NSLock()
    nonisolated(unsafe) private var observedFingerprint: String?

    init(origin: URL, approvedFingerprint: String?) {
        self.origin = origin
        self.approvedFingerprint = approvedFingerprint?.lowercased()
    }

    var unapprovedFingerprint: String? {
        lock.lock()
        defer { lock.unlock() }
        return observedFingerprint
    }

    func isSameOrigin(_ url: URL) -> Bool {
        Self.sameOrigin(url, origin)
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard Self.sameHost(challenge.protectionSpace.host, origin.host),
              challenge.protectionSpace.port == (origin.port ?? 443) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        guard let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let fingerprint = Self.fingerprint(of: certificate)
        let systemTrusted = SecTrustEvaluateWithError(trust, nil)
        if let approved = approvedFingerprint {
            guard fingerprint == approved else {
                recordObserved(fingerprint)
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            if systemTrusted {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.useCredential, URLCredential(trust: trust))
            }
            return
        }
        if systemTrusted {
            completionHandler(.performDefaultHandling, nil)
        } else {
            recordObserved(fingerprint)
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private func recordObserved(_ fingerprint: String) {
        lock.lock()
        observedFingerprint = fingerprint
        lock.unlock()
    }

    private static func fingerprint(of certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url, Self.sameOrigin(nextURL, origin) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private static func sameHost(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let left = lhs?.lowercased(), let right = rhs?.lowercased() else { return false }
        let trim = CharacterSet(charactersIn: "[]")
        return left.trimmingCharacters(in: trim) == right.trimmingCharacters(in: trim)
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.lowercased() == "https"
            && rhs.scheme?.lowercased() == "https"
            && sameHost(lhs.host, rhs.host)
            && (lhs.port ?? 443) == (rhs.port ?? 443)
    }
}
