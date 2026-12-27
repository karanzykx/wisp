// Settings of the app itself, and which tab is showing.

import SwiftUI
import ServiceManagement

enum AppSettings {
    static let changed = Notification.Name("WispSettingsChanged")

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }
    private static func set(_ key: String, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static var showMenuBarIcon: Bool {
        get { bool("showMenuBarIcon", default: true) }
        set { set("showMenuBarIcon", newValue) }
    }
    static var showFreeSpace: Bool {
        get { bool("showFreeSpace", default: false) }
        set { set("showFreeSpace", newValue) }
    }
    static var keepRunning: Bool {
        get { bool("keepRunning", default: true) }
        set { set("keepRunning", newValue) }
    }
    /// Closing the window leaves Wisp in the menu bar only when there is an icon to come back through.
    static var staysInMenuBar: Bool { showMenuBarIcon && keepRunning && !Engine.isSnapshotRun }

    /// Open at login needs macOS 13 or later.
    static var canOpenAtLogin: Bool { if #available(macOS 13.0, *) { return true }; return false }
    static var opensAtLogin: Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }
    static func setOpensAtLogin(_ on: Bool) throws {
        if #available(macOS 13.0, *) {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        }
    }
}

enum PreferencePane: String, CaseIterable { case general = "General", privacy = "Privacy", cleaning = "Cleaning", updates = "Updates", about = "About" }

final class Navigation: ObservableObject {
    static let shared = Navigation()
    @Published var tab: Tab
    @Published var pane: PreferencePane

    private init() {
        let env = ProcessInfo.processInfo.environment      // test hooks for screenshots
        func pick<T: CaseIterable & RawRepresentable>(_ raw: String?, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = raw?.lowercased(), !raw.isEmpty else { return fallback }
            return T.allCases.first { $0.rawValue.lowercased().hasPrefix(raw) } ?? fallback
        }
        tab = pick(env["WISP_TAB"], Tab.clean)
        pane = pick(env["WISP_PANE"], PreferencePane.general)
    }
}
