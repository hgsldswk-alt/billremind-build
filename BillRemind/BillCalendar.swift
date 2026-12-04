import SwiftUI

struct BillCalendar: View {
    let month: BillDay
    let today: BillDay
    let bills: [Occurrence]
    @Binding var selected: BillDay?

    private var calendar: Calendar { Calendar.autoupdatingCurrent }

    private var cells: [BillDay?] {
        let count = month.distance(to: month.adding(months: 1))
        let weekday = calendar.component(.weekday, from: month.localDate)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<count).map { Optional(month.adding(days: $0)) }
    }

    private var weekdays: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    var body: some View {
        let byDay = Dictionary(grouping: bills, by: \.due)
        VStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day { cell(day, bills: byDay[day] ?? []) } else { Color.clear.frame(height: 44) }
                }
            }
            HStack(spacing: 12) {
                legend(Palette.coral, "calendar.overdue")
                legend(Palette.gold, "calendar.open")
                legend(Palette.green, "calendar.paid")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .modifier(Card())
        .accessibilityIdentifier("home.calendar")
    }

    private func cell(_ day: BillDay, bills: [Occurrence]) -> some View {
        let isSelected = selected == day
        return Button {
            selected = isSelected ? nil : day
        } label: {
            VStack(spacing: 3) {
                Text(String(day.day))
                    .font(.subheadline.weight(day == today ? .heavy : .regular)).monospacedDigit()
                    .foregroundStyle(isSelected ? .white : (day == today ? Palette.green : .primary))
                HStack(spacing: 2) {
                    ForEach(Array(bills.prefix(3).enumerated()), id: \.offset) { _, bill in
                        Circle().fill(color(bill)).frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? Palette.green : (day == today ? Palette.green.opacity(0.1) : .clear),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.label + (bills.isEmpty ? "" : " · " + L.format("calendar.count", bills.count)))
        .accessibilityIdentifier("calendar.day." + day.iso)
    }

    private func color(_ bill: Occurrence) -> Color {
        if bill.balance == 0 { return Palette.green }
        return bill.due < today ? Palette.coral : Palette.gold
    }

    private func legend(_ color: Color, _ key: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(L.text(key))
        }
    }
}
