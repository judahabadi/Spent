import Foundation
import DeviceActivity
import FamilyControls
import ManagedSettings
import SwiftUI
import Security
import UIKit

// The receipt is drawn HERE, inside the report extension.
//
// Apple sandboxes DeviceActivityReport extensions: they can READ the App Group
// (settings, categories, subscription state) but nothing they write ever reaches
// the host app. So the extension can't hand usage numbers back to the app — it
// has to render the receipt itself. The host app just embeds this view with a
// DeviceActivityReport(.totalActivity, filter:) for the selected period.

// MARK: - Context identifier

extension DeviceActivityReport.Context {
    static let totalActivity = Self("totalActivity")
    // Pieces used when the user picked apps with "+": the main app draws the
    // tappable app rows itself (so category taps save) and embeds these.
    // Must match the main app (BackfillService.swift).
    static let receiptHeader = Self("receiptHeader")
    static let receiptTotals = Self("receiptTotals")
    static let receiptLine = Self("receiptLine")
    static let receiptRest = Self("receiptRest")
}

enum ReceiptPart {
    case full, header, totals, line, rest
}

// MARK: - Scene

struct TotalActivityReport: DeviceActivityReportScene {
    let context: DeviceActivityReport.Context
    let content: (ReceiptConfiguration) -> TotalActivityView

    init(context: DeviceActivityReport.Context = .totalActivity,
         @ViewBuilder content: @escaping (ReceiptConfiguration) -> TotalActivityView) {
        self.context = context
        self.content = content
    }

    struct ReceiptConfiguration {
        var apps: [ReportApp] = []
        var settings = SpentSettings()
        var isDegraded = false
        var periodStart: Date = .now
        var dayCount = 1
    }

    func makeConfiguration(representing data: DeviceActivityResults<DeviceActivityData>) async -> ReceiptConfiguration {
        let classifier = ReportClassifier.load()
        var totals: [String: ReportApp] = [:]
        var earliest: Date?
        var latest: Date?

        for await activityData in data {
            for await segment in activityData.activitySegments {
                let interval = segment.dateInterval
                earliest = min(earliest ?? interval.start, interval.start)
                latest = max(latest ?? interval.end, interval.end)
                for await categoryActivity in segment.categories {
                    for await appActivity in categoryActivity.applications {
                        let seconds = appActivity.totalActivityDuration
                        guard seconds > 0 else { continue }
                        let app = appActivity.application
                        let bundleID = app.bundleIdentifier ?? "unknown"
                        let key = bundleID == "unknown"
                            ? (app.localizedDisplayName ?? UUID().uuidString)
                            : bundleID
                        if var existing = totals[key] {
                            existing.seconds += seconds
                            totals[key] = existing
                        } else {
                            totals[key] = ReportApp(
                                id: key,
                                bundleID: bundleID,
                                name: app.localizedDisplayName ?? bundleID,
                                token: app.token,
                                seconds: seconds,
                                category: classifier.classify(token: app.token, bundleID: bundleID)
                            )
                        }
                    }
                }
            }
        }

        let start = earliest ?? Calendar.current.startOfDay(for: .now)
        let span = (latest ?? .now).timeIntervalSince(start)
        let days = max(1, Int((span / 86_400).rounded(.up)))
        let defaults = UserDefaults(suiteName: "group.app.spent")

        return ReceiptConfiguration(
            apps: totals.values.filter { $0.minutes > 0 },
            settings: SpentSettings.load(),
            isDegraded: defaults?.bool(forKey: "spent.isDegraded") ?? false,
            periodStart: start,
            dayCount: days
        )
    }
}

struct ReportApp: Identifiable {
    var id: String
    var bundleID: String
    var name: String
    var token: ApplicationToken?
    var seconds: TimeInterval
    var category: AppCategory

    var minutes: Int { Int(seconds / 60) }

    func cost(hourlyRate: Double) -> Double { (Double(minutes) / 60.0) * hourlyRate }

