import Foundation

/// Builds the GoBase module (GoBase's module format, schema 2) from the unanswered conversations.
enum MessagesModule {
    static let moduleID = "messages"
    static let fileName = moduleID + ".json"
    static let statusFileName = moduleID + ".status.json"

    private static let description = "Unread Messages conversations you haven’t replied to yet, from the last days on your Mac. Read-only: it never sends or changes anything."
    private static let privacy = "Shares sender names, times and counts from Messages on this Mac; message text only if you turn it on. The encrypted card also holds each sender’s phone number or email, to open the conversation, and this Mac’s name."

    /// Before the key is saved: an empty card, so it can be added to a GoBase dashboard.
    static func empty() -> [String: Any] {
        var module = header()
        module["health"] = ["state": "setup-needed",
                            "message": "Add the encryption key in Messages for GoBase to show your messages."]
        module["items"] = [[String: Any]]()
        return module
    }

    /// After Disconnect: written once, sealed with the key about to be deleted, so GoBase shows "Disconnected from
    /// Messages for GoBase".
    static func disconnected() -> [String: Any] {
        var module = header()
        module["disconnected"] = true
        module["items"] = [[String: Any]]()
        return module
    }

    /// Messages or Contacts couldn't be read: an error with nothing from Messages, never "no unanswered conversations".
    static func failed(_ message: String, checkEveryMinutes: Int, now: Date) -> [String: Any] {
        var module = header()
        module["health"] = ["state": "error", "message": message]
        setTiming(&module, checkEveryMinutes: checkEveryMinutes, now: now)
        module["emptyText"] = message
        module["items"] = [[String: Any]]()
        return module
    }

    /// The full card (only ever written sealed). `withText` is the user's setting at the moment of writing: with it
    /// off, no message text goes in the card, whatever an earlier read returned.
    static func full(_ conversations: [Conversation], withText: Bool, checkEveryMinutes: Int, now: Date) -> [String: Any] {
        let conversations = withText ? conversations : conversations.map { var c = $0; c.text = nil; return c }
        var module = header()
        let count = conversations.count
        module["badge"] = count
        module["health"] = ["state": "ok",
                            "message": count == 0 ? "No unanswered conversations" : "\(count) unanswered conversation\(count == 1 ? "" : "s")"]
        setTiming(&module, checkEveryMinutes: checkEveryMinutes, now: now)
        module["emptyText"] = "No unanswered messages"
        module["items"] = conversations.prefix(200).map(item)
        module["actionItems"] = actionItems(conversations)
        return module
    }

    /// The card's Summary lines on GoBase's dashboard: one per unanswered conversation, newest first, at most 10
    /// (the tenth says how many more). Each carries the conversation's link; GoBase ignores it until it supports it.
    static func actionItems(_ conversations: [Conversation]) -> [[String: Any]] {
        let shown = conversations.count > 10 ? Array(conversations.prefix(9)) : conversations
        var lines: [[String: Any]] = shown.map { c in
            var line: [String: Any] = ["text": clip(c.name + (c.unknown ? ": Unknown sender" : ""), 200), "value": c.unread]
            if let text = c.text { line["lines"] = [clip(text, 240)] }
            if let link = link(c) { line["link"] = link }
            return line
        }
        if conversations.count > 10 {
            lines.append(["text": "\(conversations.count - 9) more unanswered conversations", "link": "imessage://"])
        }
        return lines
    }

    private static func setTiming(_ module: inout [String: Any], checkEveryMinutes: Int, now: Date) {
        module["staleAfter"] = max(checkEveryMinutes, 1) * 60 * 4
        module["expectedUpdate"] = iso(now.addingTimeInterval(Double(max(checkEveryMinutes, 1) * 60)))
    }

    private static func header() -> [String: Any] {
        ["schema": 2, "id": moduleID, "name": "Messages", "icon": "message.fill",
         "description": description, "privacy": privacy, "homeLink": "imessage://"]
    }

