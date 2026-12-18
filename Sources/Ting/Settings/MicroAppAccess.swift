import SwiftUI
import TingCore

/// Keep the reviewed snapshot fixed even if the catalog changes while the sheet is open.
struct MicroAppAccess: View {
    @Environment(AppModel.self) private var model
    let entry: MicroAppEntry
    @State private var review: Review?

    private struct Review: Identifiable {
        let id = UUID()
        let entry: MicroAppEntry
        let app: MicroApp
    }

    var body: some View {
        if let app = entry.app, !entry.contentHash.isEmpty {
            let approved = model.isMicroAppApproved(entry)
            Button(approved ? "Revoke" : "Review…") {
                if approved {
                    model.setMicroAppApproval(entry, approved: false)
                } else {
                    review = Review(entry: entry, app: app)
                }
            }
            .controlSize(.small)
            .accessibilityLabel(approved ? "Revoke approval for \(app.id)" : "Review \(app.id)")
            .help(approved ? "Revoke approval throughout Ting and stop widgets using this micro-app."
                           : "Review the code and approve this version throughout Ting.")
            .sheet(item: $review) { snapshot in
                ApprovalBody(app: snapshot.app, file: snapshot.entry.file, onApprove: {
                    review = nil
                    model.setMicroAppApproval(snapshot.entry, approved: true)
                }, onCancel: { review = nil })
                .padding(20)
                .frame(width: 560)
            }
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
