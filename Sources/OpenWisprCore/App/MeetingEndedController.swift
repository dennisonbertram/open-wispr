import AppKit
import SwiftUI

/// Shows `MeetingEndedView` in the corner where the meeting was offered, without taking the keyboard.
@MainActor
final class MeetingEndedController {
    private var panel: MeetingBannerPanel?

    func show(meetingID: String, model: AppModel, onOpen: @escaping () -> Void) {
        close()
        let panel = MeetingBannerPanel()
        panel.contentView = NSHostingView(rootView: MeetingEndedView(
            meetingID: meetingID,
            model: model,
            onOpen: { [weak self] in self?.close(); onOpen() },
            onClose: { [weak self] in self?.close() }
        ))
        panel.placeTopRight(card: MeetingEndedView.size)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}
