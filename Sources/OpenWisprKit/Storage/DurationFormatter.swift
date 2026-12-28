import Foundation

// MARK: - Duration formatting

public enum DurationFormatter {
    /// `MM:SS` (or `H:MM:SS` past an hour) from milliseconds.
    public static func clock(_ milliseconds: Int64) -> String {
        let totalSeconds = max(0, milliseconds / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", Int(hours), Int(minutes), Int(seconds))
        }
        return String(format: "%02d:%02d", Int(minutes), Int(seconds))
    }

    /// Human-readable meeting length such as `"42m"`.
    public static func shortDuration(_ milliseconds: Int64) -> String {
        let totalMinutes = max(1, Int(milliseconds / 60000))
        if totalMinutes >= 60 {
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        return "\(totalMinutes)m"
    }

    /// Friendly date/time for meeting rows, e.g. `"Dec 25, 4:07 PM"`.
    public static func meetingTimestamp(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(epochMs) / 1000)
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "'Today' h:mm a" : "MMM d, h:mm a"
        return formatter.string(from: date)
    }
}
