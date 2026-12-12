import SentinelCore
import SwiftUI

/// Checkup: what is wrong (found on its own, or picked from a list of symptoms), then security
/// posture, network doctor, leftovers and crashes, backups, each with a fix,
/// and a toolbox of the everyday restarts.
struct CheckupView: View {
    @ObservedObject var model: Model
    @ObservedObject var store: CheckupStore
    @State private var open: Set<String> = []
    /// Snapshots show one symptom open, so the screenshot shows what a panel looks like.
    @State private var symptom: Symptom? = Model.snapshotDir == nil ? nil : .slow
    /// What the page shows, held still while it is read: taken when the page opens, on Check
    /// again, and when the person acts (ignore, a symptom, a fix), never from the live samples.
    @State private var shown: Shown?
    /// Filters every check and quick fix on the page by what it says.
    @State private var query = ""

    struct Shown {
        var attention: Attention
        var vitals: Vitals
        var checks: [Check]
        var at: Date
    }

    private func capture() {
        shown = Shown(attention: model.attention(), vitals: model.vitals(), checks: store.checks, at: Date())
    }

    var body: some View {
        let s = shown ?? Shown(attention: model.attention(), vitals: model.vitals(), checks: store.checks, at: Date())
        VStack(spacing: 10) {
            hero(s)
            searchField
            if showsCleanupLink { CleanupLink(model: model, store: model.storage.cleanup) }
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                SymptomsCard(model: model, store: store, attention: s.attention, vitals: s.vitals, open: $symptom) { AnyView(row($0)) }
                ForEach(Check.Area.allCases, id: \.self) { area in
                    let list = s.checks.filter { $0.area == area }
                    if !list.isEmpty {
                        Card(title: area.rawValue, symbol: area.symbol, tint: Tab.checkup.color,
                             trailing: AnyView(summary(list))) {
                            ForEach(list) { c in row(c) }
                        }
                    }
                }
                toolbox
            } else {
                results(s)
            }
        }
        .onAppear(perform: capture)
        .onChange(of: store.ranAt) { _, _ in capture() }
        .onChange(of: store.checks.map(\.id)) { _, _ in capture() }
        .onChange(of: store.ignored) { _, _ in capture() }
        .onChange(of: store.probes.at) { _, _ in capture() }
        .onChange(of: symptom) { _, _ in capture() }
        // Opening the menu or bringing the window back counts as opening the page, unless it
        // was only a moment ago.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if Date().timeIntervalSince(shown?.at ?? .distantPast) > 60 { capture() }
        }
    }

    private func hero(_ s: Shown) -> some View {
        let a = s.attention
        let problems = a.problems
        let warnings = a.count - a.problems
        let ok = s.checks.filter { $0.status == .ok }.count
        let colors: [Color] = problems > 0 ? [Color(hex: "#b91c1c"), Color(hex: "#9f1239")]
            : warnings > 0 ? [Color(hex: "#b45309"), Color(hex: "#c2410c")] : [Color(hex: "#047857"), Color(hex: "#0f766e")]
        return HStack(spacing: 16) {
            Image(systemName: problems + warnings == 0 ? "checkmark.seal.fill" : "stethoscope")
                .font(.system(size: 40, weight: .semibold)).foregroundStyle(.white).frame(width: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(s.checks.isEmpty ? "Running the checkup…" : problems + warnings == 0 ? "All \(ok) checks passed" : "\(problems + warnings) thing\(problems + warnings == 1 ? "" : "s") to look at")
                    .font(.title3.weight(.bold)).foregroundStyle(.white)
                Text("Performance, startup items, crashes, network, backups and security. \(store.ranAt.map { "Checked \(RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date())); again every 6 hours." } ?? "")")
                    .font(.callout).foregroundStyle(.white.opacity(0.9))
            }
            Spacer()
            // Never greyed out while busy: a faded button on the gradient reads as broken.
            Button { if !store.running { capture(); store.run() } } label: {
                Group {
                    if store.running { HStack(spacing: 8) { ProgressView().controlSize(.small).tint(colors[0]); Text("Checking…") } }
                    else { Label("Check again", systemImage: "arrow.clockwise") }
                }
                .font(.body.weight(.bold)).foregroundStyle(colors[0])
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(Capsule().fill(.white))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            }
            .buttonStyle(.plain)
            .tip(store.running ? "Running every check now. Takes about a minute" : "Run every check again now. The page holds still while you read it and updates when you open it or press this")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)))
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search checks and fixes: wifi, firewall, Outlook, printer…", text: $query)
                .textFieldStyle(.plain).font(.callout)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).tip("Clear the search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.cardStroke.opacity(0.5)))
    }

    /// Always there on the full page; in a search only when it is what was searched for.
    private var showsCleanupLink: Bool {
        query.trimmingCharacters(in: .whitespaces).isEmpty
            || matches(["Automatic file clean-up cleanup automation trash downloads caches disk space storage"])
    }

    /// Every word must appear somewhere in what the check or fix says.
    private func matches(_ text: [String]) -> Bool {
        let hay = text.joined(separator: " ")
        return query.split(separator: " ").allSatisfy { hay.localizedCaseInsensitiveContains($0) }
    }

    private func results(_ s: Shown) -> some View {
        let checks = s.checks.filter { c in
            matches([c.title, c.detail, c.why ?? "", c.area.rawValue] + c.steps + c.items + c.fixes.map(\.label))
        }
        let tools = CheckupStore.toolbox.filter { matches([$0.title, $0.about]) }
        let pseudo = Check(id: "toolbox", area: .system, title: "", status: .info, detail: "")
        return Card(title: "\(checks.count + tools.count) match\(checks.count + tools.count == 1 ? "" : "es") for “\(query)”", symbol: "magnifyingglass", tint: Tab.checkup.color) {
            ForEach(checks) { c in row(c) }
            if !tools.isEmpty {
                Text("QUICK FIXES").sectionLabel().padding(.top, checks.isEmpty ? 0 : 6)
                ForEach(tools, id: \.title) { t in
                    HStack(spacing: 10) {
                        SymbolTile(symbol: t.symbol, color: Tab.checkup.color, size: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.title).font(.callout.weight(.semibold))
                            Text(t.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        fixButton(t.fix, pseudo)
                    }
                }
            }
            if checks.isEmpty && tools.isEmpty {
                Text("Nothing on this page mentions that. The symptoms list (clear the search) covers problems in plain words.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func summary(_ list: [Check]) -> some View {
        let bad = list.filter { $0.status >= .warning }.count
        return Text(bad == 0 ? "all good" : "\(bad) to look at").font(.caption.weight(.semibold))
            .foregroundStyle(bad == 0 ? Tab.battery.color : Color(hex: "#d97706"))
    }

    private func color(_ s: Check.Status) -> Color {
        switch s {
        case .ok: return Tab.battery.color
        case .info: return Tab.processes.color
        case .warning: return Color(hex: "#d97706")
        case .problem: return Theme.heat(100)
        }
    }

    private func symbol(_ s: Check.Status) -> String {
        switch s {
        case .ok: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .problem: return "xmark.octagon.fill"
        }
    }

    private func row(_ c: Check) -> some View {
        let expandable = c.why != nil || !c.steps.isEmpty || !c.items.isEmpty
        // Search results open, so the line that matched (often in the details) is in view.
        let isOpen = open.contains(c.id) || (Model.snapshotDir != nil && c.status >= .warning) || !query.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol(c.status)).font(.title3).foregroundStyle(color(c.status)).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.callout.weight(.semibold))
                    Text(c.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if expandable {
                    Button { if open.contains(c.id) { open.remove(c.id) } else { open.insert(c.id) } } label: {
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                            .frame(width: 24, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tip(isOpen ? "Hide the details" : "Show the details")
                    .accessibilityLabel(isOpen ? "Hide the details" : "Show the details")
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    if let why = c.why { Text(metrics: why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    ForEach(Array(c.steps.enumerated()), id: \.offset) { i, s in
                        Text("\(i + 1). \(s)").font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(c.items.prefix(12), id: \.self) { i in
                        Text("• " + i).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    }
                    if c.items.count > 12 { Text("and \(c.items.count - 12) more").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.leading, 32)
            }
            if !c.fixes.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(Array(c.fixes.enumerated()), id: \.offset) { _, f in fixButton(f, c) }
                }
                .padding(.leading, 32)
            }
            if !c.actions.isEmpty {
                FixButtons(model: model, fixes: c.actions.filter { fix in
                    // Only apps can be opened again; a background process can only be stopped.
                    if case .restart(let pids, _) = fix { return model.canRestart(pids) }
                    return true
                }).padding(.leading, 32)
            }
        }
        .padding(.vertical, 2)
    }

    private func fixButton(_ f: Check.Fix, _ c: Check) -> some View {
        let busy = store.working.contains(c.id + f.label)
        let acts: Bool = { switch f { case .admin, .run, .removeAgents, .startAtLogin: return true; default: return false } }()
        return Button {
            if acts {
                Confirm.ask("\(f.label)?", c.title, symbol: "wrench.and.screwdriver.fill", tint: Tab.checkup.color,
                            points: [help(f)], undo: undoText(f), button: f.label) { store.perform(f, in: c) }
            } else {
                store.perform(f, in: c)
            }
        } label: {
            HStack(spacing: 4) {
                if busy { ProgressView().controlSize(.mini) }
                if !busy, f.needsAdmin { Image(systemName: "lock.fill") }
                Text(busy ? "Working…" : f.label)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(acts ? .white : Tab.checkup.color)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(acts ? AnyShapeStyle(Tab.checkup.color.gradient) : AnyShapeStyle(Tab.checkup.color.opacity(0.13))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .tip(help(f))
    }

    private func undoText(_ f: Check.Fix) -> String? {
        switch f {
        case .removeAgents: return "They go to the Trash. To undo, drag a file back to the folder it came from."
        case .admin, .run: return "Most of these restart something that comes straight back by itself."
        default: return nil
        }
    }

    private func help(_ f: Check.Fix) -> String {
        switch f {
        case .admin(_, let cmd): return "Asks for your admin password, then runs: \(cmd.rawValue)"
        case .run(_, let path, let args): return "Runs: \(([path] + args).joined(separator: " "))"
        case .settings: return "Opens System Settings at the right place."
        case .reveal(_, let p): return "Shows \(p) in Finder."
        case .web(_, let u): return "Opens \(u)"
        case .startAtLogin: return "Starts System Sentinel at every login. Settings turns it off."
        case .removeAgents(_, let plists):
            let admin = plists.contains { $0.hasPrefix("/Library/") }
            return "Stops \(plists.count == 1 ? "it" : "all \(plists.count)") and moves the files to the Trash\(admin ? ", asking for your admin password once for the ones in /Library" : ""). Only items whose program is still missing are touched."
        }
    }

    private var toolbox: some View {
        Card(title: "Quick fixes", symbol: "wrench.and.screwdriver.fill", tint: Tab.checkup.color) {
            let pseudo = Check(id: "toolbox", area: .system, title: "", status: .info, detail: "")
            ForEach(CheckupStore.toolbox, id: \.title) { t in
                HStack(spacing: 10) {
                    SymbolTile(symbol: t.symbol, color: Tab.checkup.color, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.title).font(.callout.weight(.semibold))
                        Text(t.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    fixButton(t.fix, pseudo)
                }
            }
            Text("Buttons with a lock ask for your admin password and show the exact command when you hover. Nothing here turns a security setting off.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
