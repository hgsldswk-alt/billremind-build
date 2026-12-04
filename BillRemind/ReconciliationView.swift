import SwiftUI
import UniformTypeIdentifiers

@MainActor struct ReconciliationView: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var close: () -> Void
    @State private var picking = false
    @State private var data: Data?
    @State private var currency = Money.defaultCode
    @State private var positive = false
    @State private var dayFirst = false
    @State private var preview: Reconciliation?
    @State private var selection: [String: BillKey] = [:]
    @State private var batch: Reconciliation.Batch?
    @State private var message: String?

    var body: some View {
        let remaining = preview?.remaining(for: selection) ?? [:]
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ScreenHeader(title: L.text("reconcile.title"), id: "reconcile", close: close)
                if !store.hasPro {
                    EmptyIllustration(title: L.text("reconcile.premium"), message: L.text("reconcile.hint"))
                    PrimaryButton(title: L.text("purchase.title"), icon: "lock", id: "reconcile.unlock", action: paywall)
                } else if let preview {
                    previewHeader(preview)
                    ForEach(preview.rows) { row in
                        transactionRow(row, remaining: remaining)
                    }
                } else {
                    fileOptions
                }
            }.padding(19)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.hasPro && preview != nil && !selection.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    let over = remaining.values.contains { $0 < 0 }
                    Text(over ? L.text("reconcile.over") : L.format("reconcile.willSettle", remaining.values.filter { $0 == 0 }.count))
                        .font(.caption).foregroundStyle(.secondary)
                    PrimaryButton(title: L.format("reconcile.apply", selection.count), icon: "checkmark.circle",
                                  id: "reconcile.apply", action: save)
                        .disabled(over).opacity(over ? 0.5 : 1)
                }
                .padding(.horizontal, 19).padding(.vertical, 8).background(.regularMaterial)
            }
        }
        .onAppear { currency = store.ledger.preferences.currency }
        .task(id: store.hasPro) {
            if Launch.featureDemo && store.hasPro && data == nil {
                data = Data("""
                date,merchant,debit,currency,transaction_id
                \(store.today.iso),\(Self.quoted(Category.power.title)),40.00,USD,power-one
                \(store.today.iso),\(Self.quoted(Category.power.title)),42.60,USD,power-two
                \(store.today.iso),\(Self.quoted(Category.phone.title)),49.00,USD,phone-one
                """.utf8)
                analyze()
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard store.hasPro else { return }
            do {
                data = try StatementImport.read(result.get())
                analyze()
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                data = nil
                preview = nil
                selection = [:]
                message = L.text("statement.invalid")
            }
        }
    }

    private var fileOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message { Text(message).font(.subheadline).accessibilityIdentifier("reconcile.message") }
            Text(L.text("reconcile.hint")).font(.subheadline).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L.text("statement.currency"))
                    Spacer()
                    CurrencyPicker(code: $currency, id: "reconcile.currency")
                }
                Toggle(L.text("statement.positive"), isOn: $positive)
                Toggle(L.text("statement.dayFirst"), isOn: $dayFirst)
            }.padding(13).modifier(Card())
            PrimaryButton(title: L.text("statement.choose"), icon: "doc.badge.plus", id: "reconcile.choose") { picking = true }
            if data != nil {
                ActionRow(title: L.text("reconcile.recheck"), icon: "arrow.clockwise", id: "reconcile.recheck", action: { analyze() })
            }
            if batch != nil { undoButton }
        }
    }

    private func previewHeader(_ preview: Reconciliation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                FinanceTile(symbol: "checklist", color: Palette.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.text("reconcile.preview")).font(.headline).accessibilityIdentifier("reconcile.preview")
                    Text(L.format("reconcile.counts", preview.rows.count, selection.count))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                IconButton(icon: "slider.horizontal.3", title: L.text("reconcile.options"), id: "reconcile.options") {
                    self.preview = nil
                    message = nil
                }
            }
            if let message { Text(message).font(.subheadline).accessibilityIdentifier("reconcile.message") }
            if batch != nil { undoButton }
            if preview.rows.isEmpty { Text(L.text("reconcile.empty")).font(.footnote).foregroundStyle(.secondary) }
        }.padding(12).modifier(Card())
    }

    private var undoButton: some View {
        ActionRow(title: L.text("reconcile.undo"), icon: "arrow.uturn.backward", id: "reconcile.undo") {
            guard let batch, store.undoReconciliation(batch) else { return }
            self.batch = nil
            analyze(message: L.text("reconcile.undone"))
        }
    }

    private func transactionRow(_ row: Reconciliation.Row, remaining: [BillKey: Int64]) -> some View {
        let key = selection[row.id]
        let chosen = row.candidates.first { $0.key == key }
        let state: (key: String, color: Color) = switch row.status {
        case .used: ("reconcile.used", Palette.blue)
        case .indistinguishable: ("reconcile.duplicateRows", Palette.gold)
        case .future: ("reconcile.future", Palette.gold)
        case .available: chosen != nil ? ("reconcile.selected", Palette.green) : ("reconcile.manual", Palette.gold)
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                FinanceTile(symbol: "building.columns", color: state.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.charge.merchant).font(.headline)
                    Text(row.charge.day.label + " · " + row.charge.currency).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 5)
                Text(Money.display(row.charge.amount, row.charge.currency))
                    .font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
            }
            StatusPill(title: L.text(state.key), color: state.color)
            if let chosen, let left = remaining[chosen.key] {
                Text(billLabel(chosen)).font(.subheadline.weight(.medium))
                Text(L.format("reconcile.remaining", Money.display(left, row.charge.currency)))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !row.candidates.isEmpty {
                Menu {
                    if chosen != nil {
                        Button(L.text("reconcile.exclude")) { selection.removeValue(forKey: row.id) }
                    }
                    ForEach(row.candidates) { bill in
                        Button(billLabel(bill)) { selection[row.id] = bill.key }
                    }
                } label: {
                    Label(L.text(chosen == nil ? "reconcile.pickBill" : "reconcile.changeBill"), systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).frame(minHeight: 44)
                        .background(Palette.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityIdentifier("reconcile.pick." + row.id)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(row.status == .used ? "reconcile.usedRow" : "reconcile.row." + row.id)
    }

    private func billLabel(_ bill: Occurrence) -> String {
        L.format("reconcile.bill", bill.terms.name, bill.due.label, Money.display(bill.balance, bill.terms.currency))
    }

    private func analyze(message: String? = nil) {
        guard let data, store.hasPro else { return }
        do {
            let charges = try StatementImport.charges(data, currency: currency, positiveDebits: positive,
                                                       order: dayFirst ? .dayFirst : .monthFirst, preferOriginalCurrency: true)
            let next = Reconciliation(charges: charges, ledger: store.ledger, today: store.today)
            self.message = message
            selection = next.suggested
            preview = next
        } catch {
            self.message = L.text("statement.invalid")
            selection = [:]
            preview = nil
        }
    }

    private func save() {
        guard let preview, let applied = store.reconcile(preview, selection: selection) else { return }
        batch = applied
        analyze(message: L.format("reconcile.applied", applied.payments.count))
        selection = [:]
    }

    private static func quoted(_ field: String) -> String {
        "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
