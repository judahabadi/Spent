import SwiftUI
import FamilyControls
import ManagedSettings

struct AppSelectionView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss

    // Start from the currently tracked selection so reopening the picker shows
    // existing apps as selected (otherwise saving would drop them).
    @State private var selection = TrackedAppTokens.savedSelection()
    @State private var isLoading = false
    @State private var newTokens: [ApplicationToken] = []
    @State private var categories: [ApplicationToken: AppCategory] = [:]
    @State private var isCategorizing = false

    // Spent tracks individual apps via per-app thresholds, so we need actual app
    // selections. Apple's "All Apps & Categories" toggle yields category tokens
    // with no application tokens, which we can't track — so require ≥1 app.
    private var canSave: Bool { !selection.applicationTokens.isEmpty }
    private var overLimit: Bool { selection.applicationTokens.count > ScreenTimeService.maxTrackedApps }

    var body: some View {
        NavigationStack {
            Group {
                if isCategorizing {
                    categorizeStep
                } else {
                    pickStep
                }
            }
            .navigationTitle(isCategorizing ? "Spent or Invested?" : "Select Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isCategorizing {
                        Button("Cancel") { dismiss() }
                            .font(.system(size: 14, design: .monospaced))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isLoading {
                        ProgressView()
                    } else if isCategorizing {
                        Button("Done") { finish() }
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    } else {
                        Button("Next") { save() }
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .disabled(!canSave)
                    }
                }
            }
        }
        .fontDesign(.monospaced)
    }

    private var pickStep: some View {
        VStack(spacing: 0) {
            FamilyActivityPicker(footerText: "Apps only. Websites you pick are ignored.", selection: $selection)

            if selection.applicationTokens.isEmpty && !selection.categoryTokens.isEmpty {
                note("Pick individual apps rather than whole categories — Spent tracks each app separately.")
            } else if overLimit {
                note("Spent can track up to \(ScreenTimeService.maxTrackedApps) apps. Only the first \(ScreenTimeService.maxTrackedApps) will be tracked.")
            }
        }
    }

    private var categorizeStep: some View {
        List {
            Section {
                ForEach(newTokens, id: \.self) { token in
                    CategoryRow(token: token, category: Binding(
                        get: { categories[token] ?? TokenCategoryStore.defaultCategory },
                        set: { categories[token] = $0 }
                    ))
                }
            } footer: {
                Text("Spent costs you money. Invested earns it back. Change these anytime in Settings.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
    }

    private func save() {
        isLoading = true
        let before = Set(TrackedAppTokens.all())
        // Names are no longer entered by the user — the receipt renders each app's
        // real name/icon. These defaults are only a fallback.
        let count = selection.applicationTokens.count
        let names = (0..<count).map { "App \($0 + 1)" }
        appVM.screenTime.setupAppTracking(selection: selection, names: names)
        isLoading = false

        // Ask about newly added apps before closing.
        newTokens = TrackedAppTokens.all().filter { !before.contains($0) }
        if newTokens.isEmpty {
            appVM.reloadTrackedApps()
            dismiss()
        } else {
            categories = Dictionary(uniqueKeysWithValues: newTokens.map { ($0, TokenCategoryStore.category(for: $0)) })
            isCategorizing = true
        }
    }

    private func finish() {
        for (token, category) in categories {
            appVM.setCategory(category, for: token)
        }
        // Refresh last: on first run this swaps the root view to the receipt.
        appVM.reloadTrackedApps()
        dismiss()
    }
}
