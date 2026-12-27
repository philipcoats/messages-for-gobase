import Foundation
import SQLite3

/// One unanswered conversation: unread messages from others with no reply from you after them.
struct Conversation: Equatable, Identifiable, Sendable {
    var id: Int64          // chat.ROWID: stable on this Mac
    var name: String       // contact name, group name, or the handle
    var handle: String     // phone number or email of the person shown
    var isGroup: Bool
    var unknown: Bool      // one-to-one with someone not in Contacts (like Messages' Unknown Senders)
    var unread: Int
    var latest: Date
    var text: String?      // the latest message's text, only when the user turned it on
}

enum ChatDBError: LocalizedError {
    case noAccess
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noAccess: return "Can’t read Messages yet: allow it in Setup, step 1."
        case .failed(let message): return message
        }
    }
}

/// Reads ~/Library/Messages/chat.db read-only. Never writes to it.
enum ChatDB {
    static var realHome: String {
        getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? NSHomeDirectory()
    }
    static var path: String { realHome + "/Library/Messages/chat.db" }

    /// True when macOS lets this app read the database. A database that is busy, damaged or in an unknown form is still
    /// one the app may read: that is a failed read, not a missing permission.
    static func canRead(database: String = path) -> Bool {
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { return permitted(opened) }
        var stmt: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "SELECT 1 FROM message LIMIT 1", -1, &stmt, nil)
        guard prepared == SQLITE_OK else { return permitted(prepared) }
        defer { sqlite3_finalize(stmt) }
        return permitted(sqlite3_step(stmt))
    }

    private static func permitted(_ rc: Int32) -> Bool {
        [SQLITE_OK, SQLITE_ROW, SQLITE_DONE, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_ERROR, SQLITE_SCHEMA, SQLITE_CORRUPT,
         SQLITE_NOTADB].contains(rc)
    }

    /// Unread incoming messages and reactions with no later reply from you, grouped by conversation, newest first.
    /// `database` and `now` are for the tests, which use a made-up database and never chat.db.
    static func unanswered(days: Int, withText: Bool, names: [String: String],
                           database: String = path, now: Date = Date()) throws -> [Conversation] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(database, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw ChatDBError.noAccess
        }
        defer { sqlite3_close(db) }
        // Messages may be writing at this moment: wait for it a little rather than fail.
        sqlite3_busy_timeout(db, 2_000)
        // One set of eligible rows decides everything the card shows: unread, from others, in the look-back, with no
        // reply from you after it. Unread reactions (tapbacks: associated_message_type 2000–2999) count like messages,
        // so the count matches the Messages Dock badge; a removed reaction (3000–3999) and other associated items don't.
        // The person and the text shown come from one row: the newest eligible one, a real message before a reaction;
        // ROWID breaks a tie in time. The time is the newest eligible row's, message or reaction.
        let pick = """
            FROM eligible e2 LEFT JOIN handle h ON h.ROWID = e2.handle_id
            WHERE e2.chat = c.ROWID ORDER BY e2.normal DESC, e2.date DESC, e2.id DESC LIMIT 1
            """
        let latestText = withText ? """
            , (SELECT e2.text \(pick))
            , (SELECT e2.body \(pick))
            """ : ""
        let sql = """
        WITH eligible AS (
          SELECT m.ROWID AS id, cmj.chat_id AS chat, m.date AS date, m.handle_id AS handle_id,
                 m.text AS text, m.attributedBody AS body, (COALESCE(m.associated_message_type, 0) = 0) AS normal
          FROM message m
          JOIN chat_message_join cmj ON cmj.message_id = m.ROWID
          WHERE m.is_from_me = 0 AND m.is_read = 0 AND m.item_type = 0
            AND (COALESCE(m.associated_message_type, 0) = 0 OR m.associated_message_type BETWEEN 2000 AND 2999)
            AND m.date > ?1
            AND NOT EXISTS (
              SELECT 1 FROM message m2 JOIN chat_message_join j2 ON j2.message_id = m2.ROWID
              WHERE j2.chat_id = cmj.chat_id AND m2.is_from_me = 1 AND m2.date > m.date)
        )
        SELECT c.ROWID, COALESCE(c.display_name, ''), c.style, COALESCE((SELECT h.id \(pick)), c.chat_identifier, ''), MAX(e.date), COUNT(e.id)\(latestText)
        FROM eligible e
        JOIN chat c ON c.ROWID = e.chat
        GROUP BY c.ROWID
        ORDER BY MAX(e.date) DESC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            if message.contains("authoriz") || message.contains("unable to open") { throw ChatDBError.noAccess }
            throw ChatDBError.failed("Couldn’t read Messages: \(message)")
        }
        defer { sqlite3_finalize(stmt) }
        let cutoff = Int64((now.timeIntervalSinceReferenceDate - Double(days) * 86_400) * 1_000_000_000)
        sqlite3_bind_int64(stmt, 1, cutoff)

        var result: [Conversation] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                if rc == SQLITE_AUTH || rc == SQLITE_CANTOPEN || rc == SQLITE_PERM { throw ChatDBError.noAccess }
                throw ChatDBError.failed("Couldn’t read Messages: \(String(cString: sqlite3_errmsg(db)))")
            }
            let chatID = sqlite3_column_int64(stmt, 0)
            let chatName = text(stmt, 1)
            let style = sqlite3_column_int(stmt, 2)
            let handle = text(stmt, 3)
            let raw = sqlite3_column_int64(stmt, 4)
            let unread = Int(sqlite3_column_int(stmt, 5))
            let when = Date(timeIntervalSinceReferenceDate: TimeInterval(raw) / 1_000_000_000)
            let isGroup = style == 43
            var name = ContactNames.displayName(handle, names)
            let unknown = !isGroup && !handle.isEmpty && name == handle
            if !chatName.isEmpty {
                name = chatName
            } else if isGroup {
                name = "Group with \(name)"
            }
            var latest: String?
            if withText {
                latest = clean(text(stmt, 6))
                if latest == nil, let blob = blob(stmt, 7) { latest = clean(plainText(fromAttributedBody: blob)) }
            }
            result.append(Conversation(id: chatID, name: name, handle: handle, isGroup: isGroup, unknown: unknown,
                                       unread: unread, latest: when, text: latest))
        }
        return result
    }

    // MARK: Helpers

    private static func text(_ stmt: OpaquePointer?, _ column: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: c)
    }

    private static func blob(_ stmt: OpaquePointer?, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        return count > 0 ? Data(bytes: bytes, count: count) : nil
    }

    /// One line, at most 160 characters, without attachment placeholders.
    private static func clean(_ s: String?) -> String? {
        guard var s else { return nil }
        s = s.replacingOccurrences(of: "\u{FFFC}", with: "")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        return s.count > 160 ? String(s.prefix(159)) + "…" : s
    }

    /// Newer Messages keep the text only in `attributedBody` (a typedstream NSAttributedString):
    /// the string follows the "NSString" class name, after 5 bytes, with a 1, 2 or 4 byte length.
    static func plainText(fromAttributedBody data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let range = bytes.firstRange(of: marker) else { return nil }
        var i = range.upperBound + 5
        guard i < bytes.count else { return nil }
        var length = Int(bytes[i])
        i += 1
        if length == 0x81 {
            guard i + 1 < bytes.count else { return nil }
            length = Int(bytes[i]) | Int(bytes[i + 1]) << 8
            i += 2
        } else if length == 0x82 {
            guard i + 3 < bytes.count else { return nil }
            length = Int(bytes[i]) | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]) << 16 | Int(bytes[i + 3]) << 24
            i += 4
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(decoding: bytes[i..<(i + length)], as: UTF8.self)
    }
}
