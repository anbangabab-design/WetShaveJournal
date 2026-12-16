import SwiftUI

extension SOTDShareTheme {
    var mastheadHeight: CGFloat { self == .barber ? 48 : 0 }

    var paper: Color {
        switch self {
        case .lightPaper: Color(red: 0.980, green: 0.974, blue: 0.960)
        case .darkFilm: Color(red: 0.085, green: 0.088, blue: 0.098)
        case .barber: Color(red: 0.973, green: 0.942, blue: 0.865)
        case .instant: Color(red: 0.987, green: 0.984, blue: 0.965)
        case .minimal: .white
        }
    }

    var ink: Color {
        switch self {
        case .barber: Color(red: 0.10, green: 0.19, blue: 0.25)
        case .darkFilm: Color(red: 0.945, green: 0.942, blue: 0.925)
        default: Color(red: 0.115, green: 0.120, blue: 0.135)
        }
    }

    var dateDesign: Font.Design {
        switch self {
        case .instant: .monospaced
        case .minimal: .default
        default: .serif
        }
    }

    var photoInset: CGFloat {
        switch self {
        case .instant: 23
        case .barber: 14
        case .minimal: 24
        default: 0
        }
    }
}

struct SOTDMasthead: View {
    let theme: SOTDShareTheme
    var body: some View {
        if theme == .barber {
            HStack(spacing: 16) {
                stripes
                Text("SHAVE OF THE DAY").font(.system(size: 16, weight: .bold, design: .serif))
                    .tracking(3).foregroundStyle(theme.ink).fixedSize()
                stripes
            }
            .padding(.horizontal, 24)
            .frame(height: theme.mastheadHeight)
        }
    }

    private var stripes: some View {
        VStack(spacing: 3) {
            Rectangle().fill(theme.ink).frame(height: 2)
            Rectangle().fill(Color(red: 0.61, green: 0.16, blue: 0.12)).frame(height: 2)
        }
    }
}

struct SOTDTemplatePicker: View {
    @Binding var options: SOTDShareCardOptions
    let payload: SOTDShareCardPayload
    let image: CGImage?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 10) {
                ForEach(SOTDShareTheme.allCases) { theme in
                    Button {
                        options.theme = theme
                    } label: {
                        VStack {
                            miniature(theme)
                                .padding(4)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5).stroke(
                                        theme == options.theme ? Color.accentColor : Color.secondary.opacity(0.25),
                                        lineWidth: 2))
                            Text(theme.displayName).font(.caption)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(theme == options.theme ? .isSelected : [])
                }
            }.padding(3)
        }
    }

    private func miniature(_ theme: SOTDShareTheme) -> some View {
        var sample = options
        sample.theme = theme
        let size = image.map { CGSize(width: $0.width, height: $0.height) }
        let plan = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: size, options: sample)
        let scale = min(78 / plan.canvasSize.width, 96 / plan.canvasSize.height)
        return SOTDShareCardView(payload: payload, photoImage: image, options: sample, plan: plan)
            .environment(\.colorScheme, theme == .darkFilm ? .dark : .light)
            .scaleEffect(scale)
            .frame(width: 78, height: 96)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
