import XCTest

/// Folder checks on a made-up `Mobile Documents/<container>/Documents/Modules` in a temporary folder.
final class GoBaseFolderTests: XCTestCase {
    private var root: URL!
    private var modules: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("GoBaseFolderTests-\(UUID().uuidString)", isDirectory: true)
        modules = root.appendingPathComponent("Mobile Documents/iCloud~test~gobase/Documents/Modules", isDirectory: true)
        try fm.createDirectory(at: modules.appendingPathComponent("v001"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private var cardFolder: URL { modules.appendingPathComponent("v001", isDirectory: true) }

    func testTheRealFoldersPass() {
        XCTAssertTrue(GoBaseFolder.isModulesFolder(modules.path, modules: modules))
        XCTAssertTrue(GoBaseFolder.isCardFolder(cardFolder.path, modules: modules))
    }

    func testAnyOtherPathIsRefused() throws {
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertFalse(GoBaseFolder.isModulesFolder(elsewhere.path, modules: modules))
        XCTAssertFalse(GoBaseFolder.isCardFolder(modules.path, modules: modules))
    }

    /// A link at v001, at Modules or at any parent on the way: the path still looks right, but it isn't GoBase's folder.
    func testALinkAnywhereOnTheWayIsRefused() throws {
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere.appendingPathComponent("v001"), withIntermediateDirectories: true)

        try fm.removeItem(at: cardFolder)
        try fm.createSymbolicLink(at: cardFolder, withDestinationURL: elsewhere)
        XCTAssertFalse(GoBaseFolder.isCardFolder(cardFolder.path, modules: modules), "v001 is a link")

        let documents = modules.deletingLastPathComponent()
        try fm.removeItem(at: documents)
        try fm.createSymbolicLink(at: documents, withDestinationURL: elsewhere)
        XCTAssertFalse(GoBaseFolder.isModulesFolder(modules.path, modules: modules), "a parent is a link")
        XCTAssertFalse(GoBaseFolder.isCardFolder(cardFolder.path, modules: modules))
    }

    func testMakesOnlyTheMissingFolderNotItsParents() throws {
        try fm.removeItem(at: modules)
        XCTAssertTrue(GoBaseFolder.ensureModulesFolder(modules))
        XCTAssertTrue(GoBaseFolder.makeFolder(cardFolder))
        XCTAssertTrue(GoBaseFolder.isCardFolder(cardFolder.path, modules: modules))

        try fm.removeItem(at: modules.deletingLastPathComponent())
        XCTAssertFalse(GoBaseFolder.ensureModulesFolder(modules), "no Documents: GoBase isn't set up, nothing is made")
        XCTAssertFalse(fm.fileExists(atPath: modules.path))
    }

    /// GoBase's container is a link: nothing is made in the folder it leads to.
    func testMakesNothingThroughALink() throws {
        let elsewhere = root.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.createDirectory(at: elsewhere.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        let container = modules.deletingLastPathComponent().deletingLastPathComponent()
        try fm.removeItem(at: container)
        try fm.createSymbolicLink(at: container, withDestinationURL: elsewhere)
        XCTAssertFalse(GoBaseFolder.ensureModulesFolder(modules))
        XCTAssertFalse(fm.fileExists(atPath: elsewhere.appendingPathComponent("Documents/Modules").path))
    }

    func testAnswerFormIsChecked() {
        XCTAssertEqual(GoBaseAnswer.accepted(["accepted": true]), true)
        XCTAssertEqual(GoBaseAnswer.accepted(["accepted": false, "errors": [["message": "x"]]]), false)
        XCTAssertEqual(GoBaseAnswer.accepted(["status": "accepted"]), true)
        XCTAssertEqual(GoBaseAnswer.accepted(["status": "rejected"]), false)
        XCTAssertNil(GoBaseAnswer.accepted([:]), "no verdict is not acceptance")
        XCTAssertNil(GoBaseAnswer.accepted(["accepted": "yes"]))
        XCTAssertNil(GoBaseAnswer.accepted(["status": "ok"]))
        XCTAssertNil(GoBaseAnswer.accepted(["accepted": true, "errors": "none"]), "errors in the wrong form")
    }
}
