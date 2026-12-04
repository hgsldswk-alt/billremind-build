import Charts
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

@MainActor struct SubscriptionView: View {
    @EnvironmentObject private var store: BillStore
    var paywall: () -> Void
    var detail: (BillKey) -> Void
    @State private var category: Category?
    @State private var customCategory: UUID?
    @State private var activeReport: Perk?
    @State private var yearOffset = 0
    @State private var share: SharePayload?

    private var month: BillDay { store.today.firstOfMonth }
    private var current: [Occurrence] {
        store.ledger.between(month, month.adding(months: 1)).filter { $0.terms.subscription && !$0.skipped }
    }

    var body: some View {
        if let activeReport {
            reports(activeReport)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text(L.text("subscriptions.title")).font(.largeTitle.bold())
                        .accessibilityIdentifier("subscriptions.title").accessibilityAddTraits(.isHeader)
                    HeroCard(title: L.text("subscriptions.total"), totals: Totals.byCurrency(current),
                             preferredCode: store.ledger.preferences.currency)
                    if !current.isEmpty {
                        PrimaryButton(title: L.text("share.monthly"), icon: "square.and.arrow.up", id: "subscriptions.share") {
                            let totals = Totals.byCurrency(current)
                            share = .subscriptions(month: month, totals: totals, counts: Dictionary(grouping: current) {
                                $0.terms.currency
                            }.mapValues(\.count))
                        }
                    }
                    HStack {
                        Text(L.text("subscriptions.next")).font(.headline)
                        Spacer(minLength: 5)
                        Menu {
                            Button(L.text("action.all")) { category = nil; customCategory = nil }.accessibilityIdentifier("subscriptions.all")
                            ForEach(Category.allCases) { item in
                                Button(item.title) { category = item; customCategory = nil }.accessibilityIdentifier("subscriptions.filter." + item.id)
                            }
                            ForEach(store.ledger.customCategories ?? []) { item in
                                Button(item.name) { category = nil; customCategory = item.id }
                            }
                        } label: {
                            Label(filterName, systemImage: "line.3.horizontal.decrease")
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }.accessibilityIdentifier("subscriptions.filter")
                    }
                    renewals
                    ActionRow(title: L.text("perk.annual"), icon: "chart.bar.xaxis", id: "subscriptions.annual") { report(.annual) }
                    ActionRow(title: L.text("perk.categories"), icon: "chart.pie", id: "subscriptions.categories") { report(.categories) }
                    nextMonth
                }
                .padding(19)
            }
            .sheet(item: $share) { card in ShareCardScreen(payload: card) { share = nil } }
        }
    }

    private var filterName: String {
        store.ledger.customCategories?.first { $0.id == customCategory }?.name ?? category?.title ?? L.text("action.all")
    }

    private var renewals: some View {
        let next = store.ledger.nextOpen(on: store.today, subscriptionsOnly: true).filter {
            if let customCategory { return $0.terms.customCategory == customCategory }
            if let category { return $0.terms.customCategory == nil && $0.terms.category == category }
            return true
        }
        return Group {
            if next.isEmpty {
                EmptyIllustration(title: L.text("subscriptions.empty"), message: L.text("subscriptions.emptyHint"))
            }
            ForEach(next) { bill in
                Button { detail(bill.key) } label: {
                    HStack(spacing: 10) {
                        CategoryTile(category: bill.terms.category)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.ledger.planName(for: bill) ?? bill.terms.name).font(.subheadline.weight(.semibold))
                            Text(bill.due.label).font(.caption).foregroundStyle(.secondary)
                            if store.ledger.tools(for: bill.key.plan).priceAlerts == true,
                               let change = store.ledger.renewalIncrease(for: bill) {
                                Text(L.format("price.change", Money.display(change.previous, bill.terms.currency),
                                              Money.display(bill.terms.amount, bill.terms.currency)))
                                    .font(.caption).foregroundStyle(Palette.coral)
                            }
                        }
                        Spacer(minLength: 6)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(Money.display(bill.terms.amount, bill.terms.currency)).font(.subheadline.monospacedDigit())
                            Text(bill.terms.currency).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .padding(10).contentShape(Rectangle())
                }.buttonStyle(.plain).modifier(Card()).accessibilityIdentifier("subscription.detail." + bill.id)
            }
        }
    }

    private var nextMonth: some View {
        let start = month.adding(months: 1)
        let totals = Totals.byCurrency(store.ledger.between(start, start.adding(months: 1)))
        return VStack(alignment: .leading, spacing: 8) {
            Text(L.text("subscriptions.forecast")).font(.headline)
            if totals.isEmpty { Text(L.text("report.none")).foregroundStyle(.secondary) }
            ForEach(totals.keys.sorted(), id: \.self) { code in
                Text(L.format("report.currencyTotal", code, Money.display(totals[code, default: .init()].due, code)))
                    .font(.subheadline.monospacedDigit())
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
    }

    private func report(_ perk: Perk) {
        guard store.canUse(perk) else { paywall(); return }
        if store.complete(perk) {
            yearOffset = 0
            activeReport = perk
        }
    }

    private func reports(_ perk: Perk) -> some View {
        let year = store.today.year + yearOffset
        let start = BillDay(year, perk == .annual ? 1 : month.month, 1)
        let finish = start.adding(months: perk == .annual ? 12 : 1)
        let bills = store.ledger.between(start, finish).filter { !$0.skipped && (perk != .annual || $0.terms.subscription) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                ScreenHeader(title: perk.title, id: "report") { activeReport = nil }
                if perk == .annual {
                    HStack {
                        IconButton(icon: "chevron.left", title: L.text("report.previous"), id: "report.previous") {
                            yearOffset = max(-100, yearOffset - 1)
                        }
                        Text(String(year)).font(.headline)
                        IconButton(icon: "chevron.right", title: L.text("report.next"), id: "report.next") {
                            yearOffset = min(100, yearOffset + 1)
                        }
                    }
                    Text(L.text("report.forecast")).font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text(month.monthLabel).font(.headline)
                }
                let groups = Dictionary(grouping: bills, by: { $0.terms.currency })
                if groups.isEmpty { Text(L.text("report.none")).foregroundStyle(.secondary) }
                ForEach(groups.keys.sorted(), id: \.self) { code in
                    currencyReport(code, bills: groups[code] ?? [], annual: perk == .annual)
                }
            }
            .padding(19)
        }
    }

    private func currencyReport(_ code: String, bills: [Occurrence], annual: Bool) -> some View {
        let total = bills.reduce(Int64(0)) { $0 + $1.terms.amount }
        let totalLabel = L.format("report.currencyTotal", code, Money.display(total, code))
        let categories = Dictionary(grouping: bills.filter { $0.terms.customCategory == nil }, by: { $0.terms.category }).mapValues {
            $0.reduce(Int64(0)) { $0 + $1.terms.amount }
        }
        let custom = bills.reduce(into: [UUID: Int64]()) { totals, bill in
            if let id = bill.terms.customCategory { totals[id, default: 0] += bill.terms.amount }
        }
        return VStack(alignment: .leading, spacing: 15) {
            if annual {
                let months = Dictionary(grouping: bills, by: { $0.due.month }).mapValues {
                    $0.reduce(Int64(0)) { $0 + $1.terms.amount }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(totalLabel).font(.headline.monospacedDigit())
                    Chart(1...12, id: \.self) { month in
                        BarMark(x: .value(L.text("report.month"), String(month)),
                                y: .value(code, Double(months[month, default: 0]) / pow(10.0, Double(Money.scale(code)))))
                            .foregroundStyle(Palette.green)
                    }
                    .frame(height: 244)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
            }
            VStack(alignment: .leading, spacing: 10) {
                if annual {
                    Text(L.text("report.categoryTotals")).font(.headline).accessibilityAddTraits(.isHeader)
                } else {
                    Text(totalLabel).font(.headline.monospacedDigit())
                }
                ForEach(Category.allCases.filter { categories[$0] != nil }) { category in
                    HStack {
                        CategoryTile(category: category)
                        Text(category.title).accessibilityIdentifier("report.category." + category.id)
                        Spacer(minLength: 6)
                        Text(Money.display(categories[category, default: 0], code)).monospacedDigit()
                    }
                }
                ForEach((store.ledger.customCategories ?? []).filter { custom[$0.id] != nil }) { category in
                    HStack {
                        CategoryTile(category: .other)
                        Text(category.name)
                        Spacer(minLength: 6)
                        Text(Money.display(custom[category.id, default: 0], code)).monospacedDigit()
                    }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
        }
    }
}

enum SharePayload: Identifiable {
    case subscriptions(month: BillDay, totals: [String: Totals], counts: [String: Int])
    case milestone

    var id: String {
        switch self {
        case .subscriptions(let month, _, _): return month.iso
        case .milestone: return "milestone"
        }
    }
    var codes: [String] {
        if case .subscriptions(_, let totals, _) = self { return totals.keys.sorted() }
        return []
    }
    var title: String {
        switch self {
        case .subscriptions: return L.text("share.title")
        case .milestone: return L.text("share.milestoneTitle")
        }
    }
}

@MainActor struct ShareCardScreen: View {
    var payload: SharePayload
    var close: () -> Void
    @State private var code = ""
    @State private var showCount = true
    @State private var image: UIImage?

    private var selectedCode: String { code.isEmpty ? payload.codes.first ?? "" : code }
    private let hashtags = "#订阅清理 #SubscriptionCheck #サブスク見直し"

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ScreenHeader(title: L.text("share.preview"), id: "share", close: close)
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 390)
                        .accessibilityLabel(payload.title).accessibilityIdentifier("share.preview")
                }
                if payload.codes.count > 1 {
                    Picker(L.text("editor.currency"), selection: Binding(get: { selectedCode }, set: { code = $0 })) {
                        ForEach(payload.codes, id: \.self) { code in
                            Text(code).tag(code).accessibilityIdentifier("share.currency." + code)
                        }
                    }.accessibilityIdentifier("share.currency")
                }
                if !payload.codes.isEmpty {
                    Toggle(L.text("share.count"), isOn: $showCount).accessibilityIdentifier("share.count")
                }
                if Launch.storeURL == nil {
                    Text(L.text("share.linkPending")).font(.caption).foregroundStyle(.secondary)
                }
                if let image {
                    let preview = Image(uiImage: image)
                    ShareLink(item: preview, message: Text(hashtags), preview: SharePreview(payload.title, image: preview)) {
                        Label(L.text("action.share"), systemImage: "square.and.arrow.up")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(.white).background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("share.send")
                }
                Button {
                    UIPasteboard.general.string = hashtags
                } label: {
                    Text(L.text("share.copyTags")).frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("share.copyTags")
            }
            .padding(19)
        }
        .onAppear(perform: render)
        .onChange(of: selectedCode) { _, _ in render() }
        .onChange(of: showCount) { _, _ in render() }
    }

    @MainActor private func render() {
        let art = ShareArtwork(payload: payload, code: selectedCode, count: showCount,
                               qr: Self.qrImage(Launch.storeURL), hashtags: hashtags)
        let renderer = ImageRenderer(content: art.environment(\.colorScheme, .light))
        renderer.scale = 3
        image = renderer.uiImage
    }

    static func qrImage(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
}

private struct ShareArtwork: View {
    var payload: SharePayload
    var code: String
    var count: Bool
    var qr: UIImage?
    var hashtags: String

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(L.text("app.title")).font(.system(size: 13, weight: .semibold))
                Spacer()
                if case .subscriptions(let month, _, _) = payload {
                    Text(month.monthLabel).font(.system(size: 13, weight: .semibold))
                }
            }
            Text(payload.title).font(.system(size: 25, weight: .bold)).fixedSize(horizontal: false, vertical: true)
            if case .subscriptions(_, let totals, let counts) = payload {
                Text(Money.display(totals[code, default: .init()].due, code))
                    .font(.system(size: 45, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.48)
                Text(code).font(.system(size: 14, weight: .semibold))
                if count { Text(L.format("share.items", counts[code, default: 0])).font(.system(size: 13)) }
            }
            Image("hero").resizable().scaledToFit().frame(height: 128)
                .frame(maxWidth: .infinity).accessibilityHidden(true)
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                Text(hashtags).font(.system(size: 10, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let qr {
                    Image(uiImage: qr).interpolation(.none).resizable()
                        .frame(width: 63, height: 63).padding(8).background(.white)
                }
            }
        }
        .padding(20)
        .frame(width: 336, height: 456)
        .foregroundStyle(Palette.evergreen)
        .background(Color(red: 0.99, green: 0.98, blue: 0.94), in: RoundedRectangle(cornerRadius: 22))
        .frame(width: 360, height: 480)
        .background(LinearGradient(colors: [Palette.green, Palette.gold], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
