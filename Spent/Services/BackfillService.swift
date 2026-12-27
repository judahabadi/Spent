import SwiftUI
import DeviceActivity
import FamilyControls
import ManagedSettings

// Hosts the receipt that the SpentActivityReport extension draws.
//
// Apple sandboxes DeviceActivityReport extensions: they can read the App Group
// but cannot send usage data back to the app. So instead of reading numbers
// out of the extension, the app embeds the extension's view, and the extension
// renders the whole receipt (exact minutes, real app names and icons).
// (File name kept from the old 30-day backfill, which can't work for the same reason.)

extension DeviceActivityReport.Context {
    static let totalActivity = Self("totalActivity")
    // Pieces of the receipt used when apps are picked with "+", so the app can
    // draw the app rows itself and save category taps. Must match the extension.
    static let receiptHeader = Self("receiptHeader")
    static let receiptTotals = Self("receiptTotals")
    static let receiptLine = Self("receiptLine")
    static let receiptRest = Self("receiptRest")
}

enum ReceiptFilter {
    static func make(period: ReceiptPeriod, includeAllDevices: Bool, apps: Set<ApplicationToken>) -> DeviceActivityFilter {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let start = cal.date(byAdding: .day, value: -(period.days - 1), to: today) ?? today
        let segment = DeviceActivityFilter.SegmentInterval.daily(during: DateInterval(start: start, end: .now))
        let devices: DeviceActivityFilter.Devices = includeAllDevices ? .all : .init([.iPhone])
        if apps.isEmpty {
            return DeviceActivityFilter(segment: segment, users: .all, devices: devices)
        }
        return DeviceActivityFilter(segment: segment, users: .all, devices: devices, applications: apps)
    }
}

struct ReceiptReportView: View {
    let period: ReceiptPeriod
    let refreshID: UUID
    // Off by default: count only this iPhone's usage, not an iPad/Mac on the same Apple ID.
    @AppStorage("spent.includeAllDevices", store: UserDefaults(suiteName: "group.app.spent"))
    private var includeAllDevices = false

    @Environment(AppViewModel.self) private var appVM
    @State private var showSetup = false
    @State private var setupSelection = FamilyActivitySelection(includeEntireCategory: true)

    var body: some View {
        let all = AllAppTokens.all()
        if all.isEmpty {
            // Before the one-time setup: the extension draws every used app.
            // Taps there can't save (Apple's sandbox), so offer the setup.
            VStack(spacing: 0) {
                Button { showSetup = true } label: {
                    Text("MAKE CATEGORY TAPS SAVE: SELECT ALL APPS ONCE")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                DeviceActivityReport(.totalActivity,
                                     filter: ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: []))
                    .id(refreshID)
            }
            .sheet(isPresented: $showSetup) { setupSheet }
        } else {
            // After setup: the app draws each used app it knows, so taps save;
            // the extension draws the rest, skipping the ones listed here.
            let used = UsedApps.tokens(for: period, from: all)
            let _ = HostRows.save(used)
            PickedReceiptView(period: period, refreshID: refreshID,
                              apps: used,
                              filterApps: all,
                              includeAllDevices: includeAllDevices)
        }
    }

    private var setupSheet: some View {
        NavigationStack {
            FamilyActivityPicker(footerText: "Tap \"All Apps & Categories\" at the top, then Save. Spent only uses this to list your apps.",
                                 selection: $setupSelection)
                .navigationTitle("Select All Apps")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showSetup = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let tokens = Array(setupSelection.applicationTokens)
                            AllAppTokens.save(tokens)
                            appVM.screenTime.setupUsedTracking(tokens: tokens)
                            showSetup = false
                            appVM.reportRefreshID = UUID()
                        }
                    }
                }
        }
    }
}

// Every app on the phone, from the one-time "Select all" setup (Apple's picker
// with includeEntireCategory, so whole categories come back as app tokens).
enum AllAppTokens {
    private static let key = "spent.apps.all"
    private static var suite: UserDefaults? { UserDefaults(suiteName: "group.app.spent") }

    static func all() -> [ApplicationToken] {
        guard let data = suite?.data(forKey: key),
              let list = try? JSONDecoder().decode([ApplicationToken].self, from: data) else { return [] }
        return list
    }

    static func save(_ tokens: [ApplicationToken]) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        suite?.set(data, forKey: key)
    }
}

// The apps the main app is drawing as rows right now. The extension's
// "receiptRest" part skips these. Must match the key read in the extension.
enum HostRows {
    static func save(_ tokens: [ApplicationToken]) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        UserDefaults(suiteName: "group.app.spent")?.set(data, forKey: "spent.receipt.hostRows")
    }
}

// Which apps were used (1+ minute) on which days. SpentActivityMonitor writes
// "spent.used.<yyyy-MM-dd>" = [index into AllAppTokens] when an app's 1-minute
// event fires. Lets the receipt hide apps with 0 minutes.
enum UsedApps {
    static func key(_ day: String) -> String { "spent.used.\(day)" }

    static func tokens(for period: ReceiptPeriod, from all: [ApplicationToken]) -> [ApplicationToken] {
        let defaults = UserDefaults(suiteName: "group.app.spent")
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        var used = Set<Int>()
        for offset in 0..<period.days {
            guard let day = cal.date(byAdding: .day, value: -offset, to: today) else { continue }
            let list = defaults?.array(forKey: key(ThresholdDataStore.dayStamp(day))) as? [Int] ?? []
            used.formUnion(list)
        }
        return all.enumerated().filter { used.contains($0.offset) }.map(\.element)
    }
}

