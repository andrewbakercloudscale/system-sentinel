import CryptoKit
import Foundation
import Security

/// Code signing requirements for the two ends of the capture helper's XPC connection, so each
/// side answers only the other: the same Developer ID team as this process, else (a self-signed
/// build) the same leaf certificate. nil when this process is ad-hoc signed: then nothing can
/// tell our code from anyone else's, so callers refuse rather than accept everybody.
public enum CodeSigning {
    public static func peerRequirement(identifier: String) -> String? {
        // Only identifiers we choose: they go into the requirement language verbatim.
        guard identifier.range(of: #"\A[A-Za-z0-9.\-]+\z"#, options: .regularExpression) != nil else { return nil }
        var me: SecCode?
        var stat: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &stat) == errSecSuccess, let stat,
              SecCodeCopySigningInformation(stat, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any] else { return nil }
        let id = #"identifier "\#(identifier)""#
        if let team = d[kSecCodeInfoTeamIdentifier as String] as? String,
           team.range(of: #"\A[A-Z0-9]{10}\z"#, options: .regularExpression) != nil {
            return #"\#(id) and anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
        }
        if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
            let hash = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
            return #"\#(id) and certificate leaf = H"\#(hash)""#
        }
        return nil
    }
}
