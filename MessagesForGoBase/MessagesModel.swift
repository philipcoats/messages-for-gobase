import AppKit
import OSLog
import ServiceManagement
import SwiftUI

enum AppSettings {
    static let showTextKey = "showMessageText"
    static let showUnknownKey = "showUnknownSenders"
    static let lookBackKey = "lookBackDays"
    static let checkEveryKey = "checkEveryMinutes"
    static let menuBarIconKey = "showMenuBarIcon"
    static let dockIconKey = "showDockIcon"
    static let folderPathKey = "gobaseFolderPath"

    static var showText: Bool { UserDefaults.standard.bool(forKey: showTextKey) }
    /// Off by default: conversations with someone not in Contacts are left
    /// out of the card and its count.
    static var showUnknown: Bool { UserDefaults.standard.bool(forKey: showUnknownKey) }
    static var lookBackDays: Int {
        let value = UserDefaults.standard.integer(forKey: lookBackKey)
        return value > 0 ? value : 14
    }
    static var checkEveryMinutes: Int {
        let value = UserDefaults.standard.integer(forKey: checkEveryKey)
        return value > 0 ? value : 5
    }
    static var showMenuBarIcon: Bool { UserDefaults.standard.object(forKey: menuBarIconKey) as? Bool ?? true }
    /// On by default, so the app is easy to find: it shows in the Dock and the app switcher as well as the
    /// menu bar. Off makes it a menu-bar-only app.
    static var showDockIcon: Bool { UserDefaults.standard.object(forKey: dockIconKey) as? Bool ?? true }