// The receipt for picked apps. The extension draws the header, each row's
// minutes and cost, and the totals (the only place exact Screen Time numbers
// can be shown). The app draws everything tappable: app names and the
// Spent / Neutral / Invested menu, which saves to the App Group.
struct PickedReceiptView: View {
    @Environment(AppViewModel.self) private var appVM
    let period: ReceiptPeriod
    let refreshID: UUID
    let apps: [ApplicationToken]
    var filterApps: [ApplicationToken] = []
    let includeAllDevices: Bool
    @State private var showNeutral = false

    // Header, totals and the rest of the rows cover every app.
    private var allFilter: DeviceActivityFilter {
        ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: [])
    }

    private func lineFilter(_ token: ApplicationToken) -> DeviceActivityFilter {
        ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: [token])
    }

    // nil = Auto (no saved choice; the extension guesses from the bundle ID).
    private func tokens(in category: AppCategory?) -> [ApplicationToken] {
        apps.filter { TokenCategoryStore.storedCategory(for: $0) == category }
    }

    private var totalsID: String { "\(refreshID)-\(appVM.categoryRefreshID)" }
    private static let rowHeight: CGFloat = 40

    // Rough height of the app-drawn rows, so they take only the room they need.
    private var hostRowsHeight: CGFloat {
        let groups: [[ApplicationToken]] = [tokens(in: .spent), tokens(in: .invested), tokens(in: nil)]
        let neutral = tokens(in: .neutral)
        let titles = groups.filter { !$0.isEmpty }.count + (neutral.isEmpty ? 0 : 1)
        let rows = groups.reduce(0) { $0 + $1.count } + (showNeutral ? neutral.count : 0)
        return CGFloat(titles) * 30 + CGFloat(rows) * Self.rowHeight + 8
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                DeviceActivityReport(.receiptHeader, filter: allFilter)
                    .frame(height: 190)
                    .allowsHitTesting(false)
                    .id(totalsID)
                    .padding(.horizontal, 20)
                // Apps Spent knows: drawn by the app, so category taps save.
                if !apps.isEmpty {
                    ScrollView {
                        VStack(spacing: 0) {
                            section("SPENT", tokens(in: .spent))
                            section("INVESTED", tokens(in: .invested))
                            section("AUTO", tokens(in: nil))
                            neutralSection
                        }
                        .background(Color(.secondarySystemBackground))
                        .padding(.horizontal, 20)
                    }
                    .frame(height: min(hostRowsHeight, geo.size.height * 0.5))
                }
                // Every other used app, drawn by the extension (never empty
                // while Spent is still learning which apps you use).
                DeviceActivityReport(.receiptRest, filter: allFilter)
                    .frame(maxHeight: .infinity)
                    .id(totalsID)
                DeviceActivityReport(.receiptTotals, filter: allFilter)
                    .frame(height: 150)
                    .allowsHitTesting(false)
                    .id(totalsID)
            }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [ApplicationToken]) -> some View {
        if !list.isEmpty {
            sectionTitle(title)
            ForEach(list, id: \.self) { row($0) }
        }
    }

    @ViewBuilder
    private var neutralSection: some View {
        let list = tokens(in: .neutral)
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
            if showNeutral {
                ForEach(list, id: \.self) { row($0) }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }

    // Tap a row to change its category. Saved by the app, so it sticks.
    private func row(_ token: ApplicationToken) -> some View {
        let current = TokenCategoryStore.storedCategory(for: token)
        return HStack(spacing: 8) {
            Menu {
                ForEach(AppCategory.allCases, id: \.self) { cat in
                    Button {
                        appVM.setCategory(cat, for: token)
                    } label: {
                        if current == cat { Label(cat.rawValue, systemImage: "checkmark") } else { Text(cat.rawValue) }
                    }
                }
                Button {
                    appVM.clearCategories([token])
                } label: {
                    if current == nil { Label("Auto", systemImage: "checkmark") } else { Text("Auto") }
                }
            } label: {
                HStack {
                    Label(token)
                        .labelStyle(.titleAndIcon)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Minutes and cost for this one app, drawn by the extension.
            // Redraws only when this row's category changes (no blink).
            DeviceActivityReport(.receiptLine, filter: lineFilter(token))
                .frame(width: 140, height: Self.rowHeight)
                .allowsHitTesting(false)
                .id("\(refreshID)-\(current?.rawValue ?? "auto")")
        }
        .frame(height: Self.rowHeight)
        .padding(.horizontal, 16)
    }
}

private struct HLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

private struct HostDashedDivider: View {
    var body: some View {
        HLine()
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .foregroundStyle(Color(.separator))
            .frame(height: 1)
            .padding(.horizontal, 12)
    }
}

// MARK: - History browser (days scored from the monitor's daily archive)

struct HistoryListView: View {
    @Environment(AppViewModel.self) private var appVM

    var body: some View {
        List {
            if appVM.receiptHistory.isEmpty {
                Text("No history yet. Each finished day is added here automatically.")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(appVM.receiptHistory) { receipt in
                        HStack {
                            Text(receipt.date.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 13, design: .monospaced))
                            Spacer()
                            Text(
                                receipt.isProfitDay
                                    ? "+\(CalculationEngine.formatCurrency(abs(receipt.netTotal)))"
                                    : CalculationEngine.formatCurrency(receipt.netTotal)
                            )
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(receipt.isProfitDay ? .green : .red)
                        }
                    }
                } footer: {
                    Text("Estimates from your tracked apps. The receipt shows exact Screen Time.")
                }
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .fontDesign(.monospaced)
    }
}
