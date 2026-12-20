import Foundation
import WidgetKit
import SwiftUI

// Timeline entry
struct SpentEntry: TimelineEntry {
    let date: Date
    let spentCost: Double
    let investedCredit: Double
    let netTotal: Double
    let topOffender: String
    let streak: Int
    let isDegraded: Bool
    let weeklyData: [DailyTotal] // for large widget

    struct DailyTotal: Identifiable {
        let id = UUID()
        let date: Date
        let net: Double
    }

    static let placeholder = SpentEntry(
        date: .now,
        spentCost: 14.20,
        investedCredit: 3.80,
        netTotal: 10.40,
        topOffender: "Instagram",
        streak: 5,
        isDegraded: false,
        weeklyData: []
    )
}

extension SpentEntry {
    // Shown before the user has picked apps — never fake numbers.
    static let empty = SpentEntry(
        date: .now, spentCost: 0, investedCredit: 0, netTotal: 0,
        topOffender: "Open Spent to start", streak: 0, isDegraded: false, weeklyData: []
    )
}

// Timeline provider — reads from shared App Group
struct SpentProvider: TimelineProvider {
    func placeholder(in context: Context) -> SpentEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping (SpentEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SpentEntry>) -> Void) {
        let entry = loadEntry()
        // Refresh every 15 minutes
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: .now)!
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    // Computes today's totals live from the per-app threshold counters written by
    // SpentActivityMonitor (which also reloads this widget as they change), using
    // the categories and hourly rate the app publishes to the App Group.
    // Note: the widget can't show app names — Screen Time tokens only render in
    // the app and its report extension — so "top offender" is shown as time.
    private func loadEntry() -> SpentEntry {
        guard let defaults = UserDefaults(suiteName: "group.app.spent"),
              defaults.integer(forKey: "spent.apps.count") > 0 else {
            return .empty
        }

        let count = defaults.integer(forKey: "spent.apps.count")
        let isToday = defaults.string(forKey: "spent.threshold.resetDay") == Self.dayStamp(.now)
        let categories = (defaults.array(forKey: "spent.widget.categories") as? [String]) ?? []
        let rate = defaults.double(forKey: "spent.widget.hourlyRate")

        var spentMinutes = 0
        var investedMinutes = 0
        var topSpent = 0
        if isToday {
            for i in 0..<count {
                let m = defaults.integer(forKey: "spent.threshold.app\(i)")
                let category = i < categories.count ? categories[i] : "Spent"
                if category == "Spent" {
                    spentMinutes += m
                    topSpent = max(topSpent, m)
                } else if category == "Invested" {
                    investedMinutes += m
                }
            }
        }

        let spentCost = Double(spentMinutes) / 60.0 * rate
        let investedCredit = Double(investedMinutes) / 60.0 * rate

        var weekly: [SpentEntry.DailyTotal] = []
        if let data = defaults.data(forKey: "spent.widget.week"),
           let days = try? JSONDecoder().decode([WidgetDay].self, from: data) {
            weekly = days.map { SpentEntry.DailyTotal(date: $0.date, net: $0.net) }
        }

        return SpentEntry(
            date: .now,
            spentCost: spentCost,
            investedCredit: investedCredit,
            netTotal: spentCost - investedCredit,
            topOffender: topSpent > 0 ? Self.duration(topSpent) + " on one app" : "—",
            streak: defaults.integer(forKey: "currentStreak"),
            isDegraded: defaults.bool(forKey: "spent.isDegraded"),
            weeklyData: weekly
        )
    }

    private static func dayStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }
}

// Must match WidgetDay in the main app (AppViewModel.swift).
struct WidgetDay: Codable {
    var date: Date
    var net: Double
}

// MARK: - Widget

struct SpentWidget: Widget {
    let kind = "SpentWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SpentProvider()) { entry in
            SpentWidgetEntryView(entry: entry)
                // Required on iOS 17+, otherwise the widget shows an
                // "adopt containerBackground API" placeholder.
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Spent")
        .description("Track your screen time cost.")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryInline, .accessoryCircular, .accessoryRectangular,
        ])
        .contentMarginsDisabled()
    }
}

// MARK: - Views

