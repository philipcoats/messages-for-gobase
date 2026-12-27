import XCTest

final class ChatDBTests: XCTestCase {
    private var fixture: FixtureDatabase!

    override func setUpWithError() throws {
        fixture = try FixtureDatabase()
        try fixture.handle(1, "+15550100100")       // in Contacts
        try fixture.handle(2, "+15550100101")       // in Contacts? no: unknown
        try fixture.handle(3, "Test.B@example.com") // in Contacts by email
        try fixture.handle(4, "+15550100104")

        // 1: one-to-one, two unread, no reply → listed.
        try fixture.chat(1, identifier: "+15550100100")
        try fixture.message(chat: 1, handle: 1, minutesAgo: 30, text: "Fixture text one, older")
        try fixture.message(chat: 1, handle: 1, minutesAgo: 10, text: "Fixture text one")
        // 2: unread, but you replied after it → not listed.
        try fixture.chat(2, identifier: "+15550100104")
        try fixture.message(chat: 2, handle: 4, minutesAgo: 50)
        try fixture.message(chat: 2, handle: 0, minutesAgo: 40, fromMe: true)
        // 3: someone not in Contacts → listed, unknown; text only in attributedBody.
        try fixture.chat(3, identifier: "+15550100101")
        try fixture.message(chat: 3, handle: 2, minutesAgo: 20, attributedBody: FixtureDatabase.attributedBody("Fixture text three"))
        // 4: a named group → listed under its name.
        try fixture.chat(4, name: "Test Group", group: true)
        try fixture.message(chat: 4, handle: 4, minutesAgo: 5)
        // 5: a group without a name → "Group with" the sender.
        try fixture.chat(5, group: true)
        try fixture.message(chat: 5, handle: 3, minutesAgo: 60)
        // 6: already read → not listed.
        try fixture.chat(6, identifier: "+15550100104")
        try fixture.message(chat: 6, handle: 4, minutesAgo: 15, read: true)
        // 7: only a reaction (tapback) → listed, like the Messages Dock badge.
        try fixture.chat(7, identifier: "+15550100104")
        try fixture.message(chat: 7, handle: 4, minutesAgo: 15, reaction: true)
        // 8: older than the 14 days looked back → not listed.
        try fixture.chat(8, identifier: "+15550100104")
        try fixture.message(chat: 8, handle: 4, minutesAgo: 15 * 24 * 60)
    }

    private func read(withText: Bool = false, days: Int = 14) throws -> [Conversation] {
        try ChatDB.unanswered(days: days, withText: withText, names: fixtureNames,
                              database: fixture.path, now: FixtureDatabase.now)
    }

    func testListsOnlyUnansweredConversationsNewestFirst() throws {
        XCTAssertEqual(try read().map(\.id), [4, 1, 7, 3, 5])
    }

    func testCountsUnreadMessagesAndKeepsTheLatestTime() throws {
        let first = try XCTUnwrap(try read().first { $0.id == 1 })
        XCTAssertEqual(first.unread, 2)
        XCTAssertEqual(first.latest.timeIntervalSince(FixtureDatabase.now), -600, accuracy: 0.01)
    }

    func testNamesFromContactsAndUnknownSenders() throws {
        let list = Dictionary(uniqueKeysWithValues: try read().map { ($0.id, $0) })
        XCTAssertEqual(list[1]?.name, "Test Person A")
        XCTAssertEqual(list[1]?.unknown, false)
        XCTAssertEqual(list[3]?.name, "+15550100101")
        XCTAssertEqual(list[3]?.unknown, true)
        XCTAssertEqual(list[4]?.name, "Test Group")
        XCTAssertEqual(list[4]?.isGroup, true)
        XCTAssertEqual(list[4]?.unknown, false, "groups are never marked unknown")
        XCTAssertEqual(list[5]?.name, "Group with Test Person B")
    }

    func testLookBackDays() throws {
        XCTAssertEqual(try read(days: 30).map(\.id), [4, 1, 7, 3, 5, 8])
    }

    func testTextOnlyWhenTurnedOn() throws {
        XCTAssertTrue(try read().allSatisfy { $0.text == nil })
        let list = Dictionary(uniqueKeysWithValues: try read(withText: true).map { ($0.id, $0) })
        XCTAssertEqual(list[1]?.text, "Fixture text one")
        XCTAssertEqual(list[3]?.text, "Fixture text three", "from attributedBody when text is empty")
    }

