// The window: sidebar, pages and the pieces they share.

import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Type and spacing

/// One place for text sizes. Body text is never smaller than 12 points.
func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
/// Big numbers only.
func figure(_ size: CGFloat) -> Font { .system(size: size, weight: .bold, design: .rounded) }

enum Layout {
    static let sidebar: CGFloat = 200
    static let column: CGFloat = 680       // pages with one column stop growing here
    static let gutter: CGFloat = 32
}

/// A page with one column of comfortable width, centred, however wide the window is.
struct Page<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        content.frame(maxWidth: Layout.column).padding(.horizontal, Layout.gutter).frame(maxWidth: .infinity)
    }
}

struct PageTitle<Trailing: View>: View {
    let title: String
    let text: String
    let trailing: Trailing
    init(_ title: String, _ text: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.text = text; self.trailing = trailing()
    }
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(ui(26, .semibold)).foregroundColor(.white)
                Text(text).font(ui(13)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.top, 34).padding(.bottom, 14)
    }
}

// MARK: - Buttons and small pieces

struct PrimaryButtonStyle: ButtonStyle {
    var tint: LinearGradient = Theme.accent
    var wide = false
    func makeBody(configuration: Configuration) -> some View { Label(configuration: configuration, tint: tint, wide: wide) }

    private struct Label: View {
        let configuration: Configuration
        let tint: LinearGradient
        let wide: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(ui(15, .semibold)).foregroundColor(.white.opacity(enabled ? 1 : 0.5)).lineLimit(1)
                .padding(.horizontal, 28).padding(.vertical, 13).frame(maxWidth: wide ? .infinity : nil)
                .background(ZStack {
                    if enabled { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint) }
                    else { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.10)) }
                })
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ui(13, .medium)).foregroundColor(Color.white.opacity(configuration.isPressed ? 1 : 0.88)).lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0.10)))
    }
}

struct LinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(ui(13, .medium)).foregroundColor(Theme.accentA.opacity(configuration.isPressed ? 0.6 : 1))
            .contentShape(Rectangle())
    }
}

struct Card<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(ui(11, .semibold)).foregroundColor(color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.opacity(0.15)))
    }
}

struct Check: View {
    var on: Bool
    var size: CGFloat = 20
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).stroke(Color.white.opacity(0.35), lineWidth: 1.5)
            if on {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(Theme.accent)
                Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .bold)).foregroundColor(.white)
            }
        }
        .frame(width: size, height: size).contentShape(Rectangle())
    }
}

struct Spinner: View {
    var size: CGFloat = 14
    @State private var spin = false
    var body: some View {
        Circle().trim(from: 0, to: 0.7)
            .stroke(Theme.accentA, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear { withAnimation(Animation.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true } }
    }
}

/// Choices in a row, in Wisp's own style.
struct Choice<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                Button(action: { selection = value }) {
                    Text(title).font(ui(12, .medium)).foregroundColor(selection == value ? .white : Theme.dim).lineLimit(1)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.white.opacity(selection == value ? 0.16 : 0)))
                        .contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle())
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

/// An app's own icon. Sample apps in screenshots get a coloured tile with their first letter.
struct AppIcon: View {
    let path: String
    let size: CGFloat
    private static let tints: [Color] = [Theme.accentB, Theme.good, Theme.warn, Theme.bad, Theme.accentA, Color(red: 0.75, green: 0.5, blue: 1)]

