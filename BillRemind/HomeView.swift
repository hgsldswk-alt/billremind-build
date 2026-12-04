import SwiftUI

enum DueRange: Int, CaseIterable {
    case month = 0, week = 7, fortnight = 14, monthAhead = 30
    var title: String { L.text("range." + String(rawValue)) }
}

@MainActor struct HomeView: View {
    @EnvironmentObject private var store: BillStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var monthOffset: Int
    @Binding var modal: Bool
    var add: () -> Void
    var detail: (BillKey) -> Void
    var older: () -> Void
    var income: (BillDay) -> Void
    var forecast: () -> Void
    @State private var range: DueRange = .month
    @State private var showSettled = false
    @State private var quick: RowOperation?
    @State private var milestone = false
    @State private var showCalendar = false
    @State private var pickedDay: BillDay?
    @State private var byAccount = false

    private var currentMonth: BillDay { store.today.firstOfMonth }
    private var month: BillDay { currentMonth.adding(months: monthOffset) }
    private var monthBills: [Occurrence] { store.ledger.between(month, month.adding(months: 1)) }
    private var visible: [Occurrence] {
        if range == .month, showCalendar, let pickedDay { return monthBills.filter { $0.due == pickedDay } }
        return range == .month ? monthBills : store.ledger.between(store.today, store.today.adding(days: range.rawValue))
    }

