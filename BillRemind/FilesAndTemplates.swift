import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct Template: Identifiable {
    var id: String { category.rawValue }
    var category: Category
    var name: String { category.title }
    var cycle: Cycle = .monthly

    static let all = Category.allCases.filter { $0 != .other }.map { Template(category: $0) }

    static func encode(_ selected: Set<String>) throws -> String {
        let ids = all.map(\.id).filter { selected.contains($0) }
        guard ids.count == selected.count else { throw LedgerIssue.invalid }
        let code = "BILL1:" + ids.joined(separator: ",")
        _ = try decode(code)
        return code
    }

    static func decode(_ raw: String) throws -> [Self] {
        guard raw.utf8.count <= 64 else { throw LedgerIssue.invalid }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("BILL1:") else { throw LedgerIssue.invalid }
        let ids = code.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard !ids.isEmpty, ids.count <= 8, Set(ids).count == ids.count else { throw LedgerIssue.invalid }
        return try ids.map { id in
            guard let template = all.first(where: { $0.id == id }) else { throw LedgerIssue.invalid }
            return template
        }
    }
}

struct BackupPreview {
    let incoming: Ledger
    let merged: Ledger
    let added: Int
    let duplicate: Int
    let conflict: Int
    let canMerge: Bool

    init(current: Ledger, incoming: Ledger) throws {
        try incoming.validate()
        var merged = current
        let categories = current.customCategories ?? []
        let income = current.income ?? []
        let categoryIDs = Set(categories.map(\.id))
        let incomeIDs = Set(income.map(\.id))
        let newCategories = (incoming.customCategories ?? []).filter { !categoryIDs.contains($0.id) }
        let newIncome = (incoming.income ?? []).filter { !incomeIDs.contains($0.id) }
        if !newCategories.isEmpty { merged.customCategories = categories + newCategories }
        if !newIncome.isEmpty { merged.income = income + newIncome }
        let existing = Dictionary(uniqueKeysWithValues: current.plans.map { ($0.id, $0) })
        let localPayments = Set(current.records.values.flatMap { $0.payments.map(\.id) })
        let byPlan = Dictionary(grouping: incoming.records.values, by: { $0.key.plan })
        var added = newCategories.count + newIncome.count
        let existingCategories = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        let existingIncome = Dictionary(uniqueKeysWithValues: income.map { ($0.id, $0) })
        var duplicate = (incoming.customCategories ?? []).filter { existingCategories[$0.id] == $0 }.count
            + (incoming.income ?? []).filter { existingIncome[$0.id] == $0 }.count
        var conflict = (incoming.customCategories ?? []).filter { categoryIDs.contains($0.id) && existingCategories[$0.id] != $0 }.count
            + (incoming.income ?? []).filter { incomeIDs.contains($0.id) && existingIncome[$0.id] != $0 }.count
        for plan in incoming.plans {
            let imported = byPlan[plan.id] ?? []
            if let old = existing[plan.id] {
                if old == plan { duplicate += 1 } else { conflict += 1 }
                guard old == plan else {
                    conflict += imported.count
                    continue
                }
            } else if imported.contains(where: { $0.payments.contains { localPayments.contains($0.id) } }) {
                conflict += 1 + imported.count
                continue
            } else {
                merged.plans.append(plan)
                added += 1
            }
            for record in imported {
                if let old = current.records[record.id] {
                    if old == record { duplicate += 1 } else { conflict += 1 }
                } else if record.payments.contains(where: { localPayments.contains($0.id) }) {
                    conflict += 1
                } else {
                    merged.records[record.id] = record
                    added += 1
                }
            }
        }
        let canMerge: Bool
        do {
            try merged.validate()
            canMerge = true
        } catch {
            canMerge = false
        }
        self.incoming = incoming
        self.merged = canMerge ? merged : current
        self.added = added
        self.duplicate = duplicate
        self.conflict = conflict
        self.canMerge = canMerge
    }
}

enum DataFiles {
    static func json(_ ledger: Ledger) throws -> Data { try JSONEncoder().encode(ledger) }

    static func read(_ url: URL) throws -> Ledger {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...25_000_000).contains(size) else { throw LedgerIssue.file }
        let ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url))
        try ledger.validate()
        return ledger
    }

    static func csv(_ ledger: Ledger, today: BillDay) -> Data {
        var rows = ["Plan,Occurrence,Name,Due,DueAmount,Paid,Balance,Currency,Status"]
        let standard = Locale(identifier: "en_US_POSIX")
        for bill in ledger.allBefore(today.firstOfMonth.adding(months: 13)) {
            let code = bill.terms.currency
            let status = bill.skipped ? "Skipped" : bill.balance == 0 ? "Paid" : bill.paid > 0 ? "Partial" : "Open"
            rows.append([bill.key.plan.uuidString, String(bill.key.index), field(bill.terms.name), bill.due.iso,
                         Money.edit(bill.terms.amount, code, locale: standard),
                         Money.edit(bill.paid, code, locale: standard),
                         Money.edit(bill.balance, code, locale: standard), code, status].joined(separator: ","))
        }
        return Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
    }

    private static func field(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        let protected = trimmed.first.map { "=+-@".contains($0) } == true || input.first?.isNewline == true
            || input.first == "\t" ? "'" + input : input
        return "\"" + protected.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

struct ExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw LedgerIssue.file }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