    private static func item(_ c: Conversation) -> [String: Any] {
        var item: [String: Any] = [
            "id": "chat-\(c.id)",
            "kind": "notification",
            "dismissible": true,
            "title": clip(c.name, 120),
            "occurredAt": iso(c.latest),
            "icon": c.isGroup ? "person.2.fill" : (c.unknown ? "questionmark.bubble" : "message"),
            "urgency": c.unknown ? "low" : "normal",
        ]
        // Bold name, "unread" on its line, the unread count at the end, the text (if on) underneath.
        item["summary"] = c.unknown ? "unread, unknown sender" : "unread"
        item["value"] = c.unread
        if let text = c.text { item["lines"] = [clip(text, 240)] }
        if c.unknown { item["tags"] = ["unknown"] }
        if let link = link(c) { item["link"] = link }
        return item
    }

    /// Opens the conversation in Messages when possible.
    static func link(_ c: Conversation) -> String? {
        guard !c.isGroup, !c.handle.isEmpty else { return "imessage://" }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+@._-"))
        guard let handle = c.handle.addingPercentEncoding(withAllowedCharacters: allowed) else { return "imessage://" }
        return c.handle.contains("@") ? "imessage:\(handle)" : "sms:\(handle)"
    }

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    static func clip(_ s: String, _ max: Int) -> String {
        s.count > max ? String(s.prefix(max - 1)) + "…" : s
    }
}

/// Reads a small file GoBase wrote, safely: a regular file only (never a link, folder or device), and never more than
/// `limit` bytes, so a file planted in GoBase's folder can't make the app follow it elsewhere or read something huge.
enum SmallFile {
    enum Outcome: Equatable {
        case missing
        case refused      // not a regular file, or bigger than the limit
        case data(Data)
    }

    static func read(_ url: URL, limit: Int) -> Outcome {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .refused }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit else { return .refused }
        var buffer = [UInt8](repeating: 0, count: limit + 1)
        var total = 0
        while total <= limit {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + total, limit + 1 - total) }
            if n < 0 { return .refused }
            if n == 0 { break }
            total += n
        }
        return total > limit ? .refused : .data(Data(buffer.prefix(total)))
    }
}

/// GoBase's folder, checked before every write, read and delete: exactly the expected path (not where links lead),
/// and every folder from iCloud Drive's own `Mobile Documents` down a real folder, never a link. So a changed
/// preference or a link planted anywhere on the way can't make the app write or delete files elsewhere. `modules` is
/// GoBase's `…/Mobile Documents/<container>/Documents/Modules` (a made-up one in the tests).
enum GoBaseFolder {
    static let versionFolder = "v001"

    static func isModulesFolder(_ path: String, modules: URL) -> Bool {
        guard standard(path) == modules.standardizedFileURL.path else { return false }
        return parentsAreReal(modules) && isRealFolder(modules)
    }

    /// `Mobile Documents`, GoBase's container and its Documents.
    private static func parentsAreReal(_ modules: URL) -> Bool {
        let documents = modules.deletingLastPathComponent()
        let container = documents.deletingLastPathComponent()
        return [container.deletingLastPathComponent(), container, documents].allSatisfy(isRealFolder)
    }

    static func isCardFolder(_ path: String, modules: URL) -> Bool {
        let expected = modules.appendingPathComponent(versionFolder, isDirectory: true)
        return standard(path) == expected.standardizedFileURL.path
            && isModulesFolder(modules.path, modules: modules) && isRealFolder(expected)
    }

    /// A folder at exactly this path (`lstat`: a link to a folder isn't one).
    static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Makes one missing folder (never its parents), then checks it's a real folder.
    static func makeFolder(_ url: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return isRealFolder(url)
    }

    /// The Modules folder, made if GoBase's Documents folder is there but Modules isn't yet. Every folder above it is
    /// checked first, so nothing is made through a link.
    static func ensureModulesFolder(_ modules: URL) -> Bool {
        guard parentsAreReal(modules), makeFolder(modules) else { return false }
        return isModulesFolder(modules.path, modules: modules)
    }

    private static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }
}

