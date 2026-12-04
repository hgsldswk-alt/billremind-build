import Foundation
import StoreKit
import SwiftUI
import UserNotifications
import WidgetKit

enum Launch {
    static let flags = ProcessInfo.processInfo.arguments
    static let testing = flags.contains("-ui-test") || flags.contains("-seed")
    static let seeded = testing && flags.contains("-seed")
    static let storeDemo = testing && flags.contains("-store-demo")
    #if DEBUG
    static let featureDemo = storeDemo && flags.contains("-feature-demo")
    #else
    static let featureDemo = false
    #endif
    static let freePeriod = false
    static var today: BillDay { seeded || storeDemo ? BillDay(2026, 11, 18) : .today }
    static let productID = "com.hgsldswk.billremind.pro"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    static var storeURL: URL? {
        let raw = Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String ?? ""
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return URL(string: "https://apps.apple.com/app/id" + raw)
    }
}

private struct LocalState: Codable {
    var ledger = Ledger()
    var usage = Usage()
    var syncDevice: UUID? = nil
    var syncRevisions: [String: [UUID: Int]]? = nil
}

@MainActor final class BillStore: ObservableObject {
    @Published private var state: LocalState
    @Published private(set) var pro = false
    @Published private(set) var product: Product?
    @Published private(set) var purchasing = false
    @Published private(set) var status: UNAuthorizationStatus = .notDetermined
    @Published private(set) var scheduledThrough: BillDay?
    @Published private(set) var unscheduled = 0
    @Published private(set) var today = Launch.today
    @Published var notice: String?
    @Published var opened: BillKey?
    @Published var undoPayment: (BillKey, Payment)?
    @Published var startupPaywall = false

    let reminders = LocalReminders()
    private let file: URL
    private let defaults: UserDefaults
    private var loadFailed = false
    private var purchaseListener: Task<Void, Never>?
    private var undoTask: Task<Void, Never>?
    private var requestingPermission = false
    private var syncDevice = UUID()

    var ledger: Ledger { state.ledger }
    var usage: Usage { state.usage }
    var hasPro: Bool { pro || Launch.freePeriod }
    var hasPendingPermission: Bool { requestingPermission }
    var slots: Int { hasPro ? 10_000 : max(0, 8 - ledger.activeCount(on: today)) }

