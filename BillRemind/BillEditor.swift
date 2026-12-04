import SwiftUI

enum EndRule: String, CaseIterable {
    case never, date, count
}

@MainActor struct BillEditor: View {
    @EnvironmentObject private var store: BillStore
    var bill: Occurrence?
    var paywall: () -> Void
    var finish: (Bool) -> Void

    @State private var name = ""
    @State private var amount = ""
    @State private var currency = "USD"
    @State private var category = Category.other
    @State private var categoryChosen = false
    @State private var customCategory: UUID?
    @State private var creatingCategory = false
    @State private var categoryName = ""
    @State private var subscription = false
    @State private var subscriptionChosen = false
    @State private var autoPay = false
    @State private var cycle = Cycle.monthly
    @State private var date = Date()
    @State private var interval = 1
    @State private var end = EndRule.never
    @State private var endDate = Date()
    @State private var count = 12
    @State private var monthEnd = false
    @State private var note = ""
    @State private var paymentAddress = ""
    @State private var account = ""
    @State private var reminders = [Reminder()]
    @State private var originalSchedule: Schedule?
    @State private var cadence: Schedule?
    @State private var originalReminders = [Reminder()]
    @State private var loaded = false
    @State private var more = false
    @FocusState private var focus: Field?
    private enum Field: Hashable { case name, amount, note }

