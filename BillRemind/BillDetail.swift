import SwiftUI
import UserNotifications

struct RowOperation: Identifiable {
    enum Kind: String { case partial, skip, early, edit, stop, delete, rename }
    var key: BillKey
    var kind: Kind
    var id: String { key.id + "." + kind.rawValue }
}

@MainActor struct BillDetail: View {
    @EnvironmentObject private var store: BillStore
    var key: BillKey
    var paywall: () -> Void
    var close: () -> Void
    @State private var operation: RowOperation?
    @State private var editing = false
    @State private var notifications = false
    @State private var tool: BillToolPanel?

    var body: some View {
        if editing, let bill = store.ledger.occurrence(key) {
            BillEditor(bill: bill, paywall: paywall) { _ in editing = false }
        } else if notifications {
            NotificationView { notifications = false }
        } else if let tool, let bill = store.ledger.occurrence(key) {
            BillToolView(panel: tool, bill: bill, paywall: paywall) { store.notice = nil; self.tool = nil }
        } else if let bill = store.ledger.occurrence(key) {
            VStack(spacing: 5) {
                ScreenHeader(title: L.text("detail.title"), id: "detail", close: close)
                    .padding(.horizontal, 19)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary(bill)
                        if bill.balance > 0, let url = BillTools.webURL(store.ledger.tools(for: key.plan).paymentAddress) {
                            PaymentSiteRow(title: L.text("payment.open"), url: url, id: "detail.paymentSite")
                        }
                        if bill.balance > 0 {
                            PrimaryButton(title: L.text("bill.markPaid"), icon: "checkmark", id: "detail.pay") {
                                _ = store.pay(key)
                            }
                            action(.partial, title: "bill.partial", icon: "circle.lefthalf.filled")
                            action(.early, title: "bill.backdate", icon: "calendar.badge.clock")
                            if bill.payments.isEmpty { action(.skip, title: "bill.skip", icon: "forward.end") }
                        }
                        billTools(bill)
                        if !bill.terms.note.isEmpty {
                            Text(bill.terms.note).font(.subheadline).padding(13)
                                .frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
                        }
                        if !bill.payments.isEmpty { history(bill.payments) }
                        if !bill.terms.reminders.isEmpty {
                            ActionRow(title: L.text(store.status == .authorized || store.status == .provisional
                                                    ? "notifications.title" : "notifications.off"),
                                      icon: "bell", id: "detail.notifications") { notifications = true }
                        }
                        action(.edit, title: "detail.edit", icon: "pencil")
                        action(.rename, title: "detail.rename", icon: "textformat")
                        if let plan = store.ledger.plans.first(where: { $0.id == key.plan }), plan.stopAfter == nil {
                            ActionRow(title: L.text("editor.future"), icon: "calendar.badge.plus", id: "detail.future") {
                                editing = true
                            }
                            action(.stop, title: "detail.stop", icon: "archivebox")
                        }
                        action(.delete, title: "detail.delete", icon: "trash")
                    }
                    .padding(19)
                }
            }
            .sheet(item: $operation) { request in
                PaymentOperationView(request: request) {
                    operation = nil
                    if request.kind == .delete && store.ledger.occurrence(key) == nil { close() }
                }
                .presentationDetents([.medium, .large])
            }
        } else {
            ScreenHeader(title: L.text("error.notFound"), id: "detail", close: close)
                .padding(19)
        }
    }

    private func summary(_ bill: Occurrence) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CategoryTile(category: bill.terms.category)
                VStack(alignment: .leading, spacing: 3) {
                    Text(bill.terms.name).font(.title2.bold()).accessibilityIdentifier("detail.name")
                    Text(bill.due.label + " · " + bill.terms.currency).font(.subheadline).foregroundStyle(.secondary)
                    if bill.terms.customCategory != nil || store.ledger.tools(for: key.plan).account != nil {
                        Text([store.ledger.categoryName(bill.terms), store.ledger.tools(for: key.plan).account]
                            .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let name = store.ledger.planName(for: bill), name != bill.terms.name {
                        Text(name).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if bill.skipped { StatusPill(title: L.text("bill.skipped"), color: .gray) }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) { amounts(bill) }
                VStack(alignment: .leading, spacing: 10) { amounts(bill) }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
    }

    private func billTools(_ bill: Occurrence) -> some View {
        let tools = store.ledger.tools(for: bill.key.plan)
        return VStack(spacing: 9) {
            ActionRow(title: L.text("payment.details"), icon: "creditcard", id: "detail.paymentDetails") { tool = .payment }
            BillPhotosView(bill: bill)
            if bill.terms.subscription || tools.cancelledOn != nil {
                ActionRow(title: L.text(tools.cancelledOn == nil ? "cancel.title" : "cancel.recorded"),
                          icon: "arrow.uturn.backward.circle", id: "detail.cancellation") {
                    if tools.cancelledOn != nil || tools.cancellationDeadline != nil || tools.cancellationSteps != nil
                        || tools.cancellationAddress != nil || store.canUse(.cancellation) { tool = .cancellation }
                    else { paywall() }
                }
                if tools.cancelledOn == nil {
                    ActionRow(title: L.text("price.title"), icon: "bell.badge", id: "detail.price") {
                        if tools.priceAlerts != nil || store.canUse(.priceAlert) { tool = .price }
                        else { paywall() }
                    }
                }
            }
            ActionRow(title: L.text("negotiation.title"), icon: "text.bubble", id: "detail.negotiation") {
                if tools.negotiation != nil || store.canUse(.negotiation) { tool = .negotiation }
                else { paywall() }
            }
        }
    }

    private func amounts(_ bill: Occurrence) -> some View {
        ForEach([("bill.due", bill.terms.amount), ("bill.paid", bill.paid), ("bill.balance", bill.balance)], id: \.0) { key, amount in
            VStack(alignment: .leading, spacing: 4) {
                Text(L.text(key)).font(.caption).foregroundStyle(.secondary)
                Text(Money.display(amount, bill.terms.currency)).font(.headline).monospacedDigit()
                    .accessibilityIdentifier("detail.amount." + key)
            }
        }
    }

    private func action(_ action: RowOperation.Kind, title: String, icon: String) -> some View {
        ActionRow(title: L.text(title), icon: icon, id: "detail." + action.rawValue) {
            operation = RowOperation(key: key, kind: action)
        }
    }

    private func history(_ payments: [Payment]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L.text("detail.history")).font(.headline)
            ForEach(payments.sorted { $0.day < $1.day }) { payment in
                HStack {
                    Text(payment.day.label).font(.subheadline)
                    Spacer()
                    if let bill = store.ledger.occurrence(key) {
                        Text(Money.display(payment.amount, bill.terms.currency)).monospacedDigit()
                    }
                    IconButton(icon: "arrow.uturn.backward", title: L.text("action.undo"),
                               id: "detail.undo." + payment.id.uuidString) { store.undo(key, payment: payment.id) }
                }
            }
        }
        .padding(14).modifier(Card())
    }
}