    var body: some View {
        Group {
            if !Engine.isDemo, FileManager.default.fileExists(atPath: path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().interpolation(.high)
            } else {
                let name = OpenApps.name(path)
                let tint = AppIcon.tints[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % AppIcon.tints.count]
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.23, style: .continuous).fill(tint).padding(size * 0.06)
                    Text(String(name.prefix(1))).font(.system(size: size * 0.46, weight: .bold, design: .rounded)).foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// A short remark with a symbol.
struct Remark: View {
    let symbol: String
    let text: String
    var color: Color = Theme.dim
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundColor(color).frame(width: 16)
            Text(text).font(ui(13)).foregroundColor(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Window

enum Tab: String, CaseIterable {
    case clean = "Clean", apps = "Apps", files = "Large Files", history = "History", preferences = "Preferences"
    var symbol: String {
        switch self {
        case .clean: return "sparkles"
        case .apps: return "square.grid.2x2"
        case .files: return "doc"
        case .history: return "clock"
        case .preferences: return "gearshape"
        }
    }
}

struct RootView: View {
    @ObservedObject var e = Engine.shared
    @ObservedObject var nav = Navigation.shared
    @ObservedObject var consent = Consent.shared
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(e: e, nav: nav).frame(width: Layout.sidebar)
            Rectangle().fill(Theme.stroke).frame(width: 1)
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    UpdateBanner()
                    ReadyBanner()
                    Group {
                        switch nav.tab {
                        case .clean: CleanView(e: e)
                        case .apps: AppsView()
                        case .files: LargeFilesView(e: e)
                        case .history: HistoryView(e: e)
                        case .preferences: PreferencesView(e: e)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let t = e.toast {
                    Text(t).font(ui(13, .medium)).foregroundColor(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.16)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
                        .padding(.bottom, 20).padding(.horizontal, 40)
                        .transition(AnyTransition.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(Theme.background)
        .overlay(consentSheet)
        .overlay(dropHint)
        .edgesIgnoringSafeArea(.all)
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 620, maxHeight: .infinity)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping, perform: drop)
    }

    @ViewBuilder private var consentSheet: some View {
        if let r = consent.request { ConsentSheet(request: r) } else if let what = consent.needsAccess { AccessSheet(what: what) }
    }

    @ViewBuilder private var dropHint: some View {
        if dropping {
            ZStack {
                Color.black.opacity(0.55)
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.app").font(.system(size: 44, weight: .light)).foregroundColor(Theme.accentA)
                    Text("Drop an app to uninstall it").font(ui(18, .semibold)).foregroundColor(.white)
                }
            }.allowsHitTesting(false)
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            DispatchQueue.main.async { if let url = url { AppsModel.shared.show(path: url.path) } }
        }
        return true
    }
}

private struct Sidebar: View {
    @ObservedObject var e: Engine
    @ObservedObject var nav: Navigation
    @ObservedObject var apps = AppsModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 26, height: 26)
                Text("Wisp").font(ui(16, .semibold)).foregroundColor(.white)
            }
            .padding(.leading, 8).padding(.top, 48).padding(.bottom, 16)

            item(.clean); item(.apps); item(.files); item(.history)
            Spacer()
            DiskBar(disk: e.disk).padding(.horizontal, 10).padding(.bottom, 12)
            item(.preferences)
        }
        .padding(.horizontal, 10).padding(.bottom, 14)
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.22))
    }

    private func item(_ t: Tab) -> some View {
        Button(action: { nav.tab = t }) {
            HStack(spacing: 10) {
                Image(systemName: t.symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
                    .foregroundColor(nav.tab == t ? Theme.accentA : Theme.dim)
                Text(t.rawValue).font(ui(14, nav.tab == t ? .semibold : .regular)).foregroundColor(nav.tab == t ? .white : .white.opacity(0.75))
                Spacer(minLength: 0)
                if t == .history && !apps.unfinished.isEmpty { Circle().fill(Theme.warn).frame(width: 7, height: 7) }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(nav.tab == t ? 0.11 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
}

struct DiskBar: View {
    let disk: DiskInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(disk.total > 0 ? "\(Fmt.gb(disk.free)) free" : "Reading disk…").font(ui(12, .medium)).foregroundColor(.white.opacity(0.8))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Theme.accent).frame(width: max(6, g.size.width * CGFloat(disk.fraction)))
                }
            }
            .frame(height: 5)
        }
    }
}
