import Foundation

struct StatementCharge: Hashable {
    let merchant: String
    let day: BillDay
    let amount: Int64
    let currency: String
    var bankReference: String? = nil
    var accountReference: String? = nil
}

struct DetectedBill: Identifiable {
    let id: String
    let latest: StatementCharge
    let previous: StatementCharge
    let cycle: Cycle
    let evidence: Int

    var increase: Int64 { max(0, latest.amount - previous.amount) }

    func makePlan(today: BillDay, subscription: Bool) -> Plan? {
        let monthEnd = cycle.monthlyBasis && latest.day == latest.day.adding(months: 0, monthEnd: true)
            && previous.day == previous.day.adding(months: 0, monthEnd: true)
        var schedule = Schedule(anchor: latest.day, cycle: cycle, monthEnd: monthEnd)
        var offset = 1
        while let date = schedule.date(offset), date < today { offset += 1 }
        guard schedule.date(offset) != nil else { return nil }
        let terms = Terms(name: latest.merchant, amount: latest.amount, currency: latest.currency,
                          category: Category.infer(latest.merchant), subscription: subscription)
        schedule.cadenceOffset = offset
        return Plan(terms: terms, schedule: schedule)
    }
}

enum StatementImport {
    static let maximumBytes = 5_000_000
    enum DateOrder { case monthFirst, dayFirst }
    private static let numericLocale = Locale(identifier: "en_US_POSIX")

