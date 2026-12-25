import DeviceActivity
import SwiftUI

@main
struct SpentActivityReportExtension: DeviceActivityReportExtension {
    var body: some DeviceActivityReportScene {
        TotalActivityReport { config in
            TotalActivityView(configuration: config)
        }
        TotalActivityReport(context: .receiptHeader) { config in
            TotalActivityView(configuration: config, part: .header)
        }
        TotalActivityReport(context: .receiptTotals) { config in
            TotalActivityView(configuration: config, part: .totals)
        }
        TotalActivityReport(context: .receiptLine) { config in
            TotalActivityView(configuration: config, part: .line)
        }
        TotalActivityReport(context: .receiptRest) { config in
            TotalActivityView(configuration: config, part: .rest)
        }
    }
}
