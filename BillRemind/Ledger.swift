import Foundation

enum LedgerIssue: String, Error {
    case invalid, limit, balance, notFound, duplicate, file, version
}

enum Category: String, CaseIterable, Codable, Identifiable {
    case rent, power, phone, internet, insurance, credit, video, music, fitness, cloud, other
    var id: String { rawValue }
    var title: String { L.text("category." + rawValue) }
    var subscription: Bool { [.video, .music, .fitness, .cloud].contains(self) }

    static func infer(_ name: String) -> Self {
        let groups: [(Self, [String])] = [
            (.rent, ["rent", "房租", "租金", "家賃"]), (.power, ["electric", "utility", "电费", "電費", "水道", "ガス"]),
            (.phone, ["phone", "mobile", "手机", "手機", "携帯"]), (.internet, ["internet", "wifi", "网络", "網路", "光回線"]),
            (.insurance, ["insurance", "保险", "保險", "保険"]), (.credit, ["credit", "信用卡", "クレカ"]),
            (.video, ["netflix", "video", "视频", "影音", "動画"]), (.music, ["spotify", "music", "音乐", "音樂", "音楽"]),
            (.fitness, ["gym", "fitness", "健身", "ジム"]), (.cloud, ["icloud", "cloud", "云盘", "雲端", "クラウド"])
        ]
        return groups.first { $0.1.contains { name.localizedCaseInsensitiveContains($0) } }?.0 ?? .other
    }
}

enum Cycle: String, CaseIterable, Codable, Identifiable {
    case once, weekly, biweekly, monthly, quarterly, yearly, days, weeks, months, years
    var id: String { rawValue }
    var title: String { L.text("cycle." + rawValue) }
    var custom: Bool { [.days, .weeks, .months, .years].contains(self) }
    var monthlyBasis: Bool { [.monthly, .quarterly, .yearly, .months, .years].contains(self) }

    func date(anchor: BillDay, offset: Int, interval: Int, monthEnd: Bool) -> BillDay? {
        guard (0...3_000_000).contains(offset), (1...3650).contains(interval) else { return nil }
        if offset == 0 { return monthEnd && monthlyBasis ? anchor.adding(months: 0, monthEnd: true) : anchor }
        let days: Int
        let months: Int
        switch self {
        case .once: return nil
        case .weekly: (days, months) = (7, 0)
        case .biweekly: (days, months) = (14, 0)
        case .monthly: (days, months) = (0, 1)
        case .quarterly: (days, months) = (0, 3)
        case .yearly: (days, months) = (0, 12)
        case .days: (days, months) = (interval, 0)
        case .weeks: (days, months) = (interval * 7, 0)
        case .months: (days, months) = (0, interval)
        case .years: (days, months) = (0, interval * 12)
        }
        if months > 0 {
            guard offset * months <= (9999 - anchor.year) * 12 + 12 - anchor.month else { return nil }
            return anchor.adding(months: offset * months, monthEnd: monthEnd)
        }
        guard offset * days <= anchor.distance(to: BillDay(9999, 12, 31)) else { return nil }
        return anchor.adding(days: offset * days)
    }
}

struct Reminder: Codable, Hashable {
    static let maxLeadDays = 365
    var days = 1
    var hour = 9
    var minute = 0
    var valid: Bool { (0...Self.maxLeadDays).contains(days) && (0...23).contains(hour) && (0...59).contains(minute) }
    var customTime: Bool { hour != 9 || minute != 0 || ![0, 1, 3, 7].contains(days) }
}

struct Terms: Codable, Equatable {
    var name: String
    var amount: Int64
    var currency: String
    var category: Category
    var subscription = false
    var note = ""
    var reminders: [Reminder] = [Reminder()]
    var autoPay: Bool? = nil
    var customCategory: UUID? = nil

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 100
            && (1...Money.limit).contains(amount) && Money.codes.contains(currency)
            && note.count <= 2000 && reminders.count <= 3
            && Set(reminders).count == reminders.count && reminders.allSatisfy(\.valid)
    }
}

