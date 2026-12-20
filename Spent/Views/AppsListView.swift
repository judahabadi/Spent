import SwiftUI
import FamilyControls
import ManagedSettings

// The receipt's "+" page. Apple's picker lists every app on the phone with a
// circle to check or uncheck (iOS never hands apps a list of installed apps,
// so the picker is the only way to show them). Saved apps are the only ones
// shown on the receipt, and each gets a Spent / Neutral / Invested menu here.
struct AppsListView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss
    @State private var tokens: [ApplicationToken] = []
    @State private var categories: [ApplicationToken: AppCategory] = [:]
    @State private var showPicker = false
    @State private var pickerSelection = FamilyActivitySelection()
    @State private var showTracking = false

    var body: some View {
        NavigationStack {
            List {
                if tokens.isEmpty {
                    Text("No apps picked, so the receipt shows every app you use. Tap Select apps to choose which ones show.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button(tokens.isEmpty ? "Select apps" : "Select apps (\(tokens.count))") { openPicker() }
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                if !tokens.isEmpty {
                    Section {
                        ForEach(tokens, id: \.self) { token in
                            AutoCategoryRow(token: token, category: Binding(
                                get: { categories[token] },
                                set: { newValue in
                                    categories[token] = newValue
                                    if let newValue {
                                        appVM.setCategory(newValue, for: token)
                                    } else {
                                        appVM.clearCategories([token])
                                    }
                                }
                            ))
                        }
                    } header: {
                        Text("On your receipt")
                    } footer: {
                        Text("Spent costs you money. Invested earns it back. Neutral doesn't count. Auto: social, video and games count as Spent, everything else Neutral.")
                            .font(.system(size: 11, design: .monospaced))
                    }
                }
                Section {
                    Button("Choose tracked apps") { showTracking = true }
                    .font(.system(size: 13, design: .monospaced))
                }
            }
            .navigationTitle("Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                NavigationStack {
                    FamilyActivityPicker(footerText: "Check the apps to show on your receipt. Websites are ignored.", selection: $pickerSelection)
                        .navigationTitle("Select Apps")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showPicker = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") { savePicked() }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showTracking) {
            AppSelectionView()
        }
        .fontDesign(.monospaced)
        .onAppear {
            load()
            // First visit: go straight to the select list.
            if tokens.isEmpty { openPicker() }
        }
    }

    private func openPicker() {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = Set(tokens)
        pickerSelection = selection
        showPicker = true
    }

    private func load() {
        tokens = ListedAppTokens.all()
        var map: [ApplicationToken: AppCategory] = [:]
        for token in tokens {
            if let saved = TokenCategoryStore.storedCategory(for: token) {
                map[token] = saved
            }
        }
        categories = map
    }

    // Checked apps are the receipt's apps. Unchecked apps keep their saved
    // category, so checking them again later brings it back.
    private func savePicked() {
        let picked = pickerSelection.applicationTokens
        // Keep the existing order; append newly checked apps.
        let kept = tokens.filter { picked.contains($0) }
        let added = picked.filter { !kept.contains($0) }
        ListedAppTokens.save(kept + Array(added))
        showPicker = false
        load()
        appVM.reportRefreshID = UUID()
    }
}

// Spent / Neutral / Invested, plus Auto (no saved choice).
struct AutoCategoryRow: View {
    let token: ApplicationToken
    @Binding var category: AppCategory?

    var body: some View {
        HStack {
            Label(token)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1)
            Spacer()
            Picker("", selection: $category) {
                Text("Auto").tag(AppCategory?.none)
                ForEach(AppCategory.allCases, id: \.self) { cat in
                    Text(cat.rawValue).tag(AppCategory?.some(cat))
                }
            }
            .pickerStyle(.menu)
            .font(.system(size: 12, design: .monospaced))
        }
    }
}

// Apps added in the Apps list. Ones with no saved category show as Auto.
enum ListedAppTokens {
    private static let key = "spent.apps.listed"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func all() -> [ApplicationToken] {
        guard let data = suite?.data(forKey: key),
              let list = try? JSONDecoder().decode([ApplicationToken].self, from: data) else { return [] }
        return list
    }

    static func add(_ token: ApplicationToken) {
        var list = all()
        if !list.contains(token) { list.append(token); save(list) }
    }

    static func save(_ tokens: [ApplicationToken]) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        suite?.set(data, forKey: key)
    }
}
