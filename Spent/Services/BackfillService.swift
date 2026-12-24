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

    var body: some View {
        // Apps picked with the receipt's "+": the app draws their rows itself,
        // so tapping a row saves its category. With none picked, the extension
        // draws the whole receipt for every app used (rows can't save there).
        let picked = ListedAppTokens.all()
        if picked.isEmpty {
            DeviceActivityReport(.totalActivity,
                                 filter: ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: []))
                .id(refreshID)
        } else {
            PickedReceiptView(period: period, refreshID: refreshID, apps: picked, includeAllDevices: includeAllDevices)
        }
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
    let includeAllDevices: Bool
    @State private var showNeutral = false

    private var allFilter: DeviceActivityFilter {
        ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: Set(apps))
    }

    private func lineFilter(_ token: ApplicationToken) -> DeviceActivityFilter {
        ReceiptFilter.make(period: period, includeAllDevices: includeAllDevices, apps: [token])
    }

    // nil = Auto (no saved choice; the extension guesses from the bundle ID).
    private func tokens(in category: AppCategory?) -> [ApplicationToken] {
        apps.filter { TokenCategoryStore.storedCategory(for: $0) == category }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    DeviceActivityReport(.receiptHeader, filter: allFilter)
                        .frame(height: 190)
                        .allowsHitTesting(false)
                        .id(refreshID)
                    HostDashedDivider()
                    section("SPENT", tokens(in: .spent))
                    section("INVESTED", tokens(in: .invested))
                    section("AUTO", tokens(in: nil))
                    neutralSection
                    Spacer().frame(height: 12)
                }
                .background(Color(.secondarySystemBackground))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            DeviceActivityReport(.receiptTotals, filter: allFilter)
                .frame(height: 150)
                .allowsHitTesting(false)
                .id(refreshID)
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
            DeviceActivityReport(.receiptLine, filter: lineFilter(token))
                .frame(width: 140, height: 22)
                .allowsHitTesting(false)
                .id(refreshID)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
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
