import AppKit
import SentinelCore
import SwiftUI

/// "Where did this come from?": the chain of processes that started one, how it gets
/// started, its command line and network, and for a virtual machine, the containers inside
/// it, busiest first. Everything is read on this Mac; nothing is sent anywhere.
@MainActor
final class TraceStore: ObservableObject {
    struct Trace {
        var chain: [ProcessOrigin.Link] = []
        var starter: ProcessOrigin.Starter = .unknown
        /// The process macOS holds responsible, when it is not in the chain (a VM's XPC
        /// service is launchd's child, but belongs to whatever asked for it).
        var responsible: [ProcessOrigin.Link] = []
        var responsibleStarter: ProcessOrigin.Starter?
        var args: [String] = []
        var folder = ""
        var vm: String?
    }

    let pid: Int32
    let sample: ProcessSample
    @Published var trace: Trace?
    @Published var network: (listening: [String], connections: Int, remotes: [String])?
    @Published var containers: [ProcessOrigin.Container]?
    @Published var dockerMissing = false
    @Published var loadingContainers = false
    @Published var restarting: Set<String> = []
    @Published var at = Date()

    private weak var model: Model?

    init(sample: ProcessSample, model: Model, now: Bool = false) {
        self.sample = sample
        self.model = model
        pid = sample.pid
        if now { loadNow() } else { load() }
    }

    func load() {
        let pid = pid, s = sample
        at = Date()
        Task.detached(priority: .userInitiated) {
            let t = Self.gather(pid, s)
            await MainActor.run { self.trace = t }
            let net = ProcessTracer.network(pid)
            await MainActor.run { self.network = net }
            if t.vm != nil { await self.loadContainers() }
        }
    }

    /// Everything at once, for `--snapshot`, which draws before any task could finish.
    func loadNow() {
        trace = Self.gather(pid, sample)
        network = ProcessTracer.network(pid)
        dockerMissing = ProcessTracer.docker == nil
        if trace?.vm != nil { containers = ProcessTracer.containers() }
    }

    nonisolated static func gather(_ pid: Int32, _ s: ProcessSample) -> Trace {
        let chain = ProcessOrigin.chain(pid, lookup: ProcessTracer.link)
        let args = ProcessDetail.arguments(pid)
        let jobs = ProcessTracer.launchJobs()
        var trace = Trace(chain: chain, starter: ProcessOrigin.starter(chain: chain, args: args, jobs: jobs),
                          args: ProcessOrigin.redact(args), folder: ProcessDetail.folder(pid))
        if let r = ProcessTracer.responsible(pid), r != pid, r > 1, !chain.contains(where: { $0.pid == r }) {
            let rc = ProcessOrigin.chain(r, lookup: ProcessTracer.link)
            trace.responsible = rc
            trace.responsibleStarter = ProcessOrigin.starter(chain: rc, args: ProcessDetail.arguments(r), jobs: jobs)
        }
        trace.vm = ProcessOrigin.vmKind(name: s.name, path: s.path, args: args, running: trace.responsible.map(\.path) + ProcessTracer.runningNames())
        // A VM's process is a macOS service on paper; what matters is who asked for it.
        if trace.vm != nil, trace.starter == .system || trace.starter == .orphan {
            trace.starter = trace.responsibleStarter ?? .app(name: trace.vm ?? "")
        }
        return trace
    }

    func loadContainers() async {
        loadingContainers = true
        let found = await Task.detached { ProcessTracer.docker == nil ? nil : ProcessTracer.containers() }.value
        dockerMissing = ProcessTracer.docker == nil
        containers = found
        loadingContainers = false
    }

    func restart(_ c: ProcessOrigin.Container) {
        restarting.insert(c.id)
        Task {
            let ok = await Task.detached { ProcessTracer.restart(container: c.name) }.value
            restarting.remove(c.id)
            model?.lastAction = ok ? "Restarted container \(c.name)" : "Could not restart \(c.name)"
            await loadContainers()
        }
    }
}

extension ProcessTracer {
    /// The process macOS counts as responsible for this one (the app behind an XPC service).
    static func responsible(_ pid: Int32) -> Int32? {
        typealias F = @convention(c) (Int32) -> Int32
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let r = unsafeBitCast(sym, to: F.self)(pid)
        return r > 0 ? r : nil
    }

    /// Paths of everything running, for telling which app a VM belongs to.
    static func runningNames() -> [String] {
        var pids = [Int32](repeating: 0, count: 4096)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard n > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(n)).compactMap { p in
            proc_pidpath(p, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
        }
    }
}

@MainActor
enum TraceWindow {
    private static var windows: [Int32: NSWindow] = [:]