struct SpentWidgetEntryView: View {
    let entry: SpentEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .systemSmall: smallView
        case .systemMedium: mediumView
        case .systemLarge: largeView
        case .accessoryInline: inlineView
        case .accessoryCircular: circularView
        case .accessoryRectangular: rectangularView
        default: smallView
        }
    }

    // Small: Invested vs Spent split
    private var smallView: some View {
        ZStack {
            Color(.systemBackground)
            if entry.isDegraded {
                paywallPrompt
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("SPENT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Circle().fill(.red).frame(width: 5, height: 5)
                            Text(formatted(entry.spentCost))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                        }
                        Text("spent")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Circle().fill(.green).frame(width: 5, height: 5)
                            Text(formatted(entry.investedCredit))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(.green)
                        }
                        Text("invested")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                    Text("🔥 \(entry.streak)d")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
            }
        }
    }

    // Medium: split + top offender
    private var mediumView: some View {
        ZStack {
            Color(.systemBackground)
            if entry.isDegraded {
                paywallPrompt
            } else {
                HStack(spacing: 0) {
                    // Left: split
                    VStack(alignment: .leading, spacing: 8) {
                        Text("TODAY")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        amountRow(label: "SPENT", amount: entry.spentCost, color: .red)
                        amountRow(label: "INVESTED", amount: entry.investedCredit, color: .green)
                        Divider()
                        HStack {
                            Text(entry.netTotal > 0 ? "DUE" : "EARNED")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(formatted(abs(entry.netTotal)))
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(entry.netTotal > 0 ? .red : .green)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)

                    Divider()

                    // Right: top offender + streak
                    VStack(alignment: .leading, spacing: 8) {
                        Text("BIGGEST DRAIN")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(entry.topOffender)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .lineLimit(2)
                        Spacer()
                        Text("🔥 \(entry.streak) day streak")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // Large: 7-day trend chart
    private var largeView: some View {
        ZStack {
            Color(.systemBackground)
            if entry.isDegraded {
                paywallPrompt
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("7-DAY SPENDING")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 16)

                    // Simple bar chart
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(entry.weeklyData) { day in
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(day.net > 0 ? Color.red.opacity(0.8) : Color.green.opacity(0.8))
                                    .frame(height: max(8, CGFloat(abs(day.net)) * 2))
                                Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 80)
                    .padding(.horizontal, 16)

                    Divider()

                    // Today summary
                    HStack {
                        amountRow(label: "TODAY SPENT", amount: entry.spentCost, color: .red)
                        Spacer()
                        amountRow(label: "INVESTED", amount: entry.investedCredit, color: .green)
                    }
                    .padding(.horizontal, 16)

                    Spacer()
                    Text("🔥 \(entry.streak) day streak")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
        }
    }

    // MARK: Lock Screen

    private var dueLabel: String {
        entry.netTotal > 0 ? formatted(entry.netTotal) : "+" + formatted(abs(entry.netTotal))
    }

    // "🧾 $14.20 spent today" above the clock.
    private var inlineView: some View {
        Group {
            if entry.isDegraded {
                Text("Spent · unlock your receipt")
            } else {
                Text("\(Image(systemName: "receipt")) \(dueLabel) \(entry.netTotal > 0 ? "spent" : "earned") today")
            }
        }
    }

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: "receipt")
                    .font(.system(size: 11, weight: .semibold))
                Text(entry.isDegraded ? "--" : shortAmount(entry.netTotal))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
            .padding(4)
        }
    }

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(entry.netTotal > 0 ? "SPENT TODAY" : "EARNED TODAY")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .widgetAccentable()
            Text(entry.isDegraded ? "$--.--" : dueLabel)
                .font(.system(size: 20, weight: .heavy, design: .monospaced))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(entry.streak > 0 ? "🔥 \(entry.streak)-day streak" : entry.topOffender)
                .font(.system(size: 10, design: .monospaced))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "$14" / "$1.2k" — fits the tiny circular widget.
    private func shortAmount(_ value: Double) -> String {
        let v = abs(value)
        let sign = value < 0 ? "+" : ""
        if v >= 1000 { return sign + String(format: "$%.1fk", v / 1000) }
        return sign + String(format: "$%.0f", v)
    }

    private var paywallPrompt: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
            Text("Unlock the full receipt.\n$1/mo")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func amountRow(label: String, amount: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(formatted(amount))
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
    }

    private func formatted(_ amount: Double) -> String {
        String(format: "$%.2f", amount)
    }
}
