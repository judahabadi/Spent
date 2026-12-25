import Foundation
import UIKit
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

    static let datesKey = "spent.categoryOverrides.tapped.dates"

    static func set(_ category: AppCategory, for bundleID: String, at date: Date = .now) {
        var map = all()
        map[bundleID] = category
        if let data = try? JSONEncoder().encode(map) { suite?.set(data, forKey: key) }
        var dates: [String: Date] = [:]
        if let data = suite?.data(forKey: datesKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) { dates = saved }
        dates[bundleID] = date
        if let data = try? JSONEncoder().encode(dates) { suite?.set(data, forKey: datesKey) }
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

// MARK: - Receipt tap handoff (experiment)

// The report extension puts "spent-category:<bundle>|<Spent|Neutral|Invested>|<time>"
// on the pasteboard when a receipt row is tapped. We watch the pasteboard's
// change count (reading it shows no paste banner) and save what we find.
// Must match CategoryHandoff in SpentActivityReport/TotalActivityView.swift.
enum CategoryHandoff {
    static let prefix = "spent-category:"
    private static var lastChangeCount = -1
    static let receivedCountKey = "spent.handoff.received"

    /// Returns true if a new choice was saved.
    @discardableResult
    static func receive() -> Bool {
        let board = UIPasteboard.general
        guard board.changeCount != lastChangeCount else { return false }
        lastChangeCount = board.changeCount
        guard board.hasStrings, let text = board.string, text.hasPrefix(prefix) else { return false }
        let parts = text.dropFirst(prefix.count).split(separator: "|").map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty, let category = AppCategory(rawValue: parts[1]) else { return false }
        let date = parts.count >= 3 ? Double(parts[2]).map { Date(timeIntervalSince1970: $0) } ?? .now : .now
        HandoffOverrides.set(category, for: parts[0], at: date)
        board.string = ""
        lastChangeCount = board.changeCount
        let defaults = UserDefaults(suiteName: "group.app.spent")
        defaults?.set((defaults?.integer(forKey: receivedCountKey) ?? 0) + 1, forKey: receivedCountKey)
        return true
    }
}

// Receipt-row choices saved by the app after a pasteboard handoff. Kept under
// their own keys (never written by the report extension) so the extension's
// sandboxed copies of the tap keys can't hide them.
// Must match the keys read in SpentActivityReport/TotalActivityView.swift.
enum HandoffOverrides {
    static let key = "spent.categoryOverrides.handoff"
    static let datesKey = "spent.categoryOverrides.handoff.dates"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func set(_ category: AppCategory, for bundleID: String, at date: Date) {
        var map: [String: AppCategory] = [:]
        if let data = suite?.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: AppCategory].self, from: data) { map = saved }
        map[bundleID] = category
        var dates: [String: Date] = [:]
        if let data = suite?.data(forKey: datesKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) { dates = saved }
        dates[bundleID] = date
        if let data = try? JSONEncoder().encode(map) { suite?.set(data, forKey: key) }
        if let data = try? JSONEncoder().encode(dates) { suite?.set(data, forKey: datesKey) }
    }
}
