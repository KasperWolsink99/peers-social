import SwiftUI

enum TimestampFormat {
    private static let dayMonth: DateFormatter = makeFormatter("dMMM")
    private static let dayMonthYear: DateFormatter = makeFormatter("dMMMyyyy")

    private static func makeFormatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func label(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            let seconds = max(0, now.timeIntervalSince(date))
            if seconds < 60 { return "Just now" }
            if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
            return "\(Int(seconds / 3600))h ago"
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return (sameYear ? dayMonth : dayMonthYear).string(from: date)
    }

    static func accessibleLabel(for date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
    }
}

struct RelativeTimestamp: View {
    let date: Date
    var prefix: String = ""

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(prefix + TimestampFormat.label(for: date, now: context.date))
        }
        .accessibilityLabel(prefix + TimestampFormat.accessibleLabel(for: date))
    }
}
