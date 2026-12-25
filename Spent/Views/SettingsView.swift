import SwiftUI
import FamilyControls

struct SettingsView: View {
    @Environment(AppViewModel.self) private var appVM
    @Environment(\.dismiss) private var dismiss
    @State private var showDeleteConfirm = false
    @State private var showAppSelection = false
    @State private var showPaywall = false
    @State private var restoreMessage: String?
    @State private var versionTaps = 0
    @AppStorage("spent.includeAllDevices", store: UserDefaults(suiteName: "group.app.spent"))
    private var includeAllDevices = false

    var body: some View {
        NavigationStack {
            List {
                rateSection
                trackedAppsSection
                notificationsSection
                securitySection
                accountSection
                subscriptionSection
                dataSection
                legalSection
                diagnosticSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 14, design: .monospaced))
                }
            }
            .sheet(isPresented: $showPaywall) {
                PaywallView()
            }
            .confirmationDialog("Delete Account", isPresented: $showDeleteConfirm) {
                Button("Delete Account", role: .destructive) {
                    Task {
                        await appVM.deleteAccount()
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes your account and all data. This cannot be undone.")
            }
        }
        .fontDesign(.monospaced)
    }

    // MARK: - Sections

    private var rateSection: some View {
        Section("Rate") {
            Picker("Mode", selection: Binding(
                get: { appVM.settings.userMode.isStudent },
                set: { isStudent in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        appVM.updateSettings { s in
                            s.userMode = isStudent
                                ? .student(currentGPA: 3.5, scale: .deviceDefault)
                                : .standard(hourlyRate: s.wage)
                        }
                    }
                }
            )) {
                Text("Standard").tag(false)
                Text("Student").tag(true)
            }
            .pickerStyle(.segmented)

            if appVM.settings.userMode.isStudent {
                HStack {
                    Text("Current GPA")
                    Spacer()
                    TextField("3.5", value: Binding(
                        get: { appVM.settings.currentGPA },
                        set: { v in appVM.updateSettings { $0.currentGPA = v } }
                    ), format: .number)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .frame(width: 80)
                }

                Picker("Scale", selection: Binding(
                    get: { appVM.settings.gpaScale },
                    set: { v in appVM.updateSettings { $0.gpaScale = v } }
                )) {
                    ForEach(GPAScale.allCases, id: \.self) { s in
                        Text(s.label).tag(s)
                    }
                }

                Stepper(
                    "Session: \(appVM.settings.studentSessionMinutes) min",
                    value: Binding(
                        get: { appVM.settings.studentSessionMinutes },
                        set: { v in appVM.updateSettings { $0.studentSessionMinutes = v } }
                    ),
                    in: 15...120,
                    step: 5
                )
            } else {
                HStack {
                    Text("Wage")
                    Spacer()
                    TextField("$20", value: Binding(
                        get: { appVM.settings.wage },
                        set: { v in appVM.updateSettings { $0.wage = v } }
                    ), format: .currency(code: Locale.current.currency?.identifier ?? "USD"))
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                }

                Picker("Per", selection: Binding(
                    get: { appVM.settings.ratePeriod },
                    set: { v in appVM.updateSettings { $0.ratePeriod = v } }
                )) {
                    ForEach(SpentSettings.RatePeriod.allCases, id: \.self) { p in
                        Text(p.label).tag(p)
                    }
                }
                if appVM.settings.ratePeriod != .hourly {
                    Text("= \(CalculationEngine.formatCurrency(appVM.settings.hourlyRate))/hr (\(Int(appVM.settings.ratePeriod.hours)) work hours per \(appVM.settings.ratePeriod.unit))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var trackedAppsSection: some View {
        let count = appVM.trackedAppCount
        return Section {
            HStack {
                Text("Apps tracked")
                Spacer()
                Text(count > 0 ? "\(count)" : "None")
                    .foregroundStyle(.secondary)
            }
            Button {
                showAppSelection = true
            } label: {
                Text(count > 0 ? "Change apps" : "Select apps to track")
                    .foregroundStyle(.primary)
            }
            .sheet(isPresented: $showAppSelection) {
                AppSelectionView()
            }
            NavigationLink("App categories") {
                CategorySettingsView()
            }
            Toggle("Include all devices", isOn: $includeAllDevices)
        } header: {
            Text("Tracked Apps")
        } footer: {
            Text("Off: only this iPhone counts. On: adds iPads and Macs signed in to the same Apple ID.")
        }
    }

    private var notificationsSection: some View {
        Section("Notifications") {
            DatePicker(
                "Daily receipt at",
                selection: Binding(
                    get: {
                        Calendar.current.date(
                            bySettingHour: appVM.settings.notificationHour,
                            minute: appVM.settings.notificationMinute,
                            second: 0,
                            of: .now
                        ) ?? .now
                    },
                    set: { date in
                        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                        appVM.updateSettings {
                            $0.notificationHour = components.hour ?? 20
                            $0.notificationMinute = components.minute ?? 0
                        }
                    }
                ),
                displayedComponents: .hourAndMinute
            )
        }
    }

    private var securitySection: some View {
        Section("Security") {
            Toggle("App Lock (Face ID / Touch ID)", isOn: Binding(
                get: { appVM.settings.appLockEnabled },
                set: { v in
                    // Confirm the user can actually unlock before turning it on.
                    guard v else { appVM.updateSettings { $0.appLockEnabled = false }; return }
                    Task {
                        if await AppLock.authenticate(reason: "Turn on App Lock") {
                            appVM.updateSettings { $0.appLockEnabled = true }
                        }
                    }
                }
            ))
        }
    }

    private var accountSection: some View {
        Section("Account") {
            Button(role: .destructive) {
                appVM.auth.signOut()
                dismiss()
            } label: {
                Text("Sign Out")
            }

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Text("Delete Account")
            }
        }
    }

    private var dataSection: some View {
        let receipt = appVM.todayReceipt
        let appCount = receipt.apps.count
        let lastUpdate = appCount > 0
            ? receipt.date.formatted(.dateTime.hour().minute().second())
            : "not yet received"
        return Section("Tracked-app estimate") {
            HStack {
                Text("Last received")
                Spacer()
                Text(lastUpdate)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("Apps today")
                Spacer()
                Text(appCount > 0 ? "\(appCount)" : "—")
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                HistoryListView()
            } label: {
                HStack {
                    Text("History")
                    Spacer()
                    Text(appVM.receiptHistory.isEmpty ? "—" : "\(appVM.receiptHistory.count) days")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var diagnosticSection: some View {
        let ud = UserDefaults(suiteName: "group.app.spent")
        let authStatus: String = {
            switch appVM.screenTime.authorizationStatus {
            case .approved: return "approved ✓"
            case .denied: return "denied ✗"
            case .notDetermined: return "not determined"
            @unknown default: return "unknown"
            }
        }()
        let authOK = appVM.screenTime.authorizationStatus == .approved
        let monDiag = ud?.string(forKey: "spent.monitoring.diagnostics") ?? "not started"
        let monOK = monDiag.hasPrefix("tracking started=") && !monDiag.hasSuffix("=0")
        let intervalEndDate = ud?.object(forKey: "lastIntervalEnd") as? Date
        let monitorFired = intervalEndDate.map { $0.formatted(.dateTime.hour().minute().second()) } ?? "never"
        let thresholdTs = ud?.double(forKey: "spent.threshold.ts") ?? 0
        let thresholdFired = thresholdTs > 0
            ? Date(timeIntervalSince1970: thresholdTs).formatted(.dateTime.hour().minute().second())
            : "never"
        let trackedCount = ud?.integer(forKey: "spent.apps.count") ?? 0
        let inExtensions = FileManager.default.fileExists(
            atPath: Bundle.main.bundlePath + "/Extensions/SpentActivityReport.appex")
        // Category saves, to see what survives an update.
        let savedCats = TokenCategoryStore.all()
        let listedCount = ListedAppTokens.all().count
        let tappedCount = TappedOverrides.all().count

        return Section("Diagnostics") {
            diagRow("Auth status", authStatus, authOK ? .green : .red)
            diagRow("Monitoring", monDiag, monOK ? .green : .orange)
            diagRow("Tracked apps", "\(trackedCount)", trackedCount > 0 ? .green : .red)
            diagRow("Monitor last fired", monitorFired, intervalEndDate != nil ? .green : .secondary)
            diagRow("Last threshold", thresholdFired, thresholdTs > 0 ? .green : .secondary)
            diagRow("Report extension", inExtensions ? "installed ✓" : "missing ✗", inExtensions ? .green : .red)
            diagRow("Saved categories", "\(savedCats.count)", .secondary)
            diagRow("Apps list apps", "\(listedCount)", .secondary)
            diagRow("Receipt taps (app)", "\(tappedCount)", .secondary)
            diagRow("Used-app watch", ud?.string(forKey: "spent.used.diagnostics") ?? "not set up", .secondary)
            diagRow("Taps handed over", "\(ud?.integer(forKey: CategoryHandoff.receivedCountKey) ?? 0)", .secondary)
            diagRow("Build", appVersion, .secondary)
        }
    }

    private func diagRow(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(color)
        }
    }

    private var subscriptionSection: some View {
        Section("Subscription") {
            if appVM.storeKit.isSubscribed {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(appVM.storeKit.isTrialing ? "Free Trial" : "Active")
                        .foregroundStyle(.green)
                }
                if let expiry = appVM.storeKit.subscriptionExpiry {
                    HStack {
                        Text("Renews")
                        Spacer()
                        Text(expiry.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Button { showPaywall = true } label: {
                    Text("Unlock Full Receipt — $1/mo")
                        .foregroundStyle(.primary)
                }
            }
            Button("Restore Purchases") {
                Task { await restore() }
            }
            if let restoreMessage {
                Text(restoreMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var legalSection: some View {
        Section("About") {
            Link("Terms of Use", destination: LegalLinks.terms)
            Link("Privacy Policy", destination: LegalLinks.privacy)
            Link("Manage Subscription", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
            HStack {
                Text("Version")
                Spacer()
                Text(appVersion).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { versionTapped() }
            if appVM.storeKit.devUnlockEnabled {
                Text("Developer premium unlock: ON (test builds only). Tap version 7× to turn off.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    // Hidden: 7 taps on the version toggles premium in TestFlight builds only.
    private func versionTapped() {
        guard StoreKitService.isSandboxInstall else { return }
        versionTaps += 1
        guard versionTaps >= 7 else { return }
        versionTaps = 0
        let turnOn = !appVM.storeKit.devUnlockEnabled
        Task {
            await appVM.storeKit.setDevUnlock(turnOn)
            await appVM.loadTodayReceipt()   // republishes isDegraded to the receipt + widget
        }
    }

    private func restore() async {
        do {
            switch try await appVM.storeKit.restorePurchases() {
            case .restored: restoreMessage = "Subscription restored."
            case .nothingToRestore: restoreMessage = "No active subscription found for this Apple ID."
            }
        } catch {
            restoreMessage = error.localizedDescription
        }
    }
}
