import SwiftUI

struct ReceiptView: View {
    @Environment(AppViewModel.self) private var appVM
    @State private var showCalendar = false
    @State private var showAppsList = false
    @State private var shareImage: ShareImage?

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
                // A soft "print" tap whenever a fresh receipt is drawn.
                .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: appVM.reportRefreshID)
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
            // Receipt rows can't save a category (Apple's sandbox), so this
            // opens the app's own list, where choices are saved.
            Button { showAppsList = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                    Text("EDIT CATEGORIES")
                }
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(.vertical, 8)
                .padding(.horizontal, 14)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.4), lineWidth: 1))
            }
            streakRow
            trialBanner
        }
        .padding(.bottom, 12)
    }

    private var headerBar: some View {
        HStack {
            // Receipt rows can't be tapped to save (Apple's sandbox), so the
            // plus button opens a list of every app with a category menu.
            Button {
                showAppsList = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.primary)
            }
            .padding(.leading, 20)
            Spacer()
            // Share today's totals (only when the receipt is unlocked).
            if !appVM.isDegraded && appVM.selectedPeriod == .daily {
                Button {
                    shareToday()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(.primary)
                }
                .padding(.trailing, 16)
                .accessibilityLabel("Share today's receipt")
            }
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
        .sheet(isPresented: $showAppsList) {
            AppsListView()
        }
        .sheet(item: $shareImage) { item in
            ShareSheet(items: [item.image])
                .presentationDetents([.medium, .large])
        }
    }

    @MainActor
    private func shareToday() {
        let card = ShareCardView(receipt: appVM.todayReceipt, streak: appVM.streak.currentStreak)
        if let image = card.renderImage() {
            shareImage = ShareImage(image: image)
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
        .sensoryFeedback(.selection, trigger: appVM.selectedPeriod)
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
            if appVM.streak.currentStreak > 0 {
                Text("\u{1F525} \(appVM.streak.currentStreak)-DAY STREAK")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground), in: Capsule())
            }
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
