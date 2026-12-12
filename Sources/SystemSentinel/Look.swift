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
/// twinkling sparkles. Drawn by Metal at 10 frames a second, and paused while the window is
/// not in front. The cards over it are still: an animated rim and glow on every card redrew
/// each card and its shadow 15 times a second, which on Settings took 1.5 cores.
struct DazzleBackdrop: View {
    @Environment(\.controlActiveState) private var active

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: active == .inactive)) { ctx in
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
            .drawingGroup()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// A rainbow rim, for cards (still) and the selected tab (turning, the one moving rim).
struct DazzleRim: View {
    var cornerRadius: CGFloat = 12
    var width: CGFloat = 2
    var turning = false
    /// Where the still rim's rainbow starts, so neighbouring cards differ.
    var angle: Double = 0
    @Environment(\.controlActiveState) private var active

    var body: some View {
        if turning {
            TimelineView(.animation(minimumInterval: 1.0 / 10, paused: active == .inactive)) { ctx in
                rim(.degrees(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8 * 360))
            }
            .allowsHitTesting(false)
        } else {
            rim(.degrees(angle)).allowsHitTesting(false)
        }
    }

    private func rim(_ a: Angle) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(AngularGradient(colors: Look.neon, center: .center, angle: a), lineWidth: width)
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

/// Switches that read at a glance: the native switch, except in Dazzle, where its grey
/// "on" track was hard to tell from "off" on the dark cards. There "on" is a bright green
/// track with the knob right, "off" a dark outlined track with the knob left.
struct SentinelSwitchStyle: ToggleStyle {
    @AppStorage(Look.key) private var look = Look.system.rawValue
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        if look == Look.dazzle.rawValue {
            HStack(spacing: 8) {
                c.label
                ZStack(alignment: c.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(c.isOn ? AnyShapeStyle(LinearGradient(colors: [Color(hex: "#22c55e"), Color(hex: "#14b8a6")], startPoint: .leading, endPoint: .trailing))
                                     : AnyShapeStyle(Color.white.opacity(0.08)))
                        .overlay(Capsule().strokeBorder(c.isOn ? Color.white.opacity(0.35) : Color.white.opacity(0.45), lineWidth: 1.5))
                        .shadow(color: c.isOn ? Color(hex: "#22c55e").opacity(0.7) : .clear, radius: 6)
                    Circle().fill(c.isOn ? Color.white : Color.white.opacity(0.55))
                        .frame(width: 18, height: 18).padding(3)
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                }
                .frame(width: 44, height: 24)
                .opacity(enabled ? 1 : 0.45)
                .contentShape(Capsule())
                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { c.isOn.toggle() } }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(c.isOn ? "On" : "Off")
                .accessibilityAction { c.isOn.toggle() }
            }
        } else {
            Toggle(isOn: c.$isOn) { c.label }.toggleStyle(.switch)
        }
    }
}

extension ToggleStyle where Self == SentinelSwitchStyle {
    static var sentinel: SentinelSwitchStyle { SentinelSwitchStyle() }
}