struct Schedule: Codable, Equatable {
    var anchor: BillDay
    var cycle: Cycle = .monthly
    var interval = 1
    var monthEnd = false
    var endDay: BillDay?
    var endCount: Int?
    var cadenceOffset: Int?

    var valid: Bool {
        anchor.valid && (1...3650).contains(interval)
            && (cadenceOffset.map({ (0...3_000_000).contains($0) }) ?? true)
            && (endDay.map { $0.valid && $0 >= anchor } ?? true)
            && (endCount.map { (1...10000).contains($0) } ?? true)
    }

    func date(_ offset: Int) -> BillDay? {
        if let endCount, offset >= endCount { return nil }
        guard let day = cycle.date(anchor: anchor, offset: offset + (cadenceOffset ?? 0),
                                   interval: interval, monthEnd: monthEnd),
              endDay.map({ day <= $0 }) ?? true else { return nil }
        return day
    }
}

struct Revision: Codable, Equatable {
    var from: Int
    var terms: Terms
    var schedule: Schedule?
}

struct Plan: Codable, Identifiable, Equatable {
    var id = UUID()
    var revisions: [Revision]
    var stopAfter: Int?
    var displayName: String?
    var billTools: BillTools? = nil

    init(id: UUID = UUID(), terms: Terms, schedule: Schedule) {
        self.id = id
        revisions = [Revision(from: 0, terms: terms, schedule: schedule)]
    }

    func revision(_ index: Int) -> Revision { revisions.last { $0.from <= index } ?? revisions[0] }

    func scheduleAt(_ index: Int) -> Revision {
        revisions.last { $0.from <= index && $0.schedule != nil } ?? revisions[0]
    }

    func date(_ index: Int) -> BillDay? {
        guard index >= 0, stopAfter.map({ index <= $0 }) ?? true else { return nil }
        let change = scheduleAt(index)
        return change.schedule?.date(index - change.from)
    }

    func editBoundary(after index: Int, today: BillDay) -> Int {
        max(index + 1, firstIndex(onOrAfter: today.adding(days: 1)))
    }

    func firstIndex(onOrAfter day: BillDay) -> Int {
        var low = 0
        var high = 3_000_001
        while low < high {
            let middle = low + (high - low) / 2
            if let date = date(middle), date < day { low = middle + 1 }
            else { high = middle }
        }
        return low
    }
}

struct BillKey: Codable, Hashable, Identifiable {
    var plan: UUID
    var index: Int
    var id: String { plan.uuidString + "." + String(index) }

    init(plan: UUID, index: Int) {
        self.plan = plan
        self.index = index
    }

    init?(id: String) {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let plan = UUID(uuidString: String(parts[0])),
              let index = Int(parts[1]), index >= 0 else { return nil }
        self.init(plan: plan, index: index)
    }
}

struct Payment: Codable, Identifiable, Equatable {
    var id = UUID()
    var amount: Int64
    var day: BillDay
    var statement: StatementSource? = nil
}

struct Occurrence: Codable, Identifiable, Equatable {
    var key: BillKey
    var due: BillDay
    var terms: Terms
    var payments: [Payment] = []
    var skipped = false
    var autoSettled: Bool? = nil
    var photos: [BillPhoto]? = nil
    var id: String { key.id }
    var paid: Int64 { payments.reduce(0) { $0 + $1.amount } }
    var balance: Int64 { skipped ? 0 : terms.amount - paid }
}

struct Totals: Equatable {
    var due: Int64 = 0
    var paid: Int64 = 0
    var balance: Int64 { due - paid }

    static func byCurrency(_ bills: [Occurrence]) -> [String: Self] {
        bills.reduce(into: [:]) { result, bill in
            guard !bill.skipped else { return }
            let code = bill.terms.currency
            result[code, default: .init()].due += bill.terms.amount
            result[code, default: .init()].paid += bill.paid
        }
    }
}

enum Perk: String, Codable, CaseIterable {
    case annual, categories, csv, widget, customTime, multiple, theme
    case customCategory, cancellation, negotiation, priceAlert
    var title: String { L.text("perk." + rawValue) }
}

