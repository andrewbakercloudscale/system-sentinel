import Foundation

/// The internet provider this Mac's traffic leaves through, for fleet reports: the public
/// address, its network (AS number) and the provider's name, from Team Cymru.
public struct ISPInfo: Codable, Equatable, Sendable {
    public var name: String
    public var asn: Int
    public var ip: String
    public init(name: String, asn: Int, ip: String) { self.name = name; self.asn = asn; self.ip = ip }
}

public enum ISP {
    /// "AFRIHOST SP (PTY) LTD" → "Afrihost"; "Telkom SA Ltd." → "Telkom SA"; "Cool Ideas Service Provider (Pty) Ltd" → "Cool Ideas".
    public static func tidy(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        let suffixes = ["(PTY) LTD", "(PTY) LIMITED", "PTY LTD", "PTY. LTD", "LIMITED", "LTD", "INC", "LLC", "SERVICE PROVIDER", "SP"]
        var changed = true
        while changed {
            changed = false
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
            for x in suffixes where s.uppercased().hasSuffix(" " + x) {
                s = String(s.dropLast(x.count)); changed = true
            }
        }
        if s.isEmpty { return raw }
        // All capitals reads as shouting: "AFRIHOST" → "Afrihost". Short words (MTN, SA) stay.
        if s == s.uppercased() {
            s = s.split(separator: " ").map { w in w.count <= 3 ? String(w) : w.prefix(1) + w.dropFirst().lowercased() }.joined(separator: " ")
        }
        return s
    }

    /// The address the internet sees for this Mac's line, from ip.zscaler.com: through Zscaler,
    /// the gateway it names (the line before Zscaler); otherwise the address the page was reached from.
    public static func publicIP(_ z: ZscalerPath) -> String? {
        if z.throughProxy { return z.gatewayIP }
        return z.gatewayIP ?? z.publicIP
    }

    /// `ip=1.2.3.4` from Cloudflare's /cdn-cgi/trace.
    public static func traceIP(_ s: String) -> String? {
        for line in s.split(separator: "\n") where line.hasPrefix("ip=") {
            let v = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? nil : v
        }
        return nil
    }
}
