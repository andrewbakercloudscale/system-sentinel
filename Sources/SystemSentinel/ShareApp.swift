import AppKit
import SentinelCore

/// "Share with a friend": an install message through the Mac's own share menu (Messages,
/// Mail, WhatsApp, AirDrop, Notes and anything else that takes text).
@MainActor
enum ShareApp {
    /// Always the newest release: signed by Apple and notarised, so it opens with no warnings.
    nonisolated static let downloadURL = "https://github.com/\(Updates.repo)/releases/latest/download/System-Sentinel.dmg"
    /// For people who prefer Terminal; it installs the same release.
    nonisolated static let installCommand = "curl -fsSL https://raw.githubusercontent.com/\(Updates.repo)/main/install.sh | bash"
    nonisolated static let subject = "System Sentinel: a free menu bar doctor for your Mac"

    nonisolated static var message: String {
        """
        I've been using System Sentinel, a free Mac app that sits in the menu bar and tells you, in plain English, why your Mac is slow, hot, full or losing battery, with a fix a click away.

        To install it (macOS 14 or later):
        1. Download it: \(downloadURL)
        2. Open the download and drag System Sentinel onto Applications.
        3. Open it from Applications. It is signed and checked by Apple, so it opens without warnings. Look for the red chip in the menu bar.

        After that it tells you when there is an update and installs it with one click.

        More, and the source code: https://github.com/\(Updates.repo)
        """
    }

    private static let delegate = PickerDelegate()

    /// Opens the share menu under the mouse, in the window that was clicked.
    static func show() {
        // Installs go through IT where updates are managed.
        // Nor where IT serves updates itself: the message points at GitHub.
        guard !Managed.noSelfUpdate, Managed.updateURL == nil else { return }
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible), let view = window.contentView else { return }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let picker = NSSharingServicePicker(items: [message])
        picker.delegate = delegate
        picker.show(relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    private final class PickerDelegate: NSObject, NSSharingServicePickerDelegate {
        // macOS's share menu has no Copy for plain text; put one first, for pasting anywhere
        // (WhatsApp, Slack, Teams) that is not in the list.
        func sharingServicePicker(_ picker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                                  proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
            let image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy") ?? NSImage()
            let copy = NSSharingService(title: "Copy to Clipboard", image: image, alternateImage: nil) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ShareApp.message, forType: .string)
            }
            return [copy] + proposed
        }

        // Mail and others take a subject line.
        func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
            service?.subject = ShareApp.subject
        }
    }
}