    var body: some View {
        VStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 10) {
                IconButton(icon: "xmark", title: L.text("action.close"), id: "editor.close") { finish(false) }
                Text(L.text(bill == nil ? "editor.add" : "editor.future"))
                    .font(.largeTitle.bold()).accessibilityIdentifier("editor.title").accessibilityAddTraits(.isHeader)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    basics
                    if bill == nil {
                        Text(L.text("editor.hint")).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(L.text("editor.futureHint")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { more.toggle() }
                    } label: {
                        Label(L.text("editor.more"), systemImage: more ? "chevron.up" : "chevron.down")
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("editor.more")
                    if more { options }
                }
                .padding(19)
            }
            .scrollDismissesKeyboard(.interactively)
            PrimaryButton(title: L.text("editor.save"), icon: "checkmark", id: "editor.save", action: save)
                .padding(.horizontal, 19)
                .padding(.bottom, 5)
        }
        .onAppear(perform: prepare)
    }

    private var basics: some View {
        VStack(spacing: 0) {
            field("editor.name") {
                TextField(L.text("editor.name"), text: $name)
                    .multilineTextAlignment(.trailing).submitLabel(.next)
                    .focused($focus, equals: .name).onSubmit { focus = .amount }
                    .accessibilityIdentifier("editor.name")
                    .onChange(of: name) { _, value in
                        if !categoryChosen { category = Category.infer(value); customCategory = nil }
                        if !subscriptionChosen { subscription = category.subscription }
                    }
            }
            Divider()
            field("editor.amount") {
                TextField("0", text: $amount)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                    .foregroundStyle(Palette.green)
                    .focused($focus, equals: .amount).accessibilityLabel(L.text("editor.amount"))
                    .accessibilityIdentifier("editor.amount")
                CurrencyPicker(code: $currency, id: "editor.currency")
            }
            Divider()
            field("editor.cycle") {
                Menu {
                    ForEach(Cycle.allCases) { item in
                        Button(item.title) { cycle = item }
                            .accessibilityIdentifier("cycle." + item.rawValue)
                    }
                } label: {
                    Label(cycle.title, systemImage: "chevron.right")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("editor.cycle")
            }
            if cycle.custom {
                Divider()
                Stepper(L.format("editor.interval", interval), value: $interval, in: 1...3650)
                    .accessibilityIdentifier("editor.interval")
            }
            Divider()
            DatePicker(L.text(bill == nil ? "editor.due" : "editor.nextDue"), selection: $date,
                       in: BillDay(1900, 1, 1).localDate...BillDay(9999, 12, 31).localDate,
                       displayedComponents: .date)
                .environment(\.calendar, BillDay.calendar())
                .frame(minHeight: 51).accessibilityIdentifier("editor.due")
            Divider()
            field("editor.category") {
                Menu {
                    ForEach(Category.allCases) { item in
                        Button(item.title) {
                            categoryChosen = true
                            category = item
                            customCategory = nil
                            creatingCategory = false
                            if !subscriptionChosen { subscription = item.subscription }
                        }.accessibilityIdentifier("editor.category." + item.rawValue)
                    }
                    ForEach((store.ledger.customCategories ?? []).filter { !$0.archived }) { item in
                        Button(item.name) { selectCategory(item) }
                    }
                    Button(L.text("category.new"), systemImage: "plus") {
                        guard store.canUse(.customCategory) else { gate(); return }
                        creatingCategory = true
                        categoryName = ""
                    }
                } label: {
                    HStack(spacing: 7) {
                        CategoryTile(category: category)
                        Text((store.ledger.customCategories ?? []).first { $0.id == customCategory }?.name ?? category.title)
                            .lineLimit(2)
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("editor.category")
            }
            if creatingCategory {
                HStack {
                    TextField(L.text("category.name"), text: $categoryName).textFieldStyle(.roundedBorder)
                    IconButton(icon: "checkmark", title: L.text("category.new"), id: "editor.categorySave") {
                        let item = BillCategory(name: BillTools.clean(categoryName))
                        if store.change({ try $0.saveCategory(item) }, perks: [.customCategory]) { selectCategory(item) }
                    }
                    IconButton(icon: "xmark", title: L.text("action.close"), id: "editor.categoryCancel") { creatingCategory = false }
                }
            }
        }
        .padding(.horizontal, 13)
        .modifier(Card())
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(L.text("editor.subscription"), isOn: $subscription).accessibilityIdentifier("editor.subscription")
                .onChange(of: subscription) { _, value in
                    if value != category.subscription { subscriptionChosen = true }
                }
            Toggle(L.text("editor.autoPay"), isOn: $autoPay).accessibilityIdentifier("editor.autoPay")
            Text(L.text("editor.autoPayHint")).font(.footnote).foregroundStyle(.secondary)
            TextField(L.text("editor.note"), text: $note, axis: .vertical).lineLimit(2...5)
                .textFieldStyle(.roundedBorder).focused($focus, equals: .note).accessibilityIdentifier("editor.note")
            if bill == nil {
                PaymentFields(address: $paymentAddress, account: $account)
            }
            if cycle != .once {
                if cycle.monthlyBasis {
                    Toggle(L.text("editor.monthEnd"), isOn: $monthEnd).accessibilityIdentifier("editor.monthEnd")
                }
                Picker(L.text("editor.end"), selection: $end) {
                    ForEach(EndRule.allCases, id: \.self) { item in
                        Text(L.text("end." + item.rawValue)).tag(item)
                            .accessibilityIdentifier("editor.end." + item.rawValue)
                    }
                }.accessibilityIdentifier("editor.end")
                if end == .date {
                    DatePicker(L.text("editor.endDay"), selection: $endDate, displayedComponents: .date)
                        .environment(\.calendar, BillDay.calendar()).accessibilityIdentifier("editor.endDay")
                }
                if end == .count {
                    Stepper(L.format("editor.count", count), value: $count, in: 1...10000)
                        .accessibilityIdentifier("editor.endCount")
                }
            }
            Divider()
            ReminderFields(reminders: $reminders, original: originalReminders, paywall: gate)
        }
        .padding(13).modifier(Card())
    }

    private func field<Content: View>(_ key: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 5) {
            Text(L.text(key)).font(.subheadline)
            Spacer(minLength: 8)
            content()
        }
        .frame(minHeight: 51)
    }

    private func prepare() {
        guard !loaded else { return }
        loaded = true
        currency = store.ledger.preferences.currency
        date = store.today.localDate
        endDate = date
        guard let bill, let plan = store.ledger.plans.first(where: { $0.id == bill.key.plan }) else {
            if !Launch.storeDemo && !Launch.testing { focus = .name }
            if Launch.storeDemo {
                name = Category.phone.title
                currency = "USD"
                amount = Money.edit(4900, currency)
                category = .phone
            }
            return
        }
        let index = plan.editBoundary(after: bill.key.index, today: store.today)
        let revision = plan.scheduleAt(index)
        let terms = plan.revision(index).terms
        var schedule = revision.schedule ?? Schedule(anchor: bill.due)
        let remaining = schedule.endCount.map { max(1, $0 - (index - revision.from)) }
        if !schedule.cycle.custom { schedule.interval = 1 }
        if let next = plan.date(index) {
            var base = schedule
            base.cadenceOffset = (base.cadenceOffset ?? 0) + index - revision.from
            cadence = base
            schedule.anchor = next
        } else {
            schedule.anchor = max(store.today.adding(days: 1), bill.due.adding(days: 1))
        }
        schedule.cadenceOffset = nil
        schedule.endCount = remaining
        originalSchedule = schedule
        name = plan.displayName ?? terms.name
        amount = Money.edit(terms.amount, terms.currency)
        currency = terms.currency
        categoryChosen = true
        category = terms.category
        customCategory = terms.customCategory
        subscriptionChosen = true
        subscription = terms.subscription
        autoPay = terms.autoPay == true
        note = terms.note
        reminders = terms.reminders
        originalReminders = terms.reminders
        cycle = schedule.cycle
        date = schedule.anchor.localDate
        interval = schedule.interval
        monthEnd = schedule.monthEnd
        end = schedule.endDay != nil ? .date : remaining != nil ? .count : .never
        endDate = (schedule.endDay ?? schedule.anchor).localDate
        count = remaining ?? 12
    }

    private func gate() {
        focus = nil
        paywall()
    }

    private func selectCategory(_ item: BillCategory) {
        creatingCategory = false
        categoryChosen = true
        category = .other
        customCategory = item.id
    }

    private func save() {
        guard let minor = Money.amount(amount, code: currency) else {
            store.notice = L.text("error.amount")
            return
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Terms(name: clean, amount: minor, currency: currency, category: category,
                          subscription: subscription, note: note, reminders: reminders, autoPay: autoPay ? true : nil,
                          customCategory: customCategory)
        var schedule = Schedule(anchor: BillDay(date), cycle: cycle, interval: cycle.custom ? interval : 1,
                                monthEnd: cycle.monthlyBasis && monthEnd,
                                endDay: cycle != .once && end == .date ? BillDay(endDate) : nil,
                                endCount: cycle != .once && end == .count ? count : nil)
        let scheduleUnchanged = schedule == originalSchedule
        if !scheduleUnchanged, let originalSchedule, let cadence,
           schedule.anchor == originalSchedule.anchor, schedule.cycle == originalSchedule.cycle,
           schedule.interval == originalSchedule.interval, schedule.monthEnd == originalSchedule.monthEnd {
            schedule.anchor = cadence.anchor
            schedule.cadenceOffset = cadence.cadenceOffset
        }
        guard terms.valid, schedule.valid, schedule.date(0) != nil else { store.notice = L.text("error.invalid"); return }
        let perks = ReminderFields.perks(from: originalReminders, to: reminders)
        guard perks.allSatisfy(store.canUse), bill != nil || store.slots > 0 else { gate(); return }
        focus = nil
        if let bill {
            let day = store.today
            if store.change({
                try $0.revise(after: bill.key, terms: terms, schedule: scheduleUnchanged ? nil : schedule, today: day)
            }, perks: perks) {
                if !reminders.isEmpty { store.requestNotificationPermission() }
                finish(true)
            }
        } else {
            let tools = BillTools(paymentAddress: BillTools.optionalText(paymentAddress), account: BillTools.optionalText(account))
            guard tools.valid else { store.notice = L.text("payment.invalid"); return }
            var plan = Plan(terms: terms, schedule: schedule)
            if tools.paymentAddress != nil || tools.account != nil { plan.billTools = tools }
            if store.add([plan], perks: perks) { finish(true) }
        }
    }
}

struct CurrencyPicker: View {
    @Binding var code: String
    var id: String
    private let frequent = ["USD", "CNY", "JPY", "TWD", "HKD", "EUR", "GBP", "CAD", "AUD"]

    var body: some View {
        Menu {
            ForEach(frequent, id: \.self) { option($0) }
            Menu(L.text("editor.otherCurrencies")) {
                ForEach(Money.codes.filter { !frequent.contains($0) }, id: \.self) { option($0) }
            }.accessibilityIdentifier(id + ".more")
        } label: {
            Label(code, systemImage: "chevron.down").font(.subheadline.weight(.semibold))
                .frame(minHeight: 44).padding(.horizontal, 5).contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    private func option(_ value: String) -> some View {
        Button(value) { code = value }.accessibilityIdentifier(id + "." + value)
    }
}

@MainActor struct ReminderFields: View {
    @EnvironmentObject private var store: BillStore
    @Binding var reminders: [Reminder]
    var original: [Reminder]
    var paywall: () -> Void

    static func perks(from original: [Reminder], to next: [Reminder]) -> Set<Perk> {
        var perks = Set<Perk>()
        if next.count > max(1, original.count) { perks.insert(.multiple) }
        if next.contains(where: { $0.customTime && !original.contains($0) }) { perks.insert(.customTime) }
        return perks
    }

    var body: some View {
        Toggle(L.text("notifications.title"), isOn: Binding(
            get: { !reminders.isEmpty }, set: { reminders = $0 ? [Reminder()] : [] }))
            .accessibilityIdentifier("editor.reminder")
        ForEach(reminders.indices, id: \.self) { index in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Menu {
                        ForEach([0, 1, 3, 7], id: \.self) { days in
                            Button(dayLabel(days)) { reminders[index].days = days }
                                .accessibilityIdentifier("editor.advance.\(index).\(days)")
                        }
                    } label: {
                        Label(dayLabel(reminders[index].days), systemImage: "bell")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("editor.advance.\(index)")
                    Spacer()
                    if reminders.count > 1 {
                        IconButton(icon: "minus.circle", title: L.text("action.remove"),
                                   id: "editor.removeReminder.\(index)") { reminders.remove(at: index) }
                    }
                }
                if store.canUse(.customTime) || original.contains(where: \.customTime) {
                    DatePicker(L.text("editor.time"), selection: timeBinding(index), displayedComponents: .hourAndMinute)
                        .accessibilityIdentifier("editor.time.\(index)")
                    Stepper(dayLabel(reminders[index].days), value: $reminders[index].days, in: 0...365)
                        .accessibilityIdentifier("editor.customAdvance.\(index)")
                } else {
                    ActionRow(title: L.text("perk.customTime"), icon: "lock", id: "editor.customTime", action: paywall)
                }
            }
        }
        if !reminders.isEmpty && reminders.count < 3 {
            ActionRow(title: L.text("editor.addReminder"), icon: "bell.badge", id: "editor.addReminder") {
                guard reminders.count < max(1, original.count) || store.canUse(.multiple) else { paywall(); return }
                if let days = [0, 1, 3, 7].first(where: { day in !reminders.contains(Reminder(days: day)) }) {
                    reminders.append(Reminder(days: days))
                }
            }
        }
    }

    private func dayLabel(_ days: Int) -> String {
        days == 0 ? L.text("editor.sameDay") : L.format("editor.daysEarly", days)
    }

    private func timeBinding(_ index: Int) -> Binding<Date> {
        Binding {
            let reminder = reminders[index]
            return BillDay.today.fire(hour: reminder.hour, minute: reminder.minute) ?? Date()
        } set: { time in
            let parts = BillDay.calendar().dateComponents([.hour, .minute], from: time)
            reminders[index].hour = parts.hour ?? 9
            reminders[index].minute = parts.minute ?? 0
        }
    }
}
