import Foundation
import XCTest
@testable import BillRemind

final class LedgerTests: XCTestCase {
    private let jan31 = BillDay(2026, 1, 31)

    private func plan(_ start: BillDay? = nil, amount: Int64 = 42000, code: String = "USD",
                      cycle: Cycle = .monthly, interval: Int = 1) -> Plan {
        Plan(terms: Terms(name: "Utilities", amount: amount, currency: code, category: .power),
             schedule: Schedule(anchor: start ?? jan31, cycle: cycle, interval: interval))
    }

    private func key(_ plan: Plan, _ index: Int = 0) -> BillKey { BillKey(plan: plan.id, index: index) }

    func testMonthEndAndLeapYearKeepAnchor() {
        let monthly = plan()
        XCTAssertEqual(monthly.date(1), BillDay(2026, 2, 28))
        XCTAssertEqual(monthly.date(2), BillDay(2026, 3, 31))
        let yearly = plan(BillDay(2024, 2, 29), cycle: .yearly)
        XCTAssertEqual(yearly.date(1), BillDay(2025, 2, 28))
        XCTAssertEqual(yearly.date(4), BillDay(2028, 2, 29))
        let eom = Schedule(anchor: BillDay(2026, 1, 15), cycle: .monthly, monthEnd: true, endCount: 2)
        XCTAssertEqual(eom.date(0), jan31)
        XCTAssertEqual(eom.date(1), BillDay(2026, 2, 28))
        XCTAssertNil(eom.date(2))
    }

    func testWeeklyAndCustomFollowGregorianDaysAndEndDate() {
        XCTAssertEqual(plan(cycle: .biweekly).date(2), BillDay(2026, 2, 28))
        XCTAssertEqual(plan(cycle: .quarterly).date(1), BillDay(2026, 4, 30))
        XCTAssertEqual(plan(cycle: .days, interval: 30).date(2), BillDay(2026, 4, 1))
        let finite = Schedule(anchor: jan31, cycle: .weekly, endDay: BillDay(2026, 2, 7))
        XCTAssertEqual(finite.date(1), BillDay(2026, 2, 7))
        XCTAssertNil(finite.date(2))
    }

    func testAmountAndCurrencyChangeOnlyFutureBills() throws {
        let bill = plan()
        var ledger = Ledger(plans: [bill])
        let jan = key(bill)
        let feb = key(bill, 1)
        let mar = key(bill, 2)
        var revised = bill.revisions[0].terms
        revised.amount = 680
        revised.currency = "JPY"
        try ledger.revise(after: jan, terms: revised, schedule: nil, today: BillDay(2026, 3, 1))
        try ledger.validate()
        XCTAssertEqual(ledger.occurrence(jan)?.terms.amount, 42000)
        XCTAssertEqual(ledger.occurrence(feb)?.terms.currency, "USD")
        XCTAssertEqual(ledger.occurrence(mar)?.terms.amount, 680)
        XCTAssertEqual(ledger.occurrence(mar)?.terms.currency, "JPY")
        XCTAssertEqual(ledger.occurrence(mar)?.due, BillDay(2026, 3, 31))
    }

    func testChangingEndCountDuringFebruaryPreservesTheOriginalDay() throws {
        let bill = plan()
        var ledger = Ledger(plans: [bill])
        let remaining = Schedule(anchor: jan31, endCount: 2, cadenceOffset: 1)
        try ledger.revise(after: key(bill), terms: bill.revisions[0].terms,
                          schedule: remaining, today: BillDay(2026, 2, 1))
        try ledger.validate()
        XCTAssertEqual(ledger.occurrence(key(bill, 1))?.due, BillDay(2026, 2, 28))
        XCTAssertEqual(ledger.occurrence(key(bill, 2))?.due, BillDay(2026, 3, 31))
        XCTAssertNil(ledger.occurrence(key(bill, 3)))
    }

