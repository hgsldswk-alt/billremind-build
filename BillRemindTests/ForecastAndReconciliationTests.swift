import Foundation
import XCTest
@testable import BillRemind

final class ForecastAndReconciliationTests: XCTestCase {
    private let today = BillDay(2026, 11, 18)

    private func plan(_ name: String, amount: Int64, offset: Int, currency: String = "USD", cycle: Cycle = .once) -> Plan {
        Plan(terms: Terms(name: name, amount: amount, currency: currency, category: .other),
             schedule: Schedule(anchor: today.adding(days: offset), cycle: cycle))
    }

    func testForecastGroupsTheFirstShortfallAndCarriesTheBalanceIntoNextMonth() throws {
        var ledger = Ledger()
        let internet = plan("Internet", amount: 8_000, offset: 2, cycle: .monthly)
        let power = plan("Power", amount: 7_000, offset: 2)
        let otherCurrency = plan("Rent", amount: 5_000, offset: 1, currency: "JPY")
        try ledger.add([internet, power, otherCurrency], pro: false, today: today)
        try ledger.saveIncome(IncomeEntry(name: "Opening", amount: 10_000, currency: "USD", day: today.firstOfMonth))
        try ledger.saveIncome(IncomeEntry(name: "Payday", amount: 20_000, currency: "USD", day: today.adding(days: 3)))
        try ledger.saveIncome(IncomeEntry(name: "Opening", amount: 80_000, currency: "JPY", day: today.firstOfMonth))
        let key = BillKey(plan: internet.id, index: 0)
        _ = try ledger.pay(key, amount: 1_000, on: today.adding(days: -1))

        let forecast = CashForecast(ledger: ledger, today: today)
        let usd = try XCTUnwrap(forecast.currencies.first { $0.id == "USD" })
        let jpy = try XCTUnwrap(forecast.currencies.first { $0.id == "JPY" })
        let shortage = try XCTUnwrap(usd.shortage)
        XCTAssertEqual(usd.opening, 9_000)
        XCTAssertEqual(shortage.date, today.adding(days: 2))
        XCTAssertEqual(shortage.balance, -5_000)
        XCTAssertEqual(shortage.entries.map(\.name), ["Internet", "Power"])
        XCTAssertEqual(usd.daily, 0)
        XCTAssertNil(jpy.shortage)

        let next = try XCTUnwrap(CashForecast(ledger: ledger, today: today, nextMonth: true).currencies.first { $0.id == "USD" })
        XCTAssertEqual(next.opening, 15_000)
        XCTAssertEqual(next.days.first?.balance, 7_000)
        XCTAssertNil(next.shortage)
    }

    func testDailyAmountReservesMoneyBeforeLaterIncomeAndCountsSameDayDeposits() throws {
        var ledger = Ledger()
        let upcoming = plan("Power", amount: 900, offset: 2)
        try ledger.add([upcoming], pro: false, today: today)
        try ledger.saveIncome(IncomeEntry(name: "Opening", amount: 1_000, currency: "USD", day: today.firstOfMonth))
        try ledger.saveIncome(IncomeEntry(name: "Payday", amount: 50_000, currency: "USD", day: today.adding(days: 4)))
        let before = try XCTUnwrap(CashForecast(ledger: ledger, today: today).currencies.first)
        XCTAssertEqual(before.daily, 25)
        XCTAssertNil(before.shortage)
        try ledger.saveIncome(IncomeEntry(name: "Deposit", amount: 800, currency: "USD", day: today.adding(days: 2)))
        let sameDay = try XCTUnwrap(CashForecast(ledger: ledger, today: today).currencies.first)
        XCTAssertEqual(sameDay.days.first?.entries.map(\.amount), [800, -900])
        XCTAssertEqual(sameDay.daily, 225)
    }

    func testSplitReconciliationRoundTripsThroughBackupAndRecognizesReusableTransactionsAfterUndo() throws {
        var ledger = Ledger()
        let bill = plan("Power Co.", amount: 10_000, offset: -2)
        let key = BillKey(plan: bill.id, index: 0)
        try ledger.add([bill], pro: false, today: today)
        let raw = Data("Date\tMerchant\tDebit\tCurrency\tTransaction ID\n2026-11-17\tPower Co\t40.00\tUSD\tA\n2026-11-18\tPOWER CO.\t60.00\tUSD\tB\n".utf8)
        let charges = try StatementImport.charges(raw, currency: "JPY", positiveDebits: false, order: .dayFirst)
        let preview = Reconciliation(charges: charges, ledger: ledger, today: today)
        XCTAssertEqual(preview.suggested.count, 2)
        XCTAssertEqual(preview.remaining(for: preview.suggested), [key: 0])
        let batch = try preview.apply(preview.suggested, to: &ledger, today: today)
        XCTAssertEqual(ledger.occurrence(key)?.balance, 0)
        XCTAssertEqual(ledger.occurrence(key)?.payments.map(\.amount), [4_000, 6_000])

        ledger = try JSONDecoder().decode(Ledger.self, from: DataFiles.json(ledger))
        try ledger.validate()
        let duplicate = Reconciliation(charges: charges, ledger: ledger, today: today)
        XCTAssertEqual(duplicate.rows.map(\.status), [.used, .used])
        XCTAssertTrue(duplicate.suggested.isEmpty)
        try Reconciliation.undo(batch, in: &ledger)
        XCTAssertEqual(ledger.occurrence(key)?.balance, 10_000)
        XCTAssertEqual(Reconciliation(charges: charges, ledger: ledger, today: today).suggested.count, 2)
    }

    func testAmbiguityAndChangedBalancesNeverAutoPost() throws {
        var ledger = Ledger()
        let one = plan("Power", amount: 5_000, offset: -2)
        let two = plan("Power", amount: 5_000, offset: 1)
        let yen = plan("Power", amount: 5_000, offset: 1, currency: "JPY")
        try ledger.add([one, two, yen], pro: false, today: today)
        let charge = StatementCharge(merchant: "Power", day: today, amount: 4_000, currency: "USD")
        let duplicate = Reconciliation(charges: [charge, charge], ledger: ledger, today: today)
        XCTAssertEqual(duplicate.rows.map(\.status), [.indistinguishable])
        let preview = Reconciliation(charges: [charge], ledger: ledger, today: today)
        let row = try XCTUnwrap(preview.rows.first)
        XCTAssertEqual(row.candidates.count, 2)
        XCTAssertTrue(preview.suggested.isEmpty)

        let key = BillKey(plan: one.id, index: 0)
        _ = try ledger.pay(key, amount: 1_500, on: today)
        let before = ledger
        XCTAssertThrowsError(try preview.apply([row.id: key], to: &ledger, today: today))
        XCTAssertEqual(ledger, before)
    }

    func testOriginalCurrencyPairAndConflictingBankReference() throws {
        let raw = Data("Date,Merchant,Amount,Currency,Original Amount,Original Currency,Transaction ID\n2026-11-17,Transit,-4.10,USD,650.00,JPY,001\n2026-11-17,Transit,-4.18,USD,660.00,JPY,001\n".utf8)
        let charges = try StatementImport.charges(raw, currency: "USD", positiveDebits: false, order: .monthFirst,
                                                  preferOriginalCurrency: true)
        XCTAssertEqual(charges.map(\.currency), ["JPY", "JPY"])
        XCTAssertEqual(charges.map(\.amount), [650, 660])
        let preview = Reconciliation(charges: charges, ledger: Ledger(), today: today)
        XCTAssertEqual(preview.rows.map(\.status), [.indistinguishable])
        XCTAssertTrue(preview.suggested.isEmpty)
    }
}
