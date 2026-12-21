import SwiftUI

struct PaperBorderSection: View {
    @Bindable var session: Session
    static let key = "paperBorder"

    var body: some View {
        PanelSection(L("Paper Border", zh: "相纸边框"), key: Self.key,
                     action: SectionAction(help: L("Reset paper border", zh: "重置相纸边框"),
                                           enabled: session.paperBorder != nil) { session.paperBorder = nil },
                     foldedNote: session.paperBorder?.title) {
            RailRows {
                PillMenu(label: L("Style", zh: "款式"),
                         options: [nil] + PaperBorder.allCases.map(Optional.some),
                         title: { $0?.title ?? L("Off", zh: "关闭") },
                         selection: $session.paperBorder)
                    .accessibilityIdentifier("effects.paperBorder.style")
                if session.params.filmEdge.active {
                    Text(L("Choosing a border turns off Film Edge.", zh: "选择相纸边框后，片边会自动关闭。"))
                        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
