import SwiftUI
import UniformTypeIdentifiers

@MainActor struct CategoryManager: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var close: () -> Void
    @State private var name = ""
    @State private var editing: BillCategory?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScreenHeader(title: L.text("category.manage"), id: "categoryManager", close: close)
                TextField(L.text("category.name"), text: $name).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("categoryManager.name")
                PrimaryButton(title: L.text(editing == nil ? "category.new" : "editor.save"), icon: "tag", id: "categoryManager.save") {
                    if editing == nil && !store.canUse(.customCategory) { paywall(); return }
                    var category = editing ?? BillCategory(name: "")
                    category.name = BillTools.clean(name)
                    let perks: Set<Perk> = editing == nil ? [.customCategory] : []
                    if store.change({ try $0.saveCategory(category) }, perks: perks) { editing = nil; name = "" }
                }
                ForEach((store.ledger.customCategories ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { category in
                    HStack {
                        ActionRow(title: category.name, icon: "tag", id: "categoryManager.edit." + category.id.uuidString) {
                            editing = category; name = category.name
                        }
                        IconButton(icon: category.archived ? "arrow.uturn.backward" : "archivebox",
                                   title: L.text(category.archived ? "category.restore" : "category.archive"),
                                   id: "categoryManager.archive." + category.id.uuidString) {
                            var updated = category
                            updated.archived.toggle()
                            if store.change({ try $0.saveCategory(updated) }), editing?.id == updated.id { editing = updated }
                        }
                    }
                }
            }.padding(19)
        }
    }
}

@MainActor struct IncomeView: View {
    @EnvironmentObject private var store: BillStore
    @State var month: BillDay
    var close: () -> Void
    @State private var editing: UUID?
    @State private var name = ""
    @State private var amount = ""
    @State private var currency = Money.defaultCode
    @State private var date = Date()
    @State private var deleting = false

    init(month: BillDay, close: @escaping () -> Void) {
        _month = State(initialValue: month)
        self.close = close
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                ScreenHeader(title: L.text("income.title"), id: "income", close: close)
                HStack {
                    IconButton(icon: "chevron.left", title: L.text("home.previous"), id: "income.previous") { move(-1) }
                    Text(month.monthLabel).font(.headline)
                    IconButton(icon: "chevron.right", title: L.text("home.next"), id: "income.next") { move(1) }
                }
                let totals = store.ledger.incomeTotals(in: month)
                if !totals.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(totals.keys.sorted(), id: \.self) { code in
                            Text(L.format("report.currencyTotal", code, Money.display(totals[code, default: 0], code)))
                                .font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
                        }
                    }.padding(13).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
                }
                form
                ForEach(entries) { entry in
                    ActionRow(title: entry.name + " · " + entry.day.label + " · " + Money.display(entry.amount, entry.currency)
                              + " " + entry.currency, icon: "banknote", id: "income.entry." + entry.id.uuidString) {
                        editing = entry.id; name = entry.name; amount = Money.edit(entry.amount, entry.currency)
                        currency = entry.currency; date = entry.day.localDate
                    }
                }
            }.padding(19)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { reset() }
        .confirmationDialog(L.text("income.remove"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L.text("action.remove"), role: .destructive) {
                if let editing, store.change({ $0.income?.removeAll { $0.id == editing } }) { reset() }
            }
        }
    }

    private var entries: [IncomeEntry] {
        (store.ledger.income ?? []).filter { $0.day.firstOfMonth == month.firstOfMonth }.sorted { $0.day > $1.day }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L.text("income.name"), text: $name).textFieldStyle(.roundedBorder).accessibilityIdentifier("income.name")
            HStack {
                TextField(L.text("editor.amount"), text: $amount).keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("income.amount")
                CurrencyPicker(code: $currency, id: "income.currency")
            }
            DatePicker(L.text("income.date"), selection: $date, displayedComponents: .date)
                .environment(\.calendar, BillDay.calendar())
            PrimaryButton(title: L.text("editor.save"), icon: "checkmark", id: "income.save", action: save)
            if editing != nil {
                ActionRow(title: L.text("income.new"), icon: "plus", id: "income.new", action: reset)
                ActionRow(title: L.text("income.remove"), icon: "trash", id: "income.remove") { deleting = true }
            }
        }.padding(13).modifier(Card())
    }

    private func move(_ offset: Int) {
        let next = month.adding(months: offset)
        guard next.valid else { return }
        month = next
        reset()
    }

    private func reset() {
        editing = nil; name = ""; amount = ""; currency = store.ledger.preferences.currency
        date = (month.firstOfMonth == store.today.firstOfMonth ? store.today : month.firstOfMonth).localDate
    }

    private func save() {
        guard let value = Money.amount(amount, code: currency) else { store.notice = L.text("error.amount"); return }
        let day = BillDay(date)
        let entry = IncomeEntry(id: editing ?? UUID(), name: BillTools.clean(name), amount: value, currency: currency, day: day)
        if store.change({ try $0.saveIncome(entry) }) { month = day.firstOfMonth; reset() }
    }
}

