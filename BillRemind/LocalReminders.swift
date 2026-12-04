import Foundation
import UserNotifications

struct ReminderSlot: Equatable {
    var key: BillKey
    var due: BillDay
    var fire: Date
}

struct ReminderTimelineEntry: Identifiable {
    let bill: Occurrence
    let slots: [ReminderSlot]
    var id: String { bill.id }
}

struct BillToolAlert: Equatable {
    let suffix: String
    let key: BillKey
    let fire: Date
    let bodyKey: String
}

enum ReminderPlan {
    static func timeline(_ ledger: Ledger, now: Date, calendar: Calendar = BillDay.calendar()) -> [ReminderTimelineEntry] {
        let today = BillDay(now, calendar: calendar)
        let end = today.adding(days: 30)
        let plannedLead = ledger.plans.lazy.flatMap(\.revisions).flatMap(\.terms.reminders).map(\.days).max() ?? 0
        let editedLead = ledger.records.values.lazy.flatMap(\.terms.reminders).map(\.days).max() ?? 0
        let dueEnd = end.adding(days: max(plannedLead, editedLead))
        let entries = ledger.between(today, dueEnd).compactMap { bill
            -> (entry: ReminderTimelineEntry, fire: Date)? in
            let upcoming = slots(for: bill, now: now, today: today, calendar: calendar, before: end)
                .sorted { $0.fire < $1.fire }
            guard let first = upcoming.first else { return nil }
            return (ReminderTimelineEntry(bill: bill, slots: upcoming), first.fire)
        }
        return entries.sorted {
            ($0.fire, $0.entry.bill.due, $0.entry.id) < ($1.fire, $1.entry.bill.due, $1.entry.id)
        }.map { $0.entry }
    }

    private static func slots(for bill: Occurrence, now: Date, today: BillDay, calendar: Calendar,
                              before end: BillDay? = nil) -> [ReminderSlot] {
        guard bill.due >= today, bill.balance > 0 else { return [] }
        return bill.terms.reminders.compactMap { reminder in
            let date = bill.due.adding(days: -reminder.days)
            guard date >= today, end.map({ date < $0 }) ?? true,
                  let fire = date.fire(hour: reminder.hour, minute: reminder.minute, calendar: calendar),
                  fire > now else { return nil }
            return ReminderSlot(key: bill.key, due: bill.due, fire: fire)
        }
    }

    static func slots(_ ledger: Ledger, now: Date, calendar: Calendar = BillDay.calendar()) -> [ReminderSlot] {
        let today = BillDay(now, calendar: calendar)
        let overrides = Dictionary(grouping: ledger.records.values, by: { $0.key.plan })
        let candidates = ledger.plans.flatMap { plan -> [ReminderSlot] in
            var results = (overrides[plan.id] ?? []).flatMap { slots(for: $0, now: now, today: today, calendar: calendar) }
            var index = plan.firstIndex(onOrAfter: today)
            var count = 0
            while let due = plan.date(index), count < 61 {
                let key = BillKey(plan: plan.id, index: index)
                let revision = plan.revision(index)
                if revision.terms.reminders.isEmpty {
                    guard let next = plan.revisions.first(where: { $0.from > index }) else { break }
                    index = next.from
                    continue
                }
                if ledger.records[key.id] == nil {
                    let additions = slots(for: Occurrence(key: key, due: due, terms: revision.terms),
                                          now: now, today: today, calendar: calendar)
                    results += additions
                    if !additions.isEmpty { count += 1 }
                }
                index += 1
            }
            return results
        }
        return candidates.sorted { ($0.due, $0.fire, $0.key.id) < ($1.due, $1.fire, $1.key.id) }
    }

    static func select(_ slots: [ReminderSlot], otherPending: Int) -> [ReminderSlot] {
        Array(slots.prefix(max(0, 60 - otherPending)))
    }

    static func toolAlerts(_ ledger: Ledger, now: Date, calendar: Calendar = BillDay.calendar()) -> [BillToolAlert] {
        let today = BillDay(now, calendar: calendar)
        let prices = ledger.renewalIncreases(from: today, to: today.adding(days: 367)).compactMap { change -> BillToolAlert? in
            let bill = change.bill
            guard let fire = bill.due.adding(days: -1).fire(hour: 9, minute: 0, calendar: calendar), fire > now else { return nil }
            return BillToolAlert(suffix: "price." + bill.id + "." + bill.due.iso, key: bill.key,
                                 fire: fire, bodyKey: "price.notification")
        }
        let cancellations = ledger.plans.compactMap { plan -> BillToolAlert? in
            guard let deadline = plan.billTools?.cancellationDeadline,
                  plan.billTools?.cancelledOn == nil, plan.stopAfter == nil,
                  let fire = deadline.fire(hour: 9, minute: 0, calendar: calendar), fire > now else { return nil }
            let index = plan.firstIndex(onOrAfter: deadline)
            let key = BillKey(plan: plan.id, index: plan.date(index) == nil ? max(0, index - 1) : index)
            return BillToolAlert(suffix: "cancel." + plan.id.uuidString + "." + deadline.iso, key: key,
                                 fire: fire, bodyKey: "cancel.notification")
        }
        return (prices + cancellations).sorted { ($0.fire, $0.suffix) < ($1.fire, $1.suffix) }
    }
}

@MainActor final class LocalReminders: NSObject, UNUserNotificationCenterDelegate {
    static let prefix = "billremind."
    static let billCategory = "BILL_REMINDER"
    static let paidAction = "BILL_MARK_PAID"
    private let center = UNUserNotificationCenter.current()
    private var latest: Ledger?
    private var driver: Task<Void, Never>?

