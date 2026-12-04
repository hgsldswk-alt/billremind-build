import CryptoKit
import Foundation

struct StatementSource: Codable, Equatable {
    let fingerprint: String
    let reference: String?

    init(_ charge: StatementCharge) {
        fingerprint = Self.hash(["data", charge.day.iso, charge.currency, String(charge.amount),
                                 StatementImport.merchantKey(charge.merchant)])
        reference = charge.bankReference.map {
            Self.hash(["reference", charge.accountReference ?? "", charge.currency, $0])
        }
    }

    var id: String { reference ?? fingerprint }

    private static func hash(_ parts: [String]) -> String {
        let input = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var valid: Bool {
        [fingerprint, reference].compactMap { $0 }.allSatisfy { value in
            value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
}

struct StatementSources {
    private var references: Set<String> = []
    private var fingerprints: Set<String> = []
    private var withoutReference: Set<String> = []

    func contains(_ source: StatementSource) -> Bool {
        if let reference = source.reference {
            return references.contains(reference) || withoutReference.contains(source.fingerprint)
        }
        return fingerprints.contains(source.fingerprint)
    }

    @discardableResult
    mutating func insert(_ source: StatementSource) -> Bool {
        guard !contains(source) else { return false }
        fingerprints.insert(source.fingerprint)
        if let reference = source.reference { references.insert(reference) }
        else { withoutReference.insert(source.fingerprint) }
        return true
    }
}

struct Reconciliation {
    struct Row: Identifiable {
        enum Status: Equatable { case available, used, indistinguishable, future }

        let charge: StatementCharge
        let source: StatementSource
        let status: Status
        let candidates: [Occurrence]
        var id: String { source.id }
    }

    struct Batch {
        let payments: [(key: BillKey, payment: UUID)]
    }

    let rows: [Row]
    let suggested: [String: BillKey]

    init(charges: [StatementCharge], ledger: Ledger, today: BillDay) {
        var used = StatementSources()
        for source in ledger.records.values.flatMap(\.payments).compactMap(\.statement) { used.insert(source) }
        let names = Dictionary(uniqueKeysWithValues: ledger.plans.compactMap { plan in
            plan.displayName.map { (plan.id, StatementImport.merchantKey($0)) }
        })
        let sources = charges.map(StatementSource.init)
        let fileGroups = Dictionary(grouping: sources, by: \.id)
        let conflicts = Set(fileGroups.compactMap { id, group -> String? in
            guard group.count > 1 else { return nil }
            return group[0].reference == nil || Set(group.map(\.fingerprint)).count > 1 ? id : nil
        })
        let referenced = Set(sources.filter { $0.reference != nil }.map(\.fingerprint))
        var seen: Set<String> = []
        var byMonth: [BillDay: [String: [Occurrence]]] = [:]
        var selections: [String: BillKey] = [:]
        var sums: [BillKey: Int64] = [:]
        var balances: [BillKey: Int64] = [:]

        rows = zip(charges, sources).compactMap { charge, source in
            guard seen.insert(source.id).inserted else { return nil }
            let status: Row.Status
            if used.contains(source) { status = .used }
            else if charge.day > today { status = .future }
            else if conflicts.contains(source.id) || (source.reference == nil && referenced.contains(source.fingerprint)) {
                status = .indistinguishable
            } else { status = .available }
            guard status == .available else { return Row(charge: charge, source: source, status: status, candidates: []) }

            let month = charge.day.firstOfMonth
            if byMonth[month] == nil {
                let open = ledger.between(month.adding(days: -7), month.adding(months: 1).adding(days: 7)).filter { $0.balance > 0 }
                byMonth[month] = Dictionary(grouping: open, by: { $0.terms.currency })
            }
            let eligible = (byMonth[month]?[charge.currency] ?? []).filter {
                charge.amount <= $0.balance && abs(charge.day.distance(to: $0.due)) <= 7
            }
            let name = StatementImport.merchantKey(charge.merchant)
            let sameMerchant = eligible.filter {
                names[$0.key.plan] == name || StatementImport.merchantKey($0.terms.name) == name
            }
            if sameMerchant.count == 1, let bill = sameMerchant.first {
                selections[source.id] = bill.key
                balances[bill.key] = bill.balance
                sums[bill.key, default: 0] += charge.amount
            }
            let matchingKeys = Set(sameMerchant.map(\.key))
            let candidates = sameMerchant + eligible.filter { !matchingKeys.contains($0.key) }
            return Row(charge: charge, source: source, status: status, candidates: candidates)
        }
        suggested = selections.filter { sums[$0.value, default: 0] <= balances[$0.value, default: 0] }
    }

    func remaining(for selection: [String: BillKey]) -> [BillKey: Int64] {
        rows.reduce(into: [:]) { balances, row in
            if let key = selection[row.id], let bill = row.candidates.first(where: { $0.key == key }) {
                balances[key, default: bill.balance] -= row.charge.amount
            }
        }
    }

    func apply(_ selection: [String: BillKey], to ledger: inout Ledger, today: BillDay) throws -> Batch {
        guard !selection.isEmpty else { throw LedgerIssue.invalid }
        var used = StatementSources()
        for source in ledger.records.values.flatMap(\.payments).compactMap(\.statement) { used.insert(source) }
        var updated = ledger
        var payments: [(key: BillKey, payment: UUID)] = []
        for row in rows {
            guard let key = selection[row.id] else { continue }
            guard row.status == .available, row.charge.day <= today,
                  let expected = row.candidates.first(where: { $0.key == key }),
                  expected == ledger.occurrence(key) else { throw LedgerIssue.balance }
            guard used.insert(row.source) else { throw LedgerIssue.duplicate }
            let payment = try updated.pay(key, amount: row.charge.amount, on: row.charge.day, statement: row.source)
            payments.append((key, payment.id))
        }
        guard payments.count == selection.count else { throw LedgerIssue.invalid }
        ledger = updated
        return Batch(payments: payments)
    }

    static func undo(_ batch: Batch, in ledger: inout Ledger) throws {
        var updated = ledger
        for item in batch.payments { try updated.undo(item.key, payment: item.payment) }
        ledger = updated
    }
}
