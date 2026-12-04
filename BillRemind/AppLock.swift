import SwiftUI
import LocalAuthentication

enum AppLock {
    static var available: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    static func authenticate() async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L.text("lock.reason"))) ?? false
    }
}

struct LockScreen: View {
    var unlock: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Palette.green)
                .accessibilityHidden(true)
            Text(L.text("lock.title")).font(.title2.bold()).accessibilityIdentifier("lock.title")
            PrimaryButton(title: L.text("lock.unlock"), icon: "faceid", id: "lock.unlock", action: unlock)
        }
        .padding(32)
    }
}
