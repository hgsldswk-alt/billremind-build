import Foundation

struct CashForecast {
    struct Entry: Identifiable {
        enum Kind {
            case income
            case due(Occurrence)
            case paid
        }

        let id: String
        let name: String
        let amount: Int64
        let kind: Kind
    }

    struct Day: Identifiable {
        let date: BillDay
        let entries: [Entry]
        let balance: Int64
        var id: BillDay { date }
    }

    struct Currency: Identifiable {
        let id: String
        let days: [Day]
        let opening: Int64
        let daily: Int64

        var shortage: Day? { days.first { $0.balance < 0 && $0.entries.contains { $0.amount < 0 } } }
    }

    let currencies: [Currency]

    init(ledger: Ledger, today: BillDay, nextMonth: Bool = false) {
        let thisMonth = today.firstOfMonth
        let start = nextMonth ? thisMonth.adding(months: 1) : today
        let end = start.firstOfMonth.adding(months: 1)
        var entries: [String: [BillDay: [Entry]]] = [:]
        for income in (ledger.income ?? []) where income.day >= thisMonth && income.day < end {
            entries[income.currency, default: [:]][income.day, default: []].append(
                Entry(id: income.id.uuidString, name: income.name, amount: income.amount, kind: .income))
        }
        for bill in ledger.records.values where !bill.payments.isEmpty {
            for payment in bill.payments where payment.day >= thisMonth && payment.day < end {
                entries[bill.terms.currency, default: [:]][payment.day, default: []].append(
                    Entry(id: payment.id.uuidString, name: bill.terms.name, amount: -payment.amount, kind: .paid))
            }
        }
        for bill in ledger.between(thisMonth, end) where bill.balance > 0 {
            entries[bill.terms.currency, default: [:]][max(today, bill.due), default: []].append(
                Entry(id: bill.id, name: bill.terms.name, amount: -bill.balance, kind: .due(bill)))
        }

        currencies = entries.keys.sorted().map { code in
            let events = entries[code, default: [:]]
            let opening = events.filter { $0.key < start }.values.joined().reduce(Int64(0)) { $0 + $1.amount }
            var balance = opening
            var daily = Int64.max
            let days = events.keys.filter { $0 >= start }.sorted().map { date in
                let items = events[date, default: []].sorted {
                    ($0.amount < 0 ? 1 : 0, $0.name, $0.id) < ($1.amount < 0 ? 1 : 0, $1.name, $1.id)
                }
                balance = items.reduce(balance) { $0 + $1.amount }
                daily = min(daily, max(0, balance) / Int64(start.distance(to: date) + 1))
                return Day(date: date, entries: items, balance: balance)
            }
            for (index, day) in days.enumerated() {
                let elapsed = start.distance(to: day.date)
                if elapsed > 0 {
                    daily = min(daily, max(0, index == 0 ? opening : days[index - 1].balance) / Int64(elapsed))
                }
            }
            daily = min(daily, max(0, balance) / Int64(max(1, start.distance(to: end))))
            return Currency(id: code, days: days, opening: opening, daily: daily)
        }.sorted { ($0.shortage?.date ?? end, $0.id) < ($1.shortage?.date ?? end, $1.id) }
    }
}
