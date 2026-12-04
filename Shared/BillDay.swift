import Foundation

struct BillDay: Codable, Hashable, Comparable {
    let year: Int
    let month: Int
    let day: Int

    static func calendar(zone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static let utc = calendar(zone: TimeZone(secondsFromGMT: 0)!)

    init(_ year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, calendar: Calendar = BillDay.calendar()) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(parts.year!, parts.month!, parts.day!)
    }

    static var today: Self { .init(Date()) }
    var firstOfMonth: Self { .init(year, month, 1) }
    var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    var valid: Bool {
        guard (1900...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = Self.utc.date(from: components) else { return false }
        return Self(date, calendar: Self.utc) == self
    }

    private var components: DateComponents { DateComponents(year: year, month: month, day: day) }
    private var utcDate: Date { Self.utc.date(from: components)! }
    var localDate: Date { Self.calendar().date(from: components) ?? utcDate }
    var label: String { localized("MMMd") }
    var monthLabel: String { localized("yMMMM") }

    private func localized(_ template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Self.utc
        formatter.timeZone = Self.utc.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: utcDate)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    func adding(days: Int) -> Self {
        Self(Self.utc.date(byAdding: .day, value: days, to: utcDate)!, calendar: Self.utc)
    }

    func adding(months: Int, monthEnd: Bool = false) -> Self {
        let target = Self.utc.date(byAdding: .month, value: months, to: firstOfMonth.utcDate)!
        let first = Self(target, calendar: Self.utc)
        let last = Self.utc.range(of: .day, in: .month, for: target)!.count
        return Self(first.year, first.month, monthEnd ? last : min(day, last))
    }

    func distance(to other: Self) -> Int {
        Self.utc.dateComponents([.day], from: utcDate, to: other.utcDate).day!
    }

    func fire(hour: Int, minute: Int, calendar: Calendar = BillDay.calendar()) -> Date? {
        guard let start = calendar.date(from: components),
              Self(start, calendar: calendar) == self,
              let time = calendar.nextDate(after: start.addingTimeInterval(-1),
                  matching: DateComponents(hour: hour, minute: minute, second: 0),
                  matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward),
              Self(time, calendar: calendar) == self else { return nil }
        return time
    }
}

enum L {
    static func text(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: args)
    }
}

enum Money {
    static let limit: Int64 = 999_999_999_999
    static let codes = Locale.commonISOCurrencyCodes.filter { $0 != "XXX" && $0 != "XTS" }.sorted()
    static var defaultCode: String {
        let code = Locale.current.currency?.identifier
        return code.flatMap { codes.contains($0) ? $0 : nil } ?? "USD"
    }

    static func scale(_ code: String) -> Int {
        switch code {
        case "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX",
             "UYI", "VND", "VUV", "XAF", "XOF", "XPF": return 0
        case "BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND": return 3
        case "CLF", "UYW": return 4
        default: return 2
        }
    }

    static func amount(_ input: String, code: String, locale: Locale = .current) -> Int64? {
        guard codes.contains(code) else { return nil }
        let separator = locale.decimalSeparator ?? "."
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: separator)
        let digits = scale(code)
        guard parts.count <= 2, let whole = parts.first, !whole.isEmpty else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= digits, parts.count == 1 || !fraction.isEmpty else { return nil }
        let padded = whole + fraction + String(repeating: "0", count: digits - fraction.count)
        var ascii = ""
        for character in padded {
            guard let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
            ascii += String(digit)
        }
        guard let minor = Int64(ascii), minor > 0, minor <= limit else { return nil }
        return minor
    }

    static func edit(_ minor: Int64, _ code: String, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = scale(code)
        formatter.maximumFractionDigits = scale(code)
        return formatter.string(from: decimal(minor, code)) ?? String(minor)
    }

    static func display(_ minor: Int64, _ code: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = .current
        formatter.currencyCode = code
        formatter.minimumFractionDigits = scale(code)
        formatter.maximumFractionDigits = scale(code)
        return formatter.string(from: decimal(minor, code)) ?? String(minor)
    }

    private static func decimal(_ minor: Int64, _ code: String) -> NSDecimalNumber {
        NSDecimalNumber(mantissa: minor.magnitude, exponent: -Int16(scale(code)), isNegative: minor < 0)
    }
}
