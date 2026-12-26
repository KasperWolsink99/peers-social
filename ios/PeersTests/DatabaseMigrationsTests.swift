import SQLite3
import XCTest
@testable import Peers

final class DatabaseMigrationsTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var db: OpaquePointer?
    private let latest = 4
    private let indexes = ["author_createdAt", "author_receivedAt", "feed_createdAt", "feed_receivedAt"]

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try check(sqlite3_open(directory.appendingPathComponent("peers.sqlite3").path, &db))
        try execute("PRAGMA foreign_keys = ON")
    }

    override func tearDownWithError() throws {
        sqlite3_close(db)
        try FileManager.default.removeItem(at: directory)
    }

    private func open() throws {
        _ = try DatabaseManager(directory: directory)
    }

    private func check(_ result: Int32) throws {
        guard result == SQLITE_OK else {
            throw NSError(domain: "SQLite", code: Int(result), userInfo: [
                NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))
            ])
        }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil))
    }

    private func seed(version: Int = 0) throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "peers-v0.2.1", withExtension: "sql"))
        try execute(String(contentsOf: url, encoding: .utf8))
        if version == 1 {
            for name in indexes { try execute("DROP INDEX \(name)") }
        }
        try execute("PRAGMA user_version = \(version)")
    }

    // Read through a separate SQLite handle so failed opens can also be inspected.
    private func rows(_ sql: String) throws -> [[String]] {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        var result = [[String]]()
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else { try check(code); return result }
            result.append((0..<sqlite3_column_count(statement)).map { column in
                switch sqlite3_column_type(statement, column) {
                case SQLITE_BLOB:
                    let size = Int(sqlite3_column_bytes(statement, column))
                    guard let bytes = sqlite3_column_blob(statement, column) else { return "blob:" }
                    return "blob:" + Data(bytes: bytes, count: size).base64EncodedString()
                case SQLITE_NULL: return "NULL"
                default: return String(cString: sqlite3_column_text(statement, column))
                }
            })
        }
    }

    private func snapshot() throws -> [String: [[String]]] {
        var result = [String: [[String]]]()
        for row in try rows("SELECT name FROM sqlite_master WHERE type='table' AND name NOT GLOB 'sqlite_*'") {
            result[row[0]] = try rows("SELECT rowid, * FROM \"\(row[0])\" ORDER BY rowid")
        }
        return result
    }

    private func postIndexes() throws -> [String] {
        try rows("SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='posts' AND sql IS NOT NULL ORDER BY name")
            .map { $0[0] }
    }

    private func assertCurrent() throws {
        XCTAssertEqual(try rows("PRAGMA user_version"), [[String(latest)]])
        XCTAssertEqual(try postIndexes(), indexes)
        XCTAssertTrue(try rows("PRAGMA foreign_key_check").isEmpty)
    }

    func testFreshInstallCreatesCurrentSchema() throws {
        try open()
        try assertCurrent()
        XCTAssertEqual(try snapshot().count, 11)
        XCTAssertTrue(try rows("SELECT * FROM activities").isEmpty)
        XCTAssertEqual(try rows("SELECT seen, feed_boundary FROM activity_state"), [["0", "0"]])
    }

    func testAdoptsUnversionedReleaseWithoutChangingIdentityOrContent() throws {
        try seed()
        let before = try snapshot()
        try open()
        try assertCurrent()
        XCTAssertEqual(try snapshot().filter { !["activity_state", "activities"].contains($0.key) }, before)
    }

    func testUpgradesFromV1ThroughBothIndexMigrations() throws {
        try seed(version: 1)
        let before = try snapshot()
        try open()
        try assertCurrent()
        XCTAssertEqual(try snapshot().filter { !["activity_state", "activities"].contains($0.key) }, before)
    }

    func testUpgradeFromV2SkipsFeedIndexes() throws {
        try seed(version: 2)
        // Leave one V2 index missing to detect an unexpected replay.
        for name in indexes where name != "feed_receivedAt" { try execute("DROP INDEX \(name)") }
        try open()
        XCTAssertEqual(try rows("PRAGMA user_version"), [[String(latest)]])
        XCTAssertEqual(try postIndexes(), indexes.filter { $0 != "feed_createdAt" })
    }

    func testUpgradeFromV3RecordsOnlyFutureActivityAndCascadesDeletes() throws {
        try seed(version: 3)
        let before = try snapshot()
        try open()
        try assertCurrent()
        XCTAssertEqual(try snapshot().filter { !["activity_state", "activities"].contains($0.key) }, before)
        XCTAssertTrue(try rows("SELECT * FROM activities").isEmpty)
        try execute("INSERT INTO comments VALUES ('new','post','peer','Hello',100,1,X'03')")
        try execute("INSERT INTO comments VALUES ('own','post','me','Reply',101,1,X'04')")
        try execute("UPDATE likes SET isLiked=1, sequence=3")
        try execute("UPDATE activity_state SET seen=2, feed_boundary=2")
        try open()
        XCTAssertEqual(try rows("SELECT seen, feed_boundary FROM activity_state"), [["2", "2"]])
        XCTAssertEqual(try rows("SELECT kind FROM activities ORDER BY id"), [["comment"], ["like"]])
        try execute("UPDATE likes SET isLiked=0, sequence=4")
        try execute("DELETE FROM comments WHERE id='new'")
        XCTAssertTrue(try rows("SELECT * FROM activities").isEmpty)
        try execute("INSERT INTO posts VALUES ('other','peer','Hi',2,X'5B5D',100,90,1,X'07')")
        XCTAssertEqual(try rows("SELECT kind, batch FROM activities"), [["post", "2"]])
        try execute("DELETE FROM posts WHERE id='other'")
        XCTAssertTrue(try rows("SELECT * FROM activities").isEmpty)
    }

    func testRepeatOpenDoesNotReplayCompletedSteps() throws {
        try open()
        try execute("DROP INDEX feed_createdAt")
        try open()
        XCTAssertEqual(try rows("PRAGMA user_version"), [[String(latest)]])
        XCTAssertEqual(try postIndexes(), indexes.filter { $0 != "feed_createdAt" })
    }

    func testFailedV3RollsBackV2AndCanBeRetried() throws {
        try seed(version: 1)
        try execute("ALTER TABLE posts RENAME COLUMN posterId TO missing")
        let before = try snapshot()
        XCTAssertThrowsError(try open())
        XCTAssertEqual(try rows("PRAGMA user_version"), [["1"]])
        XCTAssertTrue(try postIndexes().isEmpty)
        XCTAssertEqual(try snapshot(), before)
        try execute("ALTER TABLE posts RENAME COLUMN missing TO posterId")
        try open()
        try assertCurrent()
        XCTAssertEqual(try snapshot().filter { !["activity_state", "activities"].contains($0.key) }, before)
    }

    private func assertRejected() throws {
        let version = try rows("PRAGMA user_version")
        let before = try snapshot()
        let schema = try rows("SELECT * FROM sqlite_master ORDER BY name")
        XCTAssertThrowsError(try open())
        XCTAssertEqual(try rows("PRAGMA user_version"), version)
        XCTAssertEqual(try rows("SELECT * FROM sqlite_master ORDER BY name"), schema)
        XCTAssertEqual(try snapshot(), before)
    }

    func testRefusesUnknownUnversionedSchema() throws {
        try seed()
        try execute("ALTER TABLE profiles ADD COLUMN unfamiliar TEXT")
        try assertRejected()
    }

    func testRefusesNewerSchema() throws {
        try seed(version: latest + 1)
        try assertRejected()
    }
}
