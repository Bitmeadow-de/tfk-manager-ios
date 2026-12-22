import Foundation
import TFKManagerCore

enum FirewallStreamError: LocalizedError, Equatable, Sendable {
    case expired
    case httpStatus(Int)
    case closed
    case lineTooLong
    case unreadableResponse

    var errorDescription: String? {
        switch self {
        case .expired:
            "The appliance session expired."
        case .httpStatus(let status):
            "The appliance answered with HTTP \(status)."
        case .closed:
            "The appliance closed the stream."
        case .lineTooLong:
            "An event exceeded the supported size."
        case .unreadableResponse:
            "The appliance returned an unexpected response."
        }
    }
}

enum FirewallStreamMessage: Sendable {
    case connected
    case event(FirewallEvent)
}

/// Reads the live firewall SSE stream with an explicit data task so stopping (or a stale
/// watchdog) really closes the connection instead of waiting for the next event.
final class FirewallStreamClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let configuration: URLSessionConfiguration
    private weak var trustDelegate: TLSChallengeDelegate?
    private var buffer = FirewallStreamBuffer()
    private var sequence: UInt64 = 0
    private var continuation: AsyncThrowingStream<FirewallStreamMessage, Error>.Continuation?
    private var task: URLSessionDataTask?
    private var streamSession: URLSession?
    private var finished = false

    init(configuration: URLSessionConfiguration, trustDelegate: TLSChallengeDelegate) {
        self.configuration = configuration
        self.trustDelegate = trustDelegate
        super.init()
    }

    func open(request: URLRequest) -> AsyncThrowingStream<FirewallStreamMessage, Error> {
        AsyncThrowingStream { continuation in
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            lock.lock()
            streamSession = session
            self.continuation = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    self?.cancel(error: CancellationError())
                }
            }
            let task = session.dataTask(with: request)
            lock.lock()
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    private func yield(_ message: FirewallStreamMessage) {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.yield(message)
    }

    private func finish(throwing error: Error?, cancelTask: Bool) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let task = self.task
        self.task = nil
        let session = self.streamSession
        self.streamSession = nil
        lock.unlock()

        if let error {
            continuation?.finish(throwing: error)
        } else {
            continuation?.finish()
        }
        if cancelTask {
            task?.cancel()
            session?.invalidateAndCancel()
        } else {
            session?.finishTasksAndInvalidate()
        }
    }

    private func cancel(error: Error) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let task = self.task
        self.task = nil
        let session = self.streamSession
        self.streamSession = nil
        lock.unlock()

        continuation?.finish(throwing: error)
        task?.cancel()
        session?.invalidateAndCancel()
    }

    // MARK: - URLSessionDelegate

    /// The stream uses its own URLSession data delegate, so trust evaluation is forwarded to the
    /// shared TLS delegate; otherwise a self-signed appliance certificate that was already approved
    /// at sign-in would be rejected for the stream.
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if let trustDelegate {
            trustDelegate.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let trustDelegate, let url = request.url, trustDelegate.isSameOrigin(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(throwing: FirewallStreamError.unreadableResponse, cancelTask: true)
            return
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        if (300..<400).contains(http.statusCode)
            || http.statusCode == 401 || http.statusCode == 403
            || contentType.contains("text/html") {
            completionHandler(.cancel)
            finish(throwing: FirewallStreamError.expired, cancelTask: true)
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(throwing: FirewallStreamError.httpStatus(http.statusCode), cancelTask: true)
            return
        }
        completionHandler(.allow)
        yield(.connected)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let lines: [Data]
        do {
            lines = try buffer.append(data)
        } catch {
            lock.unlock()
            finish(throwing: FirewallStreamError.lineTooLong, cancelTask: true)
            return
        }
        var messages: [FirewallStreamMessage] = []
        for line in lines {
            if let event = FirewallEventParser.parse(line: line, sequence: sequence) {
                sequence &+= 1
                messages.append(.event(event))
            }
        }
        lock.unlock()
        for message in messages { yield(message) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code == .cancelled {
                finish(throwing: CancellationError(), cancelTask: false)
            } else {
                finish(throwing: error, cancelTask: false)
            }
        } else {
            finish(throwing: FirewallStreamError.closed, cancelTask: false)
        }
    }
}