    func testPartialPaymentsRecordBalancesAndUndoExactPayment() throws {
        let bill = plan()
        let id = key(bill)
        var ledger = Ledger(plans: [bill])
        let payment = try ledger.pay(id, amount: 12000, on: jan31)
        XCTAssertEqual(ledger.occurrence(id)?.balance, 30000)
        XCTAssertThrowsError(try ledger.pay(id, amount: 12000, on: jan31, id: payment.id))
        XCTAssertThrowsError(try ledger.pay(id, amount: 30001, on: jan31))
        XCTAssertThrowsError(try ledger.skip(id))
        let final = try ledger.pay(id, amount: nil, on: jan31.adding(days: 1))
        XCTAssertEqual(final.amount, 30000)
        XCTAssertThrowsError(try ledger.pay(id, amount: nil, on: jan31))
        try ledger.undo(id, payment: final.id)
        XCTAssertEqual(ledger.occurrence(id)?.payments, [payment])
        XCTAssertEqual(ledger.occurrence(id)?.balance, 30000)
    }

    func testSkipStopAndDueOverrideAffectIndependentPeriods() throws {
        let bill = plan()
        var ledger = Ledger(plans: [bill])
        try ledger.skip(key(bill))
        XCTAssertTrue(Totals.byCurrency(ledger.between(BillDay(2026, 1, 1), BillDay(2026, 2, 1))).isEmpty)
        try ledger.editOccurrence(key(bill, 1), due: BillDay(2026, 3, 2), amount: 12000, note: "Changed")
        XCTAssertTrue(ledger.between(BillDay(2026, 2, 1), BillDay(2026, 3, 1)).isEmpty)
        XCTAssertEqual(ledger.between(BillDay(2026, 3, 1), BillDay(2026, 4, 1)).map(\.due),
                       [BillDay(2026, 3, 2), BillDay(2026, 3, 31)])
        try ledger.stop(after: key(bill), today: BillDay(2026, 2, 8))
        XCTAssertNotNil(ledger.occurrence(key(bill, 1)))
        XCTAssertNil(ledger.occurrence(key(bill, 2)))
        try ledger.validate()
    }

    func testISOAmountsAndMixedCurrencies() throws {
        let usd = plan()
        let jpy = plan(amount: 500, code: "JPY")
        let ledger = Ledger(plans: [usd, jpy])
        let totals = Totals.byCurrency(ledger.between(jan31, jan31.adding(days: 1)))
        XCTAssertEqual(totals, ["USD": Totals(due: 42000), "JPY": Totals(due: 500)])
        XCTAssertEqual(Money.amount("5,75", code: "EUR", locale: Locale(identifier: "fr_FR")), 575)
        XCTAssertEqual(Money.amount("５００", code: "JPY"), 500)
        XCTAssertNil(Money.amount("500.12", code: "JPY", locale: Locale(identifier: "en_US")))
        XCTAssertNil(Money.amount("-1", code: "USD"))
    }

    func testFreeCapAndProPreserveExistingData() throws {
        var ledger = Ledger()
        try ledger.add((0..<8).map { _ in plan() }, pro: false, today: jan31)
        let ninth = plan()
        XCTAssertThrowsError(try ledger.add([ninth], pro: false, today: jan31)) { error in
            XCTAssertEqual(error as? LedgerIssue, .limit)
        }
        XCTAssertEqual(ledger.plans.count, 8)
        try ledger.add([ninth], pro: true, today: jan31)
        _ = try ledger.pay(key(ninth), amount: nil, on: jan31)
        try ledger.stop(after: key(ninth), today: jan31)
        XCTAssertEqual(ledger.activeCount(on: jan31), 8)
        XCTAssertEqual(ledger.occurrence(key(ninth))?.balance, 0)
    }

    func testTastesOnlyCountSuccessAndAreIndependent() {
        var usage = Usage()
        for perk in Perk.allCases {
            XCTAssertTrue(usage.canUse(perk, pro: false))
            usage.complete(perk, pro: false, success: false)
            XCTAssertTrue(usage.canUse(perk, pro: false))
            usage.complete(perk, pro: true, success: true)
            XCTAssertTrue(usage.canUse(perk, pro: false))
            usage.complete(perk, pro: false, success: true)
            XCTAssertFalse(usage.canUse(perk, pro: false))
            XCTAssertTrue(usage.canUse(perk, pro: true))
        }
    }

    func testTemplateWhitelistLimitsAndCanonicalRoundTrip() throws {
        let code = try Template.encode(["rent", "internet"])
        XCTAssertEqual(code, "BILL1:rent,internet")
        XCTAssertEqual(try Template.decode(code).map(\.id), ["rent", "internet"])
        for invalid in ["BILL2:rent", "BILL1:rent,xyz", "BILL1:rent,rent", "BILL1:rent,", "BILL1:",
                        "BILL1:" + String(repeating: "x", count: 59),
                        "BILL1:rent,power,phone,internet,credit,video,music,fitness,cloud"] {
            XCTAssertThrowsError(try Template.decode(invalid))
        }
    }