    init() {
        let fm = FileManager.default
        let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = root.appendingPathComponent(Launch.testing ? "BillRemindTests" : "BillRemind", isDirectory: true)
        file = directory.appendingPathComponent("ledger.json")
        defaults = Launch.testing ? UserDefaults(suiteName: "BillRemind.ui")! : .standard
        state = LocalState()
        if Launch.testing && Launch.flags.contains("-reset") {
            defaults.removeObject(forKey: "first-paywall-seen")
            if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
        }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: file.path) {
                let loaded = try JSONDecoder().decode(LocalState.self, from: Data(contentsOf: file))
                try loaded.ledger.validate()
                state = loaded
                syncDevice = loaded.syncDevice ?? syncDevice
            } else if Launch.seeded {
                state.ledger = Self.seed(today: today, storeDemo: Launch.storeDemo)
                if Launch.featureDemo {
                    try state.ledger.saveIncome(IncomeEntry(name: L.text("forecast.demoOpening"), amount: 135_000,
                                                            currency: "USD", day: today.firstOfMonth))
                    try state.ledger.saveIncome(IncomeEntry(name: L.text("forecast.demoPayday"), amount: 220_000,
                                                            currency: "USD", day: today.adding(days: 7)))
                }
                try write(state)
            }
        } catch {
            loadFailed = true
            notice = L.text("error.file")
        }
        reminders.statusChanged = { [weak self] status, date, unscheduled in
            self?.status = status
            self?.scheduledThrough = date
            self?.unscheduled = unscheduled
        }
        reminders.opened = { [weak self] key in self?.opened = key }
        reminders.markPaid = { [weak self] key, due in self?.payFromNotification(key, due: due) }
        if !Launch.freePeriod && !Launch.flags.contains("-skip-first-paywall")
            && (Launch.flags.contains("-first-paywall") || !defaults.bool(forKey: "first-paywall-seen")) {
            startupPaywall = true
            defaults.set(true, forKey: "first-paywall-seen")
        }
    }

    func start() async {
        if Launch.testing {
            if Launch.featureDemo { pro = true }
            status = Launch.storeDemo ? .authorized : .denied
            if Launch.storeDemo {
                scheduledThrough = ReminderPlan.timeline(ledger, now: today.localDate).map(\.bill.due).max()
            }
            return
        }
        guard purchaseListener == nil else { return }
        purchaseListener = Task { [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self, case .verified(let transaction) = update, transaction.productID == Launch.productID else { continue }
                await self.refreshEntitlement()
                await transaction.finish()
            }
        }
        await refreshEntitlement()
        await loadProduct()
    }

    func loadProduct() async {
        guard !Launch.testing, !Launch.freePeriod else { return }
        product = try? await Product.products(for: [Launch.productID]).first
    }

    private func refreshEntitlement() async {
        var entitled = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == Launch.productID,
               transaction.revocationDate == nil { entitled = true }
        }
        pro = entitled
        refreshWidget()
    }

    func purchase() async -> Bool {
        guard !purchasing else { return false }
        purchasing = true
        defer { purchasing = false }
        if product == nil { await loadProduct() }
        guard let product else { notice = L.text("purchase.unavailable"); return false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == Launch.productID else { return false }
                await refreshEntitlement()
                await transaction.finish()
                return hasPro
            case .pending: notice = L.text("purchase.pending")
            case .userCancelled: break
            default: notice = L.text("purchase.failed")
            }
        } catch { notice = L.text("purchase.failed") }
        return false
    }

    func restore() async -> Bool {
        guard !Launch.testing, !purchasing else { return false }
        purchasing = true
        defer { purchasing = false }
        do {
            try await AppStore.sync()
            await refreshEntitlement()
            if !hasPro { notice = L.text("purchase.none") }
            return hasPro
        } catch {
            notice = L.text("purchase.failed")
            return false
        }
    }

    func refresh() {
        today = Launch.today
        guard !loadFailed else { return }
        if !ledger.pendingAutoPay(today: today).isEmpty {
            let day = today
            try? commit { _ = $0.ledger.settleAutoPay(today: day) }
        }
        reminders.update(ledger)
        refreshWidget()
        if !Launch.storeDemo, !usage.milestoneEarned, ledger.milestone(asOf: today) {
            try? commit { _ = $0.usage.awardMilestone(eligible: true) }
        }
    }

    func add(_ plans: [Plan], perks: Set<Perk>) -> Bool {
        let pro = hasPro
        let day = today
        let succeeded = perform { state in
            try state.ledger.add(plans, pro: pro, today: day)
            for perk in perks {
                guard state.usage.canUse(perk, pro: pro) else { throw LedgerIssue.limit }
                state.usage.complete(perk, pro: pro, success: true)
            }
            if let id = plans.first?.id { state.usage.core[id] = day }
        }
        if succeeded, plans.contains(where: { !$0.revisions[0].terms.reminders.isEmpty }),
           status == .notDetermined && !requestingPermission {
            requestNotificationPermission()
        }
        return succeeded
    }

    func requestNotificationPermission() {
        guard status == .notDetermined, !requestingPermission else { return }
        requestingPermission = true
        Task {
            await reminders.request()
            requestingPermission = false
            refresh()
        }
    }

    func pay(_ key: BillKey, amount: Int64? = nil, day: BillDay? = nil) -> Bool {
        let now = today
        let date = day ?? now
        let id = UUID()
        var payment: Payment?
        let success = perform {
            payment = try $0.ledger.pay(key, amount: amount, on: date, id: id)
            $0.usage.core[id] = now
        }
        if success, let payment {
            undoTask?.cancel()
            undoPayment = (key, payment)
            undoTask = Task {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled else { return }
                undoPayment = nil
            }
        }
        return success
    }

    private func payFromNotification(_ key: BillKey, due: String?) {
        let day = Launch.today
        guard let bill = ledger.occurrence(key), bill.balance > 0,
              due == nil || due == bill.due.iso else { return }
        _ = perform {
            if let payment = try $0.ledger.payFromNotification(key, today: day) {
                $0.usage.core[payment.id] = day
            }
        }
    }

    func undo(_ key: BillKey, payment: UUID) {
        if perform({
            try $0.ledger.undo(key, payment: payment)
            $0.usage.core.removeValue(forKey: payment)
        }), undoPayment?.1.id == payment {
            undoTask?.cancel()
            undoPayment = nil
        }
    }

    func reconcile(_ preview: Reconciliation, selection: [String: BillKey]) -> Reconciliation.Batch? {
        guard hasPro else { return nil }
        var batch: Reconciliation.Batch?
        let day = today
        let succeeded = perform { state in
            let applied = try preview.apply(selection, to: &state.ledger, today: day)
            for item in applied.payments { state.usage.core[item.payment] = day }
            batch = applied
        }
        return succeeded ? batch : nil
    }

    func undoReconciliation(_ batch: Reconciliation.Batch) -> Bool {
        perform { state in
            try Reconciliation.undo(batch, in: &state.ledger)
            for item in batch.payments { state.usage.core.removeValue(forKey: item.payment) }
        }
    }

    @discardableResult
    func change(_ action: (inout Ledger) throws -> Void, perks: Set<Perk> = []) -> Bool {
        let pro = hasPro
        return perform {
            for perk in perks {
                guard $0.usage.canUse(perk, pro: pro) else { throw LedgerIssue.limit }
                $0.usage.complete(perk, pro: pro, success: true)
            }
            try action(&$0.ledger)
        }
    }

    func canUse(_ perk: Perk) -> Bool { usage.canUse(perk, pro: hasPro) }

    func complete(_ perk: Perk) -> Bool {
        if hasPro { return true }
        guard canUse(perk) else { return false }
        do {
            try commit { $0.usage.complete(perk, pro: false, success: true) }
            return true
        } catch { notice = L.text("error.file"); return false }
    }

    func review() -> Bool {
        guard !Launch.testing, notice == nil, undoPayment == nil, !requestingPermission,
              usage.canReview(Launch.version) else { return false }
        do {
            try commit { $0.usage.requestedVersions.insert(Launch.version) }
            return true
        } catch { return false }
    }

    func restoreData(_ preview: BackupPreview, replacing: Bool) -> Bool {
        do {
            if replacing {
                let safety = file.deletingLastPathComponent().appendingPathComponent("pre-restore-\(UUID().uuidString).json")
                if loadFailed && FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.copyItem(at: file, to: safety)
                } else {
                    try DataFiles.json(ledger).write(to: safety, options: .atomic)
                }
            }
            let result: Ledger
            if replacing { result = preview.incoming }
            else {
                let current = try BackupPreview(current: ledger, incoming: preview.incoming)
                guard current.canMerge else { throw LedgerIssue.file }
                result = current.merged
            }
            try commit(allowRepair: replacing) { $0.ledger = result }
            loadFailed = false
            refresh()
            return true
        } catch {
            notice = L.text("error.file")
            return false
        }
    }

    func widgetSnapshot() -> WidgetSnapshot {
        let month = today.firstOfMonth
        let totals = Totals.byCurrency(ledger.between(month, month.adding(months: 1)))
        let next = ledger.nextOpen(on: today).first?.due
        return WidgetSnapshot(month: month, lines: totals.keys.sorted().map {
            .init(currency: $0, balance: totals[$0, default: .init()].balance)
        }, next: next)
    }

    func syncDocument() throws -> LedgerSync {
        guard !loadFailed else { throw LedgerIssue.file }
        return LedgerSync(ledger: ledger, revisions: state.syncRevisions ?? [:])
    }

    private var syncSafetyFile: URL { file.deletingLastPathComponent().appendingPathComponent("pre-nearby-sync.json") }

    var hasSyncRecovery: Bool { FileManager.default.fileExists(atPath: syncSafetyFile.path) }

    func previewBeforeSync() throws -> BackupPreview {
        try BackupPreview(current: ledger, incoming: DataFiles.read(syncSafetyFile))
    }

    func applySync(_ remote: LedgerSync, choice: LedgerSync.ConflictChoice, expectedConflicts: Int) throws {
        let local = try syncDocument()
        let preview = try local.merging(remote, conflicts: choice)
        guard preview.conflicts == expectedConflicts else { throw LedgerIssue.duplicate }
        if local.ledger != preview.document.ledger {
            try DataFiles.json(local.ledger).write(to: syncSafetyFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        try commit(trackSync: false) {
            $0.ledger = preview.document.ledger
            $0.syncRevisions = preview.document.revisions
            $0.syncDevice = syncDevice
        }
        refresh()
    }

    private func refreshWidget() {
        guard !Launch.testing, let url = WidgetSnapshot.url else { return }
        do {
            if hasPro && ledger.preferences.widget {
                let data = try JSONEncoder().encode(widgetSnapshot())
                try data.write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetSnapshot.kind)
        } catch { NSLog("BillRemind could not refresh its widget.") }
    }

    private func write(_ updated: LocalState) throws {
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
    }

    private func commit(allowRepair: Bool = false, trackSync: Bool = true, _ update: (inout LocalState) throws -> Void) throws {
        guard !loadFailed || allowRepair else { throw LedgerIssue.file }
        var updated = state
        try update(&updated)
        try updated.ledger.validate()
        if trackSync {
            let document = LedgerSync(ledger: state.ledger, revisions: state.syncRevisions ?? [:])
            let revised = document.updated(to: updated.ledger, by: syncDevice)
            updated.syncRevisions = revised.revisions.isEmpty ? nil : revised.revisions
            updated.syncDevice = syncDevice
        }
        try write(updated)
        state = updated
    }

    private func perform(_ update: (inout LocalState) throws -> Void) -> Bool {
        do {
            try commit(update)
            notice = nil
            refresh()
            return true
        } catch let issue as LedgerIssue {
            notice = L.text("error." + issue.rawValue)
        } catch {
            notice = L.text("error.file")
        }
        return false
    }

    nonisolated static func seed(today: BillDay, storeDemo: Bool) -> Ledger {
        let data: [(Category, Int64, Int, Bool)] = [
            (.power, 8260, -2, false), (.phone, 4900, 0, false), (.video, 1549, 1, true),
            (.fitness, 4999, 3, true), (.rent, 128000, -4, false)
        ]
        var ledger = Ledger()
        let reminderLeads: [Category: Int] = [.power: 3, .phone: 0, .rent: 7]
        for (category, amount, offset, subscription) in data {
            let date = today.adding(days: offset)
            let anchor = storeDemo && subscription ? BillDay(today.year, 1, date.day) : date
            let lead = storeDemo ? reminderLeads[category, default: 1] : 1
            let terms = Terms(name: category.title, amount: amount, currency: "USD", category: category,
                              subscription: subscription, reminders: [Reminder(days: lead)])
            var plan = Plan(terms: terms, schedule: Schedule(anchor: anchor))
            if storeDemo && category == .fitness {
                let rateChanges: [(index: Int, amount: Int64)] = [(4, 5799), (7, 6599), (10, amount)]
                for change in rateChanges {
                    var revised = terms
                    revised.amount = change.amount
                    plan.revisions.append(Revision(from: change.index, terms: revised))
                }
            }
            ledger.plans.append(plan)
            if category == .rent {
                _ = try? ledger.pay(BillKey(plan: plan.id, index: 0), amount: nil, on: date)
            }
        }
        if storeDemo {
            let extraSubscriptions: [(Category, Int64, Schedule, Int)] = [
                (.music, 2399, Schedule(anchor: BillDay(today.year, 2, 11), cycle: .months, interval: 2), 1),
                (.cloud, 2699, Schedule(anchor: BillDay(today.year, 3, 7), cycle: .quarterly), 3)
            ]
            for (category, amount, schedule, lead) in extraSubscriptions {
                let terms = Terms(name: category.title, amount: amount, currency: "USD", category: category,
                                  subscription: true, reminders: [Reminder(days: lead)])
                ledger.plans.append(Plan(terms: terms, schedule: schedule))
            }
            let start = BillDay(today.year, 1, 1)
            for bill in ledger.between(start, today.firstOfMonth) where bill.terms.subscription {
                _ = try? ledger.pay(bill.key, amount: nil, on: bill.due)
            }
        }
        return ledger
    }
}
