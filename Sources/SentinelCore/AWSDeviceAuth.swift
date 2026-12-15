import CryptoKit
import Foundation
import Security

/// Signs a Mac in to AWS with a certificate its MDM issued, and uploads to S3 with the
/// temporary credentials it gets back (IAM Roles Anywhere). No AWS key is kept on the Mac.
/// The proof is a signature in a header, not a TLS client certificate, so it does not depend
/// on the TLS connection reaching AWS unopened (Zscaler and Netskope re-encrypt it).
/// docs: metrics/README.md
public enum AWSDeviceAuth {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case badCertificate, badURL
        case noIdentity(issuer: String, device: String)
        /// The OSStatus or CFError code: -25308 is "macOS would have to ask the person".
        case cannotSign(Int)
        case http(step: String, status: Int, body: String)
        case badResponse(String)

        public var description: String {
            switch self {
            case .badCertificate: return "The certificate could not be read."
            case .badURL: return "The address is not valid."
            case .noIdentity(let i, let d): return "No valid certificate named \(d) from \(i), with its private key, was found."
            case .cannotSign(let c): return "The certificate's private key could not be used without asking (\(c)). Turn on \"Allow all apps access to private key\" in the MDM's certificate profile."
            case .http(let s, let c, let b): return "\(s) answered \(c): \(b.prefix(300))"
            case .badResponse(let s): return "\(s) sent an answer that could not be read."
            }
        }
    }

    public struct Credentials: Equatable, Sendable {
        public var accessKey: String, secretKey: String, token: String, expires: Date
        public init(accessKey: String, secretKey: String, token: String, expires: Date) {
            self.accessKey = accessKey; self.secretKey = secretKey; self.token = token; self.expires = expires
        }
    }

    // MARK: Certificate

    /// The certificate's serial number in decimal, which is how AWS names the signer.
    /// SecCertificateCopySerialNumberData returns it as big-endian bytes.
    public static func decimal(_ bytes: Data) -> String {
        var digits: [UInt8] = [0]
        for b in bytes {
            var carry = Int(b)
            for i in digits.indices { let v = Int(digits[i]) * 256 + carry; digits[i] = UInt8(v % 10); carry = v / 10 }
            while carry > 0 { digits.append(UInt8(carry % 10)); carry /= 10 }
        }
        return String(digits.reversed().map { Character(String($0)) })
    }

    static func commonName(_ name: CFString, _ cert: SecCertificate) -> String? {
        guard let v = SecCertificateCopyValues(cert, [name] as CFArray, nil) as? [CFString: [CFString: Any]],
              let parts = v[name]?[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
        return parts.first { $0[kSecPropertyKeyLabel] as? String == (kSecOIDCommonName as String) }?[kSecPropertyKeyValue] as? String
    }

    /// The newest certificate in date issued by `issuer` to exactly `device`.
    /// `keychains` nil searches the usual ones (login and System, where MDMs put them).
    public static func identity(issuer: String, device: String, keychains: [SecKeychain]? = nil, now: Date = Date()) throws -> SecIdentity {
        var q: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
        if let k = keychains { q[kSecMatchSearchList] = k }
        var out: CFTypeRef?
        let found = SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? (out as? [SecIdentity] ?? []) : []
        func date(_ key: CFString, _ c: SecCertificate) -> Date? {
            let v = SecCertificateCopyValues(c, [key] as CFArray, nil) as? [CFString: [CFString: Any]]
            return (v?[key]?[kSecPropertyKeyValue] as? Double).map { Date(timeIntervalSinceReferenceDate: $0) }
        }
        let usable: [(SecIdentity, Date)] = found.compactMap { id in
            var c: SecCertificate?
            guard SecIdentityCopyCertificate(id, &c) == errSecSuccess, let c,
                  commonName(kSecOIDX509V1IssuerName, c) == issuer, commonName(kSecOIDX509V1SubjectName, c) == device,
                  let from = date(kSecOIDX509V1ValidityNotBefore, c), let to = date(kSecOIDX509V1ValidityNotAfter, c),
                  from <= now, now < to else { return nil }
            return (id, to)
        }
        guard let best = usable.max(by: { $0.1 < $1.1 }) else { throw Failure.noIdentity(issuer: issuer, device: device) }
        return best.0
    }

    // MARK: Signing

    static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
    static func sha(_ d: Data) -> String { hex(SHA256.hash(data: d)) }

    static func stamp(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: d)
    }

    static func encode(_ s: String, keepSlash: Bool) -> String {
        s.utf8.map { b in
            switch b {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: return String(UnicodeScalar(b))
            case 0x2F where keepSlash: return "/"
            default: return String(format: "%%%02X", b)
            }
        }.joined()
    }

    static func hostHeader(_ u: URL) -> String { (u.host ?? "") + (u.port.map { ":\($0)" } ?? "") }

    /// SigV4's canonical request, and the list of headers it covers. `headers` must be lower case.
    static func canonical(method: String, url: URL, headers: [String: String], bodyHash: String) -> (text: String, signed: String) {
        let names = headers.keys.sorted()
        let signed = names.joined(separator: ";")
        // Not url.path, which drops a trailing slash that is sent.
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = (parts?.path).flatMap { $0.isEmpty ? nil : encode($0, keepSlash: true) } ?? "/"
        let query = (parts?.queryItems ?? [])
            .map { encode($0.name, keepSlash: false) + "=" + encode($0.value ?? "", keepSlash: false) }.sorted().joined(separator: "&")
        let lines = names.map { "\($0):\(headers[$0]!.trimmingCharacters(in: .whitespaces))\n" }.joined()
        return ([method, path, query, lines, signed, bodyHash].joined(separator: "\n"), signed)
    }

    /// Step 1: prove which Mac this is. The private key stays in the keychain.
    public static func sessionRequest(endpoint: URL, region: String, trustAnchor: String, profile: String, role: String,
                                      seconds: Int = 3600, identity: SecIdentity, now: Date = Date()) throws -> URLRequest {
        var c: SecCertificate?, k: SecKey?
        guard SecIdentityCopyCertificate(identity, &c) == errSecSuccess, let cert = c,
              let serial = SecCertificateCopySerialNumberData(cert, nil) as Data? else { throw Failure.badCertificate }
        let st = SecIdentityCopyPrivateKey(identity, &k)
        guard st == errSecSuccess, let key = k else { throw Failure.cannotSign(Int(st)) }
        let ec = (SecKeyCopyAttributes(key) as? [CFString: Any])?[kSecAttrKeyType] as? String != (kSecAttrKeyTypeRSA as String)

        let body = try JSONSerialization.data(withJSONObject: ["durationSeconds": seconds, "profileArn": profile, "roleArn": role, "trustAnchorArn": trustAnchor],
                                              options: [.sortedKeys, .withoutEscapingSlashes])
        let url = endpoint.appendingPathComponent("sessions")
        let at = stamp(now), scope = "\(at.prefix(8))/\(region)/rolesanywhere/aws4_request"
        var h = ["content-type": "application/json", "host": hostHeader(url), "x-amz-date": at,
                 "x-amz-x509": (SecCertificateCopyData(cert) as Data).base64EncodedString()]
        let algorithm = ec ? "AWS4-X509-ECDSA-SHA256" : "AWS4-X509-RSA-SHA256"
        let canon = canonical(method: "POST", url: url, headers: h, bodyHash: sha(body))
        let toSign = [algorithm, at, scope, sha(Data(canon.text.utf8))].joined(separator: "\n")
        var err: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, ec ? .ecdsaSignatureMessageX962SHA256 : .rsaSignatureMessagePKCS1v15SHA256,
                                              Data(toSign.utf8) as CFData, &err) as Data? else {
            throw Failure.cannotSign(err.map { CFErrorGetCode($0.takeRetainedValue()) } ?? 0)
        }
        h["authorization"] = "\(algorithm) Credential=\(decimal(serial))/\(scope), SignedHeaders=\(canon.signed), Signature=\(hex(sig))"
        return request("POST", url, h, body)
    }

    public static func credentials(from data: Data) throws -> Credentials {
        struct Answer: Decodable {
            struct Set: Decodable { struct C: Decodable { let accessKeyId, secretAccessKey, sessionToken, expiration: String }; let credentials: C }
            let credentialSet: [Set]
        }
        guard let c = (try? JSONDecoder().decode(Answer.self, from: data))?.credentialSet.first?.credentials,
              let exp = ISO8601DateFormatter().date(from: c.expiration) else { throw Failure.badResponse("AWS sign-in") }
        return Credentials(accessKey: c.accessKeyId, secretKey: c.secretAccessKey, token: c.sessionToken, expires: exp)
    }

    /// Step 2: an S3 request signed with the temporary credentials (ordinary SigV4).
    public static func s3Request(method: String, url: URL, region: String, body: Data = Data(), headers extra: [String: String] = [:],
                                 credentials c: Credentials, now: Date = Date()) -> URLRequest {
        let at = stamp(now), day = String(at.prefix(8)), hash = sha(body)
        var h = extra
        h["host"] = hostHeader(url); h["x-amz-date"] = at; h["x-amz-content-sha256"] = hash
        if !c.token.isEmpty { h["x-amz-security-token"] = c.token }
        let canon = canonical(method: method, url: url, headers: h, bodyHash: hash)
        let scope = "\(day)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", at, scope, sha(Data(canon.text.utf8))].joined(separator: "\n")
        func mac(_ k: Data, _ s: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(s.utf8), using: SymmetricKey(data: k))) }
        let key = [day, region, "s3", "aws4_request"].reduce(Data("AWS4\(c.secretKey)".utf8), mac)
        h["authorization"] = "AWS4-HMAC-SHA256 Credential=\(c.accessKey)/\(scope),SignedHeaders=\(canon.signed),Signature=\(hex(mac(key, toSign)))"
        return request(method, url, h, body)
    }

    private static func request(_ method: String, _ url: URL, _ headers: [String: String], _ body: Data) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        r.httpMethod = method
        if !body.isEmpty { r.httpBody = body }
        for (k, v) in headers where k != "host" { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    // MARK: File name and gzip

    /// raw/2026-12-12/1919/DEVICE.json.gz: the UTC minute it was sent. A Mac sends at most once a
    /// minute, so a send never replaces an earlier one, and a late send (after being offline) lands
    /// in the window the merge job reads next. The bucket lets each Mac write only file names that
    /// are its own device ID.
    public static func objectKey(device: String, at: Date) -> String {
        let s = stamp(Date(timeIntervalSince1970: (at.timeIntervalSince1970 / 60).rounded(.down) * 60))
        let c = Array(s)
        return "raw/\(String(c[0..<4]))-\(String(c[4..<6]))-\(String(c[6..<8]))/\(String(c[9..<13]))/\(device).json.gz"
    }

    /// CRC-32 a byte at a time from a table (eight times fewer steps than bit by bit).
    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c >> 1) ^ (c & 1 == 1 ? 0xEDB8_8320 : 0) }
        return c
    }

    public static func crc32(_ d: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        crcTable.withUnsafeBufferPointer { t in
            for b in d { crc = (crc >> 8) ^ t[Int((crc ^ UInt32(b)) & 0xFF)] }
        }
        return ~crc
    }

    public static func gzip(_ d: Data) throws -> Data {
        let crc = ~crc32(d)
        func le(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF])
        out += try (d as NSData).compressed(using: .zlib) as Data  // raw deflate, no zlib header
        return out + le(~crc) + le(UInt32(truncatingIfNeeded: d.count))
    }
}
