import SwiftUI
import SentinelCore

/// An insight's verdict: a coloured badge saying whether there is a problem, and why, in one go.
struct InsightVerdictView: View {
    let ok: Bool
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Label(ok ? "No problem" : "Problem", systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(ok ? Color(hex: "#16a34a") : Color(hex: "#dc2626")))
                .fixedSize()
            Text(text).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill((ok ? Color(hex: "#16a34a") : Color(hex: "#dc2626")).opacity(0.12)))
    }
}

/// A results table: a header row, striped rows, and ✓ ✗ ! cells in green, red and orange.
struct InsightTableView: View {
    let table: InsightTable

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(table.title).font(.callout.weight(.bold))
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.columns.enumerated()), id: \.offset) { _, c in
                        Text(c).font(.callout.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(Color.primary.opacity(0.12))
                ForEach(Array(table.rows.enumerated()), id: \.offset) { n, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            cellView(cell).padding(.horizontal, 8).padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .background(n % 2 == 1 ? Color.primary.opacity(0.05) : Color.clear)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .textSelection(.enabled)
        }
    }

    @ViewBuilder private func cellView(_ s: String) -> some View {
        let (color, symbol, rest): (Color?, String?, String) = {
            if s.hasPrefix("✓") { return (Color(hex: "#16a34a"), "checkmark.circle.fill", String(s.dropFirst()).trimmingCharacters(in: .whitespaces)) }
            if s.hasPrefix("✗") { return (Color(hex: "#dc2626"), "xmark.circle.fill", String(s.dropFirst()).trimmingCharacters(in: .whitespaces)) }
            if s.hasPrefix("!") { return (Color(hex: "#d97706"), "exclamationmark.circle.fill", String(s.dropFirst()).trimmingCharacters(in: .whitespaces)) }
            return (nil, nil, s)
        }()
        if let color, let symbol {
            Label(rest, systemImage: symbol).font(.callout.weight(.semibold)).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(rest).font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }
    }
}
