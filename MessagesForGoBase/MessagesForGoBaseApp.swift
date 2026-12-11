import AppKit
import SwiftUI

// Messages for GoBase: a menu-bar app that puts your unanswered Messages conversations on a GoBase card.
// It only reads ~/Library/Messages/chat.db (Full Disk Access) and names from Contacts, on this Mac, and
// writes one encrypted module file into GoBase's iCloud Drive folder.

@main
struct MessagesForGoBaseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = MessagesModel.shared
    @AppStorage(AppSettings.menuBarIconKey) private var showMenuBarIcon = true

    var body: some Scene {
        Window("Messages for GoBase", id: AppDelegate.windowID) {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .defaultSize(width: 1000, height: 640)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(MessagesModel.shared.opensWindowAtLaunch ? .presented : .suppressed)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Messages for GoBase") { AppDelegate.showAbout() }
                Button("Check for Updates…") { model.checkForUpdates() }
            }
            CommandGroup(replacing: .help) {
                Button("Messages for GoBase Website") { MessagesModel.openLink(MessagesModel.downloadPage) }
                Button("Privacy Policy") { MessagesModel.openLink(MessagesModel.privacyPage) }
                Button("Contact Support…") { MessagesModel.openLink(MessagesModel.supportMail) }
            }
            CommandGroup(after: .appSettings) {
                Button("Uninstall Messages for GoBase…") { model.uninstall() }
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarMenu()
                .environmentObject(model)
        } label: {
            MenuBarLabel()
                .environmentObject(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let windowID = "main"

    /// The standard About panel, with the commit a release was built from when there is one.
    @MainActor static func showAbout() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        if let commit = MessagesModel.sourceCommit {
            let text = NSMutableAttributedString(string: "Built from commit \(commit)", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.secondaryLabelColor])
            if let url = MessagesModel.sourceURL {
                text.addAttribute(.link, value: url, range: NSRange(location: 18, length: commit.count))
            }
            let centered = NSMutableParagraphStyle()
            centered.alignment = .center
            text.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: text.length))
            options[.credits] = text
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }
    @MainActor static var lastShowRequest = Date.distantPast
    /// Another copy asks this one to show its window, then quits (only one copy ever runs).
    static let showWindowNotification = Notification.Name("ai.take66.gobase.messages.show-window")

    func applicationWillFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        let id = Bundle.main.bundleIdentifier ?? "ai.take66.gobase.messages"
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }
        if !others.isEmpty {
            DistributedNotificationCenter.default().postNotificationName(Self.showWindowNotification, object: nil,
                                                                         userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        // Any app can post this; it only brings our own window forward, at most once every 2 seconds.
        DistributedNotificationCenter.default().addObserver(forName: Self.showWindowNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                guard Date().timeIntervalSince(AppDelegate.lastShowRequest) > 2 else { return }
                AppDelegate.lastShowRequest = Date()
                MessagesModel.shared.showWindow()
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.applyDockIcon()
        Task { @MainActor in MessagesModel.shared.start() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in MessagesModel.shared.showWindow() } }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// GoBase's Connect: gobase-plugin://connect?id=messages&key=gobase-key-1:… Any app can
    /// open this link with us, so it's taken only from GoBase signed by Take66; anything else is ignored and logged
    /// without the key.
    func application(_ application: NSApplication, open urls: [URL]) {
        let fromGoBase = ConnectSender.isGoBase(NSAppleEventManager.shared().currentAppleEvent)
        for url in urls where url.scheme == "gobase-plugin" {
            guard url.host == "connect",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  items.first(where: { $0.name == "id" })?.value == MessagesModule.moduleID,
                  let key = items.first(where: { $0.name == "key" })?.value else { continue }
            Task { @MainActor in MessagesModel.shared.connectFromGoBase(key: key, trusted: fromGoBase) }
        }
    }
}

/// Who sent the Apple Event that opened a link: GoBase (ai.take66.gobase), validly signed by Take66's team.
enum ConnectSender {
    static let requirement = #"identifier "ai.take66.gobase" and anchor apple generic and certificate leaf[subject.OU] = "5A3582GASE""#

    static func isGoBase(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event else { return false }
        var attributes: [CFString: Any] = [:]
        // 0x746F6B6E is keyAuditTokenAttr ('tokn'), which Swift doesn't import by name.
        // Which way the sender was identified goes in the log (no key, no names), to learn whether GoBase's event always
        // carries an audit token, cold launch included, before the PID fallback is dropped.
        if let token = event.attributeDescriptor(forKeyword: 0x746F_6B6E)?.data, !token.isEmpty {
            attributes[kSecGuestAttributeAudit] = token
            MessagesModel.log.notice("Connect sender: audit token")
        } else if let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0 {
            attributes[kSecGuestAttributePid] = pid
            MessagesModel.log.notice("Connect sender: PID only (no audit token)")
        } else {
            MessagesModel.log.notice("Connect sender: none")
            return false
        }
        var code: SecCode?
        var req: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
}

/// The menu-bar icon. It also keeps SwiftUI's open-window action, so the window can be opened from anywhere.
struct MenuBarLabel: View {
    @EnvironmentObject private var model: MessagesModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image(model.menuBarState))
            .accessibilityLabel("Messages for GoBase")
            .onAppear { model.openWindowAction = openWindow }
    }
}

struct MenuBarMenu: View {
    @EnvironmentObject private var model: MessagesModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.menuSummary)
        Divider()
        Button("Update Now") { model.refresh(force: true) }
            .disabled(!model.fdaAllowed)
        Button("Open Messages for GoBase…") {
            model.openWindowAction = openWindow
            model.showWindow()
        }
        Button("Open GoBase") { model.openGoBase() }
        Divider()
        Button("Check for Updates…") { model.checkForUpdates() }
        Button("Uninstall…") { model.uninstall() }
        Button("Quit Messages for GoBase") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
