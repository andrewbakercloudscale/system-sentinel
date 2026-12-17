import Foundation

/// The internet provider this Mac's traffic leaves through, for fleet reports: the public
/// address, its network (AS number) and the provider's name, from Team Cymru.
public struct ISPInfo: Codable, Equatable, Sendable {
    public var name: String
    public var asn: Int
    public var ip: String
    public init(name: String, asn: Int, ip: String) { self.name = name; self.asn = asn; self.ip = ip }
}

/// Why the last provider lookup found nothing, shown in the app so IT can fix the network rule.
public enum ISPLookupProblem: String, Codable, Equatable, Sendable {
    /// Neither ip.zscaler.com nor 1.1.1.1/cdn-cgi/trace answered.
    case noAddress
    /// ip.zscaler.com answered through Zscaler but named only Zscaler's own address.
    case zscalerOnly
    /// The Team Cymru DNS TXT lookup failed or gave no answer.
    case cymruDNS

    public var text: String {
        switch self {
        case .noAddress: return "This Mac could not reach https://ip.zscaler.com or https://1.1.1.1/cdn-cgi/trace to learn the public address of its line. The network (Zscaler, firewall or proxy) is blocking both."
        case .zscalerOnly: return "Zscaler's page (ip.zscaler.com) named only Zscaler's own address, not this line's, so no provider can be found on this network."
        case .cymruDNS: return "The DNS TXT lookup to Team Cymru (*.asn.cymru.com) failed, so the address could not be turned into a provider. The Mac's DNS servers are blocking it."
        }
    }
}

public enum ISP {
    /// What the network must allow for the provider lookup, in plain words.
    public static let allowList = "To fix: allow https://ip.zscaler.com and https://1.1.1.1/cdn-cgi/trace, and DNS TXT lookups of *.origin.asn.cymru.com, *.origin6.asn.cymru.com and *.asn.cymru.com through this Mac's DNS servers."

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
