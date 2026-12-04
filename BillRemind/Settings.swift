import SwiftUI
import UniformTypeIdentifiers
import UIKit
import UserNotifications

@MainActor struct SettingsView: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var template: () -> Void
    var notifications: () -> Void
    var statement: () -> Void
    var categories: () -> Void
    var nearby: () -> Void
    var reconciliation: () -> Void
    @Binding var temporaryTheme: String?
    @State private var importOpen = false
    @State private var exportOpen = false
    @State private var exportDocument: ExportFile?
    @State private var csv = false
    @State private var backup: BackupPreview?
    @State private var replaceConfirmed = false
    @State private var panel: Panel?
    private enum Panel { case theme, widget }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text(L.text("settings.title")).font(.largeTitle.bold()).accessibilityIdentifier("settings.title")
                    .accessibilityAddTraits(.isHeader)
                if let panel {
                    switch panel {
                    case .theme: themePanel
                    case .widget: widgetPanel
                    }
                } else if let backup {
                    backupPanel(backup)
                } else {
                    actions
                }
            }
            .padding(19)
        }
        .fileImporter(isPresented: $importOpen, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                let incoming = try DataFiles.read(url)
                backup = try BackupPreview(current: store.ledger, incoming: incoming)
                replaceConfirmed = false
            } catch let issue as LedgerIssue { store.notice = L.text("error." + issue.rawValue) }
            catch { store.notice = L.text("error.file") }
        }
        .fileExporter(isPresented: $exportOpen, document: exportDocument,
                      contentType: csv ? .commaSeparatedText : .json,
                      defaultFilename: csv ? "BillRemind.csv" : "BillRemind.json") { result in
            if case .success = result {
                if csv { _ = store.complete(.csv) }
                if store.notice == nil { store.notice = L.text("files.saved") }
            } else {
                store.notice = L.text("error.file")
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            ActionRow(title: L.text("notifications.title"), icon: "bell", id: "settings.notifications", action: notifications)
            ActionRow(title: L.text("reconcile.title"), icon: "list.bullet.clipboard", id: "settings.reconcile", action: reconciliation)
            HStack {
                Label(L.text("settings.currency"), systemImage: "banknote")
                Spacer(minLength: 4)
                CurrencyPicker(code: Binding(get: { store.ledger.preferences.currency }, set: { code in
                    store.change { $0.preferences.currency = code }
                }), id: "settings.currency")
            }.padding(.horizontal, 13).modifier(Card())
            Toggle(isOn: Binding(get: { store.ledger.preferences.lock == true }, set: { value in
                Task { @MainActor in
                    guard !value || AppLock.available else { store.notice = L.text("lock.unavailable"); return }
                    if await AppLock.authenticate() { _ = store.change { $0.preferences.lock = value ? true : nil } }
                }
            })) {
                Label(L.text("lock.setting"), systemImage: "faceid")
            }
            .padding(.horizontal, 13).frame(minHeight: 44).modifier(Card())
            .accessibilityIdentifier("settings.lock")
            ActionRow(title: L.text("templates.title"), icon: "square.and.arrow.down", id: "settings.templates", action: template)
            ActionRow(title: L.text("files.backup"), icon: "doc.badge.arrow.up", id: "settings.backup") { export(csv: false) }
            ActionRow(title: L.text("files.restore"), icon: "arrow.counterclockwise", id: "settings.restore") { importOpen = true }
            ActionRow(title: L.text("statement.title"), icon: "list.bullet.rectangle", id: "settings.statement", action: statement)
            ActionRow(title: L.text("sync.title"), icon: "arrow.left.arrow.right", id: "settings.nearby", action: nearby)
            if store.hasSyncRecovery {
                ActionRow(title: L.text("sync.recovery"), icon: "clock.arrow.circlepath", id: "settings.syncRecovery") {
                    do { backup = try store.previewBeforeSync(); replaceConfirmed = false }
                    catch { store.notice = L.text("error.file") }
                }
            }
            ActionRow(title: L.text("category.manage"), icon: "tag", id: "settings.categories", action: categories)
            ActionRow(title: L.text("perk.csv"), icon: "tablecells", id: "settings.csv") { export(csv: true) }
            ActionRow(title: L.text("perk.widget"), icon: "square.grid.2x2", id: "settings.widget") {
                guard store.canUse(.widget) else { paywall(); return }
                if store.complete(.widget) { panel = .widget }
            }
            ActionRow(title: L.text("perk.theme"), icon: "paintpalette", id: "settings.theme") {
                guard store.canUse(.theme) else { paywall(); return }
                panel = .theme
            }
            if !Launch.freePeriod {
                ActionRow(title: L.text(store.hasPro ? "purchase.active" : "purchase.title"),
                          icon: "sparkle", id: "settings.pro", action: paywall)
            }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            let feedbackAddress: URLComponents? = {
                var components = URLComponents(string: "mailto:2522855586@qq.com")
                components?.queryItems = [URLQueryItem(name: "subject", value: "Bill Reminder \(version) Feedback")]
                return components
            }()
            if let feedbackAddress, let feedbackURL = feedbackAddress.url {
                let email = feedbackAddress.path
                Link(destination: feedbackURL) {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope")
                            .frame(width: 36, height: 36)
                            .background(Palette.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L.text("settings.feedback")).font(.subheadline.weight(.semibold))
                            Text(email).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.feedback")
                .modifier(Card())
            }
        }
    }

    private var themePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScreenHeader(title: L.text("perk.theme"), id: "theme") {
                temporaryTheme = nil
                panel = nil
            }
            ForEach(["system", "sand", "ocean"], id: \.self) { choice in
                ActionRow(title: L.text("theme." + choice), icon: "paintpalette", id: "theme." + choice) {
                    if store.hasPro {
                        store.change { $0.preferences.theme = choice }
                    } else if choice != (temporaryTheme ?? store.ledger.preferences.theme)
                                && (temporaryTheme != nil || store.complete(.theme)) {
                        temporaryTheme = choice
                    }
                }
            }
        }
    }

    private var widgetPanel: some View {
        let snapshot = store.widgetSnapshot()
        return VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: L.text("perk.widget"), id: "widget", close: { panel = nil })
            VStack(alignment: .leading, spacing: 6) {
                Text(snapshot.month.monthLabel).font(.headline)
                ForEach(snapshot.lines) { line in
                    Text(L.format("report.currencyTotal", line.currency, Money.display(line.balance, line.currency)))
                }
                if let next = snapshot.next { Text(L.format("widget.next", next.label)) }
                if snapshot.lines.isEmpty && snapshot.next == nil { Text(L.text("report.none")) }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
            if store.hasPro {
                Toggle(L.text("widget.enable"), isOn: Binding(get: { store.ledger.preferences.widget }, set: { value in
                    store.change { $0.preferences.widget = value }
                })).accessibilityIdentifier("widget.enable")
                Text(L.text("widget.instructions")).foregroundStyle(.secondary)
            } else {
                PrimaryButton(title: L.text("purchase.title"), icon: "lock.open", id: "widget.unlock", action: paywall)
            }
        }
    }

    private func backupPanel(_ preview: BackupPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: L.text("files.preview"), id: "files.preview", close: { backup = nil })
            Text(L.format("files.summary", preview.added, preview.duplicate, preview.conflict))
            Text(L.text("files.conflicts")).font(.footnote).foregroundStyle(.secondary)
            if preview.canMerge {
                PrimaryButton(title: L.text("files.merge"), icon: "arrow.triangle.merge", id: "files.merge") {
                    if store.restoreData(preview, replacing: false) { backup = nil }
                }
            } else { Text(L.text("files.mergeUnavailable")).font(.footnote).foregroundStyle(.secondary) }
            if replaceConfirmed {
                Text(L.text("files.replaceConfirm")).font(.subheadline)
                PrimaryButton(title: L.text("files.replace"), icon: "arrow.counterclockwise", id: "files.replaceConfirm") {
                    if store.restoreData(preview, replacing: true) { backup = nil }
                }
            } else {
                ActionRow(title: L.text("files.replace"), icon: "arrow.counterclockwise", id: "files.replace") {
                    replaceConfirmed = true
                }
            }
        }
    }

    private func export(csv: Bool) {
        if csv && !store.canUse(.csv) { paywall(); return }
        do {
            let data = csv ? DataFiles.csv(store.ledger, today: store.today) : try DataFiles.json(store.ledger)
            self.csv = csv
            exportDocument = ExportFile(data: data)
            exportOpen = true
        } catch { store.notice = L.text("error.file") }
    }
}

