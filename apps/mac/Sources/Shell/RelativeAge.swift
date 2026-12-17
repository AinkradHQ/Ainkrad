import Foundation

/// How long ago something happened, in the app's short words. One rule for every list.
enum RelativeAge {
    /// What an age is, before it is put in words.
    enum Span: Equatable {
        case now, yesterday
        case minutes(Int)
        case hours(Int)
        case days(Int)
        case date(Date)
    }

    static func span(_ date: Date, now: Date, calendar: Calendar = .current) -> Span {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return .now
        case ..<3600: return .minutes(Int(seconds / 60))
        case ..<(3600 * 12): return .hours(Int(seconds / 3600))
        default:
            let days =
                calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now))
                .day ?? 0
            switch days {
            case 0: return .hours(Int(seconds / 3600))
            case 1: return .yesterday
            case 2..<7: return .days(days)
            default: return .date(date)
            }
        }
    }

    /// "now", "4 min", "3 h", "Yesterday", "3 days", then the date: short, for a narrow row.
    static func short(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        switch span(date, now: now, calendar: calendar) {
        case .now: "now"
        case .minutes(let n): "\(n) min"
        case .hours(let n): "\(n) h"
        case .yesterday: "Yesterday"
        case .days(let n): "\(n) days"
        case .date(let date): date.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    /// "Thu 16:17", or "Thu 4:17 PM" on a Mac set to 12-hour time: when something started, in the person's own clock.
    static func clock(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).hour().minute()) }

    /// "just now", "4 min ago", "3 h ago", "Yesterday", "3 days ago", then the date: in a sentence.
    static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        switch span(date, now: now, calendar: calendar) {
        case .now: "just now"
        case .minutes(let n): "\(n) min ago"
        case .hours(let n): "\(n) h ago"
        case .days(let n): "\(n) days ago"
        case .yesterday, .date: short(date, now: now, calendar: calendar)
        }
    }
}
