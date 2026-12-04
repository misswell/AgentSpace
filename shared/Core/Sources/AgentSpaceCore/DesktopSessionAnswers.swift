import Foundation

/// A short memory of whether an account has a desktop session, shared by the
/// ticks of the status loop.
///
/// The loop asks every three seconds, and the only answer macOS gives that
/// survives a logout is launchd's (`LaunchdDomain`). Measured 2026-12-04: from
/// one to eleven minutes after `loginwindow` logged `LogoutComplete` for the
/// agent account, that account still owned 25 system daemons and `scutil` and
/// `who` still listed its session, so 「does this uid own a process」 read as
/// Sleeping. The true answer costs a `launchctl print` inside the root helper,
/// and an app that is idle is meant to stay near 0% CPU (§53), so it is kept
/// for a little while: a person signing an account in or out is a change of
/// that order of minutes, not of ticks.
public final class DesktopSessionAnswers: @unchecked Sendable {
    /// How long one answer stands. Fifteen seconds is five default ticks: long
    /// enough that a sleeping account costs one print per fifteen, short enough
    /// that a signed-out account stops reading Sleeping within a quarter of a
    /// minute.
    public static let lifetime: TimeInterval = 15

    private let lock = NSLock()
    private var kept: [UUID: (answer: Bool, at: Date)] = [:]

    public init() {}

    /// The remembered answer for `id`, or `ask()`'s answer, remembered from now.
    ///
    /// `ask` runs outside the lock, so a slow helper never holds a second tick
    /// waiting on it. `nil` from `ask` means "could not answer" and is not
    /// remembered: the next tick asks again rather than repeating a failure.
    public func answer(for id: UUID, now: Date = Date(), ask: () -> Bool?) -> Bool? {
        lock.lock()
        if let entry = kept[id], now.timeIntervalSince(entry.at) < Self.lifetime {
            lock.unlock()
            return entry.answer
        }
        lock.unlock()
        guard let fresh = ask() else { return nil }
        lock.lock()
        kept[id] = (fresh, now)
        lock.unlock()
        return fresh
    }

    /// Drop what is remembered, for one account or for all of them.
    public func forget(_ id: UUID? = nil) {
        lock.lock()
        if let id { kept[id] = nil } else { kept.removeAll() }
        lock.unlock()
    }
}
