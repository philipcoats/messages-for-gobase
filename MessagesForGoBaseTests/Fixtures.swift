import Foundation
import SQLite3

/// A made-up Messages database in a temporary folder, with only the tables and columns the app reads.
/// Tests never open ~/Library/Messages/chat.db or Contacts, and every name, number and text here is invented.
final class FixtureDatabase {
    let path: String
    private var db: OpaquePointer?
    private var nextMessage: Int64 = 1

    /// The tests' clock: a fixed moment, so "within the last 14 days" never depends on today.
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MessagesForGoBaseTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("fixture.db").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        try exec("""
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, display_name TEXT, style INTEGER, chat_identifier TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, attributedBody BLOB, handle_id INTEGER,
                                  is_from_me INTEGER, is_read INTEGER, item_type INTEGER, associated_message_type INTEGER,
                                  date INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            """)
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    func handle(_ id: Int64, _ address: String) throws {
        try exec("INSERT INTO handle (ROWID, id) VALUES (\(id), '\(address)')")
    }

    /// style 45 = one-to-one, 43 = group (as in Messages).
    func chat(_ id: Int64, name: String? = nil, group: Bool = false, identifier: String = "") throws {
        let display = name.map { "'\($0)'" } ?? "NULL"
        try exec("INSERT INTO chat VALUES (\(id), \(display), \(group ? 43 : 45), '\(identifier)')")
    }

    /// A message `minutesAgo` before `now`.
    func message(chat: Int64, handle: Int64, minutesAgo: Double, fromMe: Bool = false, read: Bool = false,
                 text: String? = nil, attributedBody: Data? = nil, reaction: Bool = false, associatedType: Int32? = nil) throws {
        let id = nextMessage
        nextMessage += 1
        let date = Int64((Self.now.timeIntervalSinceReferenceDate - minutesAgo * 60) * 1_000_000_000)
        var stmt: OpaquePointer?
        let sql = "INSERT INTO message VALUES (?1, ?2, ?3, ?4, ?5, ?6, 0, ?7, ?8)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_int64(stmt, 1, id)
        if let text { sqlite3_bind_text(stmt, 2, text, -1, transient) } else { sqlite3_bind_null(stmt, 2) }
        if let attributedBody {
            _ = attributedBody.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), transient) }
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_int64(stmt, 4, handle)
        sqlite3_bind_int(stmt, 5, fromMe ? 1 : 0)
        sqlite3_bind_int(stmt, 6, read || fromMe ? 1 : 0)
        sqlite3_bind_int(stmt, 7, associatedType ?? (reaction ? 2000 : 0))
        sqlite3_bind_int64(stmt, 8, date)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
        try exec("INSERT INTO chat_message_join VALUES (\(chat), \(id))")
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "FixtureDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
        }
    }

    /// What newer Messages store in `attributedBody`: the text after the "NSString" class name, 5 bytes on, with a
    /// 1-byte length, or 0x81 and a 2-byte length.
    static func attributedBody(_ text: String) -> Data {
        var bytes = Array("streamtyped\u{81}\u{e8}\u{03}\u{84}\u{01}@\u{84}\u{84}\u{84}".utf8)
        bytes += Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2b]
        let utf8 = Array(text.utf8)
        if utf8.count < 0x80 {
            bytes.append(UInt8(utf8.count))
        } else {
            bytes += [0x81, UInt8(utf8.count & 0xff), UInt8(utf8.count >> 8)]
        }
        return Data(bytes + utf8 + [0x86, 0x84])
    }
}

/// Made-up contacts: phone keys (a number saved without its country code) and lowercased emails → names.
let fixtureNames = ["5550100100": "Test Person A", "test.b@example.com": "Test Person B"]
