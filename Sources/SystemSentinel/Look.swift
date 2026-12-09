import AppKit
import SwiftUI

/// How System Sentinel looks: follow the Mac, always light, always dark, or Dazzle, a dark
/// look with glowing, colour-cycling cards and a moving backdrop. Settings, Appearance.
enum Look: String, CaseIterable, Identifiable {
    case system, light, dark, dazzle
    var id: String { rawValue }

    static let key = "appearance"

    var title: String {
        switch self {
        case .system: "Match the Mac"
        case .light: "Light"
        case .dark: "Dark"
        case .dazzle: "Dazzle ✨"
        }
    }

    static var current: Look { Look(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }

    /// Sets every window's appearance: the panel, the window, About and Permissions.
    @MainActor static func apply(_ look: Look = current) {
        switch look {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark, .dazzle: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// The colours Dazzle cycles through.
    static let neon: [Color] = ["#ff2bd6", "#8b5cf6", "#22d3ee", "#34d399", "#facc15", "#fb7185", "#ff2bd6"].map { Color(hex: $0) }
}

/// Dazzle's backdrop: a slowly drifting aurora of neon colour behind the panel, with a few
/// twinkling sparkles. 15 frames a second at most, and only while Dazzle is on.
struct DazzleBackdrop: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#0b0618")))
                let blobs: [(Color, Double, Double)] = [(Look.neon[0], 0.11, 0), (Look.neon[1], 0.07, 2), (Look.neon[2], 0.09, 4), (Look.neon[3], 0.05, 1)]
                for (c, speed, phase) in blobs {
                    let x = size.width * (0.5 + 0.42 * sin(t * speed + phase))
                    let y = size.height * (0.5 + 0.42 * cos(t * speed * 1.3 + phase))
                    let r = max(size.width, size.height) * 0.55
                    g.fill(Path(ellipseIn: CGRect(x: x - r / 2, y: y - r / 2, width: r, height: r)),
                           with: .radialGradient(Gradient(colors: [c.opacity(0.45), c.opacity(0)]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r / 2))
                }
                // Sparkles: fixed spots that fade in and out at their own pace.
                for i in 0..<28 {
                    let fx = Double((i * 7919) % 997) / 997, fy = Double((i * 104_729) % 991) / 991
                    let a = max(0, sin(t * (0.8 + Double(i % 5) * 0.3) + Double(i)))
                    let p = CGPoint(x: fx * size.width, y: fy * size.height)
                    let s = 1.5 + 2.5 * a
                    g.fill(Path(ellipseIn: CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)), with: .color(.white.opacity(0.75 * a)))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// A colour-cycling glowing rim, for cards and the selected tab in Dazzle.
struct DazzleRim: View {
    var cornerRadius: CGFloat = 12
    var width: CGFloat = 2

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15)) { ctx in
            let angle = Angle.degrees(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8 * 360)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(AngularGradient(colors: Look.neon, center: .center, angle: angle), lineWidth: width)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// Dazzle's rainbow text, for headings.
    @ViewBuilder func dazzleText(_ on: Bool) -> some View {
        if on {
            self.foregroundStyle(LinearGradient(colors: Look.neon, startPoint: .leading, endPoint: .trailing))
                .shadow(color: Look.neon[0].opacity(0.6), radius: 6)
        } else {
            self
        }
    }
}

/// Settings, Appearance.
struct AppearanceCard: View {
    @Binding var look: String

    var body: some View {
        Card(title: "Appearance", symbol: "paintpalette.fill", tint: Look.neon[1]) {
            Picker("Look", selection: $look) {
                ForEach(Look.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Match the Mac follows System Settings, light by day and dark by night if you set it so. Dazzle is dark with glowing, colour-cycling cards and a drifting aurora behind them; it uses a little more power to animate.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