    func testMilestoneRequiresEveryOneOfThreeMonthsAndAwardsOnce() throws {
        let bill = plan()
        var ledger = Ledger(plans: [bill])
        let april = BillDay(2026, 4, 1)
        for index in 0...2 {
            XCTAssertFalse(ledger.milestone(asOf: april))
            _ = try ledger.pay(key(bill, index), amount: nil, on: bill.date(index)!)
        }
        XCTAssertTrue(ledger.milestone(asOf: april))
        var usage = Usage()
        XCTAssertTrue(usage.awardMilestone(eligible: ledger.milestone(asOf: april)))
        XCTAssertFalse(usage.awardMilestone(eligible: ledger.milestone(asOf: april)))
    }

    func testReviewNeedsTwoDifferentActionDaysAndOneRequestPerVersion() {
        var usage = Usage()
        let first = UUID()
        let second = UUID()
        usage.core[first] = jan31
        XCTAssertFalse(usage.canReview("1.0"))
        usage.core[second] = jan31
        XCTAssertFalse(usage.canReview("1.0"))
        usage.core[second] = jan31.adding(days: 1)
        XCTAssertTrue(usage.canReview("1.0"))
        usage.core.removeValue(forKey: second)
        XCTAssertFalse(usage.canReview("1.0"))
        usage.core[second] = jan31.adding(days: 1)
        usage.requestedVersions.insert("1.0")
        XCTAssertFalse(usage.canReview("1.0"))
        XCTAssertTrue(usage.canReview("1.1"))
    }

    func testMergedBackupsAreIdempotentAndRejectInvalidPayment() throws {
        let bill = plan()
        var incoming = Ledger(plans: [bill])
        _ = try incoming.pay(key(bill), amount: 12000, on: jan31)
        let first = try BackupPreview(current: Ledger(), incoming: incoming)
        let second = try BackupPreview(current: first.merged, incoming: incoming)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(second.duplicate, 2)
        XCTAssertEqual(second.merged.records[key(bill).id]?.paid, 12000)
        incoming.records[key(bill).id]?.payments[0].amount = Int64.max
        XCTAssertThrowsError(try BackupPreview(current: first.merged, incoming: incoming))
    }

    func testNearestSixtyAndNoOverdueRepeat() {
        let zone = TimeZone(identifier: "Asia/Tokyo")!
        let cal = BillDay.calendar(zone: zone)
        let now = jan31.fire(hour: 10, minute: 0, calendar: cal)!
        let past = plan(jan31.adding(days: -1), cycle: .once)
        let bills = (1...80).reversed().map { plan(jan31.adding(days: $0 + 1), cycle: .once) }
        let ledger = Ledger(plans: bills + [past])
        let all = ReminderPlan.slots(ledger, now: now, calendar: cal)
        let selected = ReminderPlan.select(all, otherPending: 0)
        XCTAssertEqual(selected.count, 60)
        XCTAssertEqual(selected.first?.due, jan31.adding(days: 2))
        XCTAssertEqual(selected.last?.due, jan31.adding(days: 61))
        XCTAssertEqual(ReminderPlan.select(all, otherPending: 3).count, 57)
        XCTAssertFalse(all.contains { $0.key.plan == past.id })
        XCTAssertEqual(all, ReminderPlan.slots(ledger, now: now, calendar: cal))
    }

