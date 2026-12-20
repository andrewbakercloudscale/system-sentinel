import Foundation

/// The add-ons installed in Chrome, read from its profile files: name, who installed it, and
/// what it can reach. Chrome does not say which extension a process belongs to (only its own
/// Task Manager does), so this is the list to decide from, next to what the extension
/// processes hold altogether.
public enum ChromeExtensions {
    public struct Extension: Equatable, Sendable, Identifiable {
        public enum Source: String, Sendable { case you = "You", company = "Your company", other = "Another app" }
        public var id: String
        public var name: String
        public var version: String
        public var enabled: Bool
        public var source: Source
        /// Content scripts or host access on every site: it adds work to every page you open.
        public var everySite: Bool
        /// Runs in the background (a service worker or background page), not only when clicked.
        public var background: Bool
        /// Chrome profile names it is installed in.
        public var profiles: [String]
    }

    public static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome")
    }

    /// Extensions in the profiles Chrome last had open (all profiles when that is unknown).
    /// Built-in ones (PDF viewer, Web Store) are left out: they cannot be removed.
    public static func installed(root: URL = root) -> [Extension] {
        var profiles: [(dir: String, name: String)] = []
        if let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
           let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let p = state["profile"] as? [String: Any] {
            let names = (p["info_cache"] as? [String: [String: Any]])?.mapValues { $0["name"] as? String ?? "" } ?? [:]
            let active = (p["last_active_profiles"] as? [String]) ?? []
            let dirs = active.isEmpty ? Array(names.keys).sorted() : active
            profiles = dirs.map { ($0, names[$0].flatMap { $0.isEmpty ? nil : $0 } ?? $0) }
        }
        if profiles.isEmpty { profiles = [("Default", "Default")] }
        var byID: [String: Extension] = [:]
        var order: [String] = []
        for (dir, pname) in profiles {
            let folder = root.appendingPathComponent(dir)
            for file in ["Secure Preferences", "Preferences"] {
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(file)) else { continue }
                for var e in parse(data, folder: folder) {
                    if var known = byID[e.id] {
                        if !known.profiles.contains(pname) { known.profiles.append(pname) }
                        known.enabled = known.enabled || e.enabled
                        byID[e.id] = known
                    } else {
                        e.profiles = [pname]
                        byID[e.id] = e
                        order.append(e.id)
                    }
                }
            }
        }
        return order.compactMap { byID[$0] }.sorted { ($0.enabled ? 0 : 1, $0.name.lowercased()) < ($1.enabled ? 0 : 1, $1.name.lowercased()) }
    }

    /// One profile's preferences file. `folder` resolves localised names ("__MSG_appName__").
    public static func parse(_ data: Data, folder: URL? = nil) -> [Extension] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ext = root["extensions"] as? [String: Any],
              let settings = ext["settings"] as? [String: [String: Any]] else { return [] }
        var out: [Extension] = []
        for (id, v) in settings {
            guard isID(id), let m = v["manifest"] as? [String: Any] else { continue }
            let location = (v["location"] as? NSNumber)?.intValue ?? 0
            // 5 component, 10 external component: part of Chrome.
            guard location != 5, location != 10 else { continue }
            let source: Extension.Source = [7, 9].contains(location) || (v["was_installed_by_default"] as? Bool == true && location != 1)
                ? .company : [2, 3, 6].contains(location) ? .other : .you
            var name = m["name"] as? String ?? id
            if name.hasPrefix("__MSG_"), let folder, let path = v["path"] as? String {
                name = localised(name, in: folder.appendingPathComponent("Extensions").appendingPathComponent(path), defaultLocale: m["default_locale"] as? String) ?? id
            }
            let reasons = (v["disable_reasons"] as? [Any])?.count ?? ((v["disable_reasons"] as? NSNumber)?.intValue ?? 0 > 0 ? 1 : 0)
            let stateOff = (v["state"] as? NSNumber)?.intValue == 0
            let hosts = (m["host_permissions"] as? [String] ?? []) + (m["permissions"] as? [Any] ?? []).compactMap { $0 as? String }
            let scripts = (m["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
            let everySite = (hosts + scripts).contains { ["<all_urls>", "*://*/*", "http://*/*", "https://*/*"].contains($0) }
            out.append(Extension(id: id, name: name, version: m["version"] as? String ?? "",
                                 enabled: reasons == 0 && !stateOff, source: source,
                                 everySite: everySite, background: m["background"] != nil, profiles: []))
        }
        return out
    }

    /// Chrome extension ids are 32 letters a to p: safe to put in a URL or a script.
    public static func isID(_ s: String) -> Bool {
        s.count == 32 && s.allSatisfy { ("a"..."p").contains($0) }
    }

    static func localised(_ key: String, in dir: URL, defaultLocale: String?) -> String? {
        let k = String(key.dropFirst(6).dropLast(2))
        for loc in ["en_GB", "en", defaultLocale].compactMap({ $0 }) {
            let f = dir.appendingPathComponent("_locales/\(loc)/messages.json")
            guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] else { continue }
            if let hit = j.first(where: { $0.key.lowercased() == k.lowercased() })?.value["message"] as? String { return hit }
        }
        return nil
    }
}
