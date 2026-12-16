import SwiftUI

/// Values are half-star ticks. An empty dictionary explicitly clears a prior rating during sync.
struct GearRatings: Codable, Hashable {
    enum Axis: String, CaseIterable {
        case overall, appearance, finish, value, efficiency, closeness, smoothness, aggression
        var label: String {
            switch self {
            case .overall: L10n.t("总评", "Overall")
            case .appearance: L10n.t("颜值", "Looks")
            case .finish: L10n.t("做工", "Finish")
            case .value: L10n.t("性价比", "Value")
            case .efficiency: L10n.t("效率", "Efficiency")
            case .closeness: L10n.t("剃净度", "Closeness")
            case .smoothness: L10n.t("顺滑度", "Smoothness")
            case .aggression: L10n.t("激烈度", "Aggression")
            }
        }
    }
    private var ticks: [String: Int] = [:]
    var signature: String {
        ticks.keys.sorted().map { "\($0)=\(ticks[$0, default: 0])" }.joined(separator: ",")
    }
    var isEmpty: Bool { ticks.isEmpty }

    subscript(_ axis: Axis) -> Int {
        get { min(10, max(0, ticks[axis.rawValue] ?? 0)) }
        set { ticks[axis.rawValue] = (1...10).contains(newValue) ? newValue : nil }
    }
}

struct GearRatingsEditor: View {
    @Binding var ratings: GearRatings
    let category: GearCategory

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.t("个人评分", "Personal Ratings")).font(.headline)
                ratingRow(.overall)
                if category == .razor {
                    Divider()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 235))], alignment: .leading, spacing: 10) {
                        ForEach(GearRatings.Axis.allCases.dropFirst(), id: \.self) { ratingRow($0) }
                    }
                    Text(L10n.t("总评独立打分，激烈度仅表示强弱。", "Overall is independent. Aggression measures intensity."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ratingRow(_ axis: GearRatings.Axis) -> some View {
        let ticks = ratings[axis]
        return HStack(spacing: 5) {
            Text(axis.label).frame(minWidth: 56, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { star in
                    Image(
                        systemName: ticks >= 2 * star
                            ? "star.fill" : ticks == 2 * star - 1 ? "star.leadinghalf.filled" : "star"
                    )
                    .foregroundStyle(ticks >= 2 * star - 1 ? Color.orange : Color.secondary)
                    .frame(width: 22, height: 24)
                    .overlay {
                        HStack(spacing: 0) {
                            ForEach([star * 2 - 1, star * 2], id: \.self) { value in
                                Button {
                                    ratings[axis] = value
                                } label: {
                                    Color.clear.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(axis.label) \(Double(value) / 2)")
                            }
                        }
                    }
                }
            }
            Text(ticks == 0 ? "—" : String(format: "%.1f", Double(ticks) / 2)).monospacedDigit()
            Button {
                ratings[axis] = 0
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain).disabled(ticks == 0).help(L10n.t("清除评分", "Clear rating"))
        }
    }
}
