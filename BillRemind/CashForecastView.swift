import SwiftUI

struct ForecastCard: View {
    let forecast: CashForecast
    var nextMonth = false
    var isLink = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(L.text("forecast.title"), systemImage: "calendar.badge.clock")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 5)
                Image("hero").resizable().scaledToFit().frame(width: 48, height: 39).accessibilityHidden(true)
                if isLink { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true) }
            }
            if forecast.currencies.isEmpty {
                Text(L.text("forecast.noData")).font(.headline)
            }
            ForEach(forecast.currencies) { currency in
                VStack(alignment: .leading, spacing: 3) {
                    let title = currency.shortage.map { day in
                        L.format("forecast.shortage", day.date.label, Money.display(-day.balance, currency.id))
                    } ?? L.text(nextMonth ? "forecast.nextOK" : "forecast.currentOK")
                    Text(title).font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityIdentifier("forecast.status." + currency.id)
                    Text(L.format(nextMonth ? "forecast.nextDaily" : "forecast.daily", Money.display(currency.daily, currency.id), currency.id))
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                }
            }
            Text(L.text("forecast.estimate")).font(.caption)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Palette.evergreen)
        .background(LinearGradient(colors: [Color(red: 0.86, green: 0.93, blue: 0.86),
                                            Color(red: 0.99, green: 0.97, blue: 0.90)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.07), radius: 12, y: 4)
    }
}

@MainActor struct CashForecastView: View {
    @EnvironmentObject private var store: BillStore
    @State private var nextMonth = false
    @State private var editingIncome = false
    var paywall: () -> Void
    var close: () -> Void

    private var showingNext: Bool { nextMonth && store.hasPro }
    private var month: BillDay { store.today.firstOfMonth.adding(months: showingNext ? 1 : 0) }

    var body: some View {
        let forecast = CashForecast(ledger: store.ledger, today: store.today, nextMonth: showingNext)
        ScrollViewReader { proxy in
            timeline(forecast, proxy: proxy)
        }
        .sheet(isPresented: $editingIncome) {
            IncomeView(month: month) { editingIncome = false }
                .presentationDetents([.large])
        }
    }

    private func timeline(_ forecast: CashForecast, proxy: ScrollViewProxy) -> some View {
        let firstShortage = forecast.currencies.first.flatMap { currency in
            currency.shortage.map { day in currency.id + day.date.iso }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ScreenHeader(title: L.text("forecast.title"), id: "forecast", close: close)
                HStack(spacing: 8) {
                    monthButton(next: false)
                    monthButton(next: true)
                    if !forecast.currencies.isEmpty {
                        IconButton(icon: "banknote", title: L.text("forecast.income"), id: "forecast.income") {
                            editingIncome = true
                        }
                    }
                }
                ForecastCard(forecast: forecast, nextMonth: showingNext)
                if forecast.currencies.isEmpty {
                    EmptyIllustration(title: L.text("forecast.noData"), message: L.text("forecast.emptyHint"))
                    PrimaryButton(title: L.text("forecast.income"), icon: "banknote", id: "forecast.income") {
                        editingIncome = true
                    }
                } else {
                    HStack {
                        Text(L.text("forecast.timeline")).font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("forecast.timeline")
                        Spacer(minLength: 6)
                        if let firstShortage {
                            IconButton(icon: "arrow.down.to.line", title: L.text("forecast.firstShortage"), id: "forecast.jump") {
                                proxy.scrollTo(firstShortage, anchor: .top)
                            }
                        }
                    }
                    ForEach(forecast.currencies) { currency in
                        if !currency.days.isEmpty {
                            Text(L.format("forecast.opening", currency.id, Money.display(currency.opening, currency.id)))
                                .font(.subheadline.weight(.semibold))
                            ForEach(currency.days) { day in
                                dayCard(day, code: currency.id, firstShortage: currency.shortage?.date == day.date)
                                    .id(currency.id + day.date.iso)
                            }
                        }
                    }
                }
                Text(L.text("forecast.scope")).font(.footnote).foregroundStyle(.secondary)
            }.padding(19)
        }
    }

    private func monthButton(next: Bool) -> some View {
        Button {
            if next && !store.hasPro { paywall() }
            else { nextMonth = next }
        } label: {
            Label(L.text(next ? "forecast.next" : "forecast.current"),
                  systemImage: next && !store.hasPro ? "lock" : "calendar")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(showingNext == next ? Color.white : Color.primary)
                .background(showingNext == next ? Palette.green : Palette.green.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(showingNext == next ? .isSelected : [])
        .accessibilityIdentifier(next ? "forecast.next" : "forecast.current")
    }

    private func dayCard(_ day: CashForecast.Day, code: String, firstShortage: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(day.date.label).font(.headline)
                Spacer(minLength: 6)
                if firstShortage { StatusPill(title: L.text("forecast.firstShortage"), color: Palette.coral) }
            }
            ForEach(day.entries) { entry in
                entryRow(entry, code: code)
            }
            Text(L.format("forecast.after", Money.display(day.balance, code)))
                .font(.footnote.weight(.semibold)).monospacedDigit()
        }
        .padding(12)
        .modifier(Card())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(firstShortage ? "forecast.shortageDay." + code : "forecast.day." + day.date.iso)
    }

    private func entryRow(_ entry: CashForecast.Entry, code: String) -> some View {
        let details: (symbol: String, color: Color, subtitle: String)
        switch entry.kind {
        case .income: details = ("banknote", Palette.green, L.text("forecast.deposit"))
        case .paid: details = ("checkmark.circle", Palette.blue, L.text("bill.paid"))
        case .due(let bill):
            details = ("doc.text", Palette.coral, L.format("forecast.dueDate", bill.due.label))
        }
        return HStack(spacing: 9) {
            FinanceTile(symbol: details.symbol, color: details.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.subheadline.weight(.medium))
                Text(details.subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text(Money.display(entry.amount, code)).font(.subheadline.weight(.semibold)).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
}

struct FinanceTile: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol).font(.subheadline.weight(.semibold))
            .frame(width: 36, height: 36)
            .background(color.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}