    var formattedDuration: String {
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

// MARK: - View

struct TotalActivityView: View {
    let configuration: TotalActivityReport.ReceiptConfiguration
    var part: ReceiptPart = .full
    // NEUTRAL starts collapsed; the chevron opens and closes it.
    @State private var showNeutral = false
    // Categories picked by tapping rows (shown right away).
    @State private var tapped: [String: AppCategory] = [:]

    private var rate: Double { configuration.settings.hourlyRate }
    private var isStudent: Bool { configuration.settings.userMode.isStudent }
    private var degraded: Bool { configuration.isDegraded }

    // In .rest mode, apps the main app already draws as rows are skipped.
    // Must match the key written in the main app (BackfillService.swift).
    private var visibleApps: [ReportApp] {
        guard part == .rest,
              let data = UserDefaults(suiteName: "group.app.spent")?.data(forKey: "spent.receipt.hostRows"),
              let list = try? JSONDecoder().decode([ApplicationToken].self, from: data) else {
            return configuration.apps
        }
        let skip = Set(list)
        return configuration.apps.filter { app in app.token.map { !skip.contains($0) } ?? true }
    }

    private func apps(_ category: AppCategory) -> [ReportApp] {
        visibleApps.filter { (tapped[$0.id] ?? $0.category) == category }.sorted { $0.seconds > $1.seconds }
    }
    private func minutes(_ category: AppCategory) -> Int {
        apps(category).reduce(0) { $0 + $1.minutes }
    }
    private var spentCost: Double { apps(.spent).reduce(0) { $0 + $1.cost(hourlyRate: rate) } }
    private var investedCredit: Double { apps(.invested).reduce(0) { $0 + $1.cost(hourlyRate: rate) } }
    private var net: Double { spentCost - investedCredit }
    private var gpaImpact: Double {
        Double(max(0, minutes(.spent) - minutes(.invested))) / 60.0 * 0.152
    }

    @State private var printed = false

    var body: some View {
        switch part {
        case .full: fullReceipt
        case .header:
            header
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(.secondarySystemBackground))
        case .totals:
            // No side shadow here: the header and rows above have none.
            totalsBlock(shadow: false)
                .frame(maxHeight: .infinity, alignment: .top)
        case .line:
            lineOnly
        case .rest:
            restRows
        }
    }

    // Used apps the main app doesn't draw yet (Spent hasn't learned them).
    // Taps here move the row for now but can't save (Apple's sandbox).
    private var restRows: some View {
        ScrollView {
            VStack(spacing: 0) {
                section("SPENT", apps(.spent), sign: "")
                section("INVESTED", apps(.invested), sign: "-")
                neutralSection
            }
            .background(Color(.secondarySystemBackground))
            .padding(.horizontal, 20)
        }
        .background(Color(.systemBackground))
    }

    // One app's minutes and cost, next to the row the main app draws.
    private var lineOnly: some View {
        let app = configuration.apps.first
        let sign: String? = {
            switch app?.category {
            case .spent: return ""
            case .invested: return "-"
            default: return nil
            }
        }()
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(app?.formattedDuration ?? "0m")
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
            if let sign, !isStudent {
                Text(degraded ? "$--.--" : sign + currency(app?.cost(hourlyRate: rate) ?? 0))
                    .foregroundStyle(sign == "-" ? .green : .primary)
                    .blur(radius: degraded ? 3 : 0)
                    .frame(width: 70, alignment: .trailing)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
        .fixedSize(horizontal: false, vertical: true)
        // Centered in the row the main app gives it; ignore safe areas so the
        // text isn't pushed up and clipped.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .background(Color(.secondarySystemBackground))
        .ignoresSafeArea()
    }

    private var fullReceipt: some View {
        // App lines scroll; the subtotal / total block is pinned to the bottom
        // so it never scrolls out of view.
        ScrollView {
            VStack(spacing: 0) {
                header
                DashedDivider()
                if configuration.apps.isEmpty {
                    emptyState
                }
                section("SPENT", apps(.spent), sign: "")
                section("INVESTED", apps(.invested), sign: "-")
                neutralSection
                Spacer().frame(height: 12)
            }
            .background(Color(.secondarySystemBackground))
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
        .background(Color(.systemBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            pinnedTotals
        }
        // "Printing" effect: the receipt slides down out of the header.
        .offset(y: printed ? 0 : -40)
        .opacity(printed ? 1 : 0)
        .onAppear {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) { printed = true }
        }
    }

    private var pinnedTotals: some View { totalsBlock(shadow: true) }

    private func totalsBlock(shadow: Bool) -> some View {
        VStack(spacing: 0) {
            DashedDivider()
            totals
            footerNote
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(TornEdgeShape())
        .shadow(color: .black.opacity(shadow ? 0.12 : 0), radius: 8, y: -2)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .background(Color(.systemBackground))
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("SPENT")
                .font(.system(size: 22, weight: .bold, design: .monospaced))
            Text(subtitle)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            if rate > 0 {
                // Shows the rate actually used, so "$60 per day" isn't mistaken for "$60/hr".
                Text("AT \(currency(rate))/HR")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if !configuration.apps.isEmpty {
                heroTotal
                    .padding(.top, 14)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    // The big number: the first thing the eye lands on.
    private var heroTotal: some View {
        let label: String
        let value: String
        let color: Color
        if isStudent {
            label = "GPA IMPACT"
            value = String(format: "-%.2f", gpaImpact)
            color = gpaImpact > 0 ? .red : .green
        } else {
            label = net <= 0 ? "YOU EARNED" : "TOTAL DUE"
            value = net <= 0 ? "+" + currency(abs(net)) : currency(net)
            color = net <= 0 ? .green : .red
        }
        return VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(degraded ? (isStudent ? "--.--" : "$--.--") : value)
                .font(.system(size: 44, weight: .heavy, design: .monospaced))
                .foregroundStyle(color)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .blur(radius: degraded ? 6 : 0)
                .contentTransition(.numericText())
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("NOTHING SPENT YET")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
            Text("Your receipt fills in as you use your phone.")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }

    private var footerNote: some View {
        VStack(spacing: 4) {
            Text("THANK YOU FOR YOUR TIME")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
            Text("*** NO REFUNDS ***")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
        .padding(.bottom, 16) // room for the torn edge
    }

    private var subtitle: String {
        if configuration.dayCount <= 1 {
            return configuration.periodStart.formatted(date: .complete, time: .omitted).uppercased()
        }
        return "LAST \(configuration.dayCount) DAYS"
    }

    @ViewBuilder
    private var neutralSection: some View {
        let list = apps(.neutral)
        if !list.isEmpty {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showNeutral.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("NEUTRAL (\(list.count))")
                    Spacer()
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(showNeutral ? 0 : -90))
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showNeutral ? "Hide neutral apps" : "Show neutral apps")
            if showNeutral {
                ForEach(list) { app in
                    lineItem(app, sign: nil)
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [ReportApp], sign: String?) -> some View {
        if !list.isEmpty {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            ForEach(list) { app in
                lineItem(app, sign: sign)
            }
        }
    }

    // Tap a row to change its category. The row moves right away. Apple
    // sandboxes this extension, so to make the choice stick we also hand it to
    // the main app through the pasteboard (the app saves it the next time it's
    // active), besides the App Group and Keychain copies.
    private func lineItem(_ app: ReportApp, sign: String?) -> some View {
        Menu {
            ForEach(AppCategory.allCases, id: \.self) { cat in
                Button {
                    recategorize(app, to: cat)
                } label: {
                    if category(of: app) == cat {
                        Label(cat.rawValue, systemImage: "checkmark")
                    } else {
                        Text(cat.rawValue)
                    }
                }
            }
        } label: {
            lineItemRow(app, sign: sign)
        }
        .buttonStyle(.plain)
    }

    private func category(of app: ReportApp) -> AppCategory {
        tapped[app.id] ?? app.category
    }

    private func recategorize(_ app: ReportApp, to category: AppCategory) {
        withAnimation(.easeInOut(duration: 0.2)) { tapped[app.id] = category }
        guard app.bundleID != "unknown" else { return }
        TappedOverrides.set(category, for: app.bundleID)
        CategoryHandoff.send(bundleID: app.bundleID, category: category)
    }

    private func lineItemRow(_ app: ReportApp, sign: String?) -> some View {
        HStack {
            appLabel(app)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
            Spacer()
            Text(app.formattedDuration)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
            if let sign, !isStudent {
                if degraded {
                    Text("$--.--")
                        .font(.system(size: 11, design: .monospaced))
                        .blur(radius: 3)
                        .frame(width: 70, alignment: .trailing)
                } else {
                    Text(sign + currency(app.cost(hourlyRate: rate)))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(sign == "-" ? .green : .primary)
                        .frame(width: 70, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func appLabel(_ app: ReportApp) -> some View {
        if let token = app.token {
            Label(token).labelStyle(.titleAndIcon)
        } else {
            Text(app.name.uppercased())
        }
    }

    @ViewBuilder
    private var totals: some View {
        VStack(spacing: 0) {
            if isStudent {
                totalRow("TIME SPENT", value: duration(minutes(.spent)), color: .primary)
                totalRow("TIME INVESTED", value: duration(minutes(.invested)), color: .green)
                DashedDivider().padding(.vertical, 6)
                totalRow("GPA IMPACT",
                         value: degraded ? "--.--" : String(format: "-%.2f", gpaImpact),
                         color: gpaImpact > 0 ? .red : .green, bold: true)
            } else {
                totalRow("SUBTOTAL SPENT", value: degraded ? "$--.--" : currency(spentCost), color: .primary)
                totalRow("INVESTED CREDIT", value: degraded ? "$--.--" : "-" + currency(investedCredit), color: .green)
                DashedDivider().padding(.vertical, 6)
                totalRow(net <= 0 ? "YOU EARNED" : "TOTAL DUE",
                         value: degraded ? "$--.--" : (net <= 0 ? "+" + currency(abs(net)) : currency(net)),
                         color: net <= 0 ? .green : .red, bold: true)
            }
        }
        .padding(.vertical, 12)
    }

    private func totalRow(_ label: String, value: String, color: Color, bold: Bool = false) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(color)
                .blur(radius: degraded ? 3 : 0)
        }
        .font(.system(size: bold ? 13 : 11, weight: bold ? .bold : .regular, design: .monospaced))
        .padding(.horizontal, 16)
        .padding(.vertical, 3)
    }

    private func currency(_ value: Double) -> String {
        value.formatted(.currency(code: Locale.current.currency?.identifier ?? "USD"))
    }

    private func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

// MARK: - Paper details

/// Rectangle with a torn, zigzag bottom edge, like a till receipt.
struct TornEdgeShape: Shape {
    var toothWidth: CGFloat = 12
    var toothHeight: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        let count = max(1, Int(rect.width / toothWidth))
        let w = rect.width / CGFloat(count)
        for i in 0..<count {
            let x = rect.maxX - CGFloat(i) * w
            p.addLine(to: CGPoint(x: x - w / 2, y: rect.maxY - toothHeight))
            p.addLine(to: CGPoint(x: x - w, y: rect.maxY))
        }
        p.closeSubpath()
        return p
    }
}

/// Dashed rule used between receipt sections.
struct DashedDivider: View {
    var body: some View {
        Line()
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .foregroundStyle(Color(.separator))
            .frame(height: 1)
            .padding(.horizontal, 12)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

// MARK: - Local type mirrors
// These must match the Codable layout of the identically-named types in the main app target.

enum AppCategory: String, Codable, CaseIterable {
    case spent = "Spent"
    case invested = "Invested"
    case neutral = "Neutral"
}

enum GPAScale: Double, Codable, CaseIterable {
    case us = 4.0
    case au = 7.0
    case uk = 100.0
}

enum UserMode: Codable, Equatable {
    case standard(hourlyRate: Double)
    case student(currentGPA: Double, scale: GPAScale)

    var isStudent: Bool {
        if case .student = self { return true }
        return false
    }
}

struct SpentSettings: Codable {
    var wage: Double = 20.0
    var ratePeriod: RatePeriod = .hourly
    var userMode: UserMode = .standard(hourlyRate: 20.0)

    // Must match SpentSettings.hourlyRate in the main app.
    var hourlyRate: Double {
        guard !userMode.isStudent, ratePeriod.hours > 0 else { return 0 }
        return wage / ratePeriod.hours
    }

    static func load() -> SpentSettings {
        let defaults = UserDefaults(suiteName: "group.app.spent")
        guard let data = defaults?.data(forKey: "spent.settings"),
              let settings = try? JSONDecoder().decode(SpentSettings.self, from: data) else {
            return SpentSettings()
        }
        return settings
    }

    enum RatePeriod: String, Codable, CaseIterable {
        case hourly = "Hourly"
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"
        var hours: Double {
            switch self { case .hourly: 1; case .daily: 8; case .weekly: 40; case .monthly: 160 }
        }
    }
}

// Must match TokenCategory in the main app (CategoryClassifier.swift).
struct TokenCategory: Codable {
    var token: ApplicationToken
    var category: AppCategory
    var updated: Date? = nil
}

// Must match TappedOverrides in the main app (CategoryClassifier.swift).
// Categories chosen by tapping a receipt row, keyed by bundle ID.
//
// The App Group copy this extension writes stays in its sandbox and is wiped
// every time the app updates, so each choice is also kept in the Keychain,
// which survives updates. Reads merge both; the App Group copy wins.
enum TappedOverrides {
    static let key = "spent.categoryOverrides.tapped"
    static let datesKey = "spent.categoryOverrides.tapped.dates"
    private static let keychainService = "app.spent.report"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func all() -> [String: AppCategory] {
        var map = decode([String: AppCategory].self, readKeychain(key)) ?? [:]
        map.merge(decode([String: AppCategory].self, defaults?.data(forKey: key)) ?? [:]) { _, new in new }
        return map
    }

    /// When each tap happened, keyed by bundle ID.
    static func dates() -> [String: Date] {
        var map = decode([String: Date].self, readKeychain(datesKey)) ?? [:]
        map.merge(decode([String: Date].self, defaults?.data(forKey: datesKey)) ?? [:]) { _, new in new }
        return map
    }

    static func set(_ category: AppCategory, for bundleID: String) {
        var map = all()
        map[bundleID] = category
        var times = dates()
        times[bundleID] = .now
        save(map, key)
        save(times, datesKey)
    }

    private static func save<T: Encodable>(_ value: T, _ account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults?.set(data, forKey: account)
        writeKeychain(data, account)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: account]
    }

    private static func readKeychain(_ account: String) -> Data? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func writeKeychain(_ data: Data, _ account: String) {
        let update = [kSecValueData as String: data]
        if SecItemUpdate(baseQuery(account) as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = baseQuery(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

// Hands a receipt-row choice to the main app via the pasteboard, which may be
// the one channel out of this sandbox. Format must match CategoryHandoff in
// the main app (CategoryClassifier.swift).
enum CategoryHandoff {
    static let prefix = "spent-category:"
    static func send(bundleID: String, category: AppCategory) {
        UIPasteboard.general.string = "\(prefix)\(bundleID)|\(category.rawValue)|\(Date().timeIntervalSince1970)"
    }
}

// Category lookup, in priority order:
// 0/1. receipt row tap (bundle ID) or the "+" page menu (token), whichever
//      the user picked most recently
// (an older tap with no date loses to any dated "+" page choice)
// 2. legacy bundle-ID override
// 3. smart default: social / video / games -> Spent, else Neutral
// Do NOT use categoryActivity.category.localizedDisplayName — crashes for
// individual (non-family) authorization.
struct ReportClassifier {
    var tokenOverrides: [TokenCategory] = []
    var bundleOverrides: [String: AppCategory] = [:]
    var tappedOverrides: [String: AppCategory] = [:]
    var tappedDates: [String: Date] = [:]

    private struct LegacyOverrides: Codable { var overrides: [String: AppCategory] = [:] }

    static func load() -> ReportClassifier {
        let defaults = UserDefaults(suiteName: "group.app.spent")
        var c = ReportClassifier()
        c.tappedOverrides = TappedOverrides.all()
        c.tappedDates = TappedOverrides.dates()
        // Choices the main app saved from a pasteboard handoff (its own keys,
        // which this extension never writes). Newest choice per app wins.
        // Must match HandoffOverrides in the main app (CategoryClassifier.swift).
        if let data = defaults?.data(forKey: "spent.categoryOverrides.handoff"),
           let handoff = try? JSONDecoder().decode([String: AppCategory].self, from: data) {
            var handoffDates: [String: Date] = [:]
            if let d = defaults?.data(forKey: "spent.categoryOverrides.handoff.dates"),
               let saved = try? JSONDecoder().decode([String: Date].self, from: d) { handoffDates = saved }
            for (bundle, cat) in handoff {
                let when = handoffDates[bundle] ?? .distantPast
                if when >= (c.tappedDates[bundle] ?? .distantPast) {
                    c.tappedOverrides[bundle] = cat
                    c.tappedDates[bundle] = when
                }
            }
        }
        if let data = defaults?.data(forKey: "spent.categoryOverrides.tokens"),
           let list = try? JSONDecoder().decode([TokenCategory].self, from: data) {
            c.tokenOverrides = list
        }
        if let data = defaults?.data(forKey: "spent.categoryOverrides"),
           let legacy = try? JSONDecoder().decode(LegacyOverrides.self, from: data) {
            c.bundleOverrides = legacy.overrides
        }
        return c
    }

    func classify(token: ApplicationToken?, bundleID: String) -> AppCategory {
        let match = token.flatMap { t in tokenOverrides.first(where: { $0.token == t }) }
        if let tapped = tappedOverrides[bundleID] {
            // A "+" page choice made after the tap wins.
            if let match, let picked = match.updated,
               picked > (tappedDates[bundleID] ?? .distantPast) {
                return match.category
            }
            return tapped
        }
        if let match { return match.category }
        if let override = bundleOverrides[bundleID] { return override }
        return Self.heuristic(bundleID: bundleID)
    }

    // Smart default for apps the user never categorized: social, video and
    // games start as Spent, everything else starts as Neutral. Bundle IDs only,
    // because Apple's category name crashes the extension (see above).
    static func heuristic(bundleID: String) -> AppCategory {
        let id = bundleID.lowercased()
        if spentExact.contains(id) { return .spent }
        if spentPrefixes.contains(where: { id.hasPrefix($0) }) { return .spent }
        if spentKeywords.contains(where: { id.contains($0) }) { return .spent }
        return .neutral
    }

    // Social
    private static let socialKeywords = [
        "facebook", "instagram", "burbn", "twitter", "atebits", "snapchat", "toyopagroup",
        "tiktok", "musically", "zhiliaoapp", "bytedance", "reddit", "discord",
        "pinterest", "tumblr", "bereal", "lemon8", "bluesky", "mastodon",
        "telegram", "whatsapp", "messenger", "wechat", "tencent.xin"
    ]
    // Entertainment / video
    private static let videoKeywords = [
        "youtube", "netflix", "hulu", "disneyplus", "disney.plus", "twitch",
        "primevideo", "hbo", "wbd", "peacock", "paramount", "cbs.app",
        "crunchyroll", "plutotv", "tubi", "vimeo", "rumble"
    ]
    // Games
    private static let gameKeywords = [
        "roblox", "minecraft", "mojang", "fortnite", "epicgames", "supercell",
        "candycrush", "pokemon", "niantic", "mihoyo", "hoyoverse", "genshin",
        "pubg", "callofduty", "activision", "miniclip", "rovio", "zynga",
        "playrix", "scopely", "moonactive", "playtika", "voodoo", "ketchapp", "game"
    ]
    private static let spentKeywords = socialKeywords + videoKeywords + gameKeywords
    private static let spentPrefixes = ["com.king.", "com.ea.", "com.tencent.ig", "com.amazon.aiv", "com.chess."]
    private static let spentExact: Set<String> = ["com.apple.tv", "com.apple.arcade"]
}
