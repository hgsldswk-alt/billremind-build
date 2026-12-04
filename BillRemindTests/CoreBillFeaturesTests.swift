import Foundation
import UIKit
import XCTest
@testable import BillRemind

final class CoreBillFeaturesTests: XCTestCase {
    private let january = BillDay(2026, 1, 31)
    private let february = BillDay(2026, 2, 28)

    private func plan(_ name: String = "Video", amount: Int64 = 1200) -> Plan {
        Plan(terms: Terms(name: name, amount: amount, currency: "USD", category: .video, subscription: true),
             schedule: Schedule(anchor: january))
    }

    func testCustomCategorySurvivesArchivingAndBackupMerge() throws {
        var ledger = Ledger()
        var category = BillCategory(name: "Household")
        try ledger.saveCategory(category)
        var bill = plan()
        bill.revisions[0].terms.customCategory = category.id
        try ledger.add([bill], pro: false, today: january)
        XCTAssertThrowsError(try ledger.saveCategory(BillCategory(name: "household")))
        category.archived = true
        try ledger.saveCategory(category)
        let copied = try JSONDecoder().decode(Ledger.self, from: DataFiles.json(ledger))
        let merged = try BackupPreview(current: Ledger(), incoming: copied).merged
        XCTAssertEqual(merged.categoryName(bill.revisions[0].terms), "Household")
        XCTAssertEqual(merged.customCategories?.first?.archived, true)
        try merged.validate()
    }

    func testPaymentWebsiteRejectsUnsafeSchemesAndCredentials() throws {
        var ledger = Ledger()
        let bill = plan()
        try ledger.add([bill], pro: false, today: january)
        try ledger.editTools(bill.id) { $0.paymentAddress = "https://payments.example.com/bills?show=1" }
        XCTAssertEqual(BillTools.webURL(ledger.tools(for: bill.id).paymentAddress)?.host, "payments.example.com")
        for bad in ["javascript:alert(1)", "file:///tmp/bill", "https://", "https://name:password@example.com", "https://foo.example/a b"] {
            XCTAssertNil(BillTools.webURL(bad), bad)
            XCTAssertThrowsError(try ledger.editTools(bill.id) { $0.paymentAddress = bad })
        }
        XCTAssertNotNil(BillTools.webURL(ledger.tools(for: bill.id).paymentAddress))
    }

    func testIncomeEditAndMonthTotalsKeepCurrenciesSeparate() throws {
        var ledger = Ledger()
        var salary = IncomeEntry(name: "Salary", amount: 300000, currency: "USD", day: january)
        let gift = IncomeEntry(name: "Gift", amount: 7000, currency: "JPY", day: january)
        try ledger.saveIncome(salary)
        try ledger.saveIncome(gift)
        salary.amount = 310000
        try ledger.saveIncome(salary)
        XCTAssertEqual(ledger.incomeTotals(in: january), ["USD": 310000, "JPY": 7000])
        XCTAssertTrue(ledger.incomeTotals(in: february).isEmpty)
        XCTAssertEqual(try BackupPreview(current: ledger, incoming: ledger).merged.income?.count, 2)
        salary.amount = 0
        XCTAssertThrowsError(try ledger.saveIncome(salary))
    }

    func testNearbySyncMergesEditsAndDoesNotResurrectDeletions() throws {
        let original = LedgerSync(ledger: Ledger())
        let leftDevice = UUID(), rightDevice = UUID()
        let bill = plan()
        var left = original.ledger
        var right = original.ledger
        try left.add([bill], pro: false, today: january)
        try right.saveIncome(IncomeEntry(name: "Salary", amount: 50, currency: "USD", day: january))
        let leftVersion = original.updated(to: left, by: leftDevice)
        let rightVersion = original.updated(to: right, by: rightDevice)
        let union = try leftVersion.merging(rightVersion).document
        XCTAssertEqual(union.ledger.plans.map(\.id), [bill.id])
        XCTAssertEqual(union.ledger.incomeTotals(in: january), ["USD": 50])
        var removed = union.ledger
        removed.delete(bill.id)
        let tombstone = union.updated(to: removed, by: rightDevice)
        let wire = try LedgerSync.read(JSONEncoder().encode(tombstone))
        let after = try union.merging(wire)
        XCTAssertEqual(after.conflicts, 0)
        XCTAssertTrue(after.document.ledger.plans.isEmpty)
        XCTAssertTrue(try after.document.merging(leftVersion).document.ledger.plans.isEmpty)
    }

