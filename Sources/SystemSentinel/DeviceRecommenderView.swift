import SentinelCore
import SwiftUI

extension Model {
    /// What this Mac has done over the kept history, up to 30 days, from the stores the other
    /// pages already keep: CPU and graphics per hour, memory per minute, disk use.
    func deviceWorkload(at now: Date = Date()) -> DeviceAdvisor.Workload {
        let hours = min(retentionDays, 30) * 24
        let usage = sentinel.dailyUsage
        // Only hours with at least ten minutes sampled: an hour the app was quit for is not idle.
        let coverage = usage.coverageHourly(at: now, hours: hours)
        let cpu = zip(usage.totalHourly(at: now, hours: hours), coverage).filter { $0.1 >= 600 }.map { $0.0 / 100 }
        let sampledDays = coverage.reduce(0, +) / 86_400

        let since = Int(now.timeIntervalSince1970) - hours * 3600
        let mem = memoryHistory.points.filter { $0.t >= since }
        // Memory in use, not counting swap: macOS fills RAM and swaps a little by design, and
        // whether that hurt shows in the pressure readings instead.
        let need = mem.map { Double($0.used) }
        let pressured = mem.filter { $0.pressure >= MemoryStatus.Pressure.warning.rawValue }.count

        // Graphics: hours with ten minutes of readings, as for CPU.
        let gUse = gpuUsage
        let gCov = gUse.coverageHourly(at: now, hours: hours)
        let gpu = zip(gUse.hourly(for: DailyUsage.gpuBusyKey, at: now, hours: hours), gCov).filter { $0.1 >= 600 }.map(\.0)
        let gpuHours = gCov.reduce(0, +) / 3600
        // Under an hour stored yet (the first day after updating): the last hour in memory.
        let recentGPU = gpuHistory.map(\.busy)
        let gpuFigures: (Double, Double, Double)? = !gpu.isEmpty
            ? (DeviceAdvisor.percentile(gpu, 0.5), DeviceAdvisor.percentile(gpu, 0.95),
               gUse.peak(for: DailyUsage.gpuBusyKey, at: now, hours: hours) ?? gpu.max() ?? 0)
            : recentGPU.isEmpty ? nil
            : (DeviceAdvisor.percentile(recentGPU, 0.5), recentGPU.reduce(0, +) / Double(recentGPU.count), recentGPU.max() ?? 0)

        // Who uses this Mac, from three views of each app's share of the work: CPU time (half
        // the weight), memory held over time (a third) and graphics time (the rest). Office,
        // chat and browsers do little CPU work but hold memory all day.
        func shares(_ pairs: [(String, Double)]) -> [String: Double] {
            let t = pairs.reduce(0) { $0 + $1.1 }
            guard t > 0 else { return [:] }
            return pairs.reduce(into: [:]) { $0[$1.0, default: 0] += $1.1 / t }
        }
        let rows = usage.summaries(at: now, hours: hours, group: Model.appKey, name: Model.appName)
        let cpuShare = shares(rows.prefix(60).map { ($0.name, $0.coreSeconds) })
        var held: [String: Double] = [:]
        for p in mem { for a in p.apps { held[a.name, default: 0] += Double(a.bytes) } }
        let memShare = shares(held.map { ($0.key, $0.value) })
        let gpuRows = gUse.summaries(at: now, hours: hours, group: Model.appKey, name: Model.appName)
            .filter { $0.key != DailyUsage.gpuBusyKey && $0.name != DailyUsage.gpuBusyKey }
        let gpuShare = shares(gpuRows.prefix(30).map { ($0.name, $0.coreSeconds) })
        let weights = gpuShare.isEmpty ? (0.6, 0.4, 0.0) : (0.5, 0.3, 0.2)
        var combined: [String: Double] = [:]
        for (k, v) in cpuShare { combined[k, default: 0] += v * weights.0 }
        for (k, v) in memShare { combined[k, default: 0] += v * weights.1 }
        for (k, v) in gpuShare { combined[k, default: 0] += v * weights.2 }
        let profiles = DeviceAdvisor.profiles(in: combined.map { (name: $0.key, share: $0.value) })

        let disk = storage.disk
        let diskPoints = storage.history.since(now.addingTimeInterval(-30 * 86_400))
        let diskDays = diskPoints.first.map { Double(Int(now.timeIntervalSince1970) - $0.t) / 86_400 } ?? 0
        let kinds: [StorageAnalysis.Kind] = [.installers, .oldDownloads, .oldNodeModules, .unusedApps, .oldMovies]
        let clutter = kinds.flatMap { StorageAnalysis.items($0, in: storage.found, at: now) }.reduce(UInt64(0)) { $0 + $1.bytes }
            + (storage.caches ?? []).reduce(UInt64(0)) { $0 + $1.bytes }
        return DeviceAdvisor.Workload(
            days: sampledDays, cores: Int(cores), memory: ProcessInfo.processInfo.physicalMemory,
            disk: disk?.total ?? 0, diskUsed: disk.map { $0.total - min($0.available, $0.total) } ?? 0,
            diskGrowthPerDay: StorageAnalysis.growthPerDay(diskPoints),
            cpuTypical: DeviceAdvisor.percentile(cpu, 0.5), cpuBusy: DeviceAdvisor.percentile(cpu, 0.95), cpuPeak: cpu.max() ?? 0,
            memoryNeed: UInt64(DeviceAdvisor.percentile(need, 0.95)), memoryPeak: UInt64(need.max() ?? 0),
            pressureShare: mem.isEmpty ? 0 : Double(pressured) / Double(mem.count),
            gpuTypical: gpuFigures?.0, gpuBusy: gpuFigures?.1, gpuPeak: gpuFigures?.2,
            gpuHours: gpu.isEmpty ? (recentGPU.isEmpty ? 0 : 1) : gpuHours, profiles: profiles,
            diskDays: diskDays, diskClutter: clutter)
    }

