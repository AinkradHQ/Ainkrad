import Foundation

/// Numbers as people read them.
public enum CoreFormat {
    /// A number and its unit joined by a no-break space, so a wrapped line never leaves "12" alone above "ms".
    public static func unit(_ value: String, _ unit: String) -> String { "\(value)\u{00A0}\(unit)" }

    /// Seconds as `m:ss` (or `h:mm:ss` from an hour), in the reader's own digits.
    public static func clock(_ seconds: Int) -> String {
        let d = Duration.seconds(max(0, seconds))
        return seconds >= 3600
            ? d.formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 1)))
            : d.formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
    }
}