/// GoBase's answer (`messages.status.json`, or what's inside the sealed one).
enum GoBaseAnswer {
    /// `accepted` (true/false) or `status` ("accepted"/"rejected"), with `errors` and `warnings` lists when present;
    /// nil when the answer isn't in that form, so it never counts as accepted.
    static func accepted(_ report: [String: Any]) -> Bool? {
        for key in ["errors", "warnings"] where report[key] != nil && !(report[key] is [[String: Any]]) { return nil }
        if let accepted = report["accepted"] as? Bool { return accepted }
        switch report["status"] as? String {
        case "accepted": return true
        case "rejected": return false
        default: return nil
        }
    }
}

/// Which card may be written, from the state at the moment of writing. Kept apart from the app so the tests can check
/// every case without the Keychain, Messages or Contacts.
enum CardPolicy {
    /// How the last read of Messages and Contacts ended.
    enum ReadState: Equatable {
        case notYet
        case good
        case failed(String)
    }

    struct State {
        var hasKey: Bool
        /// The Keychain couldn't say whether there is a key.
        var keyUnavailable: Bool = false
        var read: ReadState = .good
        var canReadMessages: Bool
        var contactsAllowed: Bool
        var showText: Bool
        var showUnknown: Bool = false
        var disconnected: Bool
        var disconnecting: Bool = false
    }

    /// The card to write, or nil when nothing may be written. After Disconnect nothing is written until a new key,
    /// even if the Keychain still holds the old one (its delete failed). Without a key: an empty card only. Without
    /// permission to read Messages or Contacts: a card asking for it, with nothing from Messages and no numbers in
    /// place of names. When the last read failed: an error card with no conversations; before the first read nothing is
    /// written, and the card already there stays. Nor is anything written while the Keychain can't say whether there is
    /// a key: an empty card would replace a good one. Message text and unknown senders follow the settings now, not when Messages was read (groups
    /// always show).
    static func card(_ s: State, conversations: [Conversation], checkEveryMinutes: Int, now: Date) -> [String: Any]? {
        if s.disconnecting { return s.hasKey ? MessagesModule.disconnected() : nil }
        if s.disconnected || s.keyUnavailable { return nil }
        guard s.hasKey else { return MessagesModule.empty() }
        var module: [String: Any]
        if s.canReadMessages && s.contactsAllowed {
            switch s.read {
            case .notYet: return nil
            case .failed(let message):
                module = MessagesModule.failed(message, checkEveryMinutes: checkEveryMinutes, now: now)
            case .good:
                let shown = s.showUnknown ? conversations : conversations.filter { !$0.unknown }
                module = MessagesModule.full(shown, withText: s.showText, checkEveryMinutes: checkEveryMinutes, now: now)
            }
        } else {
            module = MessagesModule.empty()
            module["health"] = ["state": "setup-needed", "message": s.canReadMessages
                ? "Messages for GoBase needs Contacts (Setup, step 2)."
                : "Messages for GoBase needs permission to read Messages (Setup, step 1)."]
        }
        return module
    }
}

/// One read of Messages at a time. A read asked for while one runs, or a change to the options or permissions
/// (`invalidate`), means the running read's result is thrown away and Messages is read again: it may hold names or
/// text the user has just turned off.
struct ReadGate {
    enum Finish: Equatable {
        case use
        case readAgain(force: Bool)
    }

    private(set) var generation = 0
    private(set) var reading = false
    private var queued = false
    private var queuedForce = false

    mutating func invalidate() { generation += 1 }

    /// The read's token, or nil when a read is already running (this one is queued instead).
    mutating func begin(force: Bool) -> Int? {
        guard !reading else {
            queued = true
            queuedForce = queuedForce || force
            return nil
        }
        reading = true
        return generation
    }

    mutating func finish(_ token: Int, force: Bool) -> Finish {
        reading = false
        guard queued || token != generation else { return .use }
        let again = force || queuedForce
        queued = false
        queuedForce = false
        return .readAgain(force: again)
    }
}
