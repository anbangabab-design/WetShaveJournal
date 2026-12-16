import SwiftUI

struct GearCardSizing: DynamicProperty {
    @AppStorage("WetShaveJournal.cardWidth") var width = 176.0

    var columns: [GridItem] {
        [GridItem(.adaptive(minimum: width, maximum: width + 26), spacing: 12)]
    }
}

struct GearCardScaleControl: View {
    private var sizing = GearCardSizing()

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "square.grid.3x3")
            Slider(value: sizing.$width, in: 120...244, step: 4) {
                Text(L10n.t("卡片大小", "Card size"))
            }
            .frame(width: 84)
            Image(systemName: "square.grid.2x2")
        }
        .foregroundStyle(.secondary)
        .help(L10n.t("调节卡片大小", "Adjust card size"))
    }
}