    func testNearbySyncDetectsConcurrentPaymentConflictAndHonorsChoice() throws {
        let bill = plan()
        var ledger = Ledger()
        try ledger.add([bill], pro: false, today: january)
        let common = LedgerSync(ledger: ledger)
        let key = BillKey(plan: bill.id, index: 0)
        var left = ledger, right = ledger
        _ = try left.pay(key, amount: nil, on: january)
        _ = try right.pay(key, amount: 300, on: january)
        let a = common.updated(to: left, by: UUID()), b = common.updated(to: right, by: UUID())
        let remote = try a.merging(b, conflicts: .remote)
        XCTAssertEqual(remote.conflicts, 1)
        XCTAssertEqual(remote.document.ledger.occurrence(key)?.paid, 300)
        XCTAssertEqual(try a.merging(b).document.ledger.occurrence(key)?.paid, 1200)
    }

    @MainActor func testPhotoSurvivesRoundTripAndRemovalWithoutChangingBillAmount() throws {
        var ledger = Ledger()
        let bill = plan(), size = CGSize(width: 2, height: 2)
        try ledger.add([bill], pro: false, today: january)
        let key = BillKey(plan: bill.id, index: 0)
        let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.8) { context in
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: size))
        }
        let photo = BillPhoto(jpeg: data)
        try ledger.addPhoto(photo, to: key)
        var restored = try JSONDecoder().decode(Ledger.self, from: DataFiles.json(ledger))
        try restored.validate()
        XCTAssertEqual(restored.occurrence(key)?.photos, [photo])
        XCTAssertNil(restored.occurrence(BillKey(plan: bill.id, index: 1))?.photos)
        XCTAssertThrowsError(try restored.addPhoto(BillPhoto(jpeg: Data([0, 1, 2])), to: key))
        try restored.removePhoto(photo.id, from: key)
        XCTAssertNil(restored.occurrence(key)?.photos)
        XCTAssertEqual(restored.occurrence(key)?.balance, 1200)
    }

    func testPhotoBudgetStillAllowsReplacingFromAValidBackup() throws {
        let bytes = Data([0xFF, 0xD8, 0xFF]) + Data(repeating: 0, count: BillPhoto.maximumBytes - 5) + Data([0xFF, 0xD9])
        func ledgerWithPhotos(_ name: String) throws -> Ledger {
            var ledger = Ledger()
            let bill = plan(name)
            try ledger.add([bill], pro: false, today: january)
            for index in 0..<9 {
                try ledger.addPhoto(BillPhoto(jpeg: bytes), to: BillKey(plan: bill.id, index: index))
            }
            try ledger.validate()
            return ledger
        }
        let current = try ledgerWithPhotos("Current")
        let incoming = try ledgerWithPhotos("Incoming")
        let preview = try BackupPreview(current: current, incoming: incoming)
        XCTAssertFalse(preview.canMerge)
        XCTAssertEqual(preview.incoming, incoming)
        XCTAssertEqual(preview.merged, current)
    }

    func testNotificationPaymentPaysOnlyRemainingBalanceOnce() throws {
        var ledger = Ledger()
        let bill = plan()
        try ledger.add([bill], pro: false, today: january)
        let key = BillKey(plan: bill.id, index: 0)
        _ = try ledger.pay(key, amount: 400, on: january)
        XCTAssertEqual(try ledger.payFromNotification(key, today: january)?.amount, 800)
        XCTAssertNil(try ledger.payFromNotification(key, today: january))
        XCTAssertEqual(ledger.occurrence(key)?.payments.count, 2)
        ledger.delete(bill.id)
        XCTAssertNil(try ledger.payFromNotification(key, today: january))
    }

    func testAccountsGroupBillsAndKeepUnassignedBillsVisible() throws {
        var ledger = Ledger()
        let phone = plan("Phone"), rent = plan("Rent"), internet = plan("Internet")
        try ledger.add([phone, rent, internet], pro: false, today: january)
        for bill in [phone, internet] { try ledger.editTools(bill.id) { $0.account = "Bank A" } }
        let groups = ledger.groupedByAccount(ledger.between(january, january.adding(days: 1)))
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].account, "Bank A")
        XCTAssertEqual(Set(groups[0].bills.map(\.key.plan)), Set([phone.id, internet.id]))
        XCTAssertNil(groups[1].account)
        XCTAssertEqual(groups[1].bills.first?.key.plan, rent.id)
    }

    func testBankStatementRecognizesRecurringDebitsAndDetectsIncrease() throws {
        let statement = "Date,Description,Amount,Currency\r\n2026-01-31,\"Video, Inc\",-10.00,USD\r\n2026-02-28,\"VIDEO, INC\",-10.00,USD\r\n2026-03-31,\"Video, Inc\",-12.00,USD\r\n2026-03-31,\"Video, Inc\",-12.00,USD\r\n2026-01-31,Salary,100.00,USD\r\n2026-02-28,Salary,100.00,USD\r\n2026-03-31,Salary,100.00,USD\r\n"
        let matches = try StatementImport.detect(Data(statement.utf8), currency: "JPY", positiveDebits: false, order: .monthFirst)
        let match = try XCTUnwrap(matches.first)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(match.evidence, 3)
        XCTAssertEqual(match.cycle, .monthly)
        XCTAssertEqual(match.increase, 200)
        let imported = try XCTUnwrap(match.makePlan(today: BillDay(2026, 4, 1), subscription: true))
        XCTAssertEqual(imported.date(0), BillDay(2026, 4, 30))
        XCTAssertEqual(imported.date(1), BillDay(2026, 5, 31))
        XCTAssertEqual(imported.revision(0).terms.currency, "USD")
        XCTAssertTrue(imported.revision(0).terms.subscription)
        XCTAssertThrowsError(try StatementImport.detect(Data("garbage".utf8), currency: "USD", positiveDebits: false, order: .monthFirst))
    }

    func testCancellationRemindsAndStopsFutureWithoutErasingPayments() throws {
        var ledger = Ledger()
        let bill = plan()
        try ledger.add([bill], pro: false, today: january)
        let first = BillKey(plan: bill.id, index: 0)
        _ = try ledger.pay(first, amount: nil, on: january)
        try ledger.editTools(bill.id) { $0.cancellationDeadline = february.adding(days: -1) }
        let calendar = BillDay.calendar(zone: TimeZone(secondsFromGMT: 0)!)
        let now = try XCTUnwrap(january.fire(hour: 8, minute: 0, calendar: calendar))
        XCTAssertEqual(ReminderPlan.toolAlerts(ledger, now: now, calendar: calendar).map(\.bodyKey), ["cancel.notification"])
        try ledger.confirmCancellation(bill.id, on: february.adding(days: -1))
        XCTAssertNil(ledger.occurrence(BillKey(plan: bill.id, index: 1)))
        XCTAssertEqual(ledger.occurrence(first)?.paid, 1200)
        XCTAssertTrue(ReminderPlan.toolAlerts(ledger, now: now, calendar: calendar).isEmpty)
        try ledger.validate()
        var beforeFirst = Ledger()
        try beforeFirst.add([bill], pro: false, today: january.adding(days: -1))
        try beforeFirst.confirmCancellation(bill.id, on: january.adding(days: -1))
        XCTAssertNil(beforeFirst.occurrence(first))
        try beforeFirst.validate()
    }

    func testNegotiationStoresQuoteAndComputesSavingsInOriginalCurrency() throws {
        var ledger = Ledger()
        let bill = plan()
        try ledger.add([bill], pro: false, today: january)
        let quote = Negotiation(original: 1200, target: 900, currency: "USD", note: "Six months", accepted: true)
        try ledger.editTools(bill.id) { $0.negotiation = quote }
        let restored = try JSONDecoder().decode(Ledger.self, from: DataFiles.json(ledger))
        XCTAssertEqual(restored.tools(for: bill.id).negotiation, quote)
        XCTAssertEqual(quote.savings, 300)
        XCTAssertEqual(restored.plans.first?.revision(0).terms.amount, 1200)
        XCTAssertThrowsError(try ledger.editTools(bill.id) { $0.negotiation?.target = 1300 })
    }

    func testRenewalIncreaseSchedulesOnceAndStopsAfterPayment() throws {
        var ledger = Ledger()
        let bill = plan()
        let first = BillKey(plan: bill.id, index: 0), next = BillKey(plan: bill.id, index: 1)
        try ledger.add([bill], pro: false, today: january)
        try ledger.editTools(bill.id) { $0.priceAlerts = true }
        var terms = bill.revision(0).terms
        terms.amount = 1600
        try ledger.revise(after: first, terms: terms, schedule: nil, today: january)
        let calendar = BillDay.calendar(zone: TimeZone(secondsFromGMT: 0)!)
        let now = try XCTUnwrap(january.fire(hour: 8, minute: 0, calendar: calendar))
        let fire = february.adding(days: -1).fire(hour: 9, minute: 0, calendar: calendar)
        let alerts = ReminderPlan.toolAlerts(ledger, now: now, calendar: calendar)
        XCTAssertEqual(alerts.map(\.key), [next])
        XCTAssertEqual(alerts.first?.fire, fire)
        XCTAssertEqual(ledger.renewalIncreases(from: january, to: february.adding(days: 1)).first?.previous, 1200)
        _ = try ledger.pay(next, amount: nil, on: january)
        XCTAssertTrue(ReminderPlan.toolAlerts(ledger, now: now, calendar: calendar).isEmpty)
    }
}
