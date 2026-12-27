import Foundation
import SwiftUI
import FamilyControls
import ManagedSettings
import WidgetKit
import Security

@Observable
final class AppViewModel {
    var auth = AuthService()
    var screenTime = ScreenTimeService()
    var cloudKit = CloudKitService()
    var storeKit = StoreKitService()
    var notifications = NotificationService()

    // Current display state.
    // The on-screen receipt is drawn by the report extension (see ReceiptView).
    // `todayReceipt` is the app's own estimate from the monitor's threshold
    // counters; it drives streaks, history, the widget and notifications.
    var todayReceipt: DailyReceipt = .empty()
    var selectedPeriod: ReceiptPeriod = .daily
    var selectedDate: Date = .now
    var streak: StreakRecord = .empty
    var isShowingSettings = false
    var isShowingPaywall = false
    var isShowingAppSelection = false
    var receiptHistory: [DailyReceipt] = []
    var reportRefreshID = UUID()
    // Bumped when a category changes. Only the receipt parts whose numbers
    // depend on it redraw (not every row), so a tap doesn't blink the screen.
    var categoryRefreshID = UUID()

    private var updateTimer: Timer?
    private var reportTimer: Timer?
    private var handoffTimer: Timer?
    private var isInitializing = false
    private var lastPublishedDegraded: Bool?

    private static let suite = "group.app.spent"
    private var shared: UserDefaults? { UserDefaults(suiteName: Self.suite) }

    // Observable mirror of the persisted tracked-app count so SwiftUI re-renders
    // (e.g. RootView switching away from AppSelectionView) when apps are saved.
    var trackedAppCount: Int = UserDefaults(suiteName: "group.app.spent")?.integer(forKey: "spent.apps.count") ?? 0

    // True when the user hasn't selected any apps to track yet.
    var needsAppSetup: Bool { trackedAppCount == 0 }

    func refreshTrackedAppCount() {
        trackedAppCount = shared?.integer(forKey: "spent.apps.count") ?? 0
    }

    func initialize() async {
        guard !isInitializing else { return }
        isInitializing = true
        defer { isInitializing = false }
        await screenTime.requestAuthorization()
        await auth.verifyAppleCredential()
        guard auth.isSignedIn else { return }

        if TrialStore.startDate == nil { TrialStore.startDate = .now }
        migrateMonitoringIfNeeded()
        migrateUsedTrackingIfNeeded()
        if let local = loadLocalStreak() {
            streak = local
        } else {
            streak = await cloudKit.fetchStreak()
        }
        loadHistory()
        if receiptHistory.isEmpty { await restoreHistoryFromCloud() }
        await scoreArchivedDays()
        await loadTodayReceipt()
        await setUpNotifications()
        startLiveUpdates()
    }

    // MARK: - Subscription state

    var trialStartDate: Date? { TrialStore.startDate }

    var isDegraded: Bool {
        if storeKit.isSubscribed || storeKit.isTrialing { return false }
        guard let trialStart = TrialStore.startDate else { return true }
        let days = Calendar.current.dateComponents([.day], from: trialStart, to: .now).day ?? 0
        return days >= 7
    }

    // MARK: - Today

    func loadTodayReceipt() async {
        let receipt = ThresholdDataStore.loadTodayReceipt(settings: settings)
        await MainActor.run {
            self.todayReceipt = receipt ?? .empty(date: .now, hourlyRate: settings.hourlyRate, mode: settings.userMode)
            self.persistTodayIntoHistory()
            self.publishSharedState()
        }
    }

    // Upserts today's receipt into history keyed by calendar day. The final
    // number for the day is replaced by the monitor's archive once the day ends.
    private func persistTodayIntoHistory() {
        guard !todayReceipt.apps.isEmpty else { return }
        upsertHistory(todayReceipt)
        saveHistory()
    }

    private func upsertHistory(_ receipt: DailyReceipt) {
        let cal = Calendar.current
        let key = cal.startOfDay(for: receipt.date)
        var list = receiptHistory.filter { cal.startOfDay(for: $0.date) != key }
        list.append(receipt)
        receiptHistory = list.sorted { $0.date > $1.date }
    }

    // Writes everything the widget and report extension read from the App Group.
    private func publishSharedState() {
        let degraded = isDegraded
        shared?.set(degraded, forKey: "spent.isDegraded")
        shared?.set(streak.currentStreak, forKey: "currentStreak")
        shared?.set(settings.hourlyRate, forKey: "spent.widget.hourlyRate")
        let categories = TrackedAppTokens.all().map { TokenCategoryStore.category(for: $0).rawValue }
        shared?.set(categories, forKey: "spent.widget.categories")

        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let week: [WidgetDay] = (0..<7).reversed().compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let net = receiptHistory.first { cal.isDate($0.date, inSameDayAs: day) }?.netTotal ?? 0
            return WidgetDay(date: day, net: net)
        }
        if let data = try? JSONEncoder().encode(week) {
            shared?.set(data, forKey: "spent.widget.week")
        }
        WidgetCenter.shared.reloadAllTimelines()

