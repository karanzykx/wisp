// The Preferences tab: General, Cleaning, Updates and About.

import SwiftUI
import AppKit

private enum Links {
    static let repository = "https://github.com/karanzykx/wisp"
    static let author = "https://github.com/karanzykx"
    static let safety = repository + "/blob/main/docs/SAFETY.md"
    static let changelog = repository + "/blob/main/CHANGELOG.md"
    static let license = repository + "/blob/main/LICENSE"
    static let issues = repository + "/issues/new/choose"
    static let ideas = repository + "/discussions"
    static let coffee = "https://buymeacoffee.com/zykx"
    static let fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    static func open(_ link: String) { if let url = URL(string: link) { NSWorkspace.shared.open(url) } }
}

private func rounded(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

struct PreferencesView: View {
    @ObservedObject var e: Engine
    @ObservedObject var nav = Navigation.shared

    var body: some View {
        VStack(spacing: 12) {
            Picker("", selection: $nav.pane) {
                ForEach(PreferencePane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(SegmentedPickerStyle()).labelsHidden().frame(width: 380)
            .padding(.top, 14)

            ScrollView {
                VStack(spacing: 12) {
                    switch nav.pane {
                    case .general: GeneralPane(e: e)
                    case .cleaning: CleaningPane(e: e)
                    case .updates: UpdatesPane()
                    case .about: AboutPane(e: e)
                    }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 30).padding(.bottom, 20)
            }
        }
        .onAppear { e.reloadConfig(); e.loadVersion() }
    }
}

// MARK: - Building blocks

private struct Group2<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(rounded(10, .semibold)).foregroundColor(Theme.faint).padding(.leading, 4)
            Card {
                VStack(alignment: .leading, spacing: 0) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Title and explanation on the left, one control on the right.
private struct Row<Control: View>: View {
    let title: String
    let detail: String
    let control: Control
    init(_ title: String, _ detail: String = "", @ViewBuilder control: () -> Control) {
        self.title = title; self.detail = detail; self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(rounded(12, .medium)).foregroundColor(.white)
                if !detail.isEmpty {
                    Text(detail).font(rounded(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

private struct Line: View {
    var body: some View { Rectangle().fill(Theme.stroke).frame(height: 1).padding(.leading, 14) }
}

private func toggle(_ value: Binding<Bool>) -> some View {
    Toggle("", isOn: value).toggleStyle(SwitchToggleStyle()).labelsHidden()
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var e: Engine
    @State private var icon = AppSettings.showMenuBarIcon
    @State private var keep = AppSettings.keepRunning
    @State private var login = AppSettings.opensAtLogin

    var body: some View {
        Group2("Menu bar") {
            Row("Show Wisp in the menu bar", "Free disk space, Quick Clean and updates, one click away.") {
                toggle(Binding(get: { icon }, set: { icon = $0; AppSettings.showMenuBarIcon = $0 }))
            }
            Line()
            Row("Keep running when the window is closed", "Closing the window leaves only the menu bar icon.") {
                toggle(Binding(get: { keep }, set: { keep = $0; AppSettings.keepRunning = $0 })).disabled(!icon)
            }
            if AppSettings.canOpenAtLogin {
                Line()
                Row("Open at login") {
                    toggle(Binding(get: { login }, set: { on in
                        guard !Engine.isDemo else { return }
                        do { try AppSettings.setOpensAtLogin(on) }
                        catch { e.showToast("macOS did not allow that. Check System Settings > Login Items.") }
                        login = AppSettings.opensAtLogin
                    }))
                }
            }
        }
        Group2("Permissions") {
            Row("Full Disk Access (optional)",
                "Wisp works without it. Granting it lets Wisp measure and remove sandboxed app folders that macOS protects.") {
                Button("Open Settings") { Links.open(Links.fullDiskAccess) }.buttonStyle(SoftButtonStyle())
            }
        }
        Group2("Good to know") {
            Row("Cleaning shows a preview first", "Nothing is cleaned until you press Clean or agree to Quick Clean.") { EmptyView() }
            Line()
            Row("Uninstalled apps can come back", "Use Put back on the History tab, until you empty the Trash.") { EmptyView() }
            Line()
            Row("How Wisp stays safe", "What is never touched, and how every removal is checked.") {
                Button("Read") { Links.open(Links.safety) }.buttonStyle(SoftButtonStyle())
            }
        }
        Group2("Help") {
            Row("Something not right?", "The log folder shows exactly what each clean did.") {
                HStack(spacing: 8) {
                    Button("Open logs") { e.openLogs() }.buttonStyle(SoftButtonStyle())
                    Button("Report a problem") { Links.open(Links.issues) }.buttonStyle(SoftButtonStyle())
                }
            }
            Line()
            Row("Have an idea?", "Suggestions are welcome.") {
                Button("Discuss") { Links.open(Links.ideas) }.buttonStyle(SoftButtonStyle())
            }
        }
    }
}

// MARK: - Cleaning

private struct CleaningPane: View {
    @ObservedObject var e: Engine
    @State private var keepText = ""

    var body: some View {
        Group2("Never clean or remove these") {
            Text("Skipped by every clean and uninstall. Add a file, a folder, or an app-folder name such as Cursor.")
                .font(rounded(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 10)
            ForEach(e.keepEntries, id: \.self) { entry in
                Line()
                entryRow(entry) { e.removeKeep(entry) }
            }
            Line()
            HStack(spacing: 8) {
                TextField("Folder name or ~/path", text: $keepText, onCommit: addTyped)
                    .textFieldStyle(RoundedBorderTextFieldStyle()).font(.system(size: 12))
                Button("Add") { addTyped() }.buttonStyle(SoftButtonStyle())
                Button("Choose…") { choose(directoriesOnly: false) { e.addKeep(Config.storable($0)) } }.buttonStyle(SoftButtonStyle())
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }

        Group2("Rules") {
            Row("Delete logs older than", "Applied the next time you scan.") {
                Stepper(value: $e.logDays, in: 1...90) { value("\(e.logDays) days") }
            }
            Line()
            Row("Call a project idle after", "Only idle projects have old dependencies offered.") {
                Stepper(value: $e.depDays, in: 14...365, step: 7) { value("\(e.depDays) days") }
            }
        }

        Group2("Project folders") {
            Text("Common ones such as ~/Projects, ~/Developer and ~/Code are checked already. Desktop, Documents and Downloads never are.")
                .font(rounded(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 10)
            ForEach(e.rootEntries, id: \.self) { entry in
                Line()
                entryRow(entry) { e.removeRoot(entry) }
            }
            Line()
            Button("Add folder…") {
                choose(directoriesOnly: true) { url in
                    if url.path.hasPrefix(NSHomeDirectory() + "/") { e.addRoot(Config.storable(url)) }
                    else { e.showToast("Pick a folder inside your home folder.") }
                }
            }
            .buttonStyle(SoftButtonStyle()).padding(.horizontal, 14).padding(.vertical, 10)
        }

        Group2("Safety check") {
            Row("Test the safety guards on this Mac", "Documents, keychains, browser logins and passkeys must be refused.") {
                Button(e.testState == .running ? "Testing…" : "Run check") { e.runSelfTest() }
                    .buttonStyle(SoftButtonStyle()).disabled(e.testState == .running)
            }
            switch e.testState {
            case .passed(let lines): results(lines, Badge(text: "All checks passed", color: Theme.good))
            case .failed(let lines): results(lines, Badge(text: "A check failed. Do not clean", color: Theme.bad))
            default: EmptyView()
            }
        }
    }

    private func results(_ lines: [String], _ badge: Badge) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            badge
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 10, design: .monospaced)).foregroundColor(line.hasPrefix("✗") ? Theme.bad : Theme.dim)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
    }

    private func value(_ text: String) -> some View {
        Text(text).font(rounded(12, .medium)).foregroundColor(.white.opacity(0.9)).frame(width: 64, alignment: .trailing)
    }

    private func entryRow(_ text: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(rounded(12)).foregroundColor(.white.opacity(0.9)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(PlainButtonStyle()).foregroundColor(Theme.faint).help("Remove")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func addTyped() {
        let t = keepText.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        e.addKeep(t); keepText = ""
    }

    private func choose(directoriesOnly: Bool, _ done: @escaping (URL) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = !directoriesOnly
        p.allowsMultipleSelection = true
        p.showsHiddenFiles = true
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        if p.runModal() == .OK { p.urls.forEach(done) }
    }
}

// MARK: - Updates

private struct UpdatesPane: View {
    @ObservedObject var u = UpdateModel.shared

    private var status: String {
        switch u.state {
        case .checking: return "Checking…"
        case .upToDate: return "You have the latest version."
        case .available(let r): return "Version \(r.version) is available."
        case .working(let text): return text
        case .ready(let v): return "Version \(v) is installed. Restart to use it."
        case .manual(_, let why): return why
        case .brew(let r): return "Version \(r.version) is available. Update it with Homebrew."
        case .failed(let why): return why
        case .idle:
            guard let date = u.lastChecked else { return "Not checked yet." }
            return "Last checked \(DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short))."
        }
    }

    var body: some View {
        Group2("This copy") {
            Row("Wisp \(u.version)", status) {
                switch u.state {
                case .available(let r): Button(u.brew != nil ? "Copy command" : "Update now") { u.install(r) }.buttonStyle(SoftButtonStyle())
                case .ready: Button("Restart now") { u.restart() }.buttonStyle(SoftButtonStyle())
                case .manual(let r, _): Button("Download") { NSWorkspace.shared.open(r.page) }.buttonStyle(SoftButtonStyle())
                case .brew: Button("Copy command") { u.copyBrewCommand() }.buttonStyle(SoftButtonStyle())
                case .checking, .working: Spinner()
                default: Button("Check now") { u.check(userInitiated: true) }.buttonStyle(SoftButtonStyle())
                }
            }
            Line()
            Row("Check automatically", "Once a day. Wisp asks GitHub for the latest version and sends nothing about you.") {
                toggle(Binding(get: { u.automatic == true }, set: { u.allowAutomaticChecks($0) }))
            }
        }
        Group2("How updates work") {
            Row(u.brew != nil ? "Installed with Homebrew" : "Downloaded from GitHub",
                u.brew != nil ? "New versions come through Homebrew, so its records stay right. Wisp copies the command for you."
                              : "A download is installed only if it carries the project's signature. You are then asked to restart.") {
                Button("What's new") { Links.open(Links.changelog) }.buttonStyle(SoftButtonStyle())
            }
        }
    }
}

// MARK: - About

private struct AboutPane: View {
    @ObservedObject var e: Engine

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
            Text("Wisp").font(rounded(22, .semibold)).foregroundColor(.white)
            Text("Version \(UpdateModel.shared.version)  ·  \(arch)").font(rounded(11)).foregroundColor(Theme.dim)
            Text("A careful cleaner and uninstaller for developer Macs.").font(rounded(12)).foregroundColor(.white.opacity(0.8))
        }
        .padding(.vertical, 8)

        Group2("Made by") {
            Row("Karan", "Founder and maintainer of Wisp.") {
                Button("GitHub profile") { Links.open(Links.author) }.buttonStyle(SoftButtonStyle())
            }
            Line()
            Row("Open source", "Free under the MIT licence. No ads, accounts or tracking.") {
                HStack(spacing: 8) {
                    Button("Source code") { Links.open(Links.repository) }.buttonStyle(SoftButtonStyle())
                    Button("Licence") { Links.open(Links.license) }.buttonStyle(SoftButtonStyle())
                }
            }
        }

        // One quiet line, here only. No pop-ups and no reminders.
        HStack(spacing: 8) {
            Text("If Wisp saved you some time, you can").font(rounded(11)).foregroundColor(Theme.faint)
            Button(action: { Links.open(Links.coffee) }) {
                HStack(spacing: 4) {
                    Image(systemName: "cup.and.saucer")
                    Text("buy me a coffee")
                }
                .font(rounded(11, .medium)).foregroundColor(Theme.dim)
            }
            .buttonStyle(PlainButtonStyle()).help(Links.coffee)
        }
        .padding(.top, 6)
    }

    private var arch: String {
        #if arch(arm64)
        return "Apple Silicon"
        #else
        return "Intel"
        #endif
    }
}
