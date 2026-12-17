import SwiftUI
import FamilyControls
import ManagedSettings

// Lets users set Spent / Invested / Neutral for each tracked app. Stored per
// app token so the receipt (drawn by the report extension) and the app agree.
// Apps you don't track are classified automatically on the receipt.
struct CategorySettingsView: View {
    @Environment(AppViewModel.self) private var appVM
    @State private var tokens: [ApplicationToken] = []
    @State private var categories: [ApplicationToken: AppCategory] = [:]

    var body: some View {
        List {
            Section {
                Text("Tracked apps default to Spent. Untracked apps on your receipt are sorted automatically (social and video = Spent, learning and work = Invested).")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if tokens.isEmpty {
                Text("No tracked apps yet.")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            ForEach(tokens, id: \.self) { token in
                CategoryRow(token: token, category: Binding(
                    get: { categories[token] ?? TokenCategoryStore.defaultCategory },
                    set: { newValue in
                        categories[token] = newValue
                        appVM.setCategory(newValue, for: token)
                    }
                ))
            }
        }
        .navigationTitle("App Categories")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
    }

    private func load() {
        tokens = TrackedAppTokens.all()
        categories = Dictionary(uniqueKeysWithValues: tokens.map { ($0, TokenCategoryStore.category(for: $0)) })
    }
}

struct CategoryRow: View {
    let token: ApplicationToken
    @Binding var category: AppCategory

    var body: some View {
        HStack {
            Label(token)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1)
            Spacer()
            Picker("", selection: $category) {
                ForEach(AppCategory.allCases, id: \.self) { cat in
                    Text(cat.rawValue).tag(cat)
                }
            }
            .pickerStyle(.menu)
            .font(.system(size: 12, design: .monospaced))
        }
    }
}