@MainActor struct StatementView: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var close: () -> Void
    @State private var picking = false
    @State private var data: Data?
    @State private var currency = Money.defaultCode
    @State private var positive = false
    @State private var dayFirst = false
    @State private var matches: [DetectedBill] = []
    @State private var selected = Set<String>()
    @State private var subscriptions = Set<String>()
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ScreenHeader(title: L.text("statement.title"), id: "statement", close: close)
                Text(L.text("statement.hint")).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text(L.text("statement.currency"))
                    Spacer()
                    CurrencyPicker(code: $currency, id: "statement.currency")
                }.padding(12).modifier(Card())
                Toggle(L.text("statement.positive"), isOn: $positive)
                Toggle(L.text("statement.dayFirst"), isOn: $dayFirst)
                PrimaryButton(title: L.text("statement.choose"), icon: "doc.badge.plus", id: "statement.choose") { picking = true }
                if let message { Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("statement.status") }
                if !selected.isEmpty {
                    PrimaryButton(title: L.format("statement.add", selected.count), icon: "plus", id: "statement.add", action: save)
                }
                ForEach(matches) { match in candidate(match) }
            }.padding(19)
        }
        .onAppear { currency = store.ledger.preferences.currency }
        .onChange(of: currency) { _, _ in analyze() }
        .onChange(of: positive) { _, _ in analyze() }
        .onChange(of: dayFirst) { _, _ in analyze() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            do { data = try StatementImport.read(result.get()); analyze() }
            catch { data = nil; matches = []; selected = []; message = L.text("statement.invalid") }
        }
    }

    private func existing(_ match: DetectedBill) -> Bool {
        store.ledger.plans.contains { plan in
            guard plan.stopAfter == nil, let terms = plan.revisions.last?.terms else { return false }
            return terms.currency == match.latest.currency
                && StatementImport.merchantKey(plan.displayName ?? terms.name) == StatementImport.merchantKey(match.latest.merchant)
        }
    }

    private func candidate(_ match: DetectedBill) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(match.latest.merchant, systemImage: "arrow.clockwise").font(.headline)
            Text(L.format("statement.evidence", match.cycle.title, match.evidence, Money.display(match.latest.amount, match.latest.currency), match.latest.currency))
                .font(.footnote).foregroundStyle(.secondary)
            if match.increase > 0 {
                Text(L.format("price.change", Money.display(match.previous.amount, match.latest.currency),
                              Money.display(match.latest.amount, match.latest.currency)))
                    .font(.footnote).foregroundStyle(Palette.coral)
            }
            if existing(match) { Text(L.text("statement.exists")).font(.footnote).foregroundStyle(.secondary) }
            else {
                Toggle(L.text("statement.select"), isOn: membership(match.id, in: $selected))
                if selected.contains(match.id) {
                    Toggle(L.text("editor.subscription"), isOn: membership(match.id, in: $subscriptions))
                }
            }
        }.padding(13).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
    }

    private func membership(_ id: String, in selection: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { selection.wrappedValue.contains(id) }, set: { value in
            var items = selection.wrappedValue
            if value { items.insert(id) } else { items.remove(id) }
            selection.wrappedValue = items
        })
    }

    private func analyze() {
        guard let data else { return }
        selected = []; subscriptions = []
        do {
            matches = try StatementImport.detect(data, currency: currency, positiveDebits: positive, order: dayFirst ? .dayFirst : .monthFirst)
            subscriptions = Set(matches.filter { Category.infer($0.latest.merchant).subscription }.map(\.id))
            message = matches.isEmpty ? L.text("statement.empty") : nil
        } catch { matches = []; message = L.text("statement.invalid") }
    }

    private func save() {
        let plans = matches.filter { selected.contains($0.id) && !existing($0) }.compactMap {
            $0.makePlan(today: store.today, subscription: subscriptions.contains($0.id))
        }
        guard !plans.isEmpty, plans.count == selected.count else { store.notice = L.text("error.invalid"); return }
        guard plans.count <= store.slots else { paywall(); return }
        if store.add(plans, perks: []) { selected = []; message = L.text("statement.saved") }
    }
}
