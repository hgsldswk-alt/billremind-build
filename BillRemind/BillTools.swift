import Foundation

struct BillCategory: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var archived = false
}

struct IncomeEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var amount: Int64
    var currency: String
    var day: BillDay

    var valid: Bool {
        BillTools.validLabel(name) && (1...Money.limit).contains(amount) && Money.codes.contains(currency) && day.valid
    }
}

struct BillPhoto: Codable, Equatable, Identifiable {
    static let maximumBytes = 750_000
    static let ledgerBudget = 12_000_000
    var id = UUID()
    var jpeg: Data

    var valid: Bool {
        (4...Self.maximumBytes).contains(jpeg.count) && jpeg.starts(with: [0xFF, 0xD8, 0xFF])
            && jpeg.suffix(2).elementsEqual([0xFF, 0xD9])
    }
}

struct Negotiation: Codable, Equatable {
    var original: Int64
    var target: Int64
    var currency: String
    var note: String
    var accepted: Bool

    var savings: Int64 { original - target }
    var valid: Bool {
        (1...Money.limit).contains(original) && (1...original).contains(target)
            && Money.codes.contains(currency) && note.count <= 2000
    }
}

struct BillTools: Codable, Equatable {
    var paymentAddress: String?
    var account: String?
    var cancellationAddress: String?
    var cancellationSteps: String?
    var cancellationDeadline: BillDay?
    var cancelledOn: BillDay?
    var negotiation: Negotiation?
    var priceAlerts: Bool?

    static func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func optionalText(_ value: String) -> String? {
        let result = clean(value)
        return result.isEmpty ? nil : result
    }

    static func validLabel(_ value: String) -> Bool {
        !clean(value).isEmpty && value.count <= 100 && !value.contains(where: \.isNewline)
    }

    static func webURL(_ address: String?) -> URL? {
        guard let address, address.utf8.count <= 2048,
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }),
              let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }

    var valid: Bool {
        (paymentAddress == nil || Self.webURL(paymentAddress) != nil)
            && (account.map(Self.validLabel) ?? true)
            && (cancellationAddress == nil || Self.webURL(cancellationAddress) != nil)
            && (cancellationSteps?.count ?? 0) <= 2000
            && (cancellationDeadline?.valid ?? true) && (cancelledOn?.valid ?? true)
            && (negotiation?.valid ?? true)
    }
}

struct RenewalIncrease: Equatable, Identifiable {
    let bill: Occurrence
    let previous: Int64
    var id: String { bill.id }
}

struct AccountGroup: Identifiable {
    let account: String?
    let bills: [Occurrence]
    var id: String? { account }
}

extension Ledger {
    func tools(for id: UUID) -> BillTools {
        plans.first { $0.id == id }?.billTools ?? BillTools()
    }

    mutating func editTools(_ id: UUID, _ edit: (inout BillTools) -> Void) throws {
        guard let position = plans.firstIndex(where: { $0.id == id }) else { throw LedgerIssue.notFound }
        var tools = plans[position].billTools ?? BillTools()
        edit(&tools)
        guard tools.valid else { throw LedgerIssue.invalid }
        plans[position].billTools = tools
    }

    func categoryName(_ terms: Terms) -> String {
        customCategories?.first { $0.id == terms.customCategory }?.name ?? terms.category.title
    }

    mutating func saveCategory(_ category: BillCategory) throws {
        guard BillTools.validLabel(category.name) else { throw LedgerIssue.invalid }
        var categories = customCategories ?? []
        guard category.archived || !categories.contains(where: {
            $0.id != category.id && !$0.archived && $0.name.localizedCaseInsensitiveCompare(category.name) == .orderedSame
        }) else { throw LedgerIssue.duplicate }
        categories.removeAll { $0.id == category.id }
        categories.append(category)
        customCategories = categories
    }

    func incomeTotals(in month: BillDay) -> [String: Int64] {
        let start = month.firstOfMonth
        let end = start.adding(months: 1)
        return (income ?? []).filter { $0.day >= start && $0.day < end }.reduce(into: [:]) {
            $0[$1.currency, default: 0] += $1.amount
        }
    }

    mutating func saveIncome(_ entry: IncomeEntry) throws {
        guard entry.valid else { throw LedgerIssue.invalid }
        var items = income ?? []
        items.removeAll { $0.id == entry.id }
        items.append(entry)
        income = items
    }

