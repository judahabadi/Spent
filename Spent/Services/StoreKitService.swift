import Foundation
import StoreKit

@Observable
final class StoreKitService {
    var isSubscribed = false
    var isTrialing = false
    var subscriptionExpiry: Date?
    var products: [Product] = []
    var purchaseError: Error?

    private var updateListenerTask: Task<Void, Error>?

    static let standardProductID = "app.spent.standard.monthly"
    static let studentProductID = "app.spent.student.monthly"

    /// True only for Xcode debug runs and the simulator. These builds get every
    /// premium feature unlocked so testing isn't blocked by the paywall.
    /// TestFlight and App Review builds are NOT unlocked: App Review installs
    /// carry a sandbox receipt too, and reviewers must be able to see and buy
    /// the subscription.
    static let isTestBuild: Bool = {
        #if DEBUG || targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    /// TestFlight (and App Review) installs carry a sandbox receipt. Only there
    /// can the hidden developer unlock be turned on: tap the version number in
    /// Settings 7 times. App Store installs never honor it.
    static let isSandboxInstall: Bool =
        isTestBuild || Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"

    private static let devUnlockKey = "spent.devPremiumUnlock"

    /// Hidden developer unlock, honored only in sandbox installs.
    var devUnlockEnabled: Bool {
        Self.isSandboxInstall && UserDefaults.standard.bool(forKey: Self.devUnlockKey)
    }

    func setDevUnlock(_ on: Bool) async {
        guard Self.isSandboxInstall else { return }
        UserDefaults.standard.set(on, forKey: Self.devUnlockKey)
        await updateSubscriptionStatus()
    }

    enum RestoreResult { case restored, nothingToRestore }

    init() {
        if Self.isTestBuild || devUnlockEnabled { isSubscribed = true }
        updateListenerTask = listenForTransactions()
        Task { await loadProducts() }
        Task { await updateSubscriptionStatus() }
    }

    deinit {
        updateListenerTask?.cancel()
    }

    func loadProducts() async {
        do {
            products = try await Product.products(for: [Self.standardProductID, Self.studentProductID])
        } catch {
            purchaseError = error
        }
    }

    func purchase(_ product: Product) async throws -> Bool {
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            let transaction = try checkVerified(verification)
            await updateSubscriptionStatus()
            await transaction.finish()
            return true
        case .userCancelled, .pending:
            return false
        @unknown default:
            return false
        }
    }

    func updateSubscriptionStatus() async {
        var hasActive = false
        var hasTrialing = false
        var expiry: Date?

        for await result in Transaction.currentEntitlements {
            guard let transaction = try? checkVerified(result) else { continue }
            if transaction.productType == .autoRenewable {
                if let revocation = transaction.revocationDate, revocation < .now { continue }
                hasActive = true
                expiry = transaction.expirationDate
                // Check if in trial (StoreKit 2 doesn't expose trial directly in transaction)
                // Use offerType to detect introductory offer
                if #available(iOS 17.2, *) {
                    if transaction.offer?.type == .introductory {
                        hasTrialing = true
                    }
                }
            }
        }

        let finalActive = hasActive || Self.isTestBuild || devUnlockEnabled
        let finalTrialing = hasTrialing
        let finalExpiry = expiry
        await MainActor.run {
            isSubscribed = finalActive
            isTrialing = finalTrialing
            subscriptionExpiry = finalExpiry
        }
    }

    @discardableResult
    func restorePurchases() async throws -> RestoreResult {
        try await AppStore.sync()
        await updateSubscriptionStatus()
        return isSubscribed ? .restored : .nothingToRestore
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let value): return value
        }
    }

    private func listenForTransactions() -> Task<Void, Error> {
        Task.detached {
            for await result in Transaction.updates {
                guard let transaction = try? self.checkVerified(result) else { continue }
                await self.updateSubscriptionStatus()
                await transaction.finish()
            }
        }
    }
}

/// Links Apple requires on the paywall and in Settings (Guideline 3.1.2).
enum LegalLinks {
    /// Apple's standard EULA. Swap for your own terms page if you publish one.
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// TODO before submitting: must be a live, public page. Enter the same URL
    /// in App Store Connect > App Information > Privacy Policy URL.
    static let privacy = URL(string: "https://spent.app/privacy")!
}
