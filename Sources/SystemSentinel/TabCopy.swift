import AppKit
import SwiftUI
import PDFKit

/// ⌘C with nothing selected copies the whole tab being shown: its text, for an email, chat or
/// ticket, and a picture of the full page, for a slide or document. With text selected, ⌘C
/// copies that text as usual.
@MainActor
enum TabCopy {
    private static weak var model: Model?
    private static var monitor: Any?
    /// The tab each surface is showing: the panel under the icon (false) and the window (true).
    private static var shown: [Bool: Tab] = [:]

    static func install(_ model: Model) {
        self.model = model
        guard monitor == nil, Model.snapshotDir == nil else { return }
        // Local monitors run on the main thread.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let e = event
            return MainActor.assumeIsolated { handle(e) } ? nil : event
        }
    }

    static func showing(_ tab: Tab, inWindow: Bool) { shown[inWindow] = tab }

    /// True when the key was ⌘C in one of the tab windows and has been dealt with here.
    private static func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "c",
              let win = event.window, let model else { return false }
        let inWindow: Bool
        if PopOut.owns(win) { inWindow = true }
        else if String(describing: type(of: win)).contains("MenuBarExtra") { inWindow = false }
        else { return false }
        // Selected text: copy just that. The app has no Edit menu, so ⌘C would otherwise do nothing.
        if let tv = win.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
            tv.copy(nil)
            return true
        }
        // Anything else that copies a selection of its own (selectable text in a card).
        let before = NSPasteboard.general.changeCount
        if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: win),
           NSPasteboard.general.changeCount != before,
           NSPasteboard.general.string(forType: .string)?.isEmpty == false {
            return true
        }
        guard let tab = shown[inWindow] else { return false }
        copy(tab, model: model, appearance: win.effectiveAppearance)
        return true
    }

    /// The tab's name with its page, e.g. "Overview: Trends".
    static func name(_ tab: Tab, page: String?) -> String {
        guard let page, page != tab.pages.first?.title else { return tab.title }
        return "\(tab.title): \(page)"
    }

    static func copy(_ tab: Tab, model: Model, appearance: NSAppearance) {
        let page = tab.pages.isEmpty ? nil : UserDefaults.standard.string(forKey: tab.pageKey) ?? tab.pages.first?.title
        let host = render(tab, page: page, model: model, appearance: appearance)
        let when = Date().formatted(date: .abbreviated, time: .shortened)
        let title = "System Sentinel, \(name(tab, page: page)) tab, \(Host.current().localizedName ?? "this Mac"), \(when)"
        let body = text(of: host)
        let png = image(of: host)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(title + "\n\n" + body + "\n", forType: .string)
        if let png { pb.setData(png, forType: .png) }
        model.showToast(Model.Toast(ok: true, title: "Copied to clipboard",
                                    detail: "The whole \(name(tab, page: page)) tab, as text and a picture. Paste it into an email, chat, ticket or document."))
    }

    /// The full length of the page, not just the part scrolled into view.
    static func render(_ tab: Tab, page: String?, model: Model, appearance: NSAppearance) -> NSHostingView<some View> {
        let view = MenuView(model: model, tab: tab, forcedPage: page, fullLength: true)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: MenuView.width, height: 400),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.appearance = appearance
        win.contentView = host
        let size = host.fittingSize
        win.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host
    }

    static func image(of host: NSView) -> Data? {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// Every piece of text on the page, top to bottom. Drawn into a PDF, which keeps the text
    /// as text, and read back: SwiftUI's accessibility tree is built lazily and, for a page drawn
    /// off screen, held only a few tables.
    static func text(of host: NSView) -> String {
        let raw = PDFDocument(data: host.dataWithPDF(inside: host.bounds))?.string ?? ""
        return raw.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