    /// Never activates: called at launch too, and launching must not take the front.
    @MainActor static func applyDockIcon() {
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
    let isProblem: Bool
}

enum Page: String, CaseIterable, Identifiable {
    case setup, preview, log, developer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: return "Setup"
        case .preview: return "Card Preview"
        case .log: return "Activity Log"
        case .developer: return "Developer"
        }
    }
    var symbol: String {
        switch self {
        case .setup: return "gearshape"
        case .preview: return "rectangle.on.rectangle"
        case .log: return "list.bullet"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Everything the app knows and does: setup state, reading Messages, writing GoBase's module.
@MainActor
final class MessagesModel: ObservableObject {
    static let shared = MessagesModel()
    nonisolated static let log = Logger(subsystem: "ai.take66.gobase.messages", category: "Messages")
    static let updatedSignal = "ai.take66.gobase.module-updated"
    static let refreshSignal = "ai.take66.gobase.refresh-requested"

    // Setup
    @Published private(set) var fdaAllowed: Bool
    @Published private(set) var contactsAllowed: Bool
    @Published private(set) var folderPath: String?
    @Published private(set) var hasKey: Bool
    /// The saved key came from GoBase's Connect (shown as Connected to GoBase); not a secret.
    @Published private(set) var keyFromGoBase = UserDefaults.standard.bool(forKey: "keyFromGoBase")
    @Published private(set) var loginItemEnabled: Bool
    /// The user disconnected from GoBase: the sealed "Disconnected" card stays, and nothing is written until a key
    /// is added again (an empty card would replace it).
    @Published private(set) var disconnected = UserDefaults.standard.bool(forKey: "disconnectedFromGoBase")
    /// GoBase removed this card's key (`keyRemoved` in its answer). Cleared by a new key.
    @Published private(set) var keyRemovedByGoBase = UserDefaults.standard.bool(forKey: "keyRemovedByGoBase")
    /// When the current key was saved, if it was new: GoBase's answer counts only once read after it.
    private var keySavedAt = UserDefaults.standard.object(forKey: "keySavedAt") as? Date
    /// GoBase refused the card: its first error.
    @Published private(set) var gobaseRejection: String?
    /// The key arrived but no folder is linked: the Finish Connecting to GoBase alert.
    @Published var finishConnecting = false
    /// A key link that couldn't be used: the GoBase Key Not Saved alert.
    @Published var keyNotSaved: String?
    /// The user chose the Messages folder and macOS still didn't allow reading: step 1 offers Full Disk Access instead.
    @Published private(set) var folderChoiceFailed = false

    // Data and status
    /// What the card and the preview show: `allConversations` with unknown senders left out unless they're shown.
    @Published private(set) var conversations: [Conversation] = []
    private var allConversations: [Conversation] = []
    /// How the last read ended: only a good one puts conversations, or "none", on the card.
    @Published private(set) var readState = CardPolicy.ReadState.notYet
    @Published private(set) var lastRead: Date?
    @Published private(set) var lastWrite: Date?
    @Published private(set) var problem: String?
    @Published private(set) var gobaseVerdict: String?
    @Published private(set) var entries: [LogEntry] = []
    @Published var page: Page = .setup

    var openWindowAction: OpenWindowAction?

    private var started = false
    private var timer: Timer?
    private var watcher: DispatchSourceFileSystemObject?
    private var debounce: Task<Void, Never>?
    private var pendingWrite: Task<Void, Never>?
    private var lastWritten: Data?
    private var names: [String: String] = [:]
    private var namesLoaded: Date?
    /// One read at a time; a read overtaken by a request or a settings change is thrown away and done again.
    private var gate = ReadGate()
    private var keychainStatusAtLaunch = ""
    /// Disconnected, and deleting the key at launch failed: nothing is written, and the user is told.
    private var keyCleanupFailed = false
    /// GoBase's refresh signal can come from any app: at most one forced update per 15 s.
    private var lastExternalRefresh: Date?
    private var pendingExternal: Task<Void, Never>?

    private init() {
        fdaAllowed = ChatDB.canRead()
        contactsAllowed = ContactNames.isAllowed
        let stored = UserDefaults.standard.string(forKey: AppSettings.folderPathKey)
        folderPath = stored.flatMap { Self.isModulesFolder($0) ? $0 : nil }
        // After Disconnect (or an Uninstall whose Keychain delete failed) the key is deleted again before anything
        // reads it, so a key left behind is never read, moved or used. The flag stays until the user connects again.
        if UserDefaults.standard.bool(forKey: "disconnectedFromGoBase") {
            keyCleanupFailed = !GoBaseKey.delete()
            hasKey = false
        } else {
            switch GoBaseKey.lookup() {
            case .key: hasKey = true
            case .none: hasKey = false
            // No answer yet: go by whether a key was saved before.
            case .unavailable: hasKey = UserDefaults.standard.object(forKey: "keySavedAt") != nil
            }
        }
        keychainStatusAtLaunch = GoBaseKey.lastStatus
        loginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: Derived state

    /// Done when every step is done, in order.
    var setupComplete: Bool { fdaAllowed && contactsAllowed && folderPath != nil && hasKey }
    /// The first step that isn't done (0–2), or 3 when all are. Step 3, Connect to GoBase, needs the key and
    /// GoBase's folder, which the app finds by itself.
    var currentStep: Int {
        if !fdaAllowed { return 0 }
        if !contactsAllowed { return 1 }
        if !hasKey || folderPath == nil { return 2 }
        return 3
    }
    /// The window opens at launch until setup is done, and whenever the menu-bar icon is hidden.
    var opensWindowAtLaunch: Bool { !setupComplete || !AppSettings.showMenuBarIcon }
    var isLive: Bool { setupComplete && lastWrite != nil }
    /// GoBase accepted a card it opened with the current key (the verdict is cleared whenever the key changes).
    var gobaseAccepted: Bool { hasKey && gobaseVerdict?.hasPrefix("Accepted") == true }
    /// A connection problem to fix in step 3, with its reason; nil when connected or never connected.
    /// Whether GoBase has read the card yet is shown with the card's status instead.
    var waitingReason: String? {
        guard hasKey else {
            if keyRemovedByGoBase { return "GoBase removed this card’s key." }
            // A key saved by another copy of the app (builds before 30): connect again rather than a password prompt.
            if GoBaseKey.legacyUnreadable { return "Click Connect in GoBase to send this Mac’s key again." }
            return nil
        }
        if keyRemovedByGoBase { return "GoBase says it removed this card’s key. Click Connect in GoBase to connect again, or Disconnect…." }
        guard let folder = folderPath else { return "GoBase’s folder isn’t in iCloud Drive on this Mac yet. Open GoBase once, or choose its folder." }
        if !FileManager.default.fileExists(atPath: folder) { return "GoBase’s folder can’t be found." }
        return nil
    }
    /// The card's delivery, for the card status banner: nil when GoBase accepted it.
    var deliveryNote: String? {
        guard setupComplete, lastWrite != nil else { return nil }
        if let gobaseRejection { return "GoBase couldn’t read the card: " + gobaseRejection }
        if gobaseAccepted { return nil }
        return "Written; GoBase hasn’t read it yet."
    }

    var menuBarState: MenuBarIcon.State {
        if problem != nil || !setupComplete { return .attention }
        return conversations.isEmpty ? .clear : .unanswered
    }

    var menuSummary: String {
        if !setupComplete { return "Setup isn’t finished" }
        if let problem { return MessagesModule.clip(problem, 60) }
        if readState != .good { return "Reading Messages…" }
        let count = conversations.count
        return count == 0 ? "No unanswered conversations" : "\(count) unanswered conversation\(count == 1 ? "" : "s")"
    }

    // MARK: Start

    func start() {
        guard !started else { return }
        started = true
        addLog("Started \(Self.versionString)")
        // Result codes only (0 = OK, -25300 = no key saved), never the key.
        addLog("Keychain: \(keychainStatusAtLaunch.isEmpty ? "not read" : keychainStatusAtLaunch)")
        if hasKey && folderPath == nil { autoLink() }
        if keyCleanupFailed {
            setProblem("Disconnected, but the key couldn’t be removed from the Keychain (\(keychainStatusAtLaunch)). Nothing is written to GoBase; the app tries again at its next start.")
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in MessagesModel.shared.tick() }
        }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in MessagesModel.shared.refreshRequested() }
        }, Self.refreshSignal as CFString, nil, .deliverImmediately)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in MessagesModel.shared.recheckPermissions() }
        }
        // Yes/no only, so the log never holds anything private.
        Self.log.notice("Setup: Full Disk Access \(self.fdaAllowed ? "yes" : "no", privacy: .public), Contacts \(self.contactsAllowed ? "yes" : "no", privacy: .public), linked \(self.folderPath != nil ? "yes" : "no", privacy: .public), key \(self.hasKey ? "yes" : "no", privacy: .public)")
        refresh(force: true)
    }

    private func tick() {
        let every = Double(AppSettings.checkEveryMinutes * 60)
        // After a failed read, again every minute.
        if readState != .good || Date().timeIntervalSince(lastRead ?? .distantPast) >= every - 5 { refresh(force: false, reason: "scheduled") }
    }

    private func refreshRequested() {
        let wait = 15 - Date().timeIntervalSince(lastExternalRefresh ?? .distantPast)
        guard wait <= 0 else {
            // Too soon: one update when the 15 s are up, however many requests arrive.
            if pendingExternal == nil {
                pendingExternal = Task {
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    pendingExternal = nil
                    refreshRequested()
                }
            }
            return
        }
        lastExternalRefresh = Date()
        addLog("GoBase asked for an update")
        refresh(force: true)
    }

    /// Back in the app (e.g. from System Settings): the permissions may have changed.
    func recheckPermissions() {
        let fda = ChatDB.canRead()
        let contacts = ContactNames.isAllowed
        if fda != fdaAllowed || contacts != contactsAllowed {
            fdaAllowed = fda
            updateContactsPermission()
            namesLoaded = nil
            gate.invalidate()
            refresh(force: true)
        }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    // MARK: Reading

    /// Reads Messages (off the main thread) and writes the card if something changed (or `force`). `reason` goes in the
    /// Activity Log line ("scheduled", "Messages changed").
    func refresh(force: Bool, reason: String? = nil) {
        // GoBase's folder was gone (iCloud Drive off, GoBase not opened yet): found again by itself once it's there.
        if hasKey { autoLink() }
        fdaAllowed = ChatDB.canRead()
        updateContactsPermission()
        guard fdaAllowed else {
            setConversations([], read: .notYet)
            writeModule(force: force)
            return
        }
        startWatching()
        guard let token = gate.begin(force: force) else { return }
        let days = AppSettings.lookBackDays
        let withText = AppSettings.showText
        let contactsAtStart = contactsAllowed
        let loadNames = contactsAllowed && Date().timeIntervalSince(namesLoaded ?? .distantPast) > 1800
        let cached = contactsAllowed ? names : [:]
        Task {
            let result = await Task.detached(priority: .utility) { () -> (Result<[Conversation], Error>, [String: String]?, Bool) in
                let fresh = loadNames ? ContactNames.load() : nil
                let failed = loadNames && fresh == nil
                let list = Result { try ChatDB.unanswered(days: days, withText: withText, names: fresh ?? cached) }
                return (list, fresh, failed)
            }.value
            // Asked again while reading, or the options or permissions changed: this result may hold names or text
            // the user has just turned off. Throw it away and read again with the settings as they are now.
            if case .readAgain(let again) = gate.finish(token, force: force) {
                refresh(force: again, reason: reason)
                return
            }
            // Contacts allowed or turned off while reading, with nothing else noticing yet: the same.
            if ContactNames.isAllowed != contactsAtStart {
                refresh(force: true, reason: reason)
                return
            }
            if let fresh = result.1 {
                names = fresh
                namesLoaded = Date()
            }
            // Contacts couldn't be read and no names are known: everyone would look unknown.
            if result.2, names.isEmpty {
                setConversations([], read: .failed("Couldn’t read your contacts on your Mac. Trying again."))
                setProblem("Couldn’t read your contacts. Messages for GoBase tries again at the next update.")
                writeModule(force: force)
                return
            }
            if result.2 { addLog("Couldn’t read your contacts; used the names read before", problem: true) }
            switch result.0 {
            case .success(let all):
                setConversations(all, read: .good)
                // Counts only, never names. The same line again just moves to the top with the new time.
                let why = reason.map { " (\($0))" } ?? ""
                let count = conversations.count
                addLog("Read Messages\(why): \(count) unanswered conversation\(count == 1 ? "" : "s")", merge: true)
                lastRead = Date()
                if problem?.hasPrefix("Couldn’t read") == true || problem?.hasPrefix("Can’t read Messages") == true { problem = nil }
            case .failure(let error):
                if let dbError = error as? ChatDBError, case .noAccess = dbError { fdaAllowed = false }
                setConversations([], read: .failed("Couldn’t read Messages on your Mac. Trying again."))
                setProblem(error.localizedDescription)
            }
            writeModule(force: force)
        }
    }

    /// Everything read, and what's shown: unknown senders (one-to-one, not in Contacts) are left out unless the user
    /// shows them, whether or not any names loaded (an empty address book means everyone is unknown). Groups always show.
    private func setConversations(_ all: [Conversation], read: CardPolicy.ReadState) {
        readState = read
        allConversations = all
        conversations = AppSettings.showUnknown ? all : all.filter { !$0.unknown }
    }

    /// Contacts permission as it is now. When it changes, everything read before is forgotten (it had the wrong names)
    /// and any read in flight is thrown away.
    private func updateContactsPermission() {
        let contacts = ContactNames.isAllowed
        if contacts != contactsAllowed {
            gate.invalidate()
            forgetNames()
        }
        contactsAllowed = contacts
    }

    /// Messages writes to chat.db-wal: rereads a few seconds after it changes.
    private func startWatching() {
        guard watcher == nil else { return }
        let path = ChatDB.path + "-wal"
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler {
            let event = source.data
            Task { @MainActor in MessagesModel.shared.messagesChanged(event) }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        watcher = source
    }

    private func messagesChanged(_ event: DispatchSource.FileSystemEvent) {
        if event.contains(.delete) || event.contains(.rename) {
            watcher?.cancel()
            watcher = nil
        }
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            refresh(force: false, reason: "Messages changed")
        }
    }

    // MARK: Writing GoBase's module

    /// Writes the card. `disconnecting`: the one last sealed "Disconnected" card; returns whether it was written.
    @discardableResult
    private func writeModule(force: Bool, disconnecting: Bool = false) -> Bool {
        guard let folder = folderPath else { return false }
        guard Self.isModulesFolder(folder) else {
            forgetFolder(reason: "The saved folder isn’t GoBase’s folder in iCloud Drive. Click Choose GoBase Folder… under step 3.")
            return false
        }
        // After Disconnect nothing is written until a key is added again, even if the Keychain still has one: the
        // "Disconnected" card stays. The rules are in CardPolicy (tested).
        if disconnected, !disconnecting { return false }
        // Permissions as they are at this moment, not when Messages was read: a delayed write can't use a name or a
        // conversation the user has since turned off.
        if !disconnecting {
            fdaAllowed = ChatDB.canRead()
            updateContactsPermission()
        }
        let lookup = GoBaseKey.lookup()
        let key = lookup.key
        if lookup == .unavailable {
            if !disconnecting {
                setProblem("The Keychain couldn’t give this app its key (\(GoBaseKey.lastStatus)). The card stays as it is; the app tries again at the next update.")
            }
        } else {
            hasKey = key != nil && !disconnected
            if problem?.hasPrefix("The Keychain couldn’t") == true { problem = nil }
        }
        let state = CardPolicy.State(hasKey: key != nil, keyUnavailable: lookup == .unavailable, read: readState,
                                     canReadMessages: fdaAllowed, contactsAllowed: contactsAllowed,
                                     showText: AppSettings.showText, showUnknown: AppSettings.showUnknown,
                                     disconnected: disconnected, disconnecting: disconnecting)
        guard var module = CardPolicy.card(state, conversations: conversations,
                                           checkEveryMinutes: AppSettings.checkEveryMinutes, now: Date()) else { return false }
        var comparable = module
        comparable.removeValue(forKey: "expectedUpdate")
        let content = try? JSONSerialization.data(withJSONObject: comparable, options: [.sortedKeys])
        let sinceLast = Date().timeIntervalSince(lastWrite ?? .distantPast)
        // Unchanged content is still rewritten (fresh generatedAt) at half the card's staleAfter, so GoBase never calls
        // a quiet card out of date.
        let heartbeatDue = sinceLast >= Double(max(AppSettings.checkEveryMinutes, 1) * 60 * 2) - 30
        if !disconnecting, !force, !heartbeatDue, content != nil, content == lastWritten { return false }
        if !disconnecting, !force, sinceLast < 60 {
            pendingWrite?.cancel()
            pendingWrite = Task {
                try? await Task.sleep(nanoseconds: UInt64((60 - sinceLast) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                writeModule(force: false)
            }
            return false
        }
        pendingWrite?.cancel()
        module["generatedAt"] = MessagesModule.iso(Date())
        // The Mac's name only goes in the sealed card, never in the unencrypted empty one.
        var writer: [String: String] = ["app": "Messages for GoBase " + Self.versionString]
        if key != nil { writer["device"] = Host.current().localizedName ?? "Mac" }
        module["writtenBy"] = writer
        guard var data = try? JSONSerialization.data(withJSONObject: module, options: [.prettyPrinted, .sortedKeys]) else { return false }
        if let key {
            do {
                data = try GoBaseKey.seal(data, pastedKey: key)
            } catch {
                setProblem("Couldn’t encrypt the card with the saved key. Click Disconnect…, then Connect again from GoBase.")
                return false
            }
        }
        let cardFolder = Self.cardFolder(in: folder)
        // `v001` is made only inside the checked Modules folder, and checked too: a link planted there could point anywhere.
        guard Self.makeFolder(cardFolder), Self.isCardFolder(cardFolder.path) else {
            forgetFolder(reason: "The saved folder isn’t GoBase’s folder in iCloud Drive. Click Choose GoBase Folder… under step 3.")
            return false
        }
        let url = cardFolder.appendingPathComponent(MessagesModule.fileName)
        var coordinatorError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { target in
            // Only the very file asked for; an atomic write replaces a link at that name rather than following it.
            guard target.standardizedFileURL.path == url.standardizedFileURL.path, Self.isCardFolder(cardFolder.path) else {
                writeError = CocoaError(.fileWriteNoPermission)
                return
            }
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinatorError ?? writeError {
            setProblem("Couldn’t write the card to GoBase’s folder (\(error.localizedDescription)). Check that iCloud Drive is on, then click Update Now.")
            return false
        }
        lastWritten = content
        lastWrite = Date()
        if disconnecting {
            addLog("Updated the card in GoBase: disconnected")
        } else if key == nil {
            addLog("Updated the card in GoBase: empty until the encryption key is added", merge: true)
        } else if !fdaAllowed {
            addLog("Updated the card in GoBase: needs permission to read Messages", merge: true)
        } else if !contactsAllowed {
            addLog("Updated the card in GoBase: needs Contacts", merge: true)
        } else if case .failed = readState {
            addLog("Updated the card in GoBase: couldn’t read Messages or Contacts", merge: true)
        } else {
            let count = conversations.count
            addLog("Updated the card in GoBase: \(count) conversation\(count == 1 ? "" : "s"), encrypted", merge: true)
        }
        removeOldFiles(in: folder)
        if problem?.hasPrefix("Couldn’t write") == true || problem?.hasPrefix("Couldn’t encrypt") == true { problem = nil }
        Self.log.notice("module written (\(data.count, privacy: .private) bytes, encrypted \(key != nil, privacy: .private))")
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(Self.updatedSignal as CFString), nil, nil, true)
        if !disconnecting {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.readVerdict() }
        }
        return true
    }

    /// The files from before the move to `v001`: only after a successful write there, and only our own two names.
    private func removeOldFiles(in folder: String) {
        guard Self.isModulesFolder(folder) else { return }
        let linked = URL(fileURLWithPath: folder, isDirectory: true)
        var removed = false
        for name in [MessagesModule.fileName, MessagesModule.statusFileName] {
            let old = linked.appendingPathComponent(name)
            // Only our own regular file: never a folder or a link someone put at that name.
            guard (try? FileManager.default.attributesOfItem(atPath: old.path)[.type]) as? FileAttributeType == .typeRegular else { continue }
            if (try? FileManager.default.removeItem(at: old)) != nil { removed = true }
        }
        if removed { addLog("Removed the old card files from GoBase’s Modules folder") }
    }

    /// GoBase's answer (messages.status.json): accepted or rejected, with errors and warnings. Once the card has a key
    /// the answer is sealed. One that can't be opened shows a warning and never counts as accepted or leaves the old
    /// answer showing.
    private func readVerdict() {
        guard let folder = folderPath, Self.isModulesFolder(folder) else { return }
        // Disconnected: GoBase's answer is sealed with the key we deleted, and there's nothing to check.
        if disconnected { return }
        let cardFolder = Self.cardFolder(in: folder)
        guard Self.isCardFolder(cardFolder.path) else { return }
        let url = cardFolder.appendingPathComponent(MessagesModule.statusFileName)
        let data: Data
        switch SmallFile.read(url, limit: 64 * 1024) {
        case .missing:
            // None yet, or gone: nothing GoBase said before counts.
            gobaseVerdict = nil
            gobaseRejection = nil
            clearAnswerProblem()
            return
        case .refused:
            // Not a small regular file: not GoBase's answer. Nothing it said before counts any more.
            Self.log.notice("ignored a status file that isn’t a small regular file")
            gobaseVerdict = nil
            gobaseRejection = nil
            clearAnswerProblem()
            return
        case .data(let read): data = read
        }
        // Not JSON: no answer to go by (shown as not read yet), never an old Accepted.
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            gobaseVerdict = nil
            gobaseRejection = nil
            clearAnswerProblem()
            return
        }
        let lookup = GoBaseKey.lookup()
        // Without the key there's no telling what the answer says: look again after the next write.
        if lookup == .unavailable { return }
        let key = lookup.key
        let written = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        // An answer sealed with the current key was written by GoBase for this very key, however old: GoBase doesn't
        // rewrite an unchanged answer, and sends the same key again after Disconnect. Only an answer
        // that doesn't open with the current key has to be newer than the key.
        let sealedForThisKey = root["encrypted"] != nil && key.flatMap { try? GoBaseKey.openStatus(data, pastedKey: $0) } != nil
        // Written before the current key was saved: an answer about the old key, not this one.
        if key != nil, !sealedForThisKey, let keySavedAt, let written, written < keySavedAt {
            gobaseVerdict = nil
            gobaseRejection = nil
            clearAnswerProblem()
            return
        }
        // GoBase removed the key: plain, since GoBase no longer has the key, so any app could have written it.
        // Advice only: it's shown with Disconnect…, and the key is kept until the user acts.
        if key != nil, root["encrypted"] == nil, root["keyRemoved"] as? Bool == true {
            removedByGoBase()
            return
        }
        let report: [String: Any]
        if root["encrypted"] != nil {
            guard let key else {
                answerProblem("GoBase’s answer is encrypted and this Mac has no key. Add the key from the gear on the Messages card in GoBase.")
                return
            }
            guard let opened = try? GoBaseKey.openStatus(data, pastedKey: key),
                  let inner = (try? JSONSerialization.jsonObject(with: opened)) as? [String: Any],
                  GoBaseAnswer.accepted(inner) != nil else {
                answerProblem("GoBase’s answer couldn’t be opened: the key may be out of date. Create a new one from the gear on the Messages card in GoBase and add it again.")
                return
            }
            report = inner
        } else if key != nil {
            // With a key, only GoBase's encrypted answer counts: anything else could have been written by another app.
            Self.log.notice("ignored a status file that isn’t GoBase’s encrypted answer")
            gobaseVerdict = nil
            clearAnswerProblem()
            return
        } else {
            report = root
        }
        // Accepted only when the answer says so, in the expected form; anything else isn't an answer.
        guard let accepted = GoBaseAnswer.accepted(report) else {
            answerProblem("GoBase’s answer isn’t in a form this app understands. Update Messages for GoBase, or click Update Now.")
            return
        }
        func messages(_ key: String) -> [String] {
            (report[key] as? [[String: Any]] ?? []).prefix(5).map {
                MessagesModule.clip("\($0["path"] as? String ?? ""): \($0["message"] as? String ?? "")", 160)
            }
        }
        let errors = messages("errors"), warnings = messages("warnings")
        // A new key: GoBase's acceptance counts only when it read the card after the key was saved.
        if accepted, !sealedForThisKey, let keySavedAt, let readAt = (report["readAt"] as? String).flatMap({ ISO8601DateFormatter().date(from: $0) }),
           readAt < keySavedAt {
            return
        }
        if accepted, sealedForThisKey, keyRemovedByGoBase { setKeyRemovedByGoBase(false) }
        gobaseRejection = accepted ? nil : (errors.first ?? "no reason given")
        let verdict = (accepted ? "Accepted" : "Rejected") + (errors + warnings).map { "; " + $0 }.joined()
        guard verdict != gobaseVerdict else { return }
        gobaseVerdict = verdict
        clearAnswerProblem()
        if !accepted {
            setProblem(MessagesModule.clip("GoBase couldn’t read the card: " + errors.joined(separator: "; "), 400))
        } else if warnings.isEmpty {
            addLog("GoBase accepted the card")
        } else {
            setProblem(MessagesModule.clip("GoBase accepted the card, with: " + warnings.joined(separator: "; "), 400))
        }
    }

    private func answerProblem(_ message: String) {
        gobaseVerdict = "Couldn’t read GoBase’s answer"
        setProblem(message)
    }

    private func clearAnswerProblem() {
        guard let problem else { return }
        if ["GoBase couldn’t", "GoBase accepted", "GoBase’s answer"].contains(where: problem.hasPrefix) { self.problem = nil }
    }

    // MARK: Setup actions

    /// Step 1: the user chooses the Messages folder in a folder dialog, and macOS lets the app read what
    /// the user chose, with no Full Disk Access. It lasts after relaunch, updates and restarts.
    func chooseMessagesFolder() {
        let folder = URL(fileURLWithPath: (ChatDB.path as NSString).deletingLastPathComponent, isDirectory: true)
        let panel = NSOpenPanel()
        panel.message = "Click Choose to let Messages for GoBase read your Messages history. It only reads, on this Mac."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let path = picked.resolvingSymlinksInPath().standardizedFileURL.path
        guard path == folder.resolvingSymlinksInPath().standardizedFileURL.path else {
            problem = "That isn’t the Messages folder. Click Choose Messages Folder… and click Choose without changing folders."
            return
        }
        refresh(force: true)
        folderChoiceFailed = !fdaAllowed
        addLog(fdaAllowed ? "Messages folder chosen: can read Messages" : "Messages folder chosen, but macOS didn’t allow reading")
        if fdaAllowed, problem?.hasPrefix("That isn’t the Messages folder") == true { problem = nil }
    }

    func openFullDiskAccessSettings() {
        open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        addLog("Opened Full Disk Access settings")
    }

    func checkFullDiskAccess() {
        let before = fdaAllowed
        refresh(force: true)
        if !before && fdaAllowed { addLog("Full Disk Access allowed") }
    }

    func allowContacts() {
        if ContactNames.wasAsked {
            open("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Contacts")
            addLog("Opened Contacts settings")
            return
        }
        Task {
            let granted = await ContactNames.request()
            updateContactsPermission()
            addLog(granted ? "Contacts allowed" : "Contacts not allowed", problem: !granted)
            namesLoaded = nil
            gate.invalidate()
            refresh(force: true)
        }
    }

    /// Finds GoBase's folder by itself (it's at the same place on every Mac): GoBase/Documents in iCloud Drive must
    /// exist, which means GoBase is set up on this Mac. Used once there is a key; the folder dialog (link()) is only
    /// the fallback when GoBase's folder isn't there. Returns whether the app is linked afterwards.
    @discardableResult
    func autoLink() -> Bool {
        if folderPath != nil { return true }
        let modules = Self.suggestedFolder
        guard Self.ensureModulesFolder() else { return false }
        folderPath = modules.path
        UserDefaults.standard.set(modules.path, forKey: AppSettings.folderPathKey)
        lastWritten = nil
        gobaseVerdict = nil
        clearFolderProblem()
        addLog("Found GoBase’s folder in iCloud Drive")
        return true
    }

    /// Choose GoBase Folder… (fallback): the folder dialog opens at GoBase's Modules folder; the user clicks Choose.
    func link() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = Self.suggestedFolder.deletingLastPathComponent()
        panel.prompt = "Choose"
        panel.message = "Choose GoBase’s folder (iCloud Drive › GoBase)."
        NSApp.activate()
        var url: URL
        // GoBase, GoBase/Modules or GoBase/Modules/v001 ; anything else: the reason, and the panel again.
        while true {
            guard panel.runModal() == .OK, let picked = panel.url else { return }
            if let modules = Self.modulesFolder(for: picked) {
                url = modules
                break
            }
            panel.message = "That isn’t GoBase’s folder. Choose iCloud Drive › GoBase."
            panel.directoryURL = Self.suggestedFolder.deletingLastPathComponent()
        }
        guard url.standardizedFileURL.path == Self.suggestedFolder.standardizedFileURL.path, Self.ensureModulesFolder() else {
            setProblem("That isn’t GoBase’s folder in iCloud Drive. Click Choose GoBase Folder… and choose iCloud Drive › GoBase.")
            return
        }
        clearFolderProblem()
        folderPath = url.path
        UserDefaults.standard.set(url.path, forKey: AppSettings.folderPathKey)
        lastWritten = nil
        gobaseVerdict = nil
        addLog("Linked to GoBase (\(url.lastPathComponent))")
        refresh(force: true)
    }

    /// Add Key… → Save. Returns why the key was refused, or nil when saved.
    func saveKey(_ pasted: String) -> String? {
        let key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix(GoBaseKey.prefix), let moduleID = GoBaseKey.moduleID(in: key) else {
            return "That isn’t a GoBase encryption key. Copy it from the gear on the Messages card in GoBase."
        }
        guard moduleID == MessagesModule.moduleID else { return "This key is for a different card." }
        let previous = GoBaseKey.read()
        guard GoBaseKey.save(key) else {
            addLog("Couldn’t save the pasted key (Keychain: \(GoBaseKey.lastStatus))", problem: true)
            return "Couldn’t save the key in your keychain (\(GoBaseKey.lastStatus))."
        }
        clearFromClipboardLater(key)
        setKeyFromGoBase(false)
        keySaved(key, previous: previous)
        addLog("Encryption key saved")
        autoLink()
        refresh(force: true)
        if folderPath == nil { finishConnecting = true }
        return nil
    }

    /// GoBase's Connect handed us the key (AppDelegate checked the link). Replaces any older key, writes the card
    /// encrypted at once and shows the window with "Connected to GoBase". Never logs the key.
    func connectFromGoBase(key raw: String, trusted: Bool) {
        guard trusted else {
            addLog("Ignored a Connect link that didn’t come from GoBase", problem: true)
            return
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Another card's link is ignored; a bad key says why.
        if let id = GoBaseKey.moduleID(in: key), id != MessagesModule.moduleID {
            addLog("Ignored a Connect link for another card")
            return
        }
        guard key.hasPrefix(GoBaseKey.prefix), GoBaseKey.moduleID(in: key) != nil else {
            keyNotSaved = "The key GoBase sent isn’t a GoBase encryption key. In GoBase, click Send Key Again."
            showWindow()
            return
        }
        let previous = GoBaseKey.read()
        guard GoBaseKey.save(key) else {
            addLog("Couldn’t save the key from GoBase (Keychain: \(GoBaseKey.lastStatus))", problem: true)
            keyNotSaved = "Couldn’t save the key in your keychain (\(GoBaseKey.lastStatus)). In GoBase, click Send Key Again."
            showWindow()
            return
        }
        setKeyFromGoBase(true)
        keySaved(key, previous: previous)
        addLog(previous == key ? "GoBase sent the key again" : "Connected to GoBase: key received")
        autoLink()
        refresh(force: true)
        page = .setup
        // Folder known: finishes on its own, no alert; otherwise one alert for the one step left.
        if folderPath == nil { finishConnecting = true }
        showWindow()
    }

    /// A key was saved. Only a new key (not the same one sent again) resets GoBase's answer and waits for it to read
    /// the card after now.
    private func keySaved(_ key: String, previous: String?) {
        hasKey = true
        setDisconnected(false)
        setKeyRemovedByGoBase(false)
        lastWritten = nil
        guard key != previous else { return }
        keySavedAt = Date()
        UserDefaults.standard.set(keySavedAt, forKey: "keySavedAt")
        gobaseVerdict = nil
        gobaseRejection = nil
    }

    /// GoBase's answer says it removed the key. That answer isn't sealed, so another app could have written
    /// it: the key is kept, and the user decides (Connect again in GoBase, or Disconnect…).
    private func removedByGoBase() {
        gobaseVerdict = nil
        gobaseRejection = nil
        guard !keyRemovedByGoBase else { return }
        setKeyRemovedByGoBase(true)
        addLog("GoBase says it removed this card’s key", problem: true)
    }

    private func setKeyRemovedByGoBase(_ value: Bool) {
        keyRemovedByGoBase = value
        UserDefaults.standard.set(value, forKey: "keyRemovedByGoBase")
    }

    private func setKeyFromGoBase(_ value: Bool) {
        keyFromGoBase = value
        UserDefaults.standard.set(value, forKey: "keyFromGoBase")
    }

    /// Clipboard managers keep a history, but the user may still be pasting the key into a password manager: clear it
    /// 30 seconds after Save, only if the clipboard still holds that key.
    private func clearFromClipboardLater(_ key: String) {
        Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            let pasteboard = NSPasteboard.general
            guard pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) == key else { return }
            pasteboard.clearContents()
            addLog("Cleared the key from the clipboard")
        }
    }

    /// Disconnect…, in this order: stop writing, write the card once more sealed as
    /// "disconnected", then delete the key. The card file stays, so GoBase shows "Disconnected from Messages for GoBase".
    /// If that last card can't be written, the key stays so the user can try again.
    func disconnect() {
        pendingWrite?.cancel()
        debounce?.cancel()
        pendingExternal?.cancel()
        // Writes run on the main actor, so none is in flight here; a read in flight finds the flag and writes nothing.
        // GoBase's folder may have been gone for a while: look again, so GoBase is told whenever it can be. With a key
        // and no folder, the write fails and the user is asked, every time.
        if hasKey { autoLink() }
        let connected = hasKey
        let toldGoBase = connected && writeModule(force: true, disconnecting: true)
        if connected, !toldGoBase {
            // iCloud Drive may be off: the user can still stop this Mac writing; GoBase keeps the last card until it's stale.
            let alert = NSAlert()
            alert.messageText = "Couldn’t Tell GoBase"
            alert.informativeText = "The Disconnected card couldn’t be written to GoBase’s folder in iCloud Drive. Disconnect anyway? This Mac stops writing the card and removes the key; GoBase shows the last card until it goes out of date."
            alert.addButton(withTitle: "Disconnect Anyway")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                addLog("Couldn’t write the Disconnected card; still connected", problem: true)
                return
            }
        }
        // Nothing is written from here on, even if the Keychain keeps the key.
        setDisconnected(true)
        clearFolderProblem()
        hasKey = false
        setKeyFromGoBase(false)
        setKeyRemovedByGoBase(false)
        lastWritten = nil
        gobaseVerdict = nil
        gobaseRejection = nil
        if !GoBaseKey.delete() {
            setProblem("Disconnected, but the key couldn’t be removed from the Keychain (\(GoBaseKey.lastStatus)). Nothing is written to GoBase; the app tries to remove it again at its next start.")
            return
        }
        addLog(toldGoBase ? "Disconnected from GoBase: key removed; the card in GoBase says Disconnected until you connect again"
                          : "Disconnected from GoBase: key removed; GoBase wasn’t told, and shows the last card until it goes out of date")
    }

    /// Uninstall…: removes everything the app keeps on this Mac, then the user drags it to the Trash. Messages and
    /// Contacts themselves are never touched. The Disconnected card stays in GoBase's folder, so GoBase can say why the
    /// card stopped. GoBase never deletes a module's files: removing the card from a dashboard only
    /// takes it off; the files stay in iCloud Drive until the user deletes them.
    func uninstall() {
        NSApp.activate()
        let ask = NSAlert()
        ask.messageText = "Uninstall Messages for GoBase?"
        ask.informativeText = "This disconnects from GoBase, removes the key from your Keychain, turns off Open at login, resets all of the app’s privacy permissions (such as reading Messages and Contacts), and deletes its settings. Then you drag the app to the Trash. Your messages and contacts aren’t changed."
        ask.addButton(withTitle: "Uninstall")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        if hasKey {
            disconnect()
            guard disconnected else { return }  // the user cancelled Disconnect Anyway
        }
        timer?.invalidate()
        watcher?.cancel()
        pendingWrite?.cancel()
        debounce?.cancel()
        pendingExternal?.cancel()
        setDisconnected(true)  // nothing more is written from here on
        var leftovers: [String] = []
        let keyRemoved = GoBaseKey.delete()
        if !keyRemoved { leftovers.append("the key in your Keychain (search Keychain Access for “Messages for GoBase”)") }
        // Also a login item still waiting for approval.
        let login = SMAppService.mainApp.status
        if login == .enabled || login == .requiresApproval, (try? SMAppService.mainApp.unregister()) == nil {
            leftovers.append("Open at login (System Settings › General › Login Items)")
        }
        let id = Bundle.main.bundleIdentifier ?? "ai.take66.gobase.messages"
        if !Self.resetPrivacyPermissions(bundleID: id) {
            leftovers.append("its privacy permissions (System Settings › Privacy & Security, such as Full Disk Access and Contacts)")
        }
        UserDefaults.standard.removePersistentDomain(forName: id)
        // The key is still there: keep the one flag that stops the app using it, so a later launch deletes it again
        // before reading it and writes nothing.
        if !keyRemoved { setDisconnected(true) }
        Self.log.notice("Uninstalled: key \(leftovers.isEmpty ? "removed" : "check", privacy: .public)")
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        let done = NSAlert()
        done.messageText = "Now Drag Messages for GoBase to the Trash"
        done.informativeText = (leftovers.isEmpty ? "Everything else is removed." : "Remove these by hand: " + leftovers.joined(separator: "; ") + ".")
            + " In GoBase, remove the Messages card from your dashboards. Its files stay in GoBase’s folder in iCloud Drive (Modules › v001) until you delete them. The app quits when you click OK."
        done.addButton(withTitle: "OK")
        done.runModal()
        NSApp.terminate(nil)
    }

    /// `tccutil reset All <bundle ID>`: every privacy permission macOS gave this app, and no other app's. True only when
    /// it started, finished and succeeded.
    private static func resetPrivacyPermissions(bundleID: String) -> Bool {
        let tcc = Process()
        tcc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tcc.arguments = ["reset", "All", bundleID]
        tcc.standardOutput = FileHandle.nullDevice
        tcc.standardError = FileHandle.nullDevice
        do { try tcc.run() } catch { return false }
        tcc.waitUntilExit()
        return tcc.terminationReason == .exit && tcc.terminationStatus == 0
    }

    private func setDisconnected(_ value: Bool) {
        disconnected = value
        UserDefaults.standard.set(value, forKey: "disconnectedFromGoBase")
    }

    func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            addLog(on ? "Opens at login" : "Doesn’t open at login")
        } catch {
            setProblem("Couldn’t change Open at login: \(error.localizedDescription)")
        }
        loginItemEnabled = SMAppService.mainApp.status == .enabled
    }

    func optionsChanged() {
        lastWritten = nil
        gate.invalidate()
        // Message text turned off or unknown senders hidden: gone from the preview at once, and from the card at the
        // next write (CardPolicy applies both settings to every card it builds).
        setConversations(AppSettings.showText ? allConversations : allConversations.map { var c = $0; c.text = nil; return c },
                         read: readState)
        refresh(force: true)
    }

    /// Contacts turned on or off: no name read before (a person's or "Group with …"), and no number shown for want of
    /// one, may reach the card or the preview.
    private func forgetNames() {
        names = [:]
        namesLoaded = nil
        setConversations([], read: .notYet)
    }

    // MARK: Window and other apps

    func showWindow() {
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(AppDelegate.windowID) == true && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else if let openWindow = openWindowAction {
            openWindow(id: AppDelegate.windowID)
        }
    }

    func openGoBase() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.take66.gobase") else {
            setProblem("GoBase isn’t installed on this Mac.")
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func revealModuleFile() {
        guard let folder = folderPath else { return }
        let url = Self.cardFolder(in: folder).appendingPathComponent(MessagesModule.fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: folder, isDirectory: true))
        }
    }

    /// The download page, where the newest version is. The app never connects to the network itself: the browser
    /// opens the page.
    static let downloadPage = "https://take66.ai/gobase/plugins"
    static let privacyPage = "https://take66.ai/gobase/plugins/privacy"
    static let supportMail = "mailto:support@take66.ai?subject=Messages%20for%20GoBase"

    /// Opens a web page in the browser or a new email in Mail; the app itself makes no connection.
    static func openLink(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }

    /// Check for Updates…: opens the download page in the browser. No check of its own (no network access).
    func checkForUpdates() {
        addLog("Opened the download page to check for a newer version (you have \(Self.versionString)).")
        open(Self.downloadPage)
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }

    // MARK: Log

    private func setProblem(_ message: String) {
        guard problem != message else { return }
        problem = message
        addLog(message, problem: true)
    }

    /// `merge`: a routine line (a read, a write) that repeats the newest entry replaces it with the new time instead of
    /// filling the log.
    func addLog(_ text: String, problem: Bool = false, merge: Bool = false) {
        if merge, let first = entries.first, first.text == text, !first.isProblem { entries.removeFirst() }
        entries.insert(LogEntry(date: Date(), text: text, isProblem: problem), at: 0)
        if entries.count > 300 { entries.removeLast(entries.count - 300) }
        // The Activity Log shows the text on this Mac; the system log keeps it private (it can hold file paths, or text
        // from GoBase's answer), so it's redacted unless the user turns on private data in the system log.
        if problem { Self.log.error("\(text, privacy: .private)") } else { Self.log.notice("\(text, privacy: .private)") }
    }

    // MARK: Info

    static var versionString: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// The commit a release was built from (set by the release script), or nil.
    static var sourceCommit: String? {
        guard let commit = Bundle.main.object(forInfoDictionaryKey: "GoBaseSourceCommit") as? String,
              (7...40).contains(commit.count), commit.allSatisfy(\.isHexDigit) else { return nil }
        return String(commit.prefix(7))
    }

    /// That commit's page on GitHub, or nil.
    static var sourceURL: URL? {
        guard sourceCommit != nil, let string = Bundle.main.object(forInfoDictionaryKey: "GoBaseSourceURL") as? String,
              string.hasPrefix("https://github.com/"), let url = URL(string: string) else { return nil }
        return url
    }

    /// Exactly GoBase's Modules folder in iCloud Drive, every folder on the way a real one (`GoBaseFolder`, tested).
    static func isModulesFolder(_ path: String) -> Bool { GoBaseFolder.isModulesFolder(path, modules: suggestedFolder) }
    /// Exactly `v001` in GoBase's Modules folder, a real folder too.
    static func isCardFolder(_ path: String) -> Bool { GoBaseFolder.isCardFolder(path, modules: suggestedFolder) }
    private static func makeFolder(_ url: URL) -> Bool { GoBaseFolder.makeFolder(url) }
    /// GoBase's Modules folder, made if GoBase's Documents folder is there but Modules isn't yet.
    private static func ensureModulesFolder() -> Bool { GoBaseFolder.ensureModulesFolder(suggestedFolder) }

    /// Module files and GoBase's answers go in `v001` inside the linked Modules folder, where older GoBase copies don't
    /// look. The link itself stays the Modules folder.
    static let versionFolder = "v001"
    static func cardFolder(in linked: String) -> URL {
        URL(fileURLWithPath: linked, isDirectory: true).appendingPathComponent(versionFolder, isDirectory: true)
    }

    private func clearFolderProblem() {
        guard let problem else { return }
        if ["That isn’t GoBase’s folder", "The saved folder isn’t"].contains(where: problem.hasPrefix) { self.problem = nil }
    }

    private func forgetFolder(reason: String) {
        folderPath = nil
        UserDefaults.standard.removeObject(forKey: AppSettings.folderPathKey)
        lastWritten = nil
        gobaseVerdict = nil
        setProblem(reason)
    }

    /// The Modules folder for a folder the user picked: GoBase's own folder, its Modules, or Modules/v001; nil otherwise.
    static func modulesFolder(for picked: URL) -> URL? {
        let gobase = suggestedFolder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let path = picked.resolvingSymlinksInPath().standardizedFileURL.path
        let modules = gobase.appendingPathComponent("Modules", isDirectory: true)
        switch path {
        case gobase.path, modules.path, modules.appendingPathComponent(versionFolder).path: return modules
        default: return nil
        }
    }

    static var suggestedFolder: URL {
        URL(fileURLWithPath: ChatDB.realHome, isDirectory: true)
            .appendingPathComponent("Library/Mobile Documents/iCloud~ai~take66~gobase/Documents/Modules", isDirectory: true)
    }
}
