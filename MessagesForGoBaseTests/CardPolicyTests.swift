import XCTest

/// What may be written, and when a read's result may be used. Made-up conversations only; no Keychain, Messages or Contacts.
final class CardPolicyTests: XCTestCase {
    private let now = FixtureDatabase.now
    private let named = Conversation(id: 1, name: "Test Person A", handle: "+15550100100", isGroup: false, unknown: false,
                                     unread: 1, latest: FixtureDatabase.now, text: "Fixture text")

    private func state(key: Bool = true, keyUnavailable: Bool = false, lastRead: CardPolicy.ReadState = .good, read: Bool = true, contacts: Bool = true, text: Bool = true, unknown: Bool = true,
                       disconnected: Bool = false, disconnecting: Bool = false) -> CardPolicy.State {
        CardPolicy.State(hasKey: key, keyUnavailable: keyUnavailable, read: lastRead, canReadMessages: read, contactsAllowed: contacts, showText: text, showUnknown: unknown,
                         disconnected: disconnected, disconnecting: disconnecting)
    }

    /// Unknown senders hidden: left out of every card, even one built from a list read while they were shown (a later
    /// read failed). Groups always show.
    func testHiddenUnknownSendersNeverReachTheCard() throws {
        let stranger = Conversation(id: 2, name: "+15550100101", handle: "+15550100101", isGroup: false, unknown: true,
                                    unread: 1, latest: now, text: "Fixture stranger text")
        let group = Conversation(id: 3, name: "Group with +15550100102", handle: "+15550100102", isGroup: true, unknown: false,
                                 unread: 1, latest: now, text: nil)
        let card = try XCTUnwrap(CardPolicy.card(state(unknown: false), conversations: [named, stranger, group],
                                                 checkEveryMinutes: 5, now: now))
        let text = try json(card)
        for leaked in ["+15550100101", "Fixture stranger text"] { XCTAssertFalse(text.contains(leaked), leaked) }
        XCTAssertEqual(card["badge"] as? Int, 2)
        XCTAssertEqual((card["items"] as? [Any])?.count, 2)
        XCTAssertTrue(try json(CardPolicy.card(state(), conversations: [stranger], checkEveryMinutes: 5, now: now))
            .contains("+15550100101"), "shown when the user shows unknown senders")
    }

