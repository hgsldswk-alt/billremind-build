import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum BillToolPanel: String { case payment, cancellation, negotiation, price }

@MainActor struct PaymentFields: View {
    @EnvironmentObject private var store: BillStore
    @Binding var address: String
    @Binding var account: String

    var body: some View {
        TextField(L.text("payment.url"), text: $address)
            .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            .textFieldStyle(.roundedBorder).accessibilityIdentifier("payment.url")
        HStack {
            TextField(L.text("account.name"), text: $account)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("payment.account")
            let accounts = Set(store.ledger.plans.compactMap { $0.billTools?.account }).sorted()
            if !accounts.isEmpty {
                Menu {
                    ForEach(accounts, id: \.self) { value in Button(value) { account = value } }
                } label: {
                    Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel(L.text("account.name"))
            }
        }
    }
}

struct PaymentSiteRow: View {
    @Environment(\.openURL) private var openURL
    let title: String
    let url: URL
    let id: String

    var body: some View {
        ActionRow(title: title, icon: "arrow.up.right.square", id: id) { openURL(url) }
    }
}

@MainActor struct BillPhotosView: View {
    @EnvironmentObject private var store: BillStore
    let bill: Occurrence
    @State private var item: PhotosPickerItem?
    @State private var preview: BillPhoto?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if (bill.photos?.count ?? 0) < 3 {
                PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
                    Label(L.text(loading ? "photo.loading" : "photo.add"), systemImage: "photo.badge.plus")
                        .padding(.horizontal, 13).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).modifier(Card()).disabled(loading).accessibilityIdentifier("detail.addPhoto")
            }
            if let photos = bill.photos, !photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(photos) { photo in
                            if let image = UIImage(data: photo.jpeg) {
                                Button { preview = photo } label: {
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: 82, height: 68).clipShape(RoundedRectangle(cornerRadius: 11))
                                }
                                .buttonStyle(.plain).accessibilityLabel(L.text("photo.preview"))
                            }
                        }
                    }
                }
            }
        }
        .onChange(of: item) { _, value in
            guard let value else { return }
            loading = true
            Task {
                defer { item = nil; loading = false }
                do {
                    guard let data = try await value.loadTransferable(type: Data.self),
                          let jpeg = await Task.detached(priority: .userInitiated, operation: { Self.downsample(data) }).value else {
                        store.notice = L.text("photo.failed"); return
                    }
                    _ = store.change { try $0.addPhoto(BillPhoto(jpeg: jpeg), to: bill.key) }
                } catch { store.notice = L.text("photo.failed") }
            }
        }
        .sheet(item: $preview) { photo in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ScreenHeader(title: L.text("photo.preview"), id: "photo", close: { preview = nil })
                    if let image = UIImage(data: photo.jpeg) { Image(uiImage: image).resizable().scaledToFit() }
                    ActionRow(title: L.text("action.remove"), icon: "trash", id: "photo.remove") {
                        if store.change({ try $0.removePhoto(photo.id, from: bill.key) }) { preview = nil }
                    }
                }.padding(19)
            }
        }
    }

    nonisolated private static func downsample(_ data: Data) -> Data? {
        guard data.count <= 60_000_000,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        for size in [1800, 1200, 850] {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
            if CGImageDestinationFinalize(destination), output.length <= BillPhoto.maximumBytes { return output as Data }
        }
        return nil
    }
}

@MainActor struct BillToolView: View {
    @EnvironmentObject private var store: BillStore
    let panel: BillToolPanel
    let bill: Occurrence
    let paywall: () -> Void
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                ScreenHeader(title: L.text(title), id: "billTool", close: close)
                switch panel {
                case .payment: PaymentToolForm(id: bill.key.plan, close: close)
                case .cancellation: CancellationForm(bill: bill, paywall: paywall)
                case .negotiation: NegotiationForm(bill: bill, paywall: paywall)
                case .price: PriceAlertForm(bill: bill, paywall: paywall)
                }
            }.padding(19)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var title: String {
        switch panel {
        case .payment: return "payment.details"
        case .cancellation: return "cancel.title"
        case .negotiation: return "negotiation.title"
        case .price: return "price.title"
        }
    }
}

