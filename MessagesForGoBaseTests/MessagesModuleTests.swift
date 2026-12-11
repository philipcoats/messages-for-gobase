import XCTest

/// The card against GoBase's module format (schema 2).
final class MessagesModuleTests: XCTestCase {
    private let now = FixtureDatabase.now

    private func conversation(_ id: Int64, name: String = "Test Person A", handle: String = "+15550100100",
                              group: Bool = false, unknown: Bool = false, unread: Int = 1,
                              text: String? = nil) -> Conversation {
        Conversation(id: id, name: name, handle: handle, isGroup: group, unknown: unknown, unread: unread,
                     latest: now.addingTimeInterval(-Double(id) * 60), text: text)
    }

    /// Every card must survive the trip GoBase makes: JSON out, JSON in.
    private func roundTrip(_ module: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: module, options: [.sortedKeys])
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func checkRequiredFields(_ card: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(card["schema"] as? Int, 2, file: file, line: line)
        XCTAssertEqual(card["id"] as? String, "messages", file: file, line: line)
        XCTAssertEqual(card["name"] as? String, "Messages", file: file, line: line)
        let items = try XCTUnwrap(card["items"] as? [[String: Any]], file: file, line: line)
        XCTAssertEqual(Set(items.compactMap { $0["id"] as? String }).count, items.count, "unique item ids", file: file, line: line)
        for item in items {
            XCTAssertNotNil(item["title"] as? String, file: file, line: line)
            XCTAssertEqual(item["kind"] as? String, "notification", file: file, line: line)
            XCTAssertLessThanOrEqual((item["title"] as? String ?? "").count, 120, file: file, line: line)
            XCTAssertLessThanOrEqual((item["summary"] as? String ?? "").count, 240, file: file, line: line)
            for text in item["lines"] as? [String] ?? [] { XCTAssertLessThanOrEqual(text.count, 240, file: file, line: line) }
            XCTAssertLessThanOrEqual((item["lines"] as? [String] ?? []).count, 10, file: file, line: line)
            XCTAssertNotNil(ISO8601DateFormatter().date(from: item["occurredAt"] as? String ?? ""), file: file, line: line)
        }
    }

    func testEmptyCardHasNothingFromMessages() throws {
        let card = try roundTrip(MessagesModule.empty())
        try checkRequiredFields(card)
        XCTAssertEqual((card["items"] as? [Any])?.count, 0)
        XCTAssertEqual((card["health"] as? [String: Any])?["state"] as? String, "setup-needed")
        XCTAssertNil(card["writtenBy"], "the Mac's name goes only in the sealed card")
    }

