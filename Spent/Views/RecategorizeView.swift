import SwiftUI
import FamilyControls
import ManagedSettings

// Change any app on the receipt to Spent / Neutral / Invested.
//
// The receipt is drawn by the report extension, which Apple sandboxes: it can't
// send a tapped app back to us, so taps on receipt rows can't be saved. Instead
// the user picks the app from Apple's picker (which works for any app, tracked
// or not) and we store a per-token category the extension reads.
struct RecategorizeView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss
    @State private var selection = FamilyActivitySelection()
    @State private var categories: [ApplicationToken: AppCategory] = [:]
    @State private var step: Step = .pick

    private enum Step { case pick, categorize }

    private var picked: [ApplicationToken] { Array(selection.applicationTokens) }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .pick:
                    VStack(spacing: 0) {
                        FamilyActivityPicker(selection: $selection)
                        if picked.isEmpty && !selection.categoryTokens.isEmpty {
                            Text("Pick individual apps, not whole categories.")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                    }
                case .categorize:
                    List {
                        Section {
                            ForEach(picked, id: \.self) { token in
                                CategoryRow(token: token, category: Binding(
                                    get: { categories[token] ?? TokenCategoryStore.storedCategory(for: token) ?? .neutral },
                                    set: { categories[token] = $0 }
                                ))
                            }
                        } footer: {
                            Text("Spent costs you money. Invested earns it back. Neutral doesn't count.")
                                .font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
            }
            .navigationTitle(step == .pick ? "Pick Apps" : "Set Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if step == .pick {
                        Button("Next") { step = .categorize }
                            .disabled(picked.isEmpty)
                    } else {
                        Button("Save") { save() }
                    }
                }
            }
        }
        .fontDesign(.monospaced)
    }

    private func save() {
        let changes = picked.map { token in
            (token, categories[token] ?? TokenCategoryStore.storedCategory(for: token) ?? .neutral)
        }
        appVM.setCategories(changes)
        dismiss()
    }
}