struct Preferences: Codable, Equatable {
    var currency = Money.defaultCode
    var theme = "system"
    var widget = false
    var lock: Bool? = nil
}

struct Ledger: Codable, Equatable {
    var version = 1
    var plans: [Plan] = []
    var records: [String: Occurrence] = [:]
    var preferences = Preferences()
    var customCategories: [BillCategory]? = nil
    var income: [IncomeEntry]? = nil

    private var overridesByPlan: [UUID: [Occurrence]] {
        Dictionary(grouping: records.values, by: { $0.key.plan })
    }

    func occurrence(_ key: BillKey) -> Occurrence? {
        if let record = records[key.id] { return record }
        guard let plan = plans.first(where: { $0.id == key.plan }), let due = plan.date(key.index) else { return nil }
        return Occurrence(key: key, due: due, terms: plan.revision(key.index).terms)
    }

    func between(_ start: BillDay, _ end: BillDay) -> [Occurrence] {
        guard start < end else { return [] }
        let overrides = overridesByPlan
        return plans.flatMap { plan -> [Occurrence] in
            var items = (overrides[plan.id] ?? []).filter { $0.due >= start && $0.due < end }
            var index = plan.firstIndex(onOrAfter: start)
            while let due = plan.date(index), due < end {
                let key = BillKey(plan: plan.id, index: index)
                if records[key.id] == nil {
                    items.append(Occurrence(key: key, due: due, terms: plan.revision(index).terms))
                }
                index += 1
            }
            return items
        }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }
    }

    func allBefore(_ end: BillDay) -> [Occurrence] {
        guard let start = (plans.compactMap { $0.date(0) } + records.values.map(\.due)).min() else { return [] }
        return between(start, end)
    }

    func activeCount(on today: BillDay) -> Int {
        plans.filter { plan in
            guard plan.stopAfter == nil else { return false }
            let next = plan.firstIndex(onOrAfter: today)
            if plan.date(next + 1) != nil { return true }
            if let current = occurrence(BillKey(plan: plan.id, index: next)), current.balance > 0 { return true }
            let previous = next - 1
            if let prior = occurrence(BillKey(plan: plan.id, index: previous)), prior.balance > 0 { return true }
            return false
        }.count
    }

    mutating func add(_ newPlans: [Plan], pro: Bool, today: BillDay) throws {
        guard !newPlans.isEmpty else { throw LedgerIssue.invalid }
        guard pro || activeCount(on: today) + newPlans.count <= 8 else { throw LedgerIssue.limit }
        var candidate = self
        candidate.plans += newPlans
        try candidate.validate()
        self = candidate
    }

    @discardableResult
    mutating func pay(_ key: BillKey, amount: Int64?, on day: BillDay, id: UUID = UUID(),
                      statement: StatementSource? = nil) throws -> Payment {
        guard var bill = occurrence(key), !bill.skipped, day.valid else { throw LedgerIssue.notFound }
        guard !records.values.contains(where: { $0.payments.contains(where: { $0.id == id }) }) else {
            throw LedgerIssue.duplicate
        }
        let amount = amount ?? bill.balance
        guard amount > 0 && amount <= bill.balance else { throw LedgerIssue.balance }
        let payment = Payment(id: id, amount: amount, day: day, statement: statement)
        bill.payments.append(payment)
        records[key.id] = bill
        return payment
    }

    func pendingAutoPay(today: BillDay) -> [Occurrence] {
        between(today.adding(days: -62), today.adding(days: 1)).filter {
            $0.terms.autoPay == true && !$0.skipped && $0.payments.isEmpty && $0.autoSettled != true && $0.balance > 0
        }
    }

    @discardableResult
    mutating func settleAutoPay(today: BillDay) -> Int {
        var settled = 0
        for bill in pendingAutoPay(today: today) {
            guard (try? pay(bill.key, amount: nil, on: bill.due)) != nil, var record = records[bill.key.id] else { continue }
            record.autoSettled = true
            records[bill.key.id] = record
            settled += 1
        }
        return settled
    }

    mutating func undo(_ key: BillKey, payment: UUID) throws {
        guard var bill = records[key.id], bill.payments.contains(where: { $0.id == payment }) else {
            throw LedgerIssue.notFound
        }
        bill.payments.removeAll { $0.id == payment }
        records[key.id] = bill
    }

    mutating func skip(_ key: BillKey) throws {
        guard var bill = occurrence(key), bill.payments.isEmpty, !bill.skipped else { throw LedgerIssue.balance }
        bill.skipped = true
        records[key.id] = bill
    }

    mutating func editOccurrence(_ key: BillKey, due: BillDay, amount: Int64, note: String) throws {
        guard var bill = occurrence(key), due.valid, (1...Money.limit).contains(amount),
              amount >= bill.paid, note.count <= 2000 else { throw LedgerIssue.invalid }
        bill.due = due
        bill.terms.amount = amount
        bill.terms.note = note
        records[key.id] = bill
    }

    mutating func revise(after key: BillKey, terms: Terms, schedule: Schedule?, today: BillDay) throws {
        guard terms.valid, let index = plans.firstIndex(where: { $0.id == key.plan }),
              let bill = occurrence(key), plans[index].stopAfter == nil else { throw LedgerIssue.invalid }
        let plan = plans[index]
        let boundary = plan.editBoundary(after: key.index, today: today)
        guard plan.date(boundary) != nil || schedule != nil else { throw LedgerIssue.invalid }
        if let schedule {
            guard schedule.valid, let newDate = schedule.date(0),
                  newDate > today,
                  newDate > (plan.date(boundary - 1) ?? bill.due),
                  !records.values.contains(where: { $0.key.plan == key.plan && $0.key.index >= boundary })
            else { throw LedgerIssue.invalid }
        }
        let existingSchedule = plan.revisions.first(where: { $0.from == boundary })?.schedule
        var revisions = plan.revisions.filter { $0.from < boundary }
        revisions.append(Revision(from: boundary, terms: terms, schedule: schedule ?? existingSchedule))
        if schedule == nil {
            revisions += plan.revisions.filter { $0.from > boundary && $0.schedule != nil }.map {
                Revision(from: $0.from, terms: terms, schedule: $0.schedule)
            }
        }
        records[key.id] = bill
        plans[index].revisions = revisions
    }

    mutating func stop(after key: BillKey, today: BillDay) throws {
        guard let index = plans.firstIndex(where: { $0.id == key.plan }), occurrence(key) != nil else {
            throw LedgerIssue.notFound
        }
        let lastRecord = records.values.filter { $0.key.plan == key.plan }.map { $0.key.index }.max() ?? key.index
        let cutoff = max(key.index, plans[index].firstIndex(onOrAfter: today.adding(days: 1)) - 1)
        plans[index].stopAfter = cutoff
        plans[index].revisions.removeAll { $0.from > max(cutoff, lastRecord) }
    }

    mutating func rename(_ id: UUID, name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(clean.count), let index = plans.firstIndex(where: { $0.id == id }) else {
            throw LedgerIssue.invalid
        }
        plans[index].displayName = clean
    }

    func planName(for bill: Occurrence) -> String? {
        plans.first { $0.id == bill.key.plan }?.displayName
    }

    func nextOpen(on today: BillDay, subscriptionsOnly: Bool = false) -> [Occurrence] {
        let overrides = overridesByPlan
        return plans.compactMap { plan -> Occurrence? in
            let nextOverride = (overrides[plan.id] ?? [])
                .filter { $0.due >= today && $0.balance > 0 && (!subscriptionsOnly || $0.terms.subscription) }
                .min { $0.due < $1.due }
            var index = plan.firstIndex(onOrAfter: today)
            while let due = plan.date(index), nextOverride.map({ due < $0.due }) ?? true {
                let revision = plan.revision(index)
                if subscriptionsOnly && !revision.terms.subscription {
                    guard let next = plan.revisions.first(where: { $0.from > index && $0.terms.subscription }) else { break }
                    index = next.from
                    continue
                }
                let key = BillKey(plan: plan.id, index: index)
                if records[key.id] == nil { return Occurrence(key: key, due: due, terms: revision.terms) }
                index += 1
            }
            return nextOverride
        }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }
    }

    mutating func delete(_ id: UUID) {
        plans.removeAll { $0.id == id }
        records = records.filter { $0.value.key.plan != id }
    }

    func milestone(asOf day: BillDay) -> Bool {
        let start = day.firstOfMonth.adding(months: -3)
        return (0..<3).allSatisfy { offset in
            let bills = between(start.adding(months: offset), start.adding(months: offset + 1)).filter { !$0.skipped }
            return !bills.isEmpty && bills.allSatisfy { bill in
                bill.payments.filter { $0.day <= bill.due }.reduce(0) { $0 + $1.amount } == bill.terms.amount
            }
        }
    }

    func validate() throws {
        guard version == 1 else { throw LedgerIssue.version }
        guard plans.count <= 10_000, records.count <= 100_000,
              Money.codes.contains(preferences.currency), ["system", "sand", "ocean"].contains(preferences.theme) else {
            throw LedgerIssue.invalid
        }
        let ids = Set(plans.map(\.id))
        guard ids.count == plans.count else { throw LedgerIssue.invalid }
        try validateBillTools()
        let plansByID = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, $0) })
        for plan in plans {
            guard plan.revisions.first?.from == 0, plan.revisions.first?.schedule != nil,
                  plan.displayName.map({ (1...100).contains($0.count) &&
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? true,
                  plan.stopAfter.map({ (-1...3_000_000).contains($0) }) ?? true else { throw LedgerIssue.invalid }
            var previous = -1
            var activeSchedule: Revision?
            for change in plan.revisions {
                guard change.from > previous, change.from <= 3_000_000, change.terms.valid else {
                    throw LedgerIssue.invalid
                }
                if let schedule = change.schedule {
                    guard schedule.valid, let first = schedule.date(0) else { throw LedgerIssue.invalid }
                    if let activeSchedule {
                        guard let prior = activeSchedule.schedule?.date(change.from - activeSchedule.from - 1),
                              first > prior else { throw LedgerIssue.invalid }
                    }
                    activeSchedule = change
                }
                previous = change.from
            }
        }
        var paymentIDs = Set<UUID>()
        var statementSources = StatementSources()
        for (id, bill) in records {
            guard let plan = plansByID[bill.key.plan], id == bill.id,
                  (0...3_000_000).contains(bill.key.index), bill.due.valid, bill.terms.valid,
                  bill.payments.count <= 10_000, !bill.skipped || bill.payments.isEmpty else { throw LedgerIssue.invalid }
            let revision = plan.scheduleAt(bill.key.index)
            guard revision.schedule?.date(bill.key.index - revision.from) != nil else { throw LedgerIssue.invalid }
            var remaining = bill.terms.amount
            for payment in bill.payments {
                guard payment.day.valid, payment.amount > 0, payment.amount <= remaining,
                      paymentIDs.insert(payment.id).inserted else { throw LedgerIssue.invalid }
                if let source = payment.statement {
                    guard source.valid, statementSources.insert(source) else { throw LedgerIssue.duplicate }
                }
                remaining -= payment.amount
            }
        }
    }
}

struct Usage: Codable {
    var tasted: Set<Perk> = []
    var core: [UUID: BillDay] = [:]
    var requestedVersions: Set<String> = []
    var milestoneEarned = false

    func canUse(_ perk: Perk, pro: Bool) -> Bool { pro || !tasted.contains(perk) }

    mutating func complete(_ perk: Perk, pro: Bool, success: Bool) {
        if !pro && success { tasted.insert(perk) }
    }

    mutating func awardMilestone(eligible: Bool) -> Bool {
        guard eligible, !milestoneEarned else { return false }
        milestoneEarned = true
        return true
    }

    func canReview(_ version: String) -> Bool {
        core.count >= 2 && Set(core.values).count >= 2 && !requestedVersions.contains(version)
    }
}
