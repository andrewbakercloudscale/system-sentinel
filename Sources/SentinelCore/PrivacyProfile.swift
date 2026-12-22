import Foundation
import Security

/// The MDM privacy (PPPC) profile that pre-approves what System Sentinel asks for, tied to the
/// signature of the running copy: the same thing scripts/make-pppc.sh writes, so IT can get it
/// from Help without the repository. A profile made from a copy signed by anyone else does not
/// match and macOS ignores it, which is why it is always built from this copy's own requirement.
public enum PrivacyProfile {
    public static let bundleID = "consulting.cloudscale.systemsentinel"

    public struct Receiver: Equatable {
        public let id: String, requirement: String
    }

    /// Finder, Chrome and System Events, each with its requirement read from this Mac when it is
    /// installed, else the publisher's usual one.
    public static func receivers() -> [Receiver] {
        [Receiver(id: "com.apple.finder", requirement: requirement(at: "/System/Library/CoreServices/Finder.app")
                    ?? #"identifier "com.apple.finder" and anchor apple"#),
         Receiver(id: "com.google.Chrome", requirement: requirement(at: "/Applications/Google Chrome.app")
                    ?? #"identifier "com.google.Chrome" and anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV""#),
         Receiver(id: "com.apple.systemevents", requirement: requirement(at: "/System/Library/CoreServices/System Events.app")
                    ?? #"identifier "com.apple.systemevents" and anchor apple"#)]
    }

    static func requirement(at path: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var code: SecStaticCode?, req: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &req) == errSecSuccess, let req,
              SecRequirementCopyString(req, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    /// Why a requirement cannot go in a profile, or nil when it can. Ad-hoc builds name only a
    /// hash that changes with every build, so no profile could keep matching them.
    public static func problem(with requirement: String?) -> String? {
        guard let r = requirement, !r.isEmpty else { return "This copy's signature could not be read." }
        guard r.contains(#"identifier "\#(bundleID)""#) else { return "This copy is not signed as System Sentinel." }
        guard r.contains("certificate leaf") else { return "This copy is not signed with a certificate (a local build), so a profile could not match it. Use the official release." }
        return nil
    }

    /// The Team ID a requirement names, for showing IT what to check.
    public static func teamID(in requirement: String) -> String? {
        guard let r = requirement.range(of: #"subject\.OU\] = "?([A-Z0-9]{10})"?"#, options: .regularExpression) else { return nil }
        return String(requirement[r].filter { $0.isUppercase || $0.isNumber }.suffix(10))
    }

    public static func make(requirement: String, fullDisk: Bool, accessibility: Bool, receivers: [Receiver],
                            organization: String = "Your organisation") throws -> Data {
        func entry(_ extra: [String: String] = [:]) -> [String: Any] {
            var d: [String: Any] = ["Identifier": bundleID, "IdentifierType": "bundleID",
                                    "CodeRequirement": requirement, "Authorization": "Allow"]
            for (k, v) in extra { d[k] = v }
            return d
        }
        var services: [String: Any] = [
            "AppleEvents": receivers.map { entry(["AEReceiverIdentifier": $0.id, "AEReceiverIdentifierType": "bundleID",
                                                  "AEReceiverCodeRequirement": $0.requirement]) }]
        if fullDisk { services["SystemPolicyAllFiles"] = [entry()] }
        if accessibility { services["Accessibility"] = [entry()] }
        let profile: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1,
            "PayloadIdentifier": "\(bundleID).privacy", "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "System Sentinel privacy",
            "PayloadDescription": "Lets System Sentinel empty the Trash and list Chrome tabs without asking"
                + (fullDisk ? ", and gives it Full Disk Access" : "") + (accessibility ? ", and Accessibility" : "") + ".",
            "PayloadOrganization": organization, "PayloadScope": "System",
            "PayloadContent": [[
                "PayloadType": "com.apple.TCC.configuration-profile-policy", "PayloadVersion": 1,
                "PayloadIdentifier": "\(bundleID).privacy.tcc", "PayloadUUID": UUID().uuidString,
                "PayloadDisplayName": "System Sentinel privacy", "Services": services]]]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}
