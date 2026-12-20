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
                        CategoryRow(token: token, category: Binding(
                            get: { categories[token] ?? .neutral },
                            set: { newValue in
                                categories[token] = newValue
                                appVM.setCategory(newValue, for: token)
                            }
                        ))
                    }
                } footer: {
                    Text("Spent costs you money. Invested earns it back. Neutral doesn't count.")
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
                        pickerSelection = FamilyActivitySelection()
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
                        .navigationTitle("Add Apps")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showPicker = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Add") { addPicked() }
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
        tokens = (tracked + stored).filter { seen.insert($0).inserted }
        categories = Dictionary(uniqueKeysWithValues: tokens.map {
            ($0, TokenCategoryStore.storedCategory(for: $0) ?? (tracked.contains($0) ? TokenCategoryStore.defaultCategory : .neutral))
        })
    }

    // New apps start as Neutral; the user flips them from the list.
    private func addPicked() {
        let new = pickerSelection.applicationTokens.filter { !tokens.contains($0) }
        appVM.setCategories(new.map { ($0, AppCategory.neutral) })
        showPicker = false
        load()
    }
}