    /// The built-in screen's diagonal in inches, rounded. nil on a desktop Mac or with the lid shut.
    static var builtInScreenInches: Int? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return nil }
        for id in ids.prefix(Int(n)) where CGDisplayIsBuiltin(id) != 0 {
            let mm = CGDisplayScreenSize(id)
            let inches = (mm.width * mm.width + mm.height * mm.height).squareRoot() / 25.4
            return inches > 5 ? Int(inches.rounded()) : nil
        }
        return nil
    }

    /// "Apple M5" from the CPU's brand string.
    static var chipName: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let s = String(cString: buf)
        return s.isEmpty ? "This Mac" : s
    }
}

/// Overview › Next Mac: the MacBook that suits what this Mac has been doing, in a Budget and
/// a Gold Plated version, and whether this one is short of memory or disk today.
struct DeviceRecommenderView: View {
    @ObservedObject var model: Model
    /// Worked out once when the page opens: a month of minutes is too much to sort every tick.
    @State private var workload: DeviceAdvisor.Workload?
    /// "same" (this Mac's screen size), "small" (13 or 14-inch) or "large" (15 or 16-inch).
    @AppStorage("nextMacSize") private var size = "same"

    private var screen: Int? { Model.builtInScreenInches }
    private var large: Bool {
        switch size {
        case "small": return false
        case "large": return true
        default: return (screen ?? 14) >= 15
        }
    }
    private var sizeOptions: [String] {
        [screen.map { "Same as this Mac (\($0)-inch)" } ?? "Same size", "13 or 14-inch", "15 or 16-inch"]
    }
    private var sizeBinding: Binding<String> {
        Binding(get: { size == "small" ? sizeOptions[1] : size == "large" ? sizeOptions[2] : sizeOptions[0] },
                set: { size = $0 == sizeOptions[1] ? "small" : $0 == sizeOptions[2] ? "large" : "same" })
    }

    static let gold = Color(light: "#b45309", dark: "#fbbf24")
    static let budget = Color(light: "#15803d", dark: "#4ade80")

