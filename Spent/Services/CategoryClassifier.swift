import Foundation
import ManagedSettings

// Classifies apps as Spent / Invested / Neutral.
// System: preset defaults by Apple category, user can override per app.
struct CategoryClassifier: Codable {

    // User overrides: bundleID → category
    var overrides: [String: AppCategory] = [:]

    private static let key = "spent.categoryOverrides"
    private static let suite = UserDefaults(suiteName: "group.app.spent")

    static func load() -> CategoryClassifier {
        guard let data = suite?.data(forKey: key),
              let classifier = try? JSONDecoder().decode(CategoryClassifier.self, from: data) else {
            return CategoryClassifier()
        }
        return classifier
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Self.suite?.set(data, forKey: Self.key)
    }

    // Apple's app category strings → default classification
    // Social/Entertainment/Games → Spent; Productivity/Education/Reference → Invested; rest → Neutral
    func classify(bundleID: String, appleCategory: String?) -> AppCategory {
        if let override = overrides[bundleID] { return override }
        return Self.defaultCategory(for: appleCategory)
    }

    static func defaultCategory(for appleCategory: String?) -> AppCategory {
        guard let cat = appleCategory?.lowercased() else { return .neutral }
        if spentCategories.contains(where: { cat.contains($0) }) { return .spent }
        if investedCategories.contains(where: { cat.contains($0) }) { return .invested }
        return .neutral
    }

    mutating func setOverride(bundleID: String, category: AppCategory) {
        overrides[bundleID] = category
        save()
    }

    mutating func clearOverride(bundleID: String) {
        overrides.removeValue(forKey: bundleID)
        save()
    }

    // MARK: - Category Defaults

    private static let spentCategories = [
        "social", "entertainment", "game", "photo", "video",
        "shopping", "food", "sports", "news", "magazine"
    ]

    private static let investedCategories = [
        "productivity", "education", "reference", "book",
        "business", "finance", "health", "fitness",
        "developer", "medical", "navigation", "utilities"
    ]
}

// MARK: - Per-app (token) categories


// Must match TokenCategory in SpentActivityReport/TotalActivityView.swift.
struct TokenCategory: Codable {
    var token: ApplicationToken
    var category: AppCategory
    /// When the user picked it (nil for automatic entries). The receipt uses
    /// it so the newest choice wins over a receipt-row tap.
    var updated: Date? = nil
}

// Category per tracked app, keyed by its Screen Time token. Shared with the
// report extension (which reads it to colour the receipt) via the App Group.
// Tracked apps with no entry default to Spent.
enum TokenCategoryStore {
    private static let key = "spent.categoryOverrides.tokens"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static let defaultCategory: AppCategory = .spent

    static func all() -> [TokenCategory] {
        guard let data = suite?.data(forKey: key),
              let list = try? JSONDecoder().decode([TokenCategory].self, from: data) else { return [] }
        return list
    }

    /// The saved category, or nil when the user never set one.
    static func storedCategory(for token: ApplicationToken) -> AppCategory? {
        all().first(where: { $0.token == token })?.category
    }

    static func category(for token: ApplicationToken) -> AppCategory {
        all().first(where: { $0.token == token })?.category ?? defaultCategory
    }

    static func set(_ category: AppCategory, for token: ApplicationToken) {
        set([(token, category)])
    }

    static func set(_ changes: [(ApplicationToken, AppCategory)]) {
        let tokens = Set(changes.map { $0.0 })
        var list = all().filter { !tokens.contains($0.token) }
        list += changes.map { TokenCategory(token: $0.0, category: $0.1, updated: .now) }
        save(list)
    }

    static func remove(_ tokens: [ApplicationToken]) {
        let drop = Set(tokens)
        save(all().filter { !drop.contains($0.token) })
    }

    /// Gives every token without a stored category the default, so the app and
    /// the report extension always agree.
    static func ensureEntries(for tokens: [ApplicationToken]) {
        var list = all()
        var changed = false
        for token in tokens where !list.contains(where: { $0.token == token }) {
            list.append(TokenCategory(token: token, category: defaultCategory))
            changed = true
        }
        if changed { save(list) }
    }

    private static func save(_ list: [TokenCategory]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        suite?.set(data, forKey: key)
    }
}

// MARK: - Receipt row taps (experiment)

// Must match TappedOverrides in SpentActivityReport/TotalActivityView.swift.
// Set when the user taps a receipt row: the report extension opens
// spent://category?bundle=<id>&cat=<Spent|Neutral|Invested> and we save it here.
// The extension checks these first.
enum TappedOverrides {
    static let key = "spent.categoryOverrides.tapped"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func all() -> [String: AppCategory] {
        guard let data = suite?.data(forKey: key),
              let map = try? JSONDecoder().decode([String: AppCategory].self, from: data) else { return [:] }
        return map
    }

    static func set(_ category: AppCategory, for bundleID: String) {
        var map = all()
        map[bundleID] = category
        if let data = try? JSONEncoder().encode(map) { suite?.set(data, forKey: key) }
    }

    /// Handles spent://category?bundle=…&cat=…; returns true if it saved something.
    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard url.scheme == "spent", url.host == "category",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let bundle = items.first(where: { $0.name == "bundle" })?.value, !bundle.isEmpty,
              let raw = items.first(where: { $0.name == "cat" })?.value,
              let category = AppCategory(rawValue: raw) else { return false }
        set(category, for: bundle)
        return true
    }
}