        // The report extension reads spent.isDegraded; re-render it on change.
        if lastPublishedDegraded != degraded {
            lastPublishedDegraded = degraded
            reportRefreshID = UUID()
        }
    }

    // Called after the user saves a new app selection so the receipt updates.
    func reloadTrackedApps() {
        refreshTrackedAppCount()
        reportRefreshID = UUID()
        Task { await loadTodayReceipt() }
    }

    // Sets a tracked app's category and refreshes both receipts.
    func setCategory(_ category: AppCategory, for token: ApplicationToken) {
        setCategories([(token, category)])
    }

    // Forgets saved categories so those apps go back to automatic sorting.
    func clearCategories(_ tokens: [ApplicationToken]) {
        TokenCategoryStore.remove(tokens)
        categoryRefreshID = UUID()
        Task { await loadTodayReceipt() }
    }

    // Receipt row-tap experiment: the report extension opens spent://category?...
    func handleOpenURL(_ url: URL) {
        if TappedOverrides.handle(url) {
            reportRefreshID = UUID()
        }
    }

    // Sets categories for several apps at once (tracked or not) and refreshes.
    func setCategories(_ changes: [(ApplicationToken, AppCategory)]) {
        guard !changes.isEmpty else { return }
        TokenCategoryStore.set(changes)
        categoryRefreshID = UUID()
        Task { await loadTodayReceipt() }
    }

    // Tracking used groups of 4 apps and coarse thresholds before v2. Restart
    // monitoring once so existing users get the finer thresholds.
    private func migrateMonitoringIfNeeded() {
        guard (shared?.integer(forKey: "spent.monitoring.version") ?? 0) < 2 else { return }
        let selection = TrackedAppTokens.savedSelection()
        if !selection.applicationTokens.isEmpty {
            screenTime.setupAppTracking(selection: selection, names: [])
        }
        shared?.set(2, forKey: "spent.monitoring.version")
    }

    // v2 of the used-app watch counts usage from before setup. Restart it once
    // for people who already did the Select All setup.
    private func migrateUsedTrackingIfNeeded() {
        guard (shared?.integer(forKey: "spent.used.version") ?? 0) < 2 else { return }
        let all = AllAppTokens.all()
        if !all.isEmpty { screenTime.setupUsedTracking(tokens: all) }
        shared?.set(2, forKey: "spent.used.version")
    }

    // MARK: - Streaks / day scoring

    // Scores every finished day the monitor archived (even days the app wasn't
    // opened): adds it to history, updates the streak, and syncs to CloudKit.
    private func scoreArchivedDays() async {
        let archive = ThresholdDataStore.loadArchive()
        let todayStamp = ThresholdDataStore.dayStamp()
        let lastScored = shared?.string(forKey: "spent.streak.lastScoredDay") ?? ""
        let days = archive.keys.sorted().filter { $0 < todayStamp && $0 > lastScored }
        guard !days.isEmpty else { return }

        for day in days {
            guard let date = ThresholdDataStore.date(fromStamp: day),
                  let minutes = archive[day] else { continue }
            let receipt = ThresholdDataStore.receipt(minutes: minutes, date: date, settings: settings)
            upsertHistory(receipt)
            if receipt.isProfitDay {
                for milestone in streak.recordProfitDay(date: date) {
                    notifications.notifyStreakMilestone(milestone)
                }
            } else {
                streak.recordSpentDay()
            }
            await cloudKit.save(receipt: receipt)
            shared?.set(day, forKey: "spent.streak.lastScoredDay")
        }
        saveHistory()
        saveLocalStreak()
        await cloudKit.save(streak: streak)
        ThresholdDataStore.pruneArchive(through: days.last ?? todayStamp)
    }

    private func loadLocalStreak() -> StreakRecord? {
        guard let data = shared?.data(forKey: "spent.streak") else { return nil }
        return try? JSONDecoder().decode(StreakRecord.self, from: data)
    }

    private func saveLocalStreak() {
        if let data = try? JSONEncoder().encode(streak) {
            shared?.set(data, forKey: "spent.streak")
        }
        shared?.set(streak.currentStreak, forKey: "currentStreak")
    }

    // MARK: - History

    private static let historyKey = "spent.history"

    func loadHistory() {
        guard let data = shared?.data(forKey: Self.historyKey),
              let history = try? JSONDecoder().decode([DailyReceipt].self, from: data) else { return }
        receiptHistory = history.sorted { $0.date > $1.date }
    }

    private func saveHistory() {
        guard let data = try? JSONEncoder().encode(receiptHistory) else { return }
        shared?.set(data, forKey: Self.historyKey)
    }

    // After a reinstall or on a new device, pull the last year back from iCloud.
    private func restoreHistoryFromCloud() async {
        let end = Date.now
        let start = Calendar.current.date(byAdding: .day, value: -365, to: end) ?? end
        let receipts = await cloudKit.fetchReceipts(from: start, to: end)
        guard !receipts.isEmpty else { return }
        await MainActor.run {
            for r in receipts { upsertHistory(r) }
            saveHistory()
        }
    }

    // MARK: - Notifications

    private func setUpNotifications() async {
        if !(shared?.bool(forKey: "spent.notifications.asked") ?? false) {
            await notifications.requestAuthorization()
            shared?.set(true, forKey: "spent.notifications.asked")
        }
        notifications.scheduleDailyReminder(hour: settings.notificationHour, minute: settings.notificationMinute)
        notifications.scheduleWeeklyReminder()
    }

    // MARK: - Live updates

    func startLiveUpdates() {
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.loadTodayReceipt()
            }
        }

        // Pick up receipt-row category taps handed over by the extension.
        handoffTimer?.invalidate()
        handoffTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                if CategoryHandoff.receive() { self?.reportRefreshID = UUID() }
            }
        }

        // Re-render the extension-drawn receipt every minute so it stays current.
        reportTimer?.invalidate()
        reportTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reportRefreshID = UUID()
            }
        }
    }

    // MARK: - Account

    func deleteAccount() async {
        screenTime.stopMonitoring()
        await cloudKit.deleteAllData()
        notifications.cancelAll()
        if let shared {
            for key in shared.dictionaryRepresentation().keys { shared.removeObject(forKey: key) }
        }
        receiptHistory = []
        streak = .empty
        todayReceipt = .empty()
        trackedAppCount = 0
        WidgetCenter.shared.reloadAllTimelines()
        await auth.deleteAccount()
    }

    // MARK: - Settings

    var settings: SpentSettings = SpentSettings.load()

    func updateSettings(_ block: (inout SpentSettings) -> Void) {
        let before = settings
        block(&settings)
        settings.save()
        reportRefreshID = UUID()
        if before.notificationHour != settings.notificationHour || before.notificationMinute != settings.notificationMinute {
            notifications.scheduleDailyReminder(hour: settings.notificationHour, minute: settings.notificationMinute)
        }
        if before.hourlyRate != settings.hourlyRate || before.userMode != settings.userMode {
            Task { await loadTodayReceipt() }
        }
    }
}