    var body: some View {
        VStack(spacing: 10) {
            // Snapshots render before onAppear runs, so work it out here the first time.
            if let w = workload ?? (Model.snapshotDir != nil ? model.deviceWorkload() : nil) {
                if let a = DeviceAdvisor.advise(w, large: large) {
                    ThisMacCard(w: w, v: a.verdict)
                    HStack(spacing: 8) {
                        Text("Screen size").font(.callout.weight(.semibold))
                        ChipPicker(options: sizeOptions, selection: sizeBinding, color: Self.gold)
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        PickCard(title: "Recommended", symbol: "checkmark.seal.fill", tint: Self.budget,
                                 lead: "The least that fits this workload", pick: a.budget)
                        PickCard(title: "Gold Plated", symbol: "crown.fill", tint: Self.gold,
                                 lead: "Room to grow for four or five years", pick: a.gold)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Card(title: "Device Recommender", symbol: "laptopcomputer", tint: Theme.trends) {
                        Text(String(format: "Needs at least %.0f days of history to recommend a Mac; it has %.1f so far. Leave System Sentinel running and check back.",
                                    DeviceAdvisor.minimumDays, w.days))
                            .font(.callout)
                    }
                }
                Text("Based on the last \(Int(min(w.days, 30).rounded())) days this Mac was in use (Settings › History keeps up to 28). Prices are Apple's US list prices before tax, \(DeviceAdvisor.lineUpDate); memory and SSD upgrades are estimated from Apple's usual steps. Memory and SSD cannot be added to a MacBook later, so order what it will need.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .onAppear { workload = model.deviceWorkload() }
    }
}

private struct ThisMacCard: View {
    let w: DeviceAdvisor.Workload
    let v: DeviceAdvisor.Verdict

    var body: some View {
        Card(title: "This Mac's workload", symbol: "laptopcomputer", tint: Theme.trends,
             trailing: AnyView(Text(String(format: "%@ · %d cores · %@ · %@", Model.chipName, w.cores, gb(w.memory), gb(w.disk)))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary))) {
            row("cpu.fill", "Processor", v.cpu, v.cpuText)
            row("memorychip.fill", "Memory", v.memory, v.memoryText)
            row("internaldrive.fill", "Disk", v.disk, v.diskText)
            if let t = v.gpuText { row("square.stack.3d.up.fill", "Graphics", v.gpu, t) }
            if let top = w.profiles.first {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: top.profile.symbol).foregroundStyle(Theme.trends).frame(width: 18)
                    Text("User type").font(.callout.weight(.semibold)).frame(width: 86, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(top.profile.rawValue).font(.title3.weight(.bold))
                        Text(top.profile.needs).font(.callout).fixedSize(horizontal: false, vertical: true)
                        FlowLayout(spacing: 6) {
                            ForEach(w.profiles, id: \.profile) { p in
                                Pill(text: "\(p.profile.rawValue) \(Int((p.share * 100).rounded()))%: \(p.apps.joined(separator: ", "))",
                                     symbol: p.profile.symbol, color: p.profile == top.profile ? Theme.trends : .secondary)
                            }
                        }
                        Text("Share of the work: CPU time, memory held and graphics time of each app, sorted by what it is used for.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ tone: DeviceAdvisor.Verdict.Tone, _ text: String) -> some View {
        let color = tone == .good ? Color(hex: "#16a34a") : tone == .tight ? Color(hex: "#d97706") : Color(hex: "#dc2626")
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            Text(title).font(.callout.weight(.semibold)).frame(width: 86, alignment: .leading)
            Text(metrics: text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func gb(_ b: UInt64) -> String {
        let g = Double(b) / 1_073_741_824
        return g >= 1000 ? String(format: "%.0f TB", (g / 1024).rounded()) : String(format: "%.0f GB", g)
    }
}

private struct PickCard: View {
    let title: String
    let symbol: String
    let tint: Color
    let lead: String
    let pick: DeviceAdvisor.Pick

    var body: some View {
        Card(title: title, symbol: symbol, tint: tint, fill: true) {
            Text(lead).font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(pick.model.name).font(.title3.weight(.bold))
                Text("\(pick.model.chip) chip · \(pick.memoryGB) GB memory · \(size(pick.storageGB)) SSD")
                    .font(.callout.weight(.semibold)).foregroundStyle(tint)
                Text("About $\(pick.price.formatted())").font(.title2.weight(.heavy)).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(pick.reasons, id: \.self) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(tint)
                        Text(metrics: r).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func size(_ gb: Int) -> String { gb >= 1024 ? "\(gb / 1024) TB" : "\(gb) GB" }
}
