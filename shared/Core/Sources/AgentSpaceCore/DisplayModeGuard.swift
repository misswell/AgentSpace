import CoreGraphics
import Foundation

/// The shape of a display mode, without the `CGDisplayMode` object.
///
/// Kept separate so the comparison is testable on any machine.
public struct DisplayModeSignature: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
    }

    public init(_ mode: CGDisplayMode) {
        self.init(width: mode.width, height: mode.height,
                  pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                  refreshRate: mode.refreshRate)
    }
}

/// §417: Apple's Screen Sharing gives the agent desktop a virtual display, and
/// that display configuration rewrites the physical panel's own setting.
///
/// Measured on this Mac twice: at 22:52 on 2026-12-05 and again at 00:10 on
/// 2026-12-06 the built-in display fell from `1800×1169` ("More Space") to
/// `1512×982`, and its mode list came back with 10 entries, all 1× — no scaled
/// mode could be selected again until the next login. `ScreensharingAgent`
/// logged `device is virtual display`, four `begin display configuration`
/// calls, and a `3840×2160` virtual display created and deallocated within a
/// second.
///
/// The mode cannot be looked up afterwards — that is what "the list is empty"
/// means — but a `CGDisplayMode` captured *before* the window opened still
/// applies afterwards: measured 2026-12-06, a captured mode absent from the
/// post-change list was set successfully. So the app holds the person's mode
/// for the duration of the sign-in and puts it back, whether the sign-in
/// succeeds, fails or is stopped.
public final class MainDisplayModeSnapshot: @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    public let signature: DisplayModeSignature
    private let mode: CGDisplayMode

    private init(displayID: CGDirectDisplayID, mode: CGDisplayMode) {
        self.displayID = displayID
        self.mode = mode
        self.signature = DisplayModeSignature(mode)
    }

    public static func capture(displayID: CGDirectDisplayID = CGMainDisplayID()) -> MainDisplayModeSnapshot? {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else { return nil }
        return MainDisplayModeSnapshot(displayID: displayID, mode: mode)
    }

    /// Whether the display is still showing what was captured.
    public var isStillCurrent: Bool {
        guard let current = CGDisplayCopyDisplayMode(displayID) else { return false }
        return DisplayModeSignature(current) == signature
    }

    /// Put the captured mode back, permanently. Returns whether the display now
    /// shows it. A display already showing it costs nothing.
    @discardableResult
    public func restore() -> Bool {
        if isStillCurrent { return true }
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else {
            return false
        }
        let set = CGConfigureDisplayWithDisplayMode(configuration, displayID, mode, nil)
        guard set == .success else {
            CGCancelDisplayConfiguration(configuration)
            return false
        }
        guard CGCompleteDisplayConfiguration(configuration, .permanently) == .success else {
            return false
        }
        return isStillCurrent
    }
}
