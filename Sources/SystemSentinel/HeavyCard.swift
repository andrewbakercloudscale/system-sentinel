import AppKit
import SentinelCore
import SwiftUI

/// Events › Heavy processes: what ran heavy over the last 7 days, named by its script, with
/// the folder it started in and what started it, still there after it ends.
struct HeavyCard: View {
    @ObservedObject var model: Model
    @State private var showAll = false

    var body: some View {
        let all = model.heavyLog.recent
        Card(title: "Heavy processes", symbol: "flame", tint: Tab.events.color) {
            if all.isEmpty {
                Text("Nothing has kept a whole core busy or used 1 GB of memory yet. Anything that does is kept here for 7 days, with its command, folder and parent, even after it ends.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(all.prefix(showAll ? 60 : 8)) { r in row(r) }
                HStack {
                    if all.count > 8 {
                        Button(showAll ? "Show fewer" : "Show all \(min(all.count, 60))") { showAll.toggle() }.buttonStyle(.bordered).controlSize(.small)
                    }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(all.map(Self.line).joined(separator: "\n"), forType: .string)
                    } label: { Label("Copy all", systemImage: "doc.on.doc") }
                }
                Text("A whole core or more at two readings in a row, or 1 GB of memory or more. Kept 7 days.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ r: HeavyLog.Record) -> some View {
        HStack(alignment: .top, spacing: 8) {
            IconView(icon: IconCache.shared.icon(for: ProcessSample(pid: 0, uid: 501, cpu: 0, path: r.path)), size: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.title(r)).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                        .tip(r.command.isEmpty ? r.path : r.command)
                    if r.ended == nil {
                        Text("running").font(.caption.weight(.semibold)).foregroundStyle(Theme.heat(0))
                    }
                }
                Text(Self.figures(r)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                let place = [r.folder.isEmpty ? nil : r.folder, r.parent.isEmpty ? nil : "started by \(r.parent)"].compactMap { $0 }
                if !place.isEmpty {
                    Label(place.joined(separator: "  ·  "), systemImage: "folder").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(r.lastSeen.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                Text("pid \(r.pid)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            Button("Copy command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.command, forType: .string) }
            if !r.folder.isEmpty {
                Button("Reveal folder in Finder") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: (r.folder as NSString).expandingTildeInPath))
                }
            }
        }
    }

    /// "Python: exitrisk serve" for a script, the process's own name otherwise.
    static func title(_ r: HeavyLog.Record) -> String {
        let args = r.command.split(separator: " ").map(String.init)
        guard Model.isInterpreter(r.name), args.count > 1 else { return r.name }
        let what = ProcessDetail.describe(args)
        return what == "unknown" || what == (args[0] as NSString).lastPathComponent ? r.name : "\(r.name): \(what)"
    }

    static func figures(_ r: HeavyLog.Record) -> String {
        var parts = ["peak \(Fmt.cpu(r.peakCPU)) CPU", "\(ReportDocument.bytes(UInt64(r.peakKB) * 1024)) memory"]
        let span = r.lastSeen.timeIntervalSince(r.firstSeen)
        parts.append(span < 60 ? "heavy under a minute" : "heavy for \(Model.duration(span))")
        if r.ended != nil { parts.append("ended") }
        return parts.joined(separator: "  ·  ")
    }

    static func line(_ r: HeavyLog.Record) -> String {
        "\(r.lastSeen.formatted(date: .abbreviated, time: .shortened))  pid \(r.pid)  \(title(r))  \(figures(r))  folder: \(r.folder.isEmpty ? "?" : r.folder)  parent: \(r.parent.isEmpty ? "launchd" : r.parent)  command: \(r.command.isEmpty ? r.path : r.command)"
    }
}
