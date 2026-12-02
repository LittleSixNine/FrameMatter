import SwiftUI

struct PaperBorderSection: View {
    @Bindable var session: Session
    static let key = "paperBorder"

    var body: some View {
        PanelSection(L("Paper Border", zh: "相纸边框"), key: Self.key, foldedNote: session.paperBorder?.title) {
            RailRows {
                HStack(spacing: 0) {
                    RowLabel(L("Style", zh: "款式"))
                    Picker(L("Paper border style", zh: "相纸边框款式"), selection: $session.paperBorder) {
                        Text(L("Off", zh: "关闭")).tag(nil as PaperBorder?)
                        ForEach(PaperBorder.allCases, id: \.self) { style in
                            Text(style.title).tag(Optional(style))
                        }
                    }
                    .pickerStyle(.menu).labelsHidden()
                    .accessibilityIdentifier("effects.paperBorder.style")
                }
                .frame(height: Theme.Metric.rowHeight)
            }
        }
    }
}
