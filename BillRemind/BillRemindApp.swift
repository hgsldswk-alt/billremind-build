import SwiftUI
import StoreKit
import UIKit

@main @MainActor struct BillRemindApp: App {
    @UIApplicationDelegateAdaptor(BillAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { RootView(store: delegate.store) }
    }
}

@MainActor final class BillAppDelegate: NSObject, UIApplicationDelegate {
    let store = BillStore()
}

enum MainTab: String, CaseIterable {
    case bills, subscriptions, settings
    var symbol: String {
        switch self {
        case .bills: return "list.bullet.rectangle"
        case .subscriptions: return "arrow.clockwise"
        case .settings: return "gearshape"
        }
    }
}

enum Screen: Equatable {
    case add, detail(BillKey), older, template, notifications, income(BillDay), statement, categories, nearby, forecast, reconciliation
}

@MainActor struct RootView: View {
    @ObservedObject var store: BillStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.requestReview) private var requestReview
    @State private var tab: MainTab = .bills
    @State private var screen: Screen?
    @State private var paywall = false
    @State private var temporaryTheme: String?
    @State private var monthOffset = 0
    @State private var homeModal = false
    @State private var locked = true
    @State private var unlockTried = false

    private var showingPaywall: Bool { paywall || store.startupPaywall }
    private var lockOn: Bool { store.ledger.preferences.lock == true }
    private var theme: String { temporaryTheme ?? store.ledger.preferences.theme }
    private var idle: Bool {
        phase == .active && screen == nil && tab == .bills && !showingPaywall
            && store.notice == nil && store.undoPayment == nil && !store.hasPendingPermission && !homeModal
    }

    private func unlock() {
        unlockTried = true
        Task {
            if await AppLock.authenticate() { locked = false }
        }
    }

    var body: some View {
        ZStack {
            Palette.background(scheme, theme: theme).ignoresSafeArea()
            if screen == nil {
                main.allowsHitTesting(!showingPaywall)
            }
            if let screen {
                route(screen).allowsHitTesting(!showingPaywall)
            }
            if showingPaywall {
                Paywall(close: closePaywall)
                    .accessibilityAddTraits(.isModal)
                    .padding(.horizontal, 19)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.background(scheme, theme: theme).ignoresSafeArea())
                    .zIndex(1)
            }
            if lockOn && locked {
                LockScreen(unlock: unlock)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.background(scheme, theme: theme).ignoresSafeArea())
                    .zIndex(2)
            }
        }
        .environmentObject(store)
        .task(id: lockOn && locked && !unlockTried && phase == .active) {
            if lockOn && locked && !unlockTried && phase == .active { unlock() }
        }
        .tint(Palette.green)
        .task { await store.start() }
        .task(id: idle && store.usage.canReview(Launch.version)) {
            guard idle, store.usage.canReview(Launch.version) else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled && idle && store.review() { requestReview() }
        }
        .onChange(of: phase, initial: true) { _, state in
            if state == .background { locked = true; unlockTried = false }
            if state == .active { store.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            store.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            store.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            store.refresh()
        }
        .onChange(of: store.opened, initial: true) { _, key in
            guard let key else { return }
            store.opened = nil
            tab = .bills
            if store.ledger.occurrence(key) != nil { screen = .detail(key) }
            else { screen = nil }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let notice = store.notice {
                HStack(spacing: 10) {
                    Text(notice).font(.subheadline).accessibilityIdentifier("notice.message")
                    Spacer()
                    IconButton(icon: "xmark", title: L.text("action.close"), id: "notice.close") { store.notice = nil }
                }
                .padding(.horizontal, 14)
                .background(.regularMaterial)
            } else if let (key, payment) = store.undoPayment, tab == .bills, !showingPaywall {
                HStack {
                    Text(L.text("bill.recorded")).font(.subheadline)
                    Spacer()
                    Button { store.undo(key, payment: payment.id) } label: {
                        Text(L.text("action.undo")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("payment.undo")
                }
                .padding(.horizontal, 16)
                .background(.regularMaterial)
            }
        }
    }

    private var main: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .bills:
                    HomeView(monthOffset: $monthOffset, modal: $homeModal, add: { screen = .add },
                             detail: { screen = .detail($0) }, older: { screen = .older }, income: { screen = .income($0) },
                             forecast: { screen = .forecast })
                case .subscriptions:
                    SubscriptionView(paywall: openPaywall, detail: { screen = .detail($0) })
                case .settings:
                    SettingsView(paywall: openPaywall, template: { screen = .template },
                                 notifications: { screen = .notifications }, statement: { screen = .statement },
                                 categories: { screen = .categories }, nearby: { screen = .nearby },
                                 reconciliation: { screen = .reconciliation }, temporaryTheme: $temporaryTheme)
                }
            }
            Divider()
            HStack(spacing: 0) {
                ForEach(MainTab.allCases, id: \.self) { item in
                    Button {
                        tab = item
                        temporaryTheme = nil
                        store.notice = nil
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.symbol).font(.system(size: 19, weight: .medium))
                            Text(L.text("tab." + item.rawValue)).font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(item == tab ? Palette.green : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tab." + item.rawValue)
                    .accessibilityAddTraits(item == tab ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
            .background(Palette.surface(scheme))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("main.tabs")
        }
    }

    @ViewBuilder private func route(_ route: Screen) -> some View {
        switch route {
        case .add:
            BillEditor(bill: nil, paywall: openPaywall) {
                if $0 { monthOffset = 0 }
                closeScreen()
            }
        case .detail(let key):
            BillDetail(key: key, paywall: openPaywall, close: closeScreen)
        case .older:
            OlderBills(close: closeScreen, detail: { screen = .detail($0) })
        case .template:
            TemplateView(paywall: openPaywall, close: closeScreen)
        case .notifications:
            NotificationView(close: closeScreen)
        case .income(let month):
            IncomeView(month: month, close: closeScreen)
        case .statement:
            StatementView(paywall: openPaywall, close: closeScreen)
        case .forecast:
            CashForecastView(paywall: openPaywall, close: closeScreen)
        case .reconciliation:
            ReconciliationView(paywall: openPaywall, close: closeScreen)
        case .categories:
            CategoryManager(paywall: openPaywall, close: closeScreen)
        case .nearby:
            ScrollView { NearbySyncView(close: closeScreen).padding(19) }
        }
    }

    private func openPaywall() {
        guard !Launch.freePeriod else { return }
        store.notice = nil
        paywall = true
    }

    private func closePaywall() {
        paywall = false
        store.startupPaywall = false
        store.notice = nil
    }

    private func closeScreen() {
        store.notice = nil
        screen = nil
    }
}