    func testFullCard() throws {
        let list = [conversation(1, unread: 3, text: "Fixture text"),
                    conversation(2, name: "+15550100101", handle: "+15550100101", unknown: true),
                    conversation(3, name: "Test Group", handle: "test.b@example.com", group: true)]
        let card = try roundTrip(MessagesModule.full(list, withText: true, checkEveryMinutes: 5, now: now))
        try checkRequiredFields(card)
        XCTAssertEqual(card["badge"] as? Int, 3)
        XCTAssertEqual((card["health"] as? [String: Any])?["message"] as? String, "3 unanswered conversations")
        XCTAssertEqual(card["staleAfter"] as? Int, 1200)
        XCTAssertEqual(card["expectedUpdate"] as? String, MessagesModule.iso(now.addingTimeInterval(300)))

        let items = try XCTUnwrap(card["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["id"] as? String }, ["chat-1", "chat-2", "chat-3"])
        XCTAssertEqual(items[0]["summary"] as? String, "unread")
        XCTAssertEqual(items[0]["value"] as? Int, 3)
        XCTAssertEqual(items[0]["lines"] as? [String], ["Fixture text"])
        XCTAssertEqual(items[0]["urgency"] as? String, "normal")
        XCTAssertEqual(items[1]["summary"] as? String, "unread, unknown sender")
        XCTAssertEqual(items[1]["value"] as? Int, 1)
        XCTAssertEqual(items[1]["tags"] as? [String], ["unknown"])
        XCTAssertEqual(items[1]["urgency"] as? String, "low")
        XCTAssertEqual(items[2]["icon"] as? String, "person.2.fill")
        XCTAssertNil(items[2]["lines"])

        let lines = try XCTUnwrap(card["actionItems"] as? [[String: Any]])
        XCTAssertEqual(lines.map { $0["text"] as? String },
                       ["Test Person A", "+15550100101: Unknown sender", "Test Group"])
        XCTAssertEqual(lines.map { $0["value"] as? Int }, [3, 1, 1])
        XCTAssertEqual(lines[0]["lines"] as? [String], ["Fixture text"])
        XCTAssertNil(lines[1]["lines"])
        XCTAssertEqual(lines.map { $0["link"] as? String }, ["sms:+15550100100", "sms:+15550100101", "imessage://"])
    }

    func testDisconnectedCard() throws {
        let card = try roundTrip(MessagesModule.disconnected())
        try checkRequiredFields(card)
        XCTAssertEqual(card["disconnected"] as? Bool, true)
        XCTAssertEqual((card["items"] as? [Any])?.count, 0)
        XCTAssertNil(card["actionItems"])
        XCTAssertNil(card["badge"])
    }

    func testSummaryLines() throws {
        XCTAssertEqual((MessagesModule.full([], withText: true, checkEveryMinutes: 5, now: now)["actionItems"] as? [Any])?.count, 0,
                       "none when nothing is unanswered")
        XCTAssertNil(MessagesModule.empty()["actionItems"], "the empty card keeps GoBase's own line")
        let ten = MessagesModule.actionItems((1...10).map { conversation(Int64($0)) })
        XCTAssertEqual(ten.count, 10)
        let many = MessagesModule.actionItems((1...25).map { conversation(Int64($0)) })
        XCTAssertEqual(many.count, 10, "GoBase shows at most 10")
        XCTAssertEqual(many.last?["text"] as? String, "16 more unanswered conversations")
        let long = MessagesModule.actionItems([conversation(1, name: String(repeating: "x", count: 500))])
        XCTAssertEqual((long[0]["text"] as? String)?.count, 200)
    }

    func testCountWording() throws {
        let none = MessagesModule.full([], withText: true, checkEveryMinutes: 5, now: now)
        XCTAssertEqual((none["health"] as? [String: Any])?["message"] as? String, "No unanswered conversations")
        XCTAssertEqual(none["badge"] as? Int, 0)
        let one = MessagesModule.full([conversation(1)], withText: true, checkEveryMinutes: 5, now: now)
        XCTAssertEqual((one["health"] as? [String: Any])?["message"] as? String, "1 unanswered conversation")
    }

    func testAtMost200Items() throws {
        let many = (1...250).map { conversation(Int64($0)) }
        let card = MessagesModule.full(many, withText: true, checkEveryMinutes: 5, now: now)
        XCTAssertEqual((card["items"] as? [Any])?.count, 200)
        XCTAssertEqual(card["badge"] as? Int, 250, "the badge still counts them all")
    }

    func testLongNamesAndTextAreShortened() throws {
        let long = String(repeating: "x", count: 500)
        let card = try roundTrip(MessagesModule.full([conversation(1, name: long, text: long)], withText: true, checkEveryMinutes: 5, now: now))
        try checkRequiredFields(card)
        XCTAssertEqual(MessagesModule.clip("abcdef", 4), "abc…")
        XCTAssertEqual(MessagesModule.clip("abc", 4), "abc")
    }

    /// Message text turned off after a read: the card built now has none, even from a result that still holds text.
    func testNoTextWhenTurnedOff() throws {
        let card = try roundTrip(MessagesModule.full([conversation(1, text: "Fixture text")], withText: false,
                                                     checkEveryMinutes: 5, now: now))
        let items = try XCTUnwrap(card["items"] as? [[String: Any]])
        XCTAssertNil(items.first?["lines"])
        let summary = try XCTUnwrap(card["actionItems"] as? [[String: Any]])
        XCTAssertNil(summary.first?["lines"])
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: card), as: UTF8.self).contains("Fixture text"))
    }

    /// GoBase's answer file: only a small regular file is read; links, folders and big files are refused.
    func testSmallFileRefusesLinksFoldersAndBigFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MessagesForGoBaseTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let small = folder.appendingPathComponent("small.json"), big = folder.appendingPathComponent("big.json")
        try Data("{}".utf8).write(to: small)
        try Data(count: 2000).write(to: big)
        let link = folder.appendingPathComponent("link.json"), dir = folder.appendingPathComponent("dir.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: small)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertEqual(SmallFile.read(small, limit: 1000), .data(Data("{}".utf8)))
        XCTAssertEqual(SmallFile.read(big, limit: 1000), .refused)
        XCTAssertEqual(SmallFile.read(link, limit: 1000), .refused)
        XCTAssertEqual(SmallFile.read(dir, limit: 1000), .refused)
        XCTAssertEqual(SmallFile.read(folder.appendingPathComponent("none.json"), limit: 1000), .missing)
    }

    func testLinks() {
        XCTAssertEqual(MessagesModule.link(conversation(1, handle: "+15550100100")), "sms:+15550100100")
        XCTAssertEqual(MessagesModule.link(conversation(1, handle: "test.b@example.com")), "imessage:test.b@example.com")
        XCTAssertEqual(MessagesModule.link(conversation(1, group: true)), "imessage://", "a group opens Messages")
        XCTAssertEqual(MessagesModule.link(conversation(1, handle: "")), "imessage://")
        XCTAssertEqual(MessagesModule.link(conversation(1, handle: "a b&c=d")), "sms:a%20b%26c%3Dd", "nothing can add to the link")
    }
}