    /// Reactions count like messages (the Dock badge does); a removed reaction doesn't.
    func testReactionsCountLikeMessages() throws {
        let db = try FixtureDatabase()
        try db.handle(1, "+15550100199")
        try db.chat(1, identifier: "+15550100199")
        try db.message(chat: 1, handle: 1, minutesAgo: 30, text: "Fixture message")
        try db.message(chat: 1, handle: 1, minutesAgo: 20, reaction: true)
        try db.message(chat: 1, handle: 1, minutesAgo: 10, associatedType: 3000)
        try db.chat(2, identifier: "+15550100199")
        try db.message(chat: 2, handle: 1, minutesAgo: 5, text: "Fixture reaction only", reaction: true)
        let list = try ChatDB.unanswered(days: 14, withText: true, names: [:], database: db.path, now: FixtureDatabase.now)
        XCTAssertEqual(list.map(\.id), [2, 1])
        XCTAssertEqual(list.map(\.unread), [1, 2])
        XCTAssertEqual(list.first?.text, "Fixture reaction only", "a reaction's text when nothing else is unread")
    }

    /// A message you've answered never shows, even when a reaction after your reply keeps the conversation listed.
    func testAnsweredMessageTextNeverShows() throws {
        let db = try FixtureDatabase()
        try db.handle(1, "+15550100199")
        try db.chat(1, identifier: "+15550100199")
        try db.message(chat: 1, handle: 1, minutesAgo: 30, text: "Fixture answered text")
        try db.message(chat: 1, handle: 0, minutesAgo: 20, fromMe: true)
        try db.message(chat: 1, handle: 1, minutesAgo: 10, text: "Fixture later reaction", reaction: true)
        let list = try ChatDB.unanswered(days: 14, withText: true, names: [:], database: db.path, now: FixtureDatabase.now)
        XCTAssertEqual(list.map(\.unread), [1])
        XCTAssertEqual(list.first?.text, "Fixture later reaction")
        XCTAssertEqual(list.first?.latest.timeIntervalSince(FixtureDatabase.now) ?? 0, -600, accuracy: 0.01)
    }

    /// Reaction boundaries: 2000 and 2999 count; 1999, 3000 and 3999 don't.
    func testReactionBoundaries() throws {
        for (type, counts) in [(1999, false), (2000, true), (2999, true), (3000, false), (3999, false)] {
            let db = try FixtureDatabase()
            try db.handle(1, "+15550100199")
            try db.chat(1, identifier: "+15550100199")
            try db.message(chat: 1, handle: 1, minutesAgo: 10, associatedType: Int32(type))
            let list = try ChatDB.unanswered(days: 14, withText: false, names: [:], database: db.path, now: FixtureDatabase.now)
            XCTAssertEqual(list.count, counts ? 1 : 0, "associated_message_type \(type)")
        }
    }

    /// The text shown is the newest counted message, a real message before a reaction, never a message already read.
    func testTextComesFromTheCountedMessage() throws {
        let db = try FixtureDatabase()
        try db.handle(1, "+15550100199")
        try db.chat(1, identifier: "+15550100199")
        try db.message(chat: 1, handle: 1, minutesAgo: 30, text: "Fixture counted text")
        try db.message(chat: 1, handle: 1, minutesAgo: 20, read: true, text: "Fixture read text")
        try db.message(chat: 1, handle: 1, minutesAgo: 10, text: "Fixture reaction", reaction: true)
        let list = try ChatDB.unanswered(days: 14, withText: true, names: [:], database: db.path, now: FixtureDatabase.now)
        XCTAssertEqual(list.map(\.unread), [2], "the message and the reaction")
        XCTAssertEqual(list.first?.text, "Fixture counted text")
    }

    /// Two people in a group without a name: the name, the link's address and the text are one person's, even when
    /// someone else reacted later. The time and the count include the reaction.
    func testGroupNameAndTextAreTheSamePersons() throws {
        let db = try FixtureDatabase()
        try db.handle(1, "+15550100100")
        try db.handle(2, "test.b@example.com")
        try db.chat(1, group: true)
        try db.message(chat: 1, handle: 1, minutesAgo: 20, text: "Fixture words from A")
        try db.message(chat: 1, handle: 2, minutesAgo: 10, text: "Fixture reaction from B", reaction: true)
        for withText in [true, false] {
            let group = try XCTUnwrap(try ChatDB.unanswered(days: 14, withText: withText, names: fixtureNames,
                                                            database: db.path, now: FixtureDatabase.now).first)
            XCTAssertEqual(group.name, "Group with Test Person A")
            XCTAssertEqual(group.handle, "+15550100100")
            XCTAssertEqual(group.text, withText ? "Fixture words from A" : nil)
            XCTAssertEqual(group.unread, 2)
            XCTAssertEqual(group.latest.timeIntervalSince(FixtureDatabase.now), -600, accuracy: 0.01)
        }
    }

    /// A one-to-one conversation with a name of its own is still from someone not in Contacts.
    func testNamedOneToOneWithAStrangerIsUnknown() throws {
        let db = try FixtureDatabase()
        try db.handle(1, "+15550100199")
        try db.handle(2, "+15550100100")
        try db.chat(1, name: "Test Chat Name", identifier: "+15550100199")
        try db.message(chat: 1, handle: 1, minutesAgo: 10)
        try db.chat(2, name: "Test Known Name", identifier: "+15550100100")
        try db.message(chat: 2, handle: 2, minutesAgo: 20)
        let list = try ChatDB.unanswered(days: 14, withText: false, names: fixtureNames, database: db.path, now: FixtureDatabase.now)
        XCTAssertEqual(list.map(\.name), ["Test Chat Name", "Test Known Name"])
        XCTAssertEqual(list.map(\.unknown), [true, false])
    }

