import SwiftUI
import UIKit

@MainActor struct TemplateView: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var close: () -> Void
    @State private var code = ""
    @State private var export = false
    @State private var included: Set<String> = []
    @State private var amounts: [String: String] = [:]
    @State private var currency = "USD"
    @State private var reminders = true
    @FocusState private var focusing: Bool

    private var decoded: [Template] { (try? Template.decode(code)) ?? [] }

    var body: some View {
        VStack(spacing: 6) {
            ScreenHeader(title: L.text(export ? "templates.make" : "templates.title"), id: "templates", close: close)
                .padding(.horizontal, 19)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if export { exportForm } else { importForm }
                }.padding(19)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            currency = store.ledger.preferences.currency
            if !Launch.testing { focusing = true }
            if Launch.testing, let input = ProcessInfo.processInfo.environment["BILL_TEMPLATE"] { code = input }
        }
        .onChange(of: code, initial: true) { _, value in
            let ids = Set(((try? Template.decode(value)) ?? []).map(\.id))
            included = ids
            amounts = amounts.filter { ids.contains($0.key) }
        }
    }

    private var importForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("BILL1:…", text: $code)
                .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                .focused($focusing).accessibilityIdentifier("templates.code")
            if !code.isEmpty && decoded.isEmpty { Text(L.text("templates.invalid")).foregroundStyle(.secondary) }
            if !decoded.isEmpty {
                Text(L.text("templates.preview")).font(.headline).accessibilityIdentifier("templates.preview")
                HStack {
                    Text(L.text("editor.currency"))
                    Spacer()
                    CurrencyPicker(code: $currency, id: "templates.currency")
                }
                ForEach(decoded) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(isOn: selected(item.id)) {
                            HStack {
                                CategoryTile(category: item.category)
                                VStack(alignment: .leading) {
                                    Text(item.name)
                                    Text(item.cycle.title).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }.accessibilityIdentifier("templates.select." + item.id)
                        if included.contains(item.id) {
                            TextField(L.text("editor.amount"), text: Binding(
                                get: { amounts[item.id, default: ""] }, set: { amounts[item.id] = $0 }))
                                .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("templates.amount." + item.id)
                        }
                    }
                    .padding(10).modifier(Card())
                }
                Toggle(L.text("notifications.title"), isOn: $reminders).accessibilityIdentifier("templates.reminders")
                if included.count > store.slots {
                    Text(L.format("templates.slots", store.slots)).font(.footnote).foregroundStyle(.secondary)
                }
                PrimaryButton(title: L.text("templates.import"), icon: "square.and.arrow.down", id: "templates.import", action: save)
                    .disabled(included.isEmpty)
            }
            ActionRow(title: L.text("templates.make"), icon: "square.and.arrow.up", id: "templates.make") {
                focusing = false
                included.removeAll()
                export = true
            }
        }
    }

    private var exportForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.text("templates.noAmounts")).font(.subheadline).foregroundStyle(.secondary)
            ForEach(Template.all) { item in
                Toggle(item.name, isOn: selected(item.id)).accessibilityIdentifier("templates.export." + item.id)
            }
            if let result = try? Template.encode(included) {
                Text(result).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                PrimaryButton(title: L.text("templates.copy"), icon: "doc.on.doc", id: "templates.copy") {
                    UIPasteboard.general.string = result
                    store.notice = L.text("templates.copied")
                }
                ShareLink(item: result) {
                    Label(L.text("action.share"), systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("templates.share")
            } else if !included.isEmpty {
                Text(L.text("templates.tooLong")).foregroundStyle(.secondary)
            }
            ActionRow(title: L.text("templates.title"), icon: "arrow.backward", id: "templates.back") {
                export = false
                included = Set(decoded.map(\.id))
            }
        }
    }

    private func selected(_ id: String) -> Binding<Bool> {
        Binding(get: { included.contains(id) }, set: { enabled in
            if enabled { included.insert(id) } else { included.remove(id) }
        })
    }

    private func save() {
        focusing = false
        guard included.count <= store.slots else { paywall(); return }
        var plans: [Plan] = []
        for item in decoded where included.contains(item.id) {
            guard let amount = Money.amount(amounts[item.id, default: ""], code: currency) else {
                store.notice = L.text("error.amount")
                return
            }
            let terms = Terms(name: item.name, amount: amount, currency: currency, category: item.category,
                              subscription: item.category.subscription, reminders: reminders ? [Reminder()] : [])
            plans.append(Plan(terms: terms, schedule: Schedule(anchor: store.today, cycle: item.cycle)))
        }
        if store.add(plans, perks: []) { close() }
    }
}
