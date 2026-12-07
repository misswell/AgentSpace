import Foundation

/// Where AgentSpace keeps its two optional entry points.
///
/// Both are on by default: someone who has never opened Settings should see the
/// app in the Dock and in the menu bar exactly as before. The preference reads
/// treat a missing key as on, so an older install needs no migration.
public enum AppPresentation {
    public static let dockIconKey = "showDockIcon"
    public static let menuBarIconKey = "showMenuBarIcon"

    public static let dockIconDefault = true
    public static let menuBarIconDefault = true

    public static func showsDockIcon(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: dockIconKey) as? Bool ?? dockIconDefault
    }

    public static func showsMenuBarIcon(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: menuBarIconKey) as? Bool ?? menuBarIconDefault
    }
}
