import SwiftUI

enum Palette {
    static let green = Color(red: 47 / 255, green: 107 / 255, blue: 79 / 255)
    static let gold = Color(red: 232 / 255, green: 176 / 255, blue: 75 / 255)
    static let coral = Color(red: 240 / 255, green: 113 / 255, blue: 103 / 255)
    static let blue = Color(red: 78 / 255, green: 168 / 255, blue: 222 / 255)
    static let evergreen = Color(red: 0.10, green: 0.24, blue: 0.18)

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.15) : .white
    }
    static func background(_ scheme: ColorScheme, theme: String) -> Color {
        if scheme == .dark {
            if theme == "sand" { return Color(red: 0.17, green: 0.13, blue: 0.10) }
            if theme == "ocean" { return Color(red: 0.08, green: 0.13, blue: 0.17) }
            return Color(white: 0.09)
        }
        if theme == "sand" { return Color(red: 0.98, green: 0.94, blue: 0.87) }
        if theme == "ocean" { return Color(red: 0.92, green: 0.96, blue: 0.98) }
        return Color(red: 0.97, green: 0.96, blue: 0.93)
    }
}

struct Card: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background(Palette.surface(scheme), in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(scheme == .dark ? 0.2 : 0.07), radius: 12, y: 4)
    }
}

struct PrimaryButton: View {
    var title: String
    var icon: String
    var id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 8)
                .foregroundStyle(.white)
                .background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct IconButton: View {
    var icon: String
    var title: String
    var id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .background(.primary.opacity(0.045), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

struct ActionRow: View {
    var title: String
    var icon: String
    var id: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 36, height: 36)
                    .background(Palette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(Card())
        .accessibilityIdentifier(id)
    }
}

struct CategoryTile: View {
    var category: Category

    private var tint: Color {
        switch category {
        case .power, .credit: return Palette.coral
        case .phone, .insurance: return Palette.gold
        case .video, .music, .cloud, .internet: return Palette.blue
        default: return Palette.green
        }
    }

    var body: some View {
        Group {
            if category == .other {
                Image(systemName: "circle.grid.2x2.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.green)
            } else {
                Image(category.rawValue).resizable().scaledToFit().frame(width: 31, height: 31)
            }
        }
        .frame(width: 39, height: 39)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityHidden(true)
    }
}

struct StatusPill: View {
    var title: String
    var color: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
    }
}

struct HeroCard: View {
    var title: String
    var totals: [String: Totals]
    var preferredCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let codes = totals.isEmpty ? [preferredCode] : totals.keys.sorted()
            ForEach(Array(codes.enumerated()), id: \.element) { index, code in
                let total = totals[code, default: .init()]
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 5) {
                            if index == 0 { Text(title).font(.subheadline.weight(.semibold)) }
                            Text(Money.display(total.due, code))
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .monospacedDigit()
                                .minimumScaleFactor(0.55)
                            Text(code).font(.caption.weight(.semibold))
                        }
                        Spacer(minLength: 4)
                        if index == 0 {
                            Image("hero").resizable().scaledToFit()
                                .frame(maxWidth: 102, maxHeight: 92)
                                .accessibilityHidden(true)
                        }
                    }
                    ProgressView(value: total.due == 0 ? 0 : Double(total.paid) / Double(total.due))
                        .tint(Palette.green)
                        .accessibilityLabel(L.text("home.progress"))
                    HStack(alignment: .top) {
                        totalLabel("bill.paid", total.paid, code)
                        Spacer(minLength: 6)
                        totalLabel("bill.balance", total.balance, code)
                    }
                }
            }
        }
        .padding(18)
        .foregroundStyle(Palette.evergreen)
        .background(
            LinearGradient(colors: [Color(red: 0.86, green: 0.93, blue: 0.86),
                                     Color(red: 0.99, green: 0.97, blue: 0.90)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20)
        )
        .shadow(color: .black.opacity(0.07), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.hero")
    }

    private func totalLabel(_ key: String, _ minor: Int64, _ code: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L.text(key)).font(.caption)
            Text(Money.display(minor, code)).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}

struct EmptyIllustration: View {
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image("hero").resizable().scaledToFit().frame(width: 94, height: 88).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(12)
    }
}

struct ScreenHeader: View {
    var title: String
    var id: String
    var close: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.largeTitle.bold()).accessibilityIdentifier(id + ".title")
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            IconButton(icon: "xmark", title: L.text("action.close"), id: id + ".close", action: close)
        }
    }
}
