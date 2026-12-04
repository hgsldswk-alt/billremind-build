import SwiftUI
import WidgetKit

struct BillEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct BillProvider: TimelineProvider {
    func placeholder(in context: Context) -> BillEntry {
        BillEntry(date: Date(), snapshot: WidgetSnapshot(month: BillDay.today.firstOfMonth,
            lines: [.init(currency: "USD", balance: 4900)], next: BillDay.today.adding(days: 2)))
    }

    func getSnapshot(in context: Context, completion: @escaping (BillEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : BillEntry(date: Date(), snapshot: WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BillEntry>) -> Void) {
        let now = Date()
        let entry = BillEntry(date: now, snapshot: WidgetSnapshot.load())
        let midnight = BillDay(now).adding(days: 1).localDate
        completion(Timeline(entries: [entry], policy: .after(midnight)))
    }
}

struct BillWidgetView: View {
    let entry: BillEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(L.text("app.title"), systemImage: "calendar")
                .font(.caption.weight(.semibold)).accessibilityIdentifier("widget.title")
            if let value = entry.snapshot {
                if value.month == BillDay(entry.date).firstOfMonth {
                    Text(L.text("bill.balance")).font(.caption2).foregroundStyle(.secondary)
                    ForEach(value.lines.prefix(family == .systemSmall ? 2 : 4)) { line in
                        Text(L.format("report.currencyTotal", line.currency, Money.display(line.balance, line.currency)))
                            .font(.system(.subheadline, design: .rounded, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.58).privacySensitive()
                    }
                    if value.lines.count > (family == .systemSmall ? 2 : 4) {
                        Text(L.text("widget.more")).font(.caption2)
                    }
                } else {
                    Text(L.text("widget.refresh")).font(.caption2)
                }
                if let next = value.next, next >= BillDay(entry.date) {
                    Text(L.format("widget.next", next.label)).font(.caption2).privacySensitive()
                }
            } else {
                Text(L.text("widget.locked")).font(.caption)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main struct BillRemindWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: BillProvider()) { entry in
            BillWidgetView(entry: entry)
        }
        .configurationDisplayName(L.text("widget.name"))
        .description(L.text("widget.description"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
