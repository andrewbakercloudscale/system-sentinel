import SentinelCore
import SwiftUI

/// Top of the Processes tab: the last 5 minutes added up by family, and the CPU no row
/// accounts for. The list below ranks single processes, which hides many small ones of one
/// kind and processes too short-lived to be sampled; this is where those show up.
struct WhySlowCard: View {
    @ObservedObject var model: Model
    /// Closed by default: one line with the headline, opened when wanted.
    @AppStorage("whySlow.open.v2") private var open = false

    var body: some View {
        let r = model.memo.value("whySlow", stamp: model.sampleGeneration) { model.recentLoad.report(cores: Int(CPUScale.cores)) }
        let swap = model.memo.value("whySlowSwap-\(Int(r.span))", stamp: model.sampleGeneration) {
            SwapActivity.of(model.memoryHistory.since(Date().addingTimeInterval(-max(r.span, 60))))
        }
        // Green normal, amber a bit slow, red slow: the worse of the CPU and swapping.
        let level = max(r.busy == nil ? .normal : r.level, swap?.level ?? .normal)
        let hot = level == .slow
        let tint = level == .slow ? Theme.heat(100) : level == .someWhatSlow ? Theme.heat(20) : Theme.heat(0)
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.caption.weight(.bold))
                    Image(systemName: hot ? "tortoise.fill" : level == .someWhatSlow ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent")
                    Text("WHY IS IT SLOW? LAST \(max(Int((r.span / 60).rounded()), 1)) MIN").sectionLabel()
                    Spacer()
                    Text(headline(r, swap: swap)).font(.callout.weight(.semibold))
                }
                .foregroundStyle(tint).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip("What used the CPU over the last few minutes, added up by kind, including processes too short-lived for the list")
            if open {
                // Swap first when it is the bigger cause: that is what the Mac is waiting on.
                let swapFirst = swap.map { showsSwap($0) && $0.level > .normal && (r.busy == nil || $0.level >= r.level) } ?? false
                if let swap, swapFirst {
                    swapping(swap, tint: tint)
                }
                let top = Array(r.families.prefix(6))
                let peak = max(top.first?.cpu ?? 1, r.unseen ?? 0, 1)
                ForEach(top) { f in
                    row(f.name, cpu: f.cpu, peak: peak, tint: tint,
                        detail: detail(f), note: explainer(f), pids: f.pids)
                }
                if let u = r.unseen, u >= 10 {
                    row("Not in any row: kernel and short-lived processes", cpu: u, peak: peak, tint: tint,
                        detail: r.system.map { "\(Fmt.cpu($0)) of the Mac was kernel (system) time" } ?? "",
                        note: "Work the process list cannot show: the kernel, and programs that start and finish between two samples (scripts, status bars, hooks). High system time also comes from heavy disk or network work, or many processes starting at once.")
                }
                if r.started > 0 {
                    starts(r, tint: tint)
                }
                if let swap, showsSwap(swap), !swapFirst {
                    swapping(swap, tint: tint)
                }
                if indexingBusy(r) {
                    indexing(tint: tint)
                }
                if r.families.isEmpty && (r.unseen ?? 0) < 10 && !(swap.map(showsSwap) ?? false) {
                    Text("Nothing has been busy. If the Mac still feels slow, look at Memory (swap) and Energy (heat).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(level == .normal ? 0.3 : 0.45), lineWidth: hot ? 1.5 : 1))
    }

    /// Many processes starting is load no row shows: every start costs the kernel a fork,
    /// a code signature check and loading libraries, and a loop of `sleep` or `ps` in a
    /// dozen terminals adds up to whole cores.
    private func starts(_ r: RecentLoad.Report, tint: Color) -> some View {
        let rate = r.startsPerSecond
        let busy = rate >= 10
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: busy ? "exclamationmark.triangle.fill" : "arrow.triangle.branch")
                    .foregroundStyle(busy ? tint : .secondary)
                Text("\(r.started) processes started in \(period(r.span)), \(rate >= 1 ? "\(Int(rate.rounded())) a second" : "under 1 a second")")
                    .font(.callout.weight(.semibold))
            }
            .tip("Counted from process ids, which macOS hands out in order, so ones that started and finished between two samples count too.")
            if !r.startedBy.isEmpty {
                starters(r)
            }
            if busy {
                Text("Enough to keep the kernel busy. Close the scripts and panels you do not need.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .tip("That many starts keeps the kernel busy on its own. Usually scripts polling in a loop: status bars, terminal panels, file watchers or a build or test run.")
            }
        }
    }

