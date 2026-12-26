import Foundation
import Security

/// TCP connection with in-place STARTTLS upgrade, built on URLSessionStreamTask.
/// All callbacks are delivered on the main queue.
final class StreamTransport: NSObject, URLSessionTaskDelegate {
    let host: String
    let port: Int
    /// The XMPP domain; the server certificate must be valid for it (RFC 6120 §13.7.2).
    let domain: String

    var onData: ((Data) -> Void)?
    var onClose: ((Error?) -> Void)?
    private(set) var trustFailure: String?

    private var session: URLSession!
    private var task: URLSessionStreamTask?
    private var closed = false

    init(host: String, port: Int, domain: String) {
        self.host = host
        self.port = port
        self.domain = domain
        super.init()
        let config = URLSessionConfiguration.ephemeral
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }

    func open() {
        let t = session.streamTask(withHostName: host, port: port)
        task = t
        t.resume()
        read()
    }

    private func read() {
        task?.readData(ofMinLength: 1, maxLength: 65536, timeout: 0) { [weak self] data, atEOF, error in
            guard let self, !self.closed else { return }
            if let error {
                self.finish(self.trustFailure.map { TransportError(description: $0) } ?? error)
                return
            }
            if let data, !data.isEmpty { self.onData?(data) }
            if atEOF {
                self.finish(nil)
                return
            }
            // onData may have called startTLS(); it is queued before this read.
            if !self.closed { self.read() }
        }
    }

    func write(_ string: String) {
        guard !closed, let task else { return }
        task.write(Data(string.utf8), timeout: 30) { [weak self] error in
            guard let self, let error, !self.closed else { return }
            DispatchQueue.main.async { self.finish(error) }
        }
    }

    func startTLS() {
        task?.startSecureConnection()
    }

    /// Closes after giving pending writes a moment to flush.
    func close() {
        guard !closed else { return }
        closed = true
        let t = task
        let s = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            t?.closeWrite()
            t?.cancel()
            s?.invalidateAndCancel()
        }
    }

    private func finish(_ error: Error?) {
        guard !closed else { return }
        closed = true
        task?.cancel()
        session.invalidateAndCancel()
        onClose?(error)
    }

    // MARK: TLS trust

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if Self.evaluate(trust, name: domain) || Self.evaluate(trust, name: host) || Self.matchesPidginPin(trust, domain: domain) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            trustFailure = "The server certificate is not valid for \(domain)."
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    private static func evaluate(_ trust: SecTrust, name: String) -> Bool {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, name as CFString))
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// Accept a certificate the user already accepted in Pidgin (~/.purple/certificates/x509/tls_peers/<domain>).
    private static func matchesPidginPin(_ trust: SecTrust, domain: String) -> Bool {
        let url = PurpleImport.root.appendingPathComponent("certificates/x509/tls_peers/\(domain)")
        guard let pem = try? String(contentsOf: url, encoding: .utf8),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return false }
        let b64 = pem.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
        guard let pinned = Data(base64Encoded: b64) else { return false }
        return pinned == SecCertificateCopyData(leaf) as Data
    }
}

struct TransportError: LocalizedError {
    let description: String
    var errorDescription: String? { description }
}