    func groupedByAccount(_ bills: [Occurrence]) -> [AccountGroup] {
        let accounts = Dictionary(uniqueKeysWithValues: plans.compactMap { plan in
            plan.billTools?.account.map { (plan.id, $0) }
        })
        let groups = Dictionary(grouping: bills) { accounts[$0.key.plan] }
        return groups.map { AccountGroup(account: $0.key, bills: $0.value) }.sorted {
            guard let lhs = $0.account else { return false }
            guard let rhs = $1.account else { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    mutating func addPhoto(_ photo: BillPhoto, to key: BillKey) throws {
        guard var bill = occurrence(key), photo.valid, (bill.photos?.count ?? 0) < 3 else { throw LedgerIssue.invalid }
        bill.photos = (bill.photos ?? []) + [photo]
        records[bill.id] = bill
    }

    mutating func removePhoto(_ id: UUID, from key: BillKey) throws {
        guard var bill = records[key.id], let photos = bill.photos else { throw LedgerIssue.notFound }
        let remaining = photos.filter { $0.id != id }
        bill.photos = remaining.isEmpty ? nil : remaining
        records[key.id] = bill
    }

    @discardableResult
    mutating func payFromNotification(_ key: BillKey, today: BillDay) throws -> Payment? {
        guard let bill = occurrence(key), bill.balance > 0 else { return nil }
        return try pay(key, amount: nil, on: today)
    }

    mutating func confirmCancellation(_ id: UUID, on day: BillDay) throws {
        guard day.valid, let index = plans.firstIndex(where: { $0.id == id }),
              plans[index].revisions.contains(where: { $0.terms.subscription }) else { throw LedgerIssue.notFound }
        let cutoff = plans[index].firstIndex(onOrAfter: day.adding(days: 1)) - 1
        plans[index].stopAfter = min(plans[index].stopAfter ?? cutoff, cutoff)
        try editTools(id) { $0.cancelledOn = day; $0.cancellationDeadline = nil }
        for (key, bill) in records where bill.key.plan == id && bill.due > day && bill.payments.isEmpty {
            var skipped = bill
            skipped.skipped = true
            records[key] = skipped
        }
    }

    func renewalIncrease(for bill: Occurrence) -> RenewalIncrease? {
        guard bill.terms.subscription, bill.key.index > 0, bill.balance > 0,
              let plan = plans.first(where: { $0.id == bill.key.plan }),
              let previous = occurrence(BillKey(plan: bill.key.plan, index: bill.key.index - 1)),
              previous.terms.subscription, previous.terms.currency == bill.terms.currency,
              previous.due < bill.due, bill.terms.amount > previous.terms.amount,
              let priorSchedule = plan.scheduleAt(previous.key.index).schedule,
              let newSchedule = plan.scheduleAt(bill.key.index).schedule,
              priorSchedule.cycle == newSchedule.cycle,
              !newSchedule.cycle.custom || priorSchedule.interval == newSchedule.interval else { return nil }
        return RenewalIncrease(bill: bill, previous: previous.terms.amount)
    }

    func renewalIncreases(from start: BillDay, to end: BillDay) -> [RenewalIncrease] {
        var keys = Set<BillKey>()
        for plan in plans where plan.billTools?.priceAlerts == true {
            keys.formUnion(plan.revisions.dropFirst().map { BillKey(plan: plan.id, index: $0.from) })
        }
        let enabled = Set(plans.filter { $0.billTools?.priceAlerts == true }.map(\.id))
        for bill in records.values where enabled.contains(bill.key.plan) && bill.terms.subscription {
            keys.insert(bill.key)
            keys.insert(BillKey(plan: bill.key.plan, index: bill.key.index + 1))
        }
        return keys.compactMap { occurrence($0) }.filter { $0.due >= start && $0.due < end }
            .compactMap(renewalIncrease).sorted { ($0.bill.due, $0.id) < ($1.bill.due, $1.id) }
    }

    func validateBillTools() throws {
        let categories = customCategories ?? []
        let entries = income ?? []
        guard categories.count <= 10_000, entries.count <= 100_000,
              Set(categories.map(\.id)).count == categories.count,
              Set(entries.map(\.id)).count == entries.count,
              categories.allSatisfy({ BillTools.validLabel($0.name) }), entries.allSatisfy(\.valid),
              plans.allSatisfy({ $0.billTools?.valid ?? true }) else { throw LedgerIssue.invalid }
        let categoryIDs = Set(categories.map(\.id))
        for change in plans.lazy.flatMap(\.revisions) {
            if let id = change.terms.customCategory, !categoryIDs.contains(id) { throw LedgerIssue.invalid }
        }
        var bytes = 0
        for bill in records.values {
            if let id = bill.terms.customCategory, !categoryIDs.contains(id) { throw LedgerIssue.invalid }
            let photos = bill.photos ?? []
            guard photos.count <= 3, Set(photos.map(\.id)).count == photos.count else { throw LedgerIssue.invalid }
            for photo in photos {
                bytes += photo.jpeg.count
                guard photo.valid, bytes <= BillPhoto.ledgerBudget else { throw LedgerIssue.file }
            }
        }
    }
}