    static func show(_ model: Model, _ s: ProcessSample) {
        if let w = windows[s.pid] {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let tips = TipCenter()
        let view = TraceView(model: model, store: TraceStore(sample: s, model: model)).tipsAndConfirmations(tips, surface: "trace-\(s.pid)")
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = "Where \(s.displayName) came from"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 620, height: 680))
        w.center()
        w.dropContentOnClose { windows[s.pid] = nil }
        windows[s.pid] = w
        NSApp.activate(ignoringOtherApps: true)
        keepOnScreen(w)
        w.makeKeyAndOrderFront(nil)
    }
}

private let traceTint = Tab.processes.color

struct TraceView: View {
    @ObservedObject var model: Model
    @StateObject var store: TraceStore

    var body: some View {
        let s = model.sample(pid: store.pid) ?? store.sample
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header(s)
                if let t = store.trace {
                    summary(t, s)
                    if t.vm != nil { vmCard(t) }
                    startedCard(t)
                    chainCard(t)
                    commandCard(t)
                    networkCard
                } else {
                    HStack { ProgressView().controlSize(.small); Text("Tracing…") }.padding()
                }
                Text("Read from this Mac only; nothing is sent anywhere. Arguments that look like passwords or tokens are hidden.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .frame(minWidth: 520, minHeight: 420)
    }

    private func header(_ s: ProcessSample) -> some View {
        HStack(spacing: 12) {
            IconView(icon: IconCache.shared.icon(for: s), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.trace?.vm.map { "\($0)'s Linux VM" } ?? s.displayName).font(.title3.weight(.bold))
                if store.trace?.vm != nil { Text(s.displayName).font(.callout).foregroundStyle(.secondary) }
                Text("pid \(s.pid)  ·  \(Fmt.cpu(s.cpu)) CPU now  ·  \(Fmt.memory(s.rssKB))\(model.started(s).map { "  ·  " + $0 } ?? "")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { store.load() } label: { Label("Again", systemImage: "arrow.clockwise") }
                .tip("Trace it again")
        }
    }

    /// The answer in one go, before the detail.
    private func summary(_ t: TraceStore.Trace, _ s: ProcessSample) -> some View {
        var parts: [String] = []
        switch t.starter {
        case .launchJob(let label, _): parts.append("A background job (\(label)) that launchd keeps running.")
        case .terminal(let app): parts.append("Started from a command line in \(app).")
        case .app(let name): parts.append("Started by \(name).")
        case .system: parts.append("Part of macOS.")
        case .orphan: parts.append("Left running after whatever started it quit.")
        case .unknown: break
        }
        if let d = t.chain.first?.started { parts.append("Running for \(Self.since(d).dropFirst(", running ".count)).") }
        if t.vm != nil, let top = store.containers?.first, top.cpu >= 20 {
            parts.append("The load comes from the container \(top.name) at \(Self.percent(top.cpu)).")
        } else if t.vm != nil, store.containers != nil {
            parts.append("No container is busy right now.")
        }
        return Text(parts.joined(separator: " ")).font(.body.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(traceTint.opacity(0.12)))
    }

    // MARK: Inside a VM

    private func vmCard(_ t: TraceStore.Trace) -> some View {
        Card(title: "Inside the \(t.vm ?? "virtual machine") VM", symbol: "shippingbox.fill", tint: Color(hex: "#0891b2"),
             trailing: AnyView(Group {
                 if store.loadingContainers { ProgressView().controlSize(.small) }
                 else { Button { Task { await store.loadContainers() } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).tip("Measure the containers again") }
             })) {
            Text("This process is a Linux virtual machine. Its CPU is whatever runs inside it, so the busy container is the real culprit.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if store.dockerMissing {
                Text("The docker command is not installed here, so the containers cannot be listed.").font(.callout).foregroundStyle(.secondary)
            } else if let cs = store.containers {
                if cs.isEmpty {
                    Text("No containers running.").font(.callout).foregroundStyle(.secondary)
                } else {
                    if let top = cs.first, top.cpu >= 20 {
                        Label("\(top.name) is the busy one: \(Self.percent(top.cpu)) CPU" + (top.project.isEmpty ? "" : ", from the \(top.project) project") + ".",
                              systemImage: "flame.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(Theme.heat(top.cpu))
                    }
                    let busy = cs.filter { $0.cpu >= 1 }
                    let idle = cs.filter { $0.cpu < 1 }
                    ForEach(busy) { c in containerRow(c) }
                    if !idle.isEmpty {
                        DisclosureGroup(busy.isEmpty ? "\(idle.count) containers, all idle" : "\(idle.count) idle container\(idle.count == 1 ? "" : "s")") {
                            ForEach(idle) { c in containerRow(c) }
                        }
                        .font(.callout)
                    }
                }
            } else if !store.loadingContainers {
                Text("Docker did not answer; the VM may be starting or stopping.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func containerRow(_ c: ProcessOrigin.Container) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(Self.percent(c.cpu)).font(.callout.weight(.bold)).monospacedDigit().foregroundStyle(Theme.heat(c.cpu))
                .frame(width: 58, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.name).font(.callout.weight(.semibold))
                Text([c.image, c.memory, c.status].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .font(.caption).foregroundStyle(.secondary)
                if !c.project.isEmpty {
                    Text("compose project \(c.project)" + (c.folder.isEmpty ? "" : " in \(c.folder)")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if store.restarting.contains(c.id) { BusyButton(title: "Restarting…") }
            else {
                Button("Restart") {
                    Confirm.ask("Restart \(c.name)?", "Stops the container and starts it again. Whatever it was doing is cut off; its data volumes stay.",
                                symbol: "arrow.clockwise.circle.fill", tint: Color(hex: "#0891b2"),
                                button: "Restart", surface: "trace-\(store.pid)") { store.restart(c) }
                }
            }
        }
        .padding(.vertical, 2)
    }

    static func percent(_ v: Double) -> String { v >= 10 ? "\(Int(v.rounded()))%" : String(format: "%.1f%%", v) }

    // MARK: How it started

    private func startedCard(_ t: TraceStore.Trace) -> some View {
        Card(title: "How it started", symbol: "arrow.triangle.branch", tint: traceTint) {
            Text(ProcessOrigin.describe(t.starter)).font(.callout).fixedSize(horizontal: false, vertical: true)
            if case .launchJob(_, let plist) = t.starter {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: plist)]) } label: {
                    Label("Show its file in the Finder", systemImage: "folder")
                }
            }
            if let first = t.responsible.first {
                Divider()
                Text("macOS counts it as part of **\(first.name)** (pid \(first.pid))\(Self.since(first.started)).")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if let rs = t.responsibleStarter, ProcessOrigin.describe(rs) != ProcessOrigin.describe(t.starter) { Text(ProcessOrigin.describe(rs)).font(.callout).foregroundStyle(.secondary) }
                chainList(t.responsible)
            }
        }
    }

    private func chainCard(_ t: TraceStore.Trace) -> some View {
        Card(title: "Started by", symbol: "arrow.turn.left.up", tint: traceTint) {
            chainList(t.chain)
        }
    }

    private func chainList(_ chain: [ProcessOrigin.Link]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(chain.enumerated()), id: \.offset) { i, l in
                HStack(spacing: 6) {
                    Image(systemName: i == 0 ? "circle.fill" : "arrow.turn.left.up").font(.caption).foregroundStyle(i == 0 ? Theme.heat(100) : .secondary)
                        .frame(width: 14)
                    Text(l.name).font(.callout.weight(i == 0 ? .bold : .regular))
                    Text("pid \(l.pid)\(Self.since(l.started))").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.leading, CGFloat(min(i, 6)) * 12)
                .tip(l.path.isEmpty ? l.name : l.path)
            }
        }
    }

    static func since(_ d: Date?) -> String {
        guard let d else { return "" }
        let ago = Date().timeIntervalSince(d)
        let age = ago >= 86_400 ? "\(Int(ago / 86_400))d \(Int(ago.truncatingRemainder(dividingBy: 86_400) / 3600))h" : Model.duration(ago)
        return ", running \(age)"
    }

    // MARK: What it is doing

    private func commandCard(_ t: TraceStore.Trace) -> some View {
        Card(title: "Command line", symbol: "terminal.fill", tint: traceTint) {
            if t.args.isEmpty {
                Text("Not readable: it runs as another user (often root).").font(.callout).foregroundStyle(.secondary)
            } else {
                Text(t.args.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " "))
                    .font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if !t.folder.isEmpty {
                Label("Runs in \((t.folder as NSString).abbreviatingWithTildeInPath)", systemImage: "folder").font(.callout)
            }
            if let exe = t.chain.first?.path, !exe.isEmpty, t.args.first != exe {
                Text(exe).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var networkCard: some View {
        Card(title: "Network", symbol: "network", tint: Tab.network.color) {
            if let n = store.network {
                if n.listening.isEmpty && n.connections == 0 {
                    Text("No network connections.").font(.callout)
                } else {
                    if !n.listening.isEmpty { Text("Listening on port\(n.listening.count == 1 ? "" : "s") \(n.listening.joined(separator: ", ")).").font(.callout) }
                    if n.connections > 0 {
                        Text("\(n.connections) open connection\(n.connections == 1 ? "" : "s")" + (n.remotes.isEmpty ? "." : ", mostly to \(n.remotes.joined(separator: ", ")).")).font(.callout)
                    }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Looking…").font(.callout) }
            }
        }
    }
}