    var body: some View {
        let bills = visible
        let settled = bills.filter { $0.balance == 0 }
        VStack(spacing: 0) {
            top.padding(.horizontal, 18).padding(.vertical, 4)
            List {
                if monthOffset == 0 {
                    Button(action: forecast) {
                        ForecastCard(forecast: CashForecast(ledger: store.ledger, today: store.today), isLink: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.forecast")
                    .billListRow()
                }
                HeroCard(title: monthOffset == 0 ? L.text("home.due") : month.monthLabel,
                         totals: Totals.byCurrency(monthBills), preferredCode: store.ledger.preferences.currency)
                    .billListRow()
                if store.ledger.plans.isEmpty {
                    VStack(spacing: 12) {
                        EmptyIllustration(title: L.text("home.empty"), message: L.text("home.emptyHint"))
                        PrimaryButton(title: L.text("home.first"), icon: "plus", id: "home.first", action: add)
                    }
                    .billListRow()
                } else {
                    timelineHeader.billSectionRow()
                    if showCalendar && range == .month {
                        BillCalendar(month: month, today: store.today, bills: monthBills, selected: $pickedDay).billListRow()
                    }
                    if range != .month {
                        let byCurrency = Totals.byCurrency(bills)
                        ForEach(byCurrency.keys.sorted(), id: \.self) { code in
                            Text(L.format("report.currencyTotal", code, Money.display(byCurrency[code, default: .init()].due, code)))
                                .font(.subheadline)
                                .billListRow()
                        }
                    }
                    let open = bills.filter { $0.balance > 0 }
                    if byAccount {
                        if bills.isEmpty { Text(L.text("report.none")).foregroundStyle(.secondary).billListRow() }
                        ForEach(store.ledger.groupedByAccount(bills)) { group in
                            Label(group.account ?? L.text("account.none"), systemImage: "creditcard")
                                .font(.headline).accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier(group.account.map { "home.account." + $0 } ?? "home.account.unassigned")
                                .billSectionRow()
                            billRows(group.bills)
                        }
                    } else {
                        group("home.overdue", color: Palette.coral, bills: open.filter { $0.due < store.today })
                        group("home.today", color: Palette.gold, bills: open.filter { $0.due == store.today })
                        let weekEnd = store.today.adding(days: 7)
                        group("home.soon", color: Palette.blue, bills: open.filter { $0.due > store.today && $0.due <= weekEnd })
                        group("home.later", color: Palette.green, bills: open.filter { $0.due > weekEnd })
                    }
                    if !byAccount && !settled.isEmpty {
                        ActionRow(title: L.format("home.settled", settled.count), icon: "checkmark.circle", id: "home.history") {
                            showSettled.toggle()
                        }.billListRow()
                        if showSettled { billRows(settled) }
                    }
                    if monthOffset == 0 {
                        let outstanding = store.ledger.allBefore(currentMonth).filter { $0.balance > 0 }
                        if !outstanding.isEmpty {
                            ActionRow(title: L.format("home.olderCount", outstanding.count), icon: "clock.arrow.circlepath",
                                      id: "home.older", action: older).billListRow()
                            let totals = Totals.byCurrency(outstanding)
                            ForEach(totals.keys.sorted(), id: \.self) { code in
                                Text(L.format("report.currencyTotal", code, Money.display(totals[code, default: .init()].balance, code)))
                                    .font(.caption).foregroundStyle(.secondary).billListRow()
                            }
                        }
                    }
                    if store.usage.milestoneEarned {
                        ActionRow(title: L.text("share.milestone"), icon: "medal", id: "home.milestone") { milestone = true }
                            .billListRow()
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 32)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier("home.list")
            .padding(.bottom, store.ledger.plans.isEmpty ? 0 : 80)
            .overlay(alignment: .bottomTrailing) {
                if !store.ledger.plans.isEmpty {
                    Button(action: add) {
                        Image(systemName: "plus").font(.title2.weight(.medium))
                            .foregroundStyle(.white).frame(width: 54, height: 54)
                            .background(Palette.green, in: RoundedRectangle(cornerRadius: 16))
                            .contentShape(RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
                    .padding(17)
                    .accessibilityLabel(L.text("editor.add"))
                    .accessibilityIdentifier("home.add")
                }
            }
        }
        .onChange(of: quick?.id) { _, value in modal = value != nil || milestone }
        .onChange(of: milestone) { _, value in modal = value || quick != nil }
        .onDisappear { modal = false }
        .sheet(item: $quick) { request in
            PaymentOperationView(request: request) { quick = nil }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $milestone) {
            ShareCardScreen(payload: .milestone) { milestone = false }
        }
    }

    private var top: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) { heading; months }
            } else {
                HStack(spacing: 4) { heading; Spacer(minLength: 2); months }
            }
        }
    }

    private var heading: some View {
        HStack(spacing: 5) {
            Text(L.text("app.title")).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("home.title")
            IconButton(icon: "banknote", title: L.text("income.title"), id: "home.income") { income(month) }
        }
    }

    private var months: some View {
        HStack(spacing: 0) {
            IconButton(icon: "chevron.left", title: L.text("home.previous"), id: "home.previous") {
                monthOffset = max(-1200, monthOffset - 1)
                pickedDay = nil
                range = .month
            }
            Text(month.monthLabel).font(.subheadline.weight(.semibold)).monospacedDigit()
                .accessibilityIdentifier("home.month")
            IconButton(icon: "chevron.right", title: L.text("home.next"), id: "home.next") {
                monthOffset = min(1200, monthOffset + 1)
                pickedDay = nil
                range = .month
            }
        }
    }

    private var timelineHeader: some View {
        HStack {
            Text(L.text("home.timeline")).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            IconButton(icon: byAccount ? "creditcard.fill" : "creditcard", title: L.text("account.group"), id: "home.accounts") {
                byAccount.toggle()
                if byAccount { showCalendar = false; pickedDay = nil }
            }.accessibilityAddTraits(byAccount ? .isSelected : [])
            IconButton(icon: showCalendar ? "list.bullet" : "calendar", title: L.text("home.calendar"), id: "home.calendarToggle") {
                showCalendar.toggle()
                pickedDay = nil
                if showCalendar { range = .month; byAccount = false }
            }
            Menu {
                ForEach(DueRange.allCases, id: \.self) { item in
                    Button(item.title) {
                        range = item
                        if item != .month { monthOffset = 0 }
                    }.accessibilityIdentifier("range." + String(item.rawValue))
                }
            } label: {
                Label(range.title, systemImage: "chevron.down").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("home.range")
        }
    }

    @ViewBuilder private func group(_ title: String, color: Color, bills: [Occurrence]) -> some View {
        if !bills.isEmpty {
            StatusPill(title: L.text(title), color: color).billSectionRow()
            billRows(bills)
        }
    }

    private func billRows(_ bills: [Occurrence]) -> some View {
        ForEach(bills) { bill in
            let cycleLabel = store.ledger.plans.first(where: { $0.id == bill.key.plan })?
                .scheduleAt(bill.key.index).schedule?.cycle.title
            BillRow(bill: bill, cycleLabel: cycleLabel, today: store.today,
                    detail: { detail(bill.key) }, pay: { _ = store.pay(bill.key) })
                .billListRow()
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if bill.balance > 0 {
                        Button(L.text("bill.partial")) { quick = .init(key: bill.key, kind: .partial) }
                            .tint(Palette.green).accessibilityIdentifier("bill.partial." + bill.id)
                        if bill.payments.isEmpty {
                            Button(L.text("bill.skip")) { quick = .init(key: bill.key, kind: .skip) }
                                .tint(.gray).accessibilityIdentifier("bill.skip." + bill.id)
                        }
                    }
                }
        }
    }
}

extension View {
    func billListRow() -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    func billSectionRow() -> some View {
        listRowInsets(EdgeInsets(top: 9, leading: 19, bottom: 1, trailing: 19))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

@MainActor struct BillRow: View {
    @EnvironmentObject private var store: BillStore
    var bill: Occurrence
    var cycleLabel: String?
    var today: BillDay
    var detail: () -> Void
    var pay: () -> Void

    private var subtitle: String {
        if bill.skipped { return bill.due.label + " · " + L.text("bill.skipped") }
        if bill.balance == 0 { return bill.due.label + " · " + L.text("bill.paid") }
        if bill.due < today { return bill.due.label + " · " + L.format("bill.late", bill.due.distance(to: today)) }
        return [bill.due.label, cycleLabel].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 3) {
            Button(action: detail) {
                HStack(spacing: 9) {
                    CategoryTile(category: bill.terms.category)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bill.balance > 0 ? store.ledger.planName(for: bill) ?? bill.terms.name : bill.terms.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Money.display(bill.paid > 0 && bill.balance > 0 ? bill.balance : bill.terms.amount,
                                           bill.terms.currency))
                            .font(.system(.subheadline, design: .rounded, weight: .semibold))
                            .monospacedDigit().minimumScaleFactor(0.65)
                        Text(bill.terms.currency).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, bill.balance == 0 ? 10 : 0)
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("bill.detail." + bill.id)
            if bill.balance > 0 {
                Button(action: pay) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(8)
                        .background(Palette.green.opacity(0.12), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L.format("bill.payNamed", bill.terms.name))
                .accessibilityIdentifier("bill.pay." + bill.id)
            }
        }
        .modifier(Card())
    }
}

@MainActor struct OlderBills: View {
    @EnvironmentObject private var store: BillStore
    var close: () -> Void
    var detail: (BillKey) -> Void

    var body: some View {
        VStack(spacing: 10) {
            ScreenHeader(title: L.text("home.older"), id: "older", close: close).padding(.horizontal, 18)
            List {
                ForEach(store.ledger.allBefore(store.today.firstOfMonth).filter { $0.balance > 0 }) { bill in
                    BillRow(bill: bill, today: store.today, detail: { detail(bill.key) }, pay: { _ = store.pay(bill.key) })
                        .billListRow()
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        }
    }
}