@MainActor struct PaymentOperationView: View {
    @EnvironmentObject private var store: BillStore
    var request: RowOperation
    var close: () -> Void
    @State private var amount = ""
    @State private var name = ""
    @State private var note = ""
    @State private var date = Date()
    @State private var message: String?

    var body: some View {
        let kind = request.kind
        let title = L.text("operation." + kind.rawValue)
        if let bill = store.ledger.occurrence(request.key) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    ScreenHeader(title: title, id: "operation", close: close)
                    if [.partial, .edit, .early].contains(kind) {
                        TextField(L.text("editor.amount"), text: $amount)
                            .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("operation.amount")
                        Text(bill.terms.currency).font(.caption).foregroundStyle(.secondary)
                    }
                    if kind == .edit || kind == .early {
                        DatePicker(L.text(kind == .edit ? "detail.dueDate" : "detail.paidDate"),
                                   selection: $date, in: BillDay(1900, 1, 1).localDate ...
                                    (kind == .early ? Date() : BillDay(9999, 12, 31).localDate),
                                   displayedComponents: .date)
                            .environment(\.calendar, BillDay.calendar()).accessibilityIdentifier("operation.date")
                    }
                    if kind == .edit {
                        TextField(L.text("editor.note"), text: $note, axis: .vertical)
                            .textFieldStyle(.roundedBorder).accessibilityIdentifier("operation.note")
                    }
                    if kind == .rename {
                        TextField(L.text("editor.name"), text: $name)
                            .textFieldStyle(.roundedBorder).accessibilityIdentifier("operation.name")
                    }
                    if [.stop, .delete, .skip].contains(kind) {
                        Text(L.text("operation.info." + kind.rawValue)).foregroundStyle(.secondary)
                    }
                    if let message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
                    PrimaryButton(title: L.text("action.confirm"), icon: "checkmark", id: "operation.confirm") { apply(bill) }
                }
                .padding(19)
            }
            .onAppear {
                if kind == .early { amount = Money.edit(bill.balance, bill.terms.currency) }
                if kind == .edit {
                    amount = Money.edit(bill.terms.amount, bill.terms.currency)
                    date = bill.due.localDate
                    note = bill.terms.note
                }
                if kind == .rename { name = store.ledger.planName(for: bill) ?? bill.terms.name }
            }
        } else {
            ScreenHeader(title: title, id: "operation", close: close).padding(19)
        }
    }

    private func apply(_ bill: Occurrence) {
        let key = bill.key
        let chosenDay = BillDay(date)
        let minor = Money.amount(amount, code: bill.terms.currency)
        let succeeded: Bool
        switch request.kind {
        case .partial, .early:
            guard let minor else { message = L.text("error.amount"); return }
            succeeded = store.pay(key, amount: minor, day: request.kind == .early ? chosenDay : nil)
        case .edit:
            guard let minor else { message = L.text("error.amount"); return }
            succeeded = store.change { try $0.editOccurrence(key, due: chosenDay, amount: minor, note: note) }
        case .skip:
            succeeded = store.change { try $0.skip(key) }
        case .stop:
            let today = store.today
            succeeded = store.change { try $0.stop(after: key, today: today) }
        case .delete:
            succeeded = store.change { $0.delete(key.plan) }
        case .rename:
            succeeded = store.change { try $0.rename(key.plan, name: name) }
        }
        if succeeded { close() } else {
            message = store.notice
            store.notice = nil
        }
    }
}
