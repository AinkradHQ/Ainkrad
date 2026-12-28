/// The wait between reconnects: doubles from `min` to `max`, each wait randomly between half and
/// all of it, so many clients don't reconnect in step after Core restarts. Same numbers as the
/// machine's link to Core.
struct Backoff: Sendable {
    var min: Duration = .milliseconds(500)
    var max: Duration = .seconds(30)
    /// A connection that lasted this long was healthy, so the next reconnect starts fast again.
    var stableFor: Duration = .seconds(30)

    /// The wait before reconnecting after `failures` failed tries in a row.
    func wait(afterFailures failures: Int) -> Duration {
        let full = Swift.min(min * (1 << Swift.min(failures, 16)), max)
        return full * Double.random(in: 0.5...1)
    }
}