@MainActor private struct PaymentToolForm: View {
    @EnvironmentObject private var store: BillStore
    let id: UUID
    let close: () -> Void
    @State private var address = ""
    @State private var account = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            PaymentFields(address: $address, account: $account)
            Text(L.text("payment.hint")).font(.footnote).foregroundStyle(.secondary)
            PrimaryButton(title: L.text("editor.save"), icon: "checkmark", id: "payment.save") {
                let url = BillTools.optionalText(address)
                let label = BillTools.optionalText(account)
                guard BillTools(paymentAddress: url, account: label).valid else { store.notice = L.text("payment.invalid"); return }
                if store.change({ try $0.editTools(id) { $0.paymentAddress = url; $0.account = label } }) { close() }
            }
        }
        .onAppear {
            let tools = store.ledger.tools(for: id)
            address = tools.paymentAddress ?? ""; account = tools.account ?? ""
        }
    }
}

@MainActor private struct CancellationForm: View {
    @EnvironmentObject private var store: BillStore
    let bill: Occurrence
    let paywall: () -> Void
    @State private var address = ""
    @State private var steps = ""
    @State private var enabled = false
    @State private var deadline = Date()

    private var tools: BillTools { store.ledger.tools(for: bill.key.plan) }
    private var hasSaved: Bool { tools.cancellationDeadline != nil || tools.cancellationAddress != nil || tools.cancellationSteps != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let date = tools.cancelledOn {
                StatusPill(title: L.format("cancel.date", date.label), color: Palette.green)
            } else {
                Text(L.text("cancel.hint")).font(.subheadline).foregroundStyle(.secondary)
                if let link = BillTools.webURL(BillTools.optionalText(address) ?? tools.paymentAddress) {
                    PaymentSiteRow(title: L.text("cancel.merchant"), url: link, id: "cancel.merchant")
                }
                if let apple = URL(string: "https://apps.apple.com/account/subscriptions") {
                    PaymentSiteRow(title: L.text("cancel.apple"), url: apple, id: "cancel.apple")
                }
                TextField(L.text("cancel.url"), text: $address).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                TextField(L.text("cancel.steps"), text: $steps, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
                Toggle(L.text("cancel.remind"), isOn: $enabled)
                if enabled {
                    DatePicker(L.text("cancel.deadline"), selection: $deadline, displayedComponents: .date)
                        .environment(\.calendar, BillDay.calendar())
                }
                PrimaryButton(title: L.text("editor.save"), icon: "checkmark", id: "cancel.save") { save(confirm: false) }
                ActionRow(title: L.text("cancel.confirm"), icon: "checkmark.circle", id: "cancel.confirm") { save(confirm: true) }
            }
        }
        .onAppear {
            address = tools.cancellationAddress ?? ""
            steps = tools.cancellationSteps ?? ""
            enabled = tools.cancellationDeadline != nil
            deadline = (tools.cancellationDeadline ?? max(store.today.adding(days: 1), bill.due.adding(days: -1))).localDate
        }
    }

    private func save(confirm: Bool) {
        let url = BillTools.optionalText(address)
        guard url == nil || BillTools.webURL(url) != nil else { store.notice = L.text("payment.invalid"); return }
        let note = BillTools.optionalText(steps)
        let day = store.today
        let chosen = enabled && !confirm ? BillDay(deadline) : nil
        if !hasSaved && !confirm && url == nil && note == nil && chosen == nil { store.notice = L.text("error.invalid"); return }
        if let chosen, chosen < day && chosen != tools.cancellationDeadline { store.notice = L.text("error.invalid"); return }
        guard hasSaved || store.canUse(.cancellation) else { paywall(); return }
        let perks: Set<Perk> = hasSaved ? [] : [.cancellation]
        if store.change({ ledger in
            try ledger.editTools(bill.key.plan) {
                $0.cancellationAddress = url; $0.cancellationSteps = note; $0.cancellationDeadline = chosen
            }
            if confirm { try ledger.confirmCancellation(bill.key.plan, on: day) }
        }, perks: perks) {
            if chosen != nil { store.requestNotificationPermission() }
            if !confirm { store.notice = L.text("tools.saved") }
        }
    }
}