    var statusChanged: ((UNAuthorizationStatus, BillDay?, Int) -> Void)?
    var opened: ((BillKey) -> Void)?
    var markPaid: ((BillKey, String?) -> Void)?

    override init() {
        super.init()
        center.delegate = self
        if !Launch.testing {
            let paid = UNNotificationAction(identifier: Self.paidAction, title: L.text("bill.markPaid"),
                                            options: [.authenticationRequired])
            center.setNotificationCategories([UNNotificationCategory(identifier: Self.billCategory, actions: [paid],
                                                                      intentIdentifiers: [], options: [])])
        }
    }

    func request() async {
        guard !Launch.testing else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func update(_ ledger: Ledger) {
        guard !Launch.testing else { return }
        latest = ledger
        guard driver == nil else { return }
        driver = Task {
            while let ledger = latest {
                latest = nil
                await reconcile(ledger)
            }
            driver = nil
        }
    }

    private func reconcile(_ ledger: Ledger) async {
        let status = await center.notificationSettings().authorizationStatus
        let pending = await center.pendingNotificationRequests()
        let ours = pending.filter { $0.identifier.hasPrefix(Self.prefix) }
        let allowed = [.authorized, .provisional, .ephemeral].contains(status)
        guard allowed else {
            center.removePendingNotificationRequests(withIdentifiers: ours.map(\.identifier))
            statusChanged?(status, nil, 0)
            return
        }

        let calendar = BillDay.calendar()
        let now = Date()
        let candidates = ReminderPlan.slots(ledger, now: now, calendar: calendar)
        let limit = max(0, 60 - (pending.count - ours.count))
        let alerts = Array(ReminderPlan.toolAlerts(ledger, now: now, calendar: calendar).prefix(min(20, limit)))
        let selected = Array(candidates.prefix(limit - alerts.count))
        let ids = Set(selected.map(identifier) + alerts.map { Self.prefix + $0.suffix })
        center.removePendingNotificationRequests(withIdentifiers: ours.map(\.identifier).filter { !ids.contains($0) })
        let delivered = await center.deliveredNotifications()
        center.removeDeliveredNotifications(withIdentifiers: delivered.compactMap { item in
            let request = item.request
            guard request.content.categoryIdentifier == Self.billCategory,
                  let raw = request.content.userInfo["bill"] as? String, let key = BillKey(id: raw),
                  (ledger.occurrence(key)?.balance ?? 0) == 0 else { return nil }
            return request.identifier
        })
        let existing = Dictionary(uniqueKeysWithValues: ours.map { ($0.identifier, $0) })
        for slot in selected {
            if latest != nil { return }
            guard slot.fire > Date() else { continue }
            let id = identifier(slot)
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: slot.fire)
            components.calendar = calendar
            let last = calendar.nextDate(after: calendar.startOfDay(for: slot.fire).addingTimeInterval(-1),
                matching: DateComponents(hour: components.hour, minute: components.minute, second: components.second),
                matchingPolicy: .strict, repeatedTimePolicy: .last, direction: .forward)
            if let last, last > slot.fire, BillDay(last, calendar: calendar) == BillDay(slot.fire, calendar: calendar) {
                let utc = BillDay.calendar(zone: TimeZone(secondsFromGMT: 0)!)
                components = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: slot.fire)
                components.calendar = utc
                components.timeZone = utc.timeZone
            }
            if (existing[id]?.trigger as? UNCalendarNotificationTrigger)?.dateComponents == components,
               existing[id]?.content.categoryIdentifier == Self.billCategory { continue }
            let content = UNMutableNotificationContent()
            content.title = L.text("app.title")
            content.body = L.text("notifications.body")
            content.sound = .default
            content.categoryIdentifier = Self.billCategory
            content.userInfo = ["bill": slot.key.id, "due": slot.due.iso]
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            } catch {
                NSLog("BillRemind could not schedule a local reminder.")
            }
        }
        for alert in alerts {
            if latest != nil { return }
            let id = Self.prefix + alert.suffix
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: alert.fire)
            if (existing[id]?.trigger as? UNCalendarNotificationTrigger)?.dateComponents == components,
               existing[id]?.content.userInfo["bill"] as? String == alert.key.id { continue }
            let content = UNMutableNotificationContent()
            content.title = L.text("app.title")
            content.body = L.text(alert.bodyKey)
            content.sound = .default
            content.userInfo = ["bill": alert.key.id]
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
        let actual = Set(await center.pendingNotificationRequests().map(\.identifier))
        guard latest == nil else { return }
        let booked = selected.filter { actual.contains(identifier($0)) }
        let unbooked = Set(candidates.filter { !actual.contains(identifier($0)) }.map(\.key))
        statusChanged?(status, booked.map(\.due).max(), unbooked.count)
    }

    private func identifier(_ slot: ReminderSlot) -> String {
        Self.prefix + slot.key.id + "." + String(Int64(slot.fire.timeIntervalSince1970))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        guard let value = response.notification.request.content.userInfo["bill"] as? String,
              let key = BillKey(id: value) else { return }
        let action = response.actionIdentifier
        let due = response.notification.request.content.userInfo["due"] as? String
        await MainActor.run {
            if action == Self.paidAction { markPaid?(key, due) }
            if action == UNNotificationDefaultActionIdentifier { opened?(key) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}
