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
}

struct ReceiptReportView: View {
    let period: ReceiptPeriod
    let refreshID: UUID
    // Off by default: count only this iPhone's usage, not an iPad/Mac on the same Apple ID.
    @AppStorage("spent.includeAllDevices", store: UserDefaults(suiteName: "group.app.spent"))
    private var includeAllDevices = false

    private var filter: DeviceActivityFilter {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let start = cal.date(byAdding: .day, value: -(period.days - 1), to: today) ?? today
        let segment = DeviceActivityFilter.SegmentInterval.daily(during: DateInterval(start: start, end: .now))
        let devices: DeviceActivityFilter.Devices = includeAllDevices ? .all : .init([.iPhone])
        // Apps picked with the receipt's "+" are the only ones shown. With none
        // picked, the receipt shows every app actually used.
        let picked = Set(ListedAppTokens.all())
        if picked.isEmpty {
            return DeviceActivityFilter(segment: segment, users: .all, devices: devices)
        }
        return DeviceActivityFilter(segment: segment, users: .all, devices: devices, applications: picked)
    }

    var body: some View {
        DeviceActivityReport(.totalActivity, filter: filter)
            .id(refreshID)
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