    /// Top 10 starters. A sample every 5 seconds catches only some of the new processes, so
    /// each one's rate is its share of those caught, times the real rate from the pid count.
    private func starters(_ r: RecentLoad.Report) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow {
                Text("Top starters")
                Text("Share").gridColumnAlignment(.trailing)
                Text("About").gridColumnAlignment(.trailing)
                Text("Caught").gridColumnAlignment(.trailing)
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(r.startedBy) { s in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(home(s.name)).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if !s.detail.isEmpty && s.detail != s.name {
                            Text(home(s.detail)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(Int((s.share * 100).rounded()))%").font(.caption.monospacedDigit())
                    Text(perSecond(s.share * r.startsPerSecond)).font(.caption.monospacedDigit())
                    Text("\(s.caught)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .help(home(s.detail))
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        .tip("Who started the new processes. Samples a few seconds apart catch only some of them (Caught); Share is each one's part of those, and About is that share of the real rate. Hover a row for its full command.")
    }

    /// Paths under the home folder as ~/…: shorter, and no user name in a screenshot.
    private func home(_ s: String) -> String {
        s.replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
    }

    private func perSecond(_ v: Double) -> String {
        v >= 1 ? "\(Int(v.rounded()))/s" : v >= 0.1 ? String(format: "%.1f/s", v) : "<0.1/s"
    }

    /// "40 seconds" just after launch, "5 minutes" once the window is full.
    private func period(_ span: TimeInterval) -> String {
        span < 90 ? "\(max(Int(span.rounded()), 1)) seconds" : "\(Int((span / 60).rounded())) minutes"
    }

    private func headline(_ r: RecentLoad.Report, swap: SwapActivity?) -> String {
        guard let b = r.busy else { return "measuring…" }
        var s = "Mac \(Fmt.cpu(b)) busy"
        if let sys = r.system, sys >= 0.1 * r.capacity { s += ", \(Fmt.cpu(sys)) kernel" }
        if r.startsPerSecond >= 10 { s += ", \(Int(r.startsPerSecond.rounded())) new processes a second" }
        if let swap, swap.grew >= SwapActivity.jump { s += ", swap up \(ReportDocument.bytes(swap.grew))" }
        if let swap, swap.rate >= 5_000_000 { s += ", swapping \(IORow.rate(swap.rate))" }
        return s
    }

    private func showsSwap(_ swap: SwapActivity) -> Bool {
        swap.rate >= 1_000_000 || swap.pressure >= 1 || swap.grew >= 256 << 20 || model.readingBack.contains { $0.rate >= 1_000_000 }
    }

    /// Memory written out to disk and read back: each page read back stalls whoever needed
    /// it, so this is slow the CPU rows cannot show. Swap usually jumps (an app grows, macOS
    /// writes gigabytes out at once) rather than the Mac running out. macOS keeps no swap
    /// count per process; page-ins (which include file reads) and what is out of RAM are the
    /// closest per app, so those apps are listed, each with a Quit button.
    private func swapping(_ swap: SwapActivity, tint: Color) -> some View {
        let heavy = swap.level > .normal
        let pressure = swap.pressure >= 2 ? ", memory pressure critical" : swap.pressure == 1 ? ", memory pressure high" : ""
        let title = swap.grew >= 256 << 20
            ? "Swap jumped \(ReportDocument.bytes(swap.grew)) to \(ReportDocument.bytes(swap.used))\(pressure)"
            : "Swapping \(IORow.rate(swap.rate)) to and from disk\(pressure)"
        let apps = swapApps()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: heavy ? "exclamationmark.triangle.fill" : "memorychip")
                    .foregroundStyle(heavy ? tint : .secondary)
                Text(title).font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                if swap.grew >= 256 << 20, swap.rate >= 1_000_000 {
                    Text(IORow.rate(swap.rate)).font(.callout.monospacedDigit().weight(.semibold))
                        .tip("Swap traffic in and out, averaged over these minutes")
                }
            }
            if !apps.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Most likely causes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(apps, id: \.app.id) { e in
                        swapAppRow(e.app, back: e.back)
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
            if heavy {
                Text("Everything waits on the disk. Quit the app with the most out of RAM.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .tip("Apps want more memory than the Mac has, so macOS writes it to disk and reads it back. Quit the app with the most out of RAM, or close tabs and windows you do not need.")
            }
        }
        .tip("Swap for the whole Mac over these minutes. macOS does not count swap per app, so the apps listed are the ones reading pages back from disk (files included) and holding the most outside RAM (compressed or in swap).")
    }

    /// Up to 4 apps reading memory back or holding at least 512 MB outside RAM, the
    /// readers first since they are the ones stalling now.
    private func swapApps() -> [(app: Model.MemoryApp, back: Double)] {
        var back: [String: Double] = [:]
        for r in model.readingBack { back[r.name, default: 0] += r.rate }
        let reading: Double = 500_000
        let away: UInt64 = 512 << 20
        var list: [(app: Model.MemoryApp, back: Double)] = []
        for a in model.memoryApps {
            let b = back[a.name] ?? 0
            if b >= reading || a.outOfRAM >= away { list.append((app: a, back: b)) }
        }
        list.sort { x, y in
            let xr = x.back >= reading, yr = y.back >= reading
            return xr != yr ? xr : x.app.outOfRAM > y.app.outOfRAM
        }
        return Array(list.prefix(4))
    }

    private func swapAppRow(_ a: Model.MemoryApp, back: Double) -> some View {
        let canQuit = !Model.isVM(a.key) && a.sample.pid != getpid() && Safety.canKillManually(a.sample)
        let what = [a.outOfRAM >= 64 << 20 ? "\(ReportDocument.bytes(a.outOfRAM)) out of RAM" : nil,
                    back >= 500_000 ? "reading back \(IORow.rate(back))" : nil,
                    "\(ReportDocument.bytes(a.bytes)) in all"].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(a.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(what).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if canQuit {
                Button { model.confirmAndPerform(.quit(pids: a.pids, name: a.name)) } label: {
                    Label("Quit", systemImage: "xmark.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Theme.heat(100).gradient))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).fixedSize()
                .tip("Ask \(a.name) to quit, so it can save first, and give its memory back. You are asked first.")
            } else {
                Text(Model.isVM(a.key) ? "quit it in its app" : "part of macOS").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
        }
    }

    /// Spotlight (and Photos and Siri) indexing among the load: a family using a twentieth of
    /// a core or more, or starting two or more workers a second.
    private func indexingBusy(_ r: RecentLoad.Report) -> Bool {
        let cpu = r.families.first { $0.name == LoadFamily.indexing }?.cpu ?? 0
        let starts = r.startedBy.first { $0.name == LoadFamily.indexing }.map { $0.share * r.startsPerSecond } ?? 0
        return cpu >= 5 || starts >= 2
    }

    /// What Spotlight is re-reading, and how to stop it: macOS does not say which files it
    /// indexes, but it indexes every file that changes, so the folders changing most are it.
    private func indexing(tint: Color) -> some View {
        let folders = model.folderChurn.top()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Spotlight is indexing").font(.callout.weight(.semibold))
                Spacer()
                Button {
                    NSWorkspace.shared.open(URL(string: ProcessFixes.spotlight)!)
                } label: {
                    Label("Spotlight settings", systemImage: "gearshape")
                }
                .controlSize(.small)
                .tip("Opens Spotlight in System Settings: Search Privacy (or Spotlight Privacy) at the bottom keeps folders out of the index")
            }
            if folders.isEmpty {
                Text("Catching up after an update or a big copy. It settles by itself within hours.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .tip("No folder in your home folder is changing much, so it is most likely catching up after a macOS update, a new disk or a big copy. Leaving the Mac awake on the charger lets it finish sooner.")
            } else {
                Text("Spotlight re-reads every file that changes. These folders changed most in the last few minutes:")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
                    ForEach(folders) { f in
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(home(f.path)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                Text(f.generated ? "Written by a build or package tool: never worth searching" : "Your files")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(f.changes) changes").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)])
                            } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless)
                            .tip("Show in Finder, to drag it into Spotlight's privacy list")
                        }
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                Text("To calm it, add the folders you never search to Spotlight's Search Privacy.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .tip("Open Spotlight settings, then Search Privacy, and drag in the folders you never search from Finder. Build output and packages are the usual ones. A folder named with .noindex at the end (out.noindex) is skipped too.")
            }
        }
    }

    /// What the row is, in a line: the family's own note, else the process guide's entry.
    private func explainer(_ f: RecentLoad.Family) -> String? {
        if let n = f.note { return n }
        guard let g = ProcessGuide.note(for: f.examples.first ?? f.name) ?? ProcessGuide.note(for: f.name) else { return nil }
        return "\(g.headline): \(g.detail)"
    }

    private func detail(_ f: RecentLoad.Family) -> String {
        // The name again ("log" under "log") says nothing: leave it out.
        let who = f.examples == [f.name] ? "" : f.examples.joined(separator: ", ")
        let n = f.processes > 1 ? "\(f.processes) processes" : ""
        return [n, who].filter { !$0.isEmpty }.joined(separator: ": ")
    }

    private func row(_ name: String, cpu: Double, peak: Double, tint: Color, detail: String, note: String?, pids: [Int32] = []) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(name).font(.callout.weight(.semibold)).lineLimit(1)
                if note != nil {
                    Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !pids.isEmpty { GroupKillMenu(model: model, pids: pids, label: name) }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule().fill(Theme.heat(min(cpu / peak * 100, 100))).frame(width: g.size.width * min(cpu / peak, 1))
                    }
                }
                .frame(width: 90, height: 6)
                Text(Fmt.cpu(cpu)).font(.callout.monospacedDigit().weight(.semibold)).frame(width: 56, alignment: .trailing)
            }
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
        }
        // The explanation is on hover (the ⓘ marks it): a paragraph under every row made the
        // card a wall of text.
        .tip(note ?? name)
    }
}
