import SwiftUI

struct ReceiptView: View {
    @Environment(AppViewModel.self) private var appVM
    @State private var showCalendar = false
    @State private var showRecategorize = false

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > 700 {
                HStack(spacing: 0) {
                    receiptPane
                        .frame(maxWidth: .infinity)
                    Divider()
                    statsPanel
                        .frame(width: 300)
                }
            } else {
                receiptPane
            }
        }
        .background(Color(.systemBackground))
        .fullScreenCover(isPresented: Bindable(appVM).isShowingSettings) {
            SettingsView()
        }
        .sheet(isPresented: Bindable(appVM).isShowingPaywall) {
            PaywallView()
        }
    }

    private var receiptPane: some View {
        VStack(spacing: 0) {
            headerBar
            periodToggle
            // The receipt itself is drawn by the SpentActivityReport extension —
            // the only place iOS lets exact Screen Time data be shown.
            ReceiptReportView(period: appVM.selectedPeriod, refreshID: appVM.reportRefreshID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if appVM.isDegraded {
                Button { appVM.isShowingPaywall = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                        Text("UNLOCK YOUR RECEIPT")
                    }
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(.primary)
                    .foregroundStyle(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .padding(.horizontal, 20)
            }
            recategorizeButton
            streakRow
            trialBanner
        }
        .padding(.bottom, 12)
    }

    // Receipt rows can't be tapped to save (Apple's sandbox), so this opens
    // Apple's app picker to change any app to Spent / Neutral / Invested.
    private var recategorizeButton: some View {
        Button { showRecategorize = true } label: {
            Text("CHANGE AN APP'S CATEGORY")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .underline()
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 4)
        .sheet(isPresented: $showRecategorize) {
            RecategorizeView()
        }
    }

    private var headerBar: some View {
        HStack {
            Button {
                appVM.isShowingAppSelection = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.primary)
            }
            .padding(.leading, 20)
            Spacer()
            Button {
                appVM.isShowingSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.primary)
            }
            .padding(.trailing, 20)
        }
        .frame(height: 50)
        .sheet(isPresented: Bindable(appVM).isShowingAppSelection) {
            AppSelectionView()
        }
    }

    private var periodToggle: some View {
        HStack(spacing: 0) {
            ForEach(ReceiptPeriod.allCases, id: \.self) { period in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appVM.selectedPeriod = period
                    }
                } label: {
                    Text(period.rawValue.uppercased())
                        .font(.system(.caption, design: .monospaced, weight: appVM.selectedPeriod == period ? .bold : .regular))
                        .foregroundStyle(appVM.selectedPeriod == period ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var trialBanner: some View {
        if !appVM.storeKit.isSubscribed, let trialStart = appVM.trialStartDate {
            let daysUsed = Calendar.current.dateComponents([.day], from: trialStart, to: .now).day ?? 0
            let daysLeft = max(0, 7 - daysUsed)
            if daysLeft > 0 {
                Button { appVM.isShowingPaywall = true } label: {
                    Text("FREE TRIAL — \(daysLeft) DAY\(daysLeft == 1 ? "" : "S") LEFT")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
        }
    }

    private var streakRow: some View {
        HStack {
            Spacer()
            Text("STREAK: \u{1F525} \(appVM.streak.currentStreak) DAYS")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var statsPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("STATS")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .padding(.top, 60)

            VStack(alignment: .leading, spacing: 8) {
                Text("CURRENT STREAK")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("\u{1F525} \(appVM.streak.currentStreak) days")
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("BEST STREAK")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("\(appVM.streak.longestStreak) days")
                    .font(.system(size: 18, design: .monospaced))
            }

            Spacer()
        }
        .padding(.horizontal, 24)
    }
}