@MainActor struct NotificationView: View {
    @EnvironmentObject private var store: BillStore
    @Environment(\.openURL) private var openURL
    var close: () -> Void

    var body: some View {
        let now = Launch.seeded || Launch.storeDemo ? store.today.localDate : Date()
        let timeline = ReminderPlan.timeline(store.ledger, now: now)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ScreenHeader(title: L.text("notifications.title"), id: "notifications", close: close)
                StatusPill(title: L.text(allowed ? "notifications.on" : "notifications.off"),
                           color: allowed ? Palette.green : Palette.coral)
                    .accessibilityIdentifier("notifications.status")
                ActionRow(title: L.text("notifications.system"), icon: "gearshape", id: "notifications.system") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                Text(L.text("notifications.upcoming")).font(.headline)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("notifications.upcoming")
                if timeline.isEmpty {
                    Text(L.text("notifications.empty")).font(.subheadline).foregroundStyle(.secondary)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
                }
                ForEach(timeline) { entry in
                    reminderRow(entry)
                }
                if let through = store.scheduledThrough {
                    Text(L.format("notifications.through", through.label)).font(.subheadline)
                }
                if store.unscheduled > 0 {
                    Text(L.format("notifications.remaining", store.unscheduled)).font(.subheadline)
                }
                Text(L.text("notifications.help")).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(19)
        }
    }

    private func reminderRow(_ entry: ReminderTimelineEntry) -> some View {
        let bill = entry.bill
        return HStack(alignment: .top, spacing: 10) {
            CategoryTile(category: bill.terms.category)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text(store.ledger.planName(for: bill) ?? bill.terms.name)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Money.display(bill.terms.amount, bill.terms.currency))
                        .font(.subheadline.monospacedDigit()).gridColumnAlignment(.trailing)
                }
                ForEach(Array(entry.slots.enumerated()), id: \.offset) { _, slot in
                    let day = BillDay(slot.fire)
                    let lead = day.distance(to: slot.due)
                    GridRow {
                        Text(day.label)
                        Text(lead == 0 ? L.text("notifications.onDueDay") : L.format("notifications.leadDays", lead))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notifications.bill." + entry.id)
    }

    private var allowed: Bool { [.authorized, .provisional, .ephemeral].contains(store.status) }
}