@MainActor private struct NegotiationForm: View {
    @EnvironmentObject private var store: BillStore
    let bill: Occurrence
    let paywall: () -> Void
    @State private var target = ""
    @State private var note = ""
    @State private var accepted = false

    private var saved: Negotiation? { store.ledger.tools(for: bill.key.plan).negotiation }
    private var currency: String { saved?.currency ?? bill.terms.currency }
    private var original: Int64 { saved?.original ?? bill.terms.amount }
    private var draft: Negotiation? {
        guard let amount = Money.amount(target, code: currency) else { return nil }
        let quote = Negotiation(original: original, target: amount, currency: currency, note: note, accepted: accepted)
        return quote.valid ? quote : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(L.text("negotiation.hint")).font(.subheadline).foregroundStyle(.secondary)
            Text(L.format("negotiation.current", Money.display(original, currency), currency)).font(.headline)
            TextField(L.text("negotiation.target"), text: $target).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("negotiation.target")
            if let draft {
                StatusPill(title: L.format("negotiation.savings", Money.display(draft.savings, currency), currency), color: Palette.green)
            }
            TextField(L.text("negotiation.notes"), text: $note, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            Toggle(L.text("negotiation.accepted"), isOn: $accepted)
            PrimaryButton(title: L.text("editor.save"), icon: "checkmark", id: "negotiation.save") {
                guard let draft else { store.notice = L.text("error.amount"); return }
                guard saved != nil || store.canUse(.negotiation) else { paywall(); return }
                let perks: Set<Perk> = saved == nil ? [.negotiation] : []
                if store.change({ try $0.editTools(bill.key.plan) { $0.negotiation = draft } }, perks: perks) {
                    store.notice = L.text("tools.saved")
                }
            }
            if let saved, let draft, saved == draft {
                ShareLink(item: L.format("negotiation.message", bill.terms.name, Money.display(saved.original, currency),
                                         Money.display(saved.target, currency), currency)) {
                    Label(L.text("negotiation.share"), systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("negotiation.share")
                if saved.accepted { Text(L.text("negotiation.applyHint")).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .onAppear {
            if let saved { target = Money.edit(saved.target, currency); note = saved.note; accepted = saved.accepted }
        }
    }
}

@MainActor private struct PriceAlertForm: View {
    @EnvironmentObject private var store: BillStore
    let bill: Occurrence
    let paywall: () -> Void

    var body: some View {
        let existing = store.ledger.tools(for: bill.key.plan).priceAlerts
        let enabled = existing == true
        VStack(alignment: .leading, spacing: 11) {
            Text(L.text("price.hint")).font(.subheadline).foregroundStyle(.secondary)
            if let increase = store.ledger.renewalIncrease(for: bill) {
                StatusPill(title: L.format("price.change", Money.display(increase.previous, bill.terms.currency),
                                           Money.display(bill.terms.amount, bill.terms.currency)), color: Palette.coral)
            }
            Toggle(L.text("price.enable"), isOn: Binding(get: { enabled }, set: { value in
                guard !value || existing != nil || store.canUse(.priceAlert) else { paywall(); return }
                let perks: Set<Perk> = value && existing == nil ? [.priceAlert] : []
                if store.change({ try $0.editTools(bill.key.plan) { $0.priceAlerts = value } }, perks: perks), value {
                    store.requestNotificationPermission()
                }
            })).accessibilityIdentifier("price.enable")
        }
    }
}
