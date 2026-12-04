import MultipeerConnectivity
import SwiftUI

@MainActor private final class NearbyTransfer: NSObject, ObservableObject, MCSessionDelegate {
    static let service = "duelist-sync"
    let code = String(Int.random(in: 1000...9999))
    @Published private(set) var receiving = false
    @Published private(set) var remote: LedgerSync?
    @Published private(set) var status: String?
    private(set) var session: MCSession?
    private var advertiser: MCAdvertiserAssistant?
    private var payload: URL?
    private var sent = false
    private var sendCompleted = false
    private var receivedDocument: LedgerSync?
    private var receivingPeer: MCPeerID?
    private var connectedPeer: MCPeerID?

    func start(_ document: LedgerSync, receive: Bool) -> Bool {
        stop()
        do {
            let data = try JSONEncoder().encode(document)
            guard data.count <= LedgerSync.maximumBytes else { throw LedgerIssue.file }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            payload = url
            let peer = MCPeerID(displayName: "DueList " + code)
            let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
            session.delegate = self
            self.session = session
            if receive {
                let assistant = MCAdvertiserAssistant(serviceType: Self.service, discoveryInfo: nil, session: session)
                advertiser = assistant
                assistant.start()
                receiving = true
                status = "sync.waiting"
            }
            return true
        } catch {
            status = "sync.failed"
            return false
        }
    }

    func stop() {
        advertiser?.stop()
        advertiser = nil
        session?.disconnect()
        session = nil
        if let payload { try? FileManager.default.removeItem(at: payload) }
        payload = nil
        sent = false
        sendCompleted = false
        receivedDocument = nil
        receivingPeer = nil
        connectedPeer = nil
        receiving = false
        remote = nil
        status = nil
    }

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard self.session === session else { return }
            if state == .notConnected && self.receivedDocument == nil { self.status = "sync.disconnected" }
            guard state == .connected else { return }
            guard !self.sent, session.connectedPeers.count == 1, let payload = self.payload else { return }
            self.advertiser?.stop()
            self.receiving = false
            self.sent = true
            self.connectedPeer = peerID
            self.status = "sync.transferring"
            session.sendResource(at: payload, withName: "DueList.json", toPeer: peerID) { [weak self] issue in
                Task { @MainActor in
                    guard let self, self.session === session else { return }
                    guard issue == nil else { self.status = "sync.failed"; return }
                    self.sendCompleted = true
                    self.showPreviewIfReady()
                }
            }
        }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError issue: Error?) {
        let document: LedgerSync?
        if issue == nil, resourceName == "DueList.json", let localURL,
           let size = try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           (1...LedgerSync.maximumBytes).contains(size), let content = try? Data(contentsOf: localURL) {
            document = try? LedgerSync.read(content)
        } else { document = nil }
        Task { @MainActor in
            guard self.session === session, self.connectedPeer == nil || self.connectedPeer == peerID else { return }
            guard let document else { self.status = "sync.failed"; return }
            self.receivedDocument = document
            self.receivingPeer = peerID
            self.showPreviewIfReady()
        }
    }

    private func showPreviewIfReady() {
        guard sendCompleted, connectedPeer == receivingPeer, let receivedDocument else { return }
        remote = receivedDocument
        status = nil
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {}
}

@MainActor private struct NearbyBrowser: UIViewControllerRepresentable {
    let session: MCSession
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(close: close) }

    func makeUIViewController(context: Context) -> MCBrowserViewController {
        let view = MCBrowserViewController(serviceType: NearbyTransfer.service, session: session)
        view.delegate = context.coordinator
        view.minimumNumberOfPeers = 2
        view.maximumNumberOfPeers = 2
        return view
    }

    func updateUIViewController(_ uiViewController: MCBrowserViewController, context: Context) {}

    final class Coordinator: NSObject, MCBrowserViewControllerDelegate {
        let close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        func browserViewControllerDidFinish(_ browserViewController: MCBrowserViewController) { close() }
        func browserViewControllerWasCancelled(_ browserViewController: MCBrowserViewController) { close() }
    }
}

@MainActor struct NearbySyncView: View {
    @EnvironmentObject private var store: BillStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var transfer = NearbyTransfer()
    @State private var browsing = false
    @State private var applied = false
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenHeader(title: L.text("sync.title"), id: "sync", close: close)
            Text(L.format("sync.code", transfer.code)).font(.title2.bold()).monospacedDigit()
            Text(L.text("sync.hint")).font(.footnote).foregroundStyle(.secondary)
            if let remote = transfer.remote {
                preview(remote)
            } else {
                PrimaryButton(title: L.text("sync.find"), icon: "dot.radiowaves.left.and.right", id: "sync.find") {
                    if start(receive: false) { browsing = true }
                }
                ActionRow(title: L.text(transfer.receiving ? "sync.stop" : "sync.receive"), icon: "iphone", id: "sync.receive") {
                    if transfer.receiving { transfer.stop() } else { _ = start(receive: true) }
                }
            }
            if applied { Text(L.text("sync.done")).foregroundStyle(Palette.green) }
            if let status = transfer.status { Text(L.text(status)).foregroundStyle(.secondary) }
        }
        .sheet(isPresented: $browsing) {
            if let session = transfer.session { NearbyBrowser(session: session) { browsing = false } }
        }
        .onDisappear { transfer.stop() }
        .onChange(of: transfer.remote != nil) { _, ready in if ready { browsing = false } }
        .onChange(of: phase) { _, phase in
            if phase == .background { browsing = false; transfer.stop() }
        }
    }

    @ViewBuilder private func preview(_ remote: LedgerSync) -> some View {
        if let preview = try? store.syncDocument().merging(remote) {
            if preview.conflicts > 0 {
                Text(L.format("sync.conflicts", preview.conflicts)).foregroundStyle(.secondary)
                ActionRow(title: L.text("sync.keepLocal"), icon: "iphone", id: "sync.keepLocal") { apply(remote, choice: .local, count: preview.conflicts) }
                ActionRow(title: L.text("sync.keepRemote"), icon: "arrow.down.to.line", id: "sync.keepRemote") { apply(remote, choice: .remote, count: preview.conflicts) }
            } else {
                PrimaryButton(title: L.text("sync.apply"), icon: "arrow.triangle.merge", id: "sync.apply") {
                    apply(remote, choice: .local, count: 0)
                }
            }
            ActionRow(title: L.text("action.close"), icon: "xmark", id: "sync.discard") { transfer.stop() }
        } else { Text(L.text("sync.failed")) }
    }

    private func start(receive: Bool) -> Bool {
        applied = false
        guard let document = try? store.syncDocument() else { store.notice = L.text("error.file"); return false }
        return transfer.start(document, receive: receive)
    }

    private func apply(_ remote: LedgerSync, choice: LedgerSync.ConflictChoice, count: Int) {
        do {
            try store.applySync(remote, choice: choice, expectedConflicts: count)
            applied = true
            transfer.stop()
        } catch { store.notice = L.text("sync.failed") }
    }
}