@MainActor struct Paywall: View {
    @EnvironmentObject private var store: BillStore
    var close: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    IconButton(icon: "xmark", title: L.text("action.close"), id: "paywall.close", action: close)
                    Spacer()
                }
                Image("hero").resizable().scaledToFit().frame(height: 114).accessibilityHidden(true)
                Text(L.text("purchase.title")).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    .accessibilityIdentifier("paywall.title").accessibilityAddTraits(.isHeader)
                Text(L.text("purchase.free")).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                let perks = ["purchase.unlimited", "purchase.forecast", "purchase.reports", "purchase.tools", "purchase.reminders", "purchase.billTools", "perk.theme"]
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(perks, id: \.self) { perk in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark").font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.green).frame(width: 24, height: 24)
                                .background(Palette.green.opacity(0.12), in: Circle()).accessibilityHidden(true)
                            Text(L.text(perk)).font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        if perk != perks.last { Divider() }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 6).modifier(Card())
                if store.hasPro {
                    StatusPill(title: L.text("purchase.active"), color: Palette.green)
                } else {
                    PrimaryButton(title: buttonTitle, icon: "checkmark", id: "paywall.buy") {
                        Task { if await store.purchase() { close() } }
                    }.disabled(store.purchasing)
                }
                Text(L.text("purchase.noAds")).font(.footnote).foregroundStyle(.secondary)
                Button {
                    Task { if await store.restore() { close() } }
                } label: {
                    Text(L.text("purchase.restore")).frame(minHeight: 44).padding(.horizontal, 12).contentShape(Rectangle())
                }
                .accessibilityIdentifier("paywall.restore").disabled(store.purchasing)
            }
            .padding(.horizontal, 1).padding(.bottom, 10)
        }
    }

    private var buttonTitle: String {
        if store.purchasing { return L.text("purchase.working") }
        if let price = store.product?.displayPrice { return L.format("purchase.price", price) }
        if Launch.testing { return L.format("purchase.price", "US$2.99") }
        return L.text("purchase.fetch")
    }
}
