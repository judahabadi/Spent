import SwiftUI
import FamilyControls
import ManagedSettings

// Every app Spent knows about, one row each, with a Spent / Neutral / Invested
// menu. iOS never hands an app a list of installed apps, so "knows about" means
// tracked apps plus any app the user has added here through Apple's picker.
// (The receipt itself can't save taps: the report extension is sandboxed.)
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
                    Text("No apps yet. Tap + to add apps from your phone.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Section {
                    ForEach(tokens, id: \.self) { token in
                        AutoCategoryRow(token: token, category: Binding(
                            get: { categories[token] },
                            set: { newValue in
                                categories[token] = newValue
                                if let newValue {
                                    appVM.setCategory(newValue, for: token)
                                } else {
                                    ListedAppTokens.add(token)
                                    appVM.clearCategories([token])
                                }
                            }
                        ))
                    }
                } footer: {
                    Text("Spent costs you money. Invested earns it back. Neutral doesn't count. Auto: social, video and games count as Spent, everything else Neutral.")
                        .font(.system(size: 11, design: .monospaced))
                }
                Section {
                    Button("Choose tracked apps") { showTracking = true }
                    .font(.system(size: 13, design: .monospaced))
                }
            }
            .navigationTitle("Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        // Open with every listed app already checked.
                        var selection = FamilyActivitySelection()
                        selection.applicationTokens = Set(tokens)
                        pickerSelection = selection
                        showPicker = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add apps")
                }
            }
            .sheet(isPresented: $showPicker) {
                NavigationStack {
                    FamilyActivityPicker(footerText: "Apps only. Websites you pick are ignored.", selection: $pickerSelection)
                        .navigationTitle("Choose Apps")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showPicker = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { applyPicked() }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showTracking, onDismiss: load) {
            AppSelectionView()
        }
        .fontDesign(.monospaced)
        .onAppear(perform: load)
    }

    private func load() {
        let tracked = TrackedAppTokens.all()
        let stored = TokenCategoryStore.all().map(\.token)
        var seen = Set<ApplicationToken>()
        tokens = (tracked + stored + ListedAppTokens.all()).filter { seen.insert($0).inserted }
        var map: [ApplicationToken: AppCategory] = [:]
        for token in tokens {
            if let saved = TokenCategoryStore.storedCategory(for: token) {
                map[token] = saved
            }
        }
        categories = map
    }

    // Newly checked apps start on Auto: the receipt picks Spent for social,
    // video and games (by bundle ID), Neutral for the rest. Unchecked apps
    // leave the list, except tracked apps, which stay.
    private func applyPicked() {
        let picked = pickerSelection.applicationTokens
        let tracked = Set(TrackedAppTokens.all())
        let removed = tokens.filter { !picked.contains($0) && !tracked.contains($0) }
        ListedAppTokens.save(Array(picked))
        if !removed.isEmpty { appVM.clearCategories(removed) }
        showPicker = false
        load()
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