    /// A file the app may read but can't make sense of is a failed read, not a missing permission.
    func testDamagedDatabaseIsAFailedReadNotAMissingPermission() throws {
        let damaged = fixture.path + "-damaged"
        try Data("not a database, only made-up text for this test".utf8).write(to: URL(fileURLWithPath: damaged))
        let empty = fixture.path + "-empty"
        try Data().write(to: URL(fileURLWithPath: empty))
        for path in [damaged, empty] {
            XCTAssertTrue(ChatDB.canRead(database: path))
            XCTAssertThrowsError(try ChatDB.unanswered(days: 14, withText: false, names: [:], database: path)) { error in
                guard case ChatDBError.failed = error else { return XCTFail("expected failed, got \(error)") }
            }
        }
        XCTAssertTrue(ChatDB.canRead(database: fixture.path))
        XCTAssertFalse(ChatDB.canRead(database: fixture.path + "-missing"))
    }

    func testMissingDatabaseMeansNoAccess() {
        XCTAssertThrowsError(try ChatDB.unanswered(days: 14, withText: false, names: [:],
                                                   database: fixture.path + "-missing")) { error in
            guard case ChatDBError.noAccess = error else { return XCTFail("expected noAccess, got \(error)") }
        }
    }

    func testPlainTextFromAttributedBody() {
        XCTAssertEqual(ChatDB.plainText(fromAttributedBody: FixtureDatabase.attributedBody("Short")), "Short")
        let long = String(repeating: "Long fixture text ", count: 20)
        XCTAssertEqual(ChatDB.plainText(fromAttributedBody: FixtureDatabase.attributedBody(long)), long)
        XCTAssertNil(ChatDB.plainText(fromAttributedBody: Data("no marker here".utf8)))
        XCTAssertNil(ChatDB.plainText(fromAttributedBody: Data("NSString".utf8)), "cut off after the marker")
    }

    func testContactNames() {
        XCTAssertEqual(ContactNames.displayName("+15550100100", fixtureNames), "Test Person A")
        XCTAssertEqual(ContactNames.displayName("TEST.B@example.com", fixtureNames), "Test Person B")
        XCTAssertEqual(ContactNames.displayName("+15550100199", fixtureNames), "+15550100199")
        XCTAssertEqual(ContactNames.displayName("", fixtureNames), "")
    }

    private func name(_ handle: String, savedAs number: String, plusOne: Bool) -> String? {
        var names: [String: String] = [:]
        ContactNames.addPhone(number, "Test Person", to: &names, plusOne: plusOne)
        let name = ContactNames.displayName(handle, names, plusOne: plusOne)
        return name == handle ? nil : name
    }

    /// The same last ten digits in two countries are two people.
    func testNumbersFromTwoCountriesDontMatch() {
        for plusOne in [true, false] {
            XCTAssertNil(name("+442025550123", savedAs: "+1 202 555 0123", plusOne: plusOne))
            XCTAssertNil(name("+12025550123", savedAs: "+44 20 2555 0123", plusOne: plusOne))
        }
        XCTAssertNil(name("+442025550123", savedAs: "(202) 555-0123", plusOne: true), "a ten-digit number at home in +1")
    }

    /// The ways people write one number in Contacts still find it.
    func testTheSameNumberWrittenDifferently() {
        for saved in ["+1 (202) 555-0123", "(202) 555-0123", "1-202-555-0123", "001 202 555 0123"] {
            for plusOne in [true, false] {
                XCTAssertNotNil(name("+12025550123", savedAs: saved, plusOne: plusOne), "\(saved) \(plusOne)")
                XCTAssertNotNil(name("2025550123", savedAs: saved, plusOne: plusOne), "\(saved) \(plusOne)")
            }
        }
        for saved in ["020 7946 0958", "+44 (0)20 7946 0958", "0044 20 7946 0958", "44 20 7946 0958"] {
            XCTAssertNotNil(name("+442079460958", savedAs: saved, plusOne: false), saved)
            XCTAssertNotNil(name("02079460958", savedAs: saved, plusOne: false), saved)
        }
        XCTAssertNotNil(name("+442079460958", savedAs: "011 44 20 7946 0958", plusOne: true))
        XCTAssertNotNil(name("+5215550100100", savedAs: "+52 55 5010 0100", plusOne: true), "Mexico's extra 1")
        XCTAssertNotNil(name("12345", savedAs: "12345", plusOne: true), "a short code")
        XCTAssertNil(name("12345", savedAs: "+1 202 551 2345", plusOne: true), "a short code isn't the end of a number")
    }
}