enum ReceiptPeriod: String, CaseIterable {
    case daily = "Daily"
    case weekly = "Weekly"
    case monthly = "Monthly"
    case yearly = "Yearly"

    /// Days covered, ending today.
    var days: Int {
        switch self {
        case .daily: return 1
        case .weekly: return 7
        case .monthly: return 30
        case .yearly: return 365
        }
    }
}

// Must match WidgetDay in SpentWidgets/SpentWidget.swift.
struct WidgetDay: Codable {
    var date: Date
    var net: Double
}

struct SpentSettings: Codable {
    var wage: Double = 20.0
    var ratePeriod: RatePeriod = .hourly
    var userMode: UserMode = .standard(hourlyRate: 20.0)
    var notificationHour: Int = 20
    var notificationMinute: Int = 0
    var studentSessionMinutes: Int = 45
    var appLockEnabled: Bool = false
    var trialStartDate: Date? = nil   // legacy; TrialStore (Keychain) is the source of truth

    // Wage converted to an hourly rate. Must match SpentSettings.hourlyRate in
    // the report extension (SpentActivityReport/TotalActivityView.swift).
    var hourlyRate: Double {
        guard !userMode.isStudent else { return 0 }
        return CalculationEngine.deriveHourlyRate(wage: wage, hoursPerPeriod: ratePeriod.hours)
    }

    var currentGPA: Double {
        get {
            if case .student(let gpa, _) = userMode { return gpa }
            return 3.5
        }
        set {
            if case .student(_, let scale) = userMode {
                userMode = .student(currentGPA: newValue, scale: scale)
            }
        }
    }

    var gpaScale: GPAScale {
        get {
            if case .student(_, let scale) = userMode { return scale }
            return .deviceDefault
        }
        set {
            if case .student(let gpa, _) = userMode {
                userMode = .student(currentGPA: gpa, scale: newValue)
            }
        }
    }

    private static let key = "spent.settings"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func load() -> SpentSettings {
        guard let data = suite?.data(forKey: key),
              let settings = try? JSONDecoder().decode(SpentSettings.self, from: data) else {
            return SpentSettings()
        }
        return settings
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Self.suite?.set(data, forKey: Self.key)
    }