    private func json(_ card: [String: Any]?) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: try XCTUnwrap(card)), as: UTF8.self)
    }

    func testConnectedCardHasNamesAndText() throws {
        let card = try json(CardPolicy.card(state(), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertTrue(card.contains("Test Person A"))
        XCTAssertTrue(card.contains("Fixture text"))
    }

    /// Contacts turned off (idle, or while a read was running): the card asks for Contacts, with no names, numbers or text.
    func testWithoutContactsNothingFromMessages() throws {
        let card = try XCTUnwrap(CardPolicy.card(state(contacts: false), conversations: [named], checkEveryMinutes: 5, now: now))
        let text = try json(card)
        for leaked in ["Test Person A", "+15550100100", "Fixture text"] { XCTAssertFalse(text.contains(leaked), leaked) }
        XCTAssertEqual((card["health"] as? [String: String])?["state"], "setup-needed")
        XCTAssertEqual((card["items"] as? [Any])?.count, 0)
    }

    func testWithoutMessagesAccessNothingFromMessages() throws {
        let card = try XCTUnwrap(CardPolicy.card(state(read: false), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertFalse(try json(card).contains("Test Person A"))
        XCTAssertEqual((card["health"] as? [String: String])?["state"], "setup-needed")
    }

    /// A result read with text on, written after text was turned off: no text.
    func testTextTurnedOffAfterTheRead() throws {
        XCTAssertFalse(try json(CardPolicy.card(state(text: false), conversations: [named], checkEveryMinutes: 5, now: now)).contains("Fixture text"))
    }

    /// A failed read is an error with nothing from Messages: never "ok", never a count, never an older list.
    func testFailedReadIsNeverAHealthyCard() throws {
        for list in [[], [named]] {
            let card = try XCTUnwrap(CardPolicy.card(state(lastRead: .failed("Fixture failure")), conversations: list,
                                                     checkEveryMinutes: 5, now: now))
            XCTAssertEqual((card["health"] as? [String: String])?["state"], "error")
            XCTAssertEqual((card["health"] as? [String: String])?["message"], "Fixture failure")
            XCTAssertNil(card["badge"])
            XCTAssertNil(card["actionItems"])
            XCTAssertEqual((card["items"] as? [Any])?.count, 0)
            let text = try json(card)
            for wrong in ["No unanswered", "Test Person A", "Fixture text"] { XCTAssertFalse(text.contains(wrong), wrong) }
        }
        let recovered = try XCTUnwrap(CardPolicy.card(state(), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertEqual((recovered["health"] as? [String: String])?["state"], "ok", "the next good read")
    }

    /// Before the first read the card already in GoBase stays; a missing permission or key is still said.
    func testNothingFromMessagesIsWrittenBeforeTheFirstRead() throws {
        XCTAssertNil(CardPolicy.card(state(lastRead: .notYet), conversations: [], checkEveryMinutes: 5, now: now))
        for s in [state(lastRead: .notYet, read: false), state(lastRead: .notYet, contacts: false), state(key: false, lastRead: .notYet)] {
            let card = try XCTUnwrap(CardPolicy.card(s, conversations: [], checkEveryMinutes: 5, now: now))
            XCTAssertEqual((card["health"] as? [String: String])?["state"], "setup-needed")
        }
    }

    /// The Keychain couldn't answer: no empty card over a good one.
    func testNothingIsWrittenWhileTheKeychainIsUnavailable() {
        XCTAssertNil(CardPolicy.card(state(key: false, keyUnavailable: true), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertNil(CardPolicy.card(state(key: false, keyUnavailable: true, disconnecting: true), conversations: [],
                                     checkEveryMinutes: 5, now: now))
    }

    func testWithoutKeyOnlyTheEmptyCard() throws {
        let text = try json(CardPolicy.card(state(key: false), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertFalse(text.contains("Test Person A"))
    }

    /// Disconnected, even with a key the Keychain failed to delete: nothing is written.
    func testDisconnectedWritesNothingEvenWithAKeyLeft() {
        XCTAssertNil(CardPolicy.card(state(disconnected: true), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertNil(CardPolicy.card(state(key: false, disconnected: true), conversations: [named], checkEveryMinutes: 5, now: now))
    }

    func testDisconnectingWritesOnlyTheDisconnectedCard() throws {
        let card = try XCTUnwrap(CardPolicy.card(state(disconnecting: true), conversations: [named], checkEveryMinutes: 5, now: now))
        XCTAssertEqual(card["disconnected"] as? Bool, true)
        XCTAssertFalse(try json(card).contains("Test Person A"))
        XCTAssertNil(CardPolicy.card(state(key: false, disconnecting: true), conversations: [named], checkEveryMinutes: 5, now: now))
    }

    // MARK: ReadGate

    func testReadUsedWhenNothingChanged() throws {
        var gate = ReadGate()
        let token = try XCTUnwrap(gate.begin(force: false))
        XCTAssertEqual(gate.finish(token, force: false), .use)
    }

    /// Contacts or message text turned off while reading: the result is thrown away and Messages read again.
    func testSettingsChangedWhileReadingMeansReadAgain() throws {
        var gate = ReadGate()
        let token = try XCTUnwrap(gate.begin(force: false))
        gate.invalidate()
        XCTAssertEqual(gate.finish(token, force: false), .readAgain(force: false))
        let next = try XCTUnwrap(gate.begin(force: false))
        XCTAssertEqual(gate.finish(next, force: false), .use)
    }

    /// A request while reading isn't dropped: it's done after, keeping its force.
    func testRequestWhileReadingIsQueued() throws {
        var gate = ReadGate()
        let token = try XCTUnwrap(gate.begin(force: false))
        XCTAssertNil(gate.begin(force: true))
        XCTAssertEqual(gate.finish(token, force: false), .readAgain(force: true))
        let next = try XCTUnwrap(gate.begin(force: true))
        XCTAssertEqual(gate.finish(next, force: true), .use)
    }
}
