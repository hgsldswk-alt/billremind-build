import Foundation

struct LedgerSync: Codable {
    enum ConflictChoice: Equatable { case local, remote }

    struct Bill: Equatable {
        let plan: Plan
        let records: [String: Occurrence]
    }

    struct Preview {
        let document: LedgerSync
        let conflicts: Int
    }

    static let maximumBytes = 25_000_000
    var version = 1
    var ledger: Ledger
    var revisions: [String: [UUID: Int]] = [:]

    private var bills: [UUID: Bill] {
        let records = Dictionary(grouping: ledger.records.values, by: { $0.key.plan })
        return Dictionary(uniqueKeysWithValues: ledger.plans.map { plan in
            (plan.id, Bill(plan: plan, records: Dictionary(uniqueKeysWithValues: (records[plan.id] ?? []).map { ($0.id, $0) })))
        })
    }

    private var categories: [UUID: BillCategory] { Self.byID(ledger.customCategories ?? []) }
    private var income: [UUID: IncomeEntry] { Self.byID(ledger.income ?? []) }

    private static func byID<Value: Identifiable>(_ values: [Value]) -> [UUID: Value] where Value.ID == UUID {
        Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
    }

    func validate() throws {
        guard version == 1, revisions.count <= 150_000 else { throw LedgerIssue.version }
        for (key, counters) in revisions {
            guard let prefix = key.first, "bci".contains(prefix), UUID(uuidString: String(key.dropFirst())) != nil,
                  (1...64).contains(counters.count), counters.values.allSatisfy({ (1...Int.max / 2).contains($0) })
            else { throw LedgerIssue.invalid }
        }
        try ledger.validate()
    }

    func updated(to ledger: Ledger, by device: UUID) -> LedgerSync {
        var next = LedgerSync(ledger: ledger, revisions: revisions)
        func recordChanges<Value: Equatable>(_ prefix: String, _ before: [UUID: Value], _ after: [UUID: Value]) {
            for id in Set(before.keys).union(after.keys) where before[id] != after[id] {
                next.revisions[prefix + id.uuidString, default: [:]][device, default: 0] += 1
            }
        }
        if self.ledger.plans != ledger.plans || self.ledger.records != ledger.records { recordChanges("b", bills, next.bills) }
        recordChanges("c", categories, next.categories)
        recordChanges("i", income, next.income)
        return next
    }

    func merging(_ remote: LedgerSync, conflicts choice: ConflictChoice = .local) throws -> Preview {
        try remote.validate()
        var next = ledger
        var mergedRevisions = revisions
        var conflicts = 0

        func merge<Value: Equatable>(_ prefix: String, _ left: [UUID: Value], _ right: [UUID: Value]) -> [Value] {
            let tombstones = Set(revisions.keys).union(remote.revisions.keys).compactMap { key in
                key.hasPrefix(prefix) ? UUID(uuidString: String(key.dropFirst())) : nil
            }
            return Set(left.keys).union(right.keys).union(tombstones).sorted { $0.uuidString < $1.uuidString }.compactMap { id in
                let key = prefix + id.uuidString
                let localValue = left[id]
                let remoteValue = right[id]
                let a = revisions[key] ?? [:]
                let b = remote.revisions[key] ?? [:]
                if !b.isEmpty { mergedRevisions[key] = a.merging(b, uniquingKeysWith: max) }
                if localValue == remoteValue { return localValue }
                if localValue == nil && a.isEmpty { return remoteValue }
                if remoteValue == nil && b.isEmpty { return localValue }
                if a.isEmpty && !b.isEmpty { return remoteValue }
                if b.isEmpty && !a.isEmpty { return localValue }
                let localAhead = a.contains { $0.value > b[$0.key, default: 0] }
                let remoteAhead = b.contains { $0.value > a[$0.key, default: 0] }
                if localAhead != remoteAhead { return localAhead ? localValue : remoteValue }
                conflicts += 1
                return choice == .local ? localValue : remoteValue
            }
        }

        let result = merge("b", bills, remote.bills)
        next.plans = result.map(\.plan)
        next.records = result.reduce(into: [:]) { $0.merge($1.records, uniquingKeysWith: { previous, _ in previous }) }
        let mergedCategories = merge("c", categories, remote.categories)
        let mergedIncome = merge("i", income, remote.income)
        next.customCategories = mergedCategories.isEmpty ? nil : mergedCategories
        next.income = mergedIncome.isEmpty ? nil : mergedIncome
        let document = LedgerSync(ledger: next, revisions: mergedRevisions)
        try document.validate()
        return Preview(document: document, conflicts: conflicts)
    }

    static func read(_ data: Data) throws -> LedgerSync {
        guard (1...maximumBytes).contains(data.count) else { throw LedgerIssue.file }
        let document = try JSONDecoder().decode(Self.self, from: data)
        try document.validate()
        return document
    }
}
