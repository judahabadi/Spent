import SwiftUI
import StoreKit

struct PaywallView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false
    @State private var error: String?
    @State private var restoreMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 16) {
                Text("Unlock the full receipt.")
                    .font(.system(size: 26, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)

                Text("Full receipts, history, widgets.\n$1/mo.")
                    .font(.system(size: 15, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            VStack(spacing: 12) {
                if let restoreMessage {
                    Text(restoreMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let error {
                    Text(error)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task { await purchase() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .tint(Color(.systemBackground))
                    } else if appVM.storeKit.products.isEmpty {
                        Text("Loading...")
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    } else {
                        Text("Subscribe for \(priceLabel)")
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    }
                }
                .disabled(appVM.storeKit.products.isEmpty || isLoading)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(.primary)
                .foregroundStyle(.background)
                .clipShape(RoundedRectangle(cornerRadius: 4))

                Button {
                    Task { await restore() }
                } label: {
                    Text("Restore Purchases")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Button { dismiss() } label: {
                    Text("Not now")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                // Required subscription disclosure (App Store Guideline 3.1.2).
                Text("\(planName): \(priceLabel), billed monthly. Renews automatically until cancelled at least 24 hours before the end of the period. Payment is charged to your Apple ID. Manage or cancel anytime in Settings > Apple ID > Subscriptions.")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                HStack(spacing: 16) {
                    Link("Terms of Use", destination: LegalLinks.terms)
                    Link("Privacy Policy", destination: LegalLinks.privacy)
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 48)
        }
        .task {
            if appVM.storeKit.products.isEmpty {
                await appVM.storeKit.loadProducts()
            }
        }
    }

    private var selectedProduct: Product? {
        let wanted = appVM.settings.userMode.isStudent
            ? StoreKitService.studentProductID : StoreKitService.standardProductID
        return appVM.storeKit.products.first(where: { $0.id == wanted }) ?? appVM.storeKit.products.first
    }

    private var priceLabel: String {
        selectedProduct.map { "\($0.displayPrice)/mo" } ?? "$1/mo"
    }

    private var planName: String {
        selectedProduct?.displayName
            ?? (appVM.settings.userMode.isStudent ? "Spent Student" : "Spent Monthly")
    }

    // MARK: - Actions

    private func restore() async {
        error = nil
        restoreMessage = nil
        do {
            switch try await appVM.storeKit.restorePurchases() {
            case .restored:
                await appVM.loadTodayReceipt()
                dismiss()
            case .nothingToRestore:
                restoreMessage = "No active subscription found for this Apple ID."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func purchase() async {
        // Students get the student plan; everyone else the standard plan.
        let wanted = appVM.settings.userMode.isStudent
            ? StoreKitService.studentProductID : StoreKitService.standardProductID
        guard let product = appVM.storeKit.products.first(where: { $0.id == wanted })
                ?? appVM.storeKit.products.first else {
            self.error = "Products unavailable. Please try again."
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let purchased = try await appVM.storeKit.purchase(product)
            if purchased {
                await appVM.loadTodayReceipt()   // unblurs the receipt + widget
                dismiss()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