    enum RatePeriod: String, Codable, CaseIterable {
        case hourly = "Hourly"
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"

        var hours: Double {
            switch self {
            case .hourly: return 1.0
            case .daily: return 8.0
            case .weekly: return 40.0
            case .monthly: return 160.0
            }
        }

        var label: String { rawValue }

        var unit: String {
            switch self {
            case .hourly: return "hour"
            case .daily: return "day"
            case .weekly: return "week"
            case .monthly: return "month"
            }
        }
    }
}

// Trial start date in the Keychain, so deleting and reinstalling the app
// doesn't restart the free week.
enum TrialStore {
    private static let account = "spent.trialStart"

    static var startDate: Date? {
        get {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data,
                  let interval = Double(String(decoding: data, as: UTF8.self)) else {
                // Fall back to the old settings value so existing users keep their trial date.
                return SpentSettings.load().trialStartDate
            }
            return Date(timeIntervalSince1970: interval)
        }
        set {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(base as CFDictionary)
            guard let newValue else { return }
            var add = base
            add[kSecValueData as String] = Data(String(newValue.timeIntervalSince1970).utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// Reads threshold data written by SpentActivityMonitor to estimate usage.
struct ThresholdDataStore {
    private static let groupID = "group.app.spent"
    private static let archiveKey = "spent.threshold.archive"

    // Stable per-calendar-day key (yyyy-MM-dd) shared with the monitor extension.
    static func dayStamp(_ date: Date = .now) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(fromStamp stamp: String) -> Date? {
        let parts = stamp.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Clears all per-app threshold counters once per calendar day, archiving the
    /// finished day first. Both this and the monitor honor the shared
    /// "spent.threshold.resetDay" flag, so whichever runs first claims the day.
    static func resetIfNewDay() {
        let defaults = UserDefaults(suiteName: groupID)
        let today = dayStamp()
        guard defaults?.string(forKey: "spent.threshold.resetDay") != today else { return }
        let count = defaults?.integer(forKey: "spent.apps.count") ?? 0
        archiveCounters(count: count)
        for i in 0..<max(count, 64) {
            defaults?.removeObject(forKey: "spent.threshold.app\(i)")
        }
        defaults?.set(today, forKey: "spent.threshold.resetDay")
    }

    // Must match SpentDeviceActivityMonitor.archiveCounters.
    private static func archiveCounters(count: Int) {
        let defaults = UserDefaults(suiteName: groupID)
        guard let day = defaults?.string(forKey: "spent.threshold.resetDay"), count > 0 else { return }
        let minutes = (0..<count).map { defaults?.integer(forKey: "spent.threshold.app\($0)") ?? 0 }
        var archive = loadArchive()
        archive[day] = minutes
        saveArchive(archive)
    }

    static func loadArchive() -> [String: [Int]] {
        guard let data = UserDefaults(suiteName: groupID)?.data(forKey: archiveKey),
              let archive = try? JSONDecoder().decode([String: [Int]].self, from: data) else { return [:] }
        return archive
    }

    static func pruneArchive(through stamp: String) {
        saveArchive(loadArchive().filter { $0.key > stamp })
    }

    private static func saveArchive(_ archive: [String: [Int]]) {
        guard let data = try? JSONEncoder().encode(archive) else { return }
        UserDefaults(suiteName: groupID)?.set(data, forKey: archiveKey)
    }

    /// Builds a receipt from per-app minutes (indexed like the tracked tokens).
    static func receipt(minutes: [Int], date: Date, settings: SpentSettings,
                        tokens: [ApplicationToken] = TrackedAppTokens.all()) -> DailyReceipt {
        let apps: [AppUsage] = minutes.enumerated().compactMap { i, m in
            guard m > 0 else { return nil }
            let category = i < tokens.count ? TokenCategoryStore.category(for: tokens[i]) : TokenCategoryStore.defaultCategory
            return AppUsage(id: UUID(), bundleID: "tracked.\(i)", displayName: "App \(i + 1)",
                            minutes: m, category: category)
        }
        return DailyReceipt(id: UUID(), date: date, apps: apps,
                            hourlyRate: settings.hourlyRate, mode: settings.userMode)
    }

    static func loadTodayReceipt(settings: SpentSettings) -> DailyReceipt? {
        resetIfNewDay()
        let defaults = UserDefaults(suiteName: groupID)
        let count = defaults?.integer(forKey: "spent.apps.count") ?? 0
        guard count > 0 else { return nil }
        let minutes = (0..<count).map { defaults?.integer(forKey: "spent.threshold.app\($0)") ?? 0 }
        return receipt(minutes: minutes, date: .now, settings: settings)
    }
}