    func testThirtyDayTimelineUsesFireDateAndGroupsRemindersByBill() throws {
        let calendar = BillDay.calendar(zone: TimeZone(secondsFromGMT: 0)!)
        let now = try XCTUnwrap(jan31.fire(hour: 10, minute: 0, calendar: calendar))
        var multiple = plan(jan31.adding(days: 3), cycle: .once)
        multiple.revisions[0].terms.reminders = [Reminder(days: 1), Reminder(days: 3, hour: 12)]
        let elapsed = plan(jan31.adding(days: 1), cycle: .once)
        let paid = plan(jan31.adding(days: 3), cycle: .once)
        let skipped = plan(jan31.adding(days: 4), cycle: .once)
        let outside = plan(jan31.adding(days: 31), cycle: .once)
        var distant = plan(jan31.adding(days: 29 + Reminder.maxLeadDays), cycle: .once)
        distant.revisions[0].terms.reminders = [Reminder(days: Reminder.maxLeadDays)]
        var ledger = Ledger(plans: [outside, paid, elapsed, skipped, distant, multiple])
        try ledger.pay(key(paid), amount: nil, on: jan31)
        try ledger.skip(key(skipped))

        let timeline = ReminderPlan.timeline(ledger, now: now, calendar: calendar)
        XCTAssertEqual(timeline.map(\.bill.key), [key(multiple), key(distant)])
        XCTAssertEqual(timeline.first?.slots.map { BillDay($0.fire, calendar: calendar) },
                       [jan31, jan31.adding(days: 2)])
        XCTAssertEqual(timeline.last?.slots.map { BillDay($0.fire, calendar: calendar) }, [jan31.adding(days: 29)])
    }

    func testStoreDemoHasAFullYearAndKeepsTheRegularSeed() throws {
        let today = BillDay(2026, 11, 18)
        let start = BillDay(today.year, 1, 1)
        let ledger = BillStore.seed(today: today, storeDemo: true)
        try ledger.validate()
        let subscriptions = ledger.between(start, start.adding(months: 12)).filter(\.terms.subscription)
        let totals = Dictionary(grouping: subscriptions, by: { $0.due.month }).mapValues {
            $0.reduce(Int64(0)) { $0 + $1.terms.amount }
        }
        XCTAssertEqual(totals.keys.sorted(), Array(1...12))
        XCTAssertTrue(totals.values.allSatisfy { (6000...13000).contains($0) })
        XCTAssertGreaterThan(Set(totals.values).count, 4)
        XCTAssertEqual(Set(subscriptions.map(\.terms.category)), [.video, .music, .cloud, .fitness])
        XCTAssertTrue(subscriptions.filter { $0.due < today.firstOfMonth }.allSatisfy { $0.balance == 0 })
        let date = today.firstOfMonth
        XCTAssertEqual(ledger.between(date, date.adding(months: 1)).filter { $0.balance == 0 }.count, 1)
        let upcoming = ReminderPlan.timeline(ledger, now: today.localDate)
        XCTAssertEqual(upcoming.count, 7)
        XCTAssertEqual(Set(upcoming.map(\.bill.terms.category)).count, 7)
        XCTAssertEqual(BillStore.seed(today: today, storeDemo: false).activeCount(on: today), 5)
    }

    func testLocalDSTMissingAndRepeatedHours() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let cal = BillDay.calendar(zone: zone)
        let spring = try XCTUnwrap(BillDay(2026, 3, 8).fire(hour: 2, minute: 30, calendar: cal))
        XCTAssertEqual(cal.component(.hour, from: spring), 3)
        XCTAssertEqual(cal.component(.minute, from: spring), 0)
        let fall = try XCTUnwrap(BillDay(2026, 11, 1).fire(hour: 1, minute: 30, calendar: cal))
        XCTAssertEqual(zone.secondsFromGMT(for: fall), -14400)
    }

    func testAutoPaySettlesDueBillsOnceAndRespectsUndo() throws {
        var auto = plan(BillDay(2026, 11, 1))
        auto.revisions[0].terms.autoPay = true
        var ledger = Ledger()
        ledger.plans = [auto]
        let today = BillDay(2026, 11, 18)
        XCTAssertEqual(ledger.settleAutoPay(today: today), 1)
        let bill = try XCTUnwrap(ledger.occurrence(key(auto)))
        XCTAssertEqual(bill.balance, 0)
        XCTAssertEqual(bill.payments.first?.day, BillDay(2026, 11, 1))
        XCTAssertNoThrow(try ledger.validate())
        try ledger.undo(key(auto), payment: bill.payments[0].id)
        XCTAssertEqual(ledger.settleAutoPay(today: today), 0)
        XCTAssertEqual(ledger.occurrence(key(auto))?.balance, 42000)
        let old = try JSONDecoder().decode(Terms.self, from: JSONEncoder().encode(
            Terms(name: "Rent", amount: 1, currency: "USD", category: .rent)))
        XCTAssertNil(old.autoPay)
    }
}
