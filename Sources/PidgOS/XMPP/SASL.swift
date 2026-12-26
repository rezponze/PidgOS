import CommonCrypto
import CryptoKit
import Foundation

/// SCRAM-SHA-1 / SCRAM-SHA-256 client (RFC 5802 / RFC 7677), no channel binding.
struct SCRAM {
    enum Algorithm {
        case sha1, sha256
        var mechanism: String { self == .sha1 ? "SCRAM-SHA-1" : "SCRAM-SHA-256" }
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    let algorithm: Algorithm
    let username: String
    let password: String
    let clientNonce: String
    private(set) var serverSignature: Data?

    init(algorithm: Algorithm, username: String, password: String) {
        self.algorithm = algorithm
        self.username = username
        self.password = password
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        clientNonce = Data(bytes).base64EncodedString()
    }

    private var clientFirstBare: String {
        let user = username.replacingOccurrences(of: "=", with: "=3D").replacingOccurrences(of: ",", with: "=2C")
        return "n=\(user),r=\(clientNonce)"
    }

    var initialMessage: String { "n,," + clientFirstBare }

    mutating func finalMessage(serverFirst: String) throws -> String {
        let a = Self.attributes(serverFirst)
        guard let nonce = a["r"], nonce.hasPrefix(clientNonce),
              let saltB64 = a["s"], let salt = Data(base64Encoded: saltB64),
              let iterStr = a["i"], let iterations = Int(iterStr), iterations > 0
        else { throw Failure(description: "malformed SCRAM challenge") }

        let salted = pbkdf2(salt: salt, iterations: iterations)
        let clientKey = hmac(key: salted, Data("Client Key".utf8))
        let storedKey = hash(clientKey)
        let withoutProof = "c=biws,r=\(nonce)"
        let authMessage = Data("\(clientFirstBare),\(serverFirst),\(withoutProof)".utf8)
        let clientSig = hmac(key: storedKey, authMessage)
        let proof = Data(zip(clientKey, clientSig).map { $0 ^ $1 })
        let serverKey = hmac(key: salted, Data("Server Key".utf8))
        serverSignature = hmac(key: serverKey, authMessage)
        return "\(withoutProof),p=\(proof.base64EncodedString())"
    }

    func verify(serverFinal: String) -> Bool {
        let a = Self.attributes(serverFinal)
        guard let v = a["v"], let sig = Data(base64Encoded: v), let expected = serverSignature else { return false }
        return sig == expected
    }

    private static func attributes(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in s.split(separator: ",") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            out[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        return out
    }

    private func hmac(key: Data, _ data: Data) -> Data {
        let k = SymmetricKey(data: key)
        switch algorithm {
        case .sha1: return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: k))
        case .sha256: return Data(HMAC<SHA256>.authenticationCode(for: data, using: k))
        }
    }

    private func hash(_ data: Data) -> Data {
        switch algorithm {
        case .sha1: return Data(Insecure.SHA1.hash(data: data))
        case .sha256: return Data(SHA256.hash(data: data))
        }
    }

    private func pbkdf2(salt: Data, iterations: Int) -> Data {
        let length = algorithm == .sha1 ? 20 : 32
        let prf = algorithm == .sha1 ? kCCPRFHmacAlgSHA1 : kCCPRFHmacAlgSHA256
        var out = [UInt8](repeating: 0, count: length)
        let saltBytes = [UInt8](salt)
        _ = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            password, password.utf8.count,
            saltBytes, saltBytes.count,
            CCPseudoRandomAlgorithm(prf),
            UInt32(iterations),
            &out, length
        )
        return Data(out)
    }
}
