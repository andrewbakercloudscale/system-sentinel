import AppKit
import SentinelCore
import SwiftUI
import UniformTypeIdentifiers

/// "PDF" in the footer: the tab on screen, the whole of it rather than the part scrolled to,
/// as an A4 PDF to send to IT or keep. Drawn as on screen, in the light appearance.
@MainActor
enum TabPDF {
    struct ExportError: LocalizedError { var errorDescription: String? { "The PDF could not be drawn." } }

    static let paper = CGSize(width: 595, height: 842)
    static let margin: CGFloat = 32
    static let headerHeight: CGFloat = 30

    static func save(_ model: Model, tab: Tab) {
        let page = tab.pages.isEmpty ? nil : (UserDefaults.standard.string(forKey: tab.pageKey) ?? tab.pages.first?.title)
        let name = page.map { $0 == tab.pages.first?.title ? tab.title : "\(tab.title) \($0)" } ?? tab.title
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "System Sentinel \(name) \(Date().formatted(.iso8601.year().month().day())).pdf"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try write(model, tab: tab, page: page, title: name, to: url)
            model.showToast(Model.Toast(ok: true, title: "\(name) saved as PDF", detail: url.lastPathComponent))
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            model.showToast(Model.Toast(ok: false, title: "Could not save the PDF", detail: error.localizedDescription))
        }
    }

    static func write(_ model: Model, tab: Tab, page: String?, title: String, to url: URL) throws {
        // The whole tab, laid out at the panel's width, drawn into a bitmap at screen resolution.
        let view = VStack(spacing: 10) { TabContent(model: model, tab: tab, forcedPage: page) }
            .padding(14)
            .frame(width: MenuView.width)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let light = NSAppearance(named: .aqua)
        host.appearance = light
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: MenuView.width, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = light
        win.contentView = host
        let size = settle(host, in: win)
        guard size.height > 0, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw ExportError() }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let image = rep.cgImage else { throw ExportError() }

        // Sliced into A4 pages at the page's width.
        let width = paper.width - margin * 2
        let scale = width / size.width
        let bodyHeight = paper.height - margin * 2 - headerHeight
        let slicePoints = bodyHeight / scale
        let pixelsPerPoint = CGFloat(image.height) / size.height
        let pages = max(Int(ceil(size.height / slicePoints)), 1)

        var box = CGRect(origin: .zero, size: paper)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle as String: "System Sentinel: \(title)"] as CFDictionary) else { throw ExportError() }
        let stamp = "\(Host.current().localizedName ?? "Mac")  ·  \(Date().formatted(date: .abbreviated, time: .shortened))  ·  System Sentinel \(Model.appVersion)"
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            let top = CGFloat(i) * slicePoints
            let h = min(slicePoints, size.height - top)
            let crop = CGRect(x: 0, y: (top * pixelsPerPoint).rounded(), width: CGFloat(image.width), height: (h * pixelsPerPoint).rounded())
            if let part = image.cropping(to: crop) {
                ctx.draw(part, in: CGRect(x: margin, y: paper.height - margin - headerHeight - h * scale, width: width, height: h * scale))
            }
            text(ctx, "System Sentinel  ·  \(title)", at: CGPoint(x: margin, y: paper.height - margin - 12), size: 11, bold: true)
            text(ctx, stamp, at: CGPoint(x: margin, y: paper.height - margin - 25), size: 8, bold: false)
            text(ctx, "Page \(i + 1) of \(pages)", at: CGPoint(x: paper.width - margin - 60, y: margin / 2), size: 8, bold: false)
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    /// Sizes the window to its content until the size stops changing: cards that fill in on
    /// appearing make the page taller after the first measure, which cut off its top.
    static func settle(_ host: NSView, in win: NSWindow) -> NSSize {
        var size = host.fittingSize
        for _ in 0..<6 {
            win.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let again = host.fittingSize
            if abs(again.height - size.height) < 1 { break }
            size = again
        }
        return size
    }

    /// Real text, so the PDF can be searched by its title and date.
    private static func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, bold: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular),
                                                    .foregroundColor: bold ? NSColor.black : NSColor.darkGray]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        ctx.saveGState()
        ctx.textPosition = p
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