    static func read(_ url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maximumBytes + 1), (1...maximumBytes).contains(data.count) else {
            throw LedgerIssue.file
        }
        return data
    }

    static func detect(_ data: Data, currency: String, positiveDebits: Bool, order: DateOrder) throws -> [DetectedBill] {
        let charges = Set(try charges(data, currency: currency, positiveDebits: positiveDebits, order: order).map {
            StatementCharge(merchant: $0.merchant, day: $0.day, amount: $0.amount, currency: $0.currency)
        })
        let groups = Dictionary(grouping: charges) { $0.currency + "|" + merchantKey($0.merchant) }
        return groups.compactMap { detection(id: $0.key, charges: $0.value) }.sorted {
            ($0.latest.day, $0.id) > ($1.latest.day, $1.id)
        }
    }

    static func charges(_ data: Data, currency: String, positiveDebits: Bool, order: DateOrder,
                        preferOriginalCurrency: Bool = false) throws -> [StatementCharge] {
        guard Money.codes.contains(currency), (1...maximumBytes).contains(data.count) else { throw LedgerIssue.invalid }
        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS)
        }
        guard let text else { throw LedgerIssue.file }
        let first = text.prefix { !$0.isNewline }
        let delimiter: Character = first.contains("\t") ? "\t" : first.contains(";") && !first.contains(",") ? ";" : ","
        let rows = try csvRows(text, delimiter: delimiter)
        guard let header = rows.first?.map(headerKey) else { throw LedgerIssue.invalid }
        func index(_ aliases: [String]) -> Int? { header.firstIndex { aliases.contains($0) } }
        let originalAmountColumn = index(["originalamount", "originaltransactionamount", "原币金额", "原幣金額", "現地通貨額"])
        let originalCurrencyColumn = index(["originalcurrency", "originalcurrencycode", "原币币种", "原幣幣別", "現地通貨"])
        guard let dateColumn = index(["date", "transactiondate", "postingdate", "posteddate", "日期", "交易日期", "入账日期", "交易日", "日付", "利用日", "取引日"]),
              let nameColumn = index(["description", "merchant", "name", "payee", "transactiondescription", "details", "描述", "摘要", "商户", "商戶", "交易说明", "摘要欄", "利用先", "内容"]),
              let amountColumn = index(["debit", "withdrawal", "moneyout", "支出", "出金", "amount", "transactionamount", "金额", "金額", "利用金額"])
                  ?? (preferOriginalCurrency && originalCurrencyColumn != nil ? originalAmountColumn : nil)
        else { throw LedgerIssue.invalid }
        let currencyColumn = index(["currency", "currencycode", "币种", "幣別", "通貨"])
        let referenceColumn = index(["transactionid", "transactionreference", "reference", "fitid", "交易编号", "流水号", "交易序號", "取引番号", "明細番号"])
        let accountColumn = index(["accountid", "accountnumber", "账户号", "帳號", "口座番号"])
        let debitColumn = ["debit", "withdrawal", "moneyout", "支出", "出金"].contains(header[amountColumn])
        func amountText(_ cell: String) -> (negative: Bool, magnitude: String) {
            var raw = BillTools.clean(cell).replacingOccurrences(of: "−", with: "-")
            if raw.hasPrefix("(") && raw.hasSuffix(")") { raw = "-" + String(raw.dropFirst().dropLast()) }
            let negative = raw.hasPrefix("-")
            if negative || raw.hasPrefix("+") { raw.removeFirst() }
            if delimiter == ";", raw.contains(",") { raw = raw.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
            if raw.range(of: #"^[0-9]{1,3}(,[0-9]{3})+(\.[0-9]+)?$"#, options: .regularExpression) != nil {
                raw = raw.replacingOccurrences(of: ",", with: "")
            }
            return (negative, raw)
        }
        var charges: [StatementCharge] = []
        var readableRows = 0
        for row in rows.dropFirst() {
            guard row.count > max(dateColumn, nameColumn, amountColumn),
                  let day = date(row[dateColumn], order: order) else { continue }
            let merchant = BillTools.clean(row[nameColumn].replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " "))
            guard BillTools.validLabel(merchant), !merchantKey(merchant).isEmpty else { continue }
            func value(_ column: Int?) -> String? {
                guard let column, row.indices.contains(column) else { return nil }
                return BillTools.optionalText(row[column])
            }
            let debit = amountText(row[amountColumn])
            if debit.magnitude.isEmpty && debitColumn { readableRows += 1; continue }
            if ["0", "0.00", "0.0"].contains(debit.magnitude) { readableRows += 1; continue }
            let code: String
            var magnitude: String
            if preferOriginalCurrency, let original = value(originalAmountColumn), let originalCode = value(originalCurrencyColumn) {
                code = originalCode.uppercased()
                magnitude = amountText(original).magnitude
            } else {
                code = value(currencyColumn)?.uppercased() ?? currency
                magnitude = debit.magnitude
            }
            if preferOriginalCurrency, let dot = magnitude.firstIndex(of: ".") {
                let fraction = magnitude[magnitude.index(after: dot)...]
                let excess = fraction.dropFirst(Money.scale(code))
                if !excess.isEmpty, excess.allSatisfy({ $0 == "0" }) {
                    magnitude.removeLast(excess.count + (Money.scale(code) == 0 ? 1 : 0))
                }
            }
            guard let amount = Money.amount(magnitude, code: code, locale: numericLocale) else { continue }
            readableRows += 1
            guard debitColumn || (positiveDebits != debit.negative) else { continue }
            charges.append(StatementCharge(merchant: merchant, day: day, amount: amount, currency: code,
                                           bankReference: value(referenceColumn), accountReference: value(accountColumn)))
        }
        guard readableRows > 0 else { throw LedgerIssue.invalid }
        return charges
    }

    static func merchantKey(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: numericLocale)
        return folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private static func headerKey(_ name: String) -> String { merchantKey(name) }

    private static func detection(id: String, charges: [StatementCharge]) -> DetectedBill? {
        let sorted = charges.sorted { ($0.day, $0.amount, $0.merchant) < ($1.day, $1.amount, $1.merchant) }
        guard sorted.count >= 2, let latest = sorted.last else { return nil }
        let previous = sorted[sorted.count - 2]
        let candidates: [(Cycle, Int)] = [(.weekly, 1), (.biweekly, 2), (.monthly, 4), (.quarterly, 7), (.yearly, 10)]
        for (cycle, tolerance) in candidates {
            if sorted.count < 3 && (cycle == .weekly || cycle == .biweekly) { continue }
            let suffix = Array(sorted.suffix(4))
            let aligned = zip(suffix, suffix.dropFirst()).allSatisfy { pair in
                guard let expected = cycle.date(anchor: pair.0.day, offset: 1, interval: 1, monthEnd: false) else { return false }
                return abs(expected.distance(to: pair.1.day)) <= tolerance
            }
            if aligned { return DetectedBill(id: id, latest: latest, previous: previous, cycle: cycle, evidence: suffix.count) }
        }
        return nil
    }

    private static func date(_ input: String, order: DateOrder) -> BillDay? {
        let value = BillTools.clean(input).prefix { $0 != "T" && $0 != " " }
        let parts = value.split(whereSeparator: { "-/.".contains($0) })
        let ints = parts.compactMap { Int($0) }
        guard parts.count == 3, ints.count == 3, parts[0].count == 4 || parts[2].count == 4 else { return nil }
        let date = parts[0].count == 4 ? BillDay(ints[0], ints[1], ints[2])
            : order == .monthFirst ? BillDay(ints[2], ints[0], ints[1]) : BillDay(ints[2], ints[1], ints[0])
        return date.valid ? date : nil
    }

    private static func csvRows(_ source: String, delimiter: Character) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var quoteEnded = false
        var cursor = source.startIndex
        while cursor < source.endIndex {
            let character = source[cursor]
            source.formIndex(after: &cursor)
            if character == "\u{FEFF}" && rows.isEmpty && row.isEmpty && field.isEmpty { continue }
            if quoted {
                if character == "\"" {
                    if cursor < source.endIndex && source[cursor] == "\"" {
                        field.append("\""); source.formIndex(after: &cursor)
                    } else { quoted = false; quoteEnded = true }
                } else { field.append(character) }
            } else if character == delimiter || character.isNewline {
                row.append(field)
                field = ""
                quoteEnded = false
                if character.isNewline {
                    if !row.allSatisfy(\.isEmpty) { rows.append(row) }
                    row = []
                }
            } else if character == "\"" && field.isEmpty && !quoteEnded {
                quoted = true
            } else {
                guard !quoteEnded else { throw LedgerIssue.invalid }
                field.append(character)
            }
            guard rows.count <= 100_000, row.count <= 100, field.utf8.count <= 16_384 else { throw LedgerIssue.invalid }
        }
        guard !quoted else { throw LedgerIssue.invalid }
        if !row.isEmpty || !field.isEmpty { rows.append(row + [field]) }
        return rows
    }
}
