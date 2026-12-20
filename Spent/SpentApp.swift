import SwiftUI
import LocalAuthentication
import MetricKit

@main
struct SpentApp: App {
    @State private var appVM = AppViewModel()
    @State private var isLocked = SpentSettings.load().appLockEnabled
    @Environment(\.scenePhase) private var scenePhase

    init() {
        MXMetricManager.shared.add(MetricsCollector.shared)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                    .environment(appVM)
                    .preferredColorScheme(nil) // follows system
                if isLocked && appVM.settings.appLockEnabled {
                    LockScreen { isLocked = false }
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                appVM.screenTime.recheckAuthorization()
                if appVM.auth.isSignedIn {
                    Task { await appVM.initialize() }
                }
            case .background:
                if appVM.settings.appLockEnabled { isLocked = true }
            default:
                break
            }
        }
    }
}

struct RootView: View {
    @Environment(AppViewModel.self) private var appVM

    var body: some View {
        Group {
            if !appVM.auth.isSignedIn {
                OnboardingView()
            } else if appVM.screenTime.authorizationStatus == .notDetermined || appVM.screenTime.authorizationStatus == .denied {
                PermissionDeniedView()
            } else if appVM.needsAppSetup {
                AppSelectionView()
            } else {
                ReceiptView()
            }
        }
        .task {
            await appVM.initialize()
        }
        .onOpenURL { url in appVM.handleOpenURL(url) }
        .onChange(of: appVM.auth.isSignedIn) { _, isSignedIn in
            if isSignedIn {
                Task { await appVM.initialize() }
            }
        }
    }
}

// MARK: - App Lock

enum AppLock {
    /// Face ID / Touch ID, falling back to the device passcode.
    static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

struct LockScreen: View {
    let onUnlock: () -> Void

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 36))
                Text("SPENT IS LOCKED")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                Button("Unlock") { unlock() }
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
            }
        }
        .task { unlock() }
    }

    private func unlock() {
        Task {
            if await AppLock.authenticate(reason: "Unlock Spent") {
                await MainActor.run { onUnlock() }
            }
        }
    }
}

// MARK: - MetricKit

/// Saves MetricKit crash and performance payloads to Documents/Diagnostics so
/// they can be pulled off a device (Files app or Xcode) when debugging.
final class MetricsCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricsCollector()

    private var folder: URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for p in payloads { write(p.jsonRepresentation(), prefix: "metrics") }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads { write(p.jsonRepresentation(), prefix: "diagnostics") }
    }

    private func write(_ data: Data, prefix: String) {
        guard let folder else { return }
        let name = "\(prefix)-\(Int(Date.now.timeIntervalSince1970)).json"
        try? data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }
}
