import AppKit
import SwiftUI

struct AccessibilitySettingsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let access = model.accessibility.access
        LabeledContent("Accessibility") {
            HStack(spacing: 8) {
                if access.isTrusted {
                    Label("Allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Text("Not allowed").foregroundStyle(Color.tingAmber)
                    Button("Allow…") { model.accessibility.show() }
                }
            }
        }
        .onAppear { access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            access.refresh()
        }
    }
}
