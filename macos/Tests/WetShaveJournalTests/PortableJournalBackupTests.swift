import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import WetShaveJournal

final class PortableJournalBackupTests: XCTestCase {
    private let fm = FileManager.default
    private struct Fixture {
        let root, live, backup, restored: URL
        let journal, logo, photo, detached: Data
        var photoPath: String { "Photos/" + PhotoStorageService.digest(photo) + ".jpg" }
        var detachedPath: String { "Photos/" + PhotoStorageService.digest(detached) + ".jpg" }
    }
    private func png(_ color: CGFloat) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 32,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: color, green: 0.1, blue: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let img = try XCTUnwrap(ctx.makeImage())
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
    private func fixture() throws -> Fixture {
        let root = fm.temporaryDirectory.appendingPathComponent("wsj-backup-tests-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("live", isDirectory: true)
        let logos = live.appendingPathComponent("CustomLogos", isDirectory: true)
        try fm.createDirectory(at: logos, withIntermediateDirectories: true)
        let storage = PhotoStorageService(dataDirectory: live, cacheDirectory: root.appendingPathComponent("cache"))
        let logo = try png(0.3)
        let photo = try storage.preparePhoto(data: logo)
        let detached = try storage.preparePhoto(data: png(0.8))
        try storage.storeVerified(photo.data, hash: photo.hash)
        try storage.storeVerified(detached.data, hash: detached.hash)
        try logo.write(to: logos.appendingPathComponent("示例.png"))
        try Data("do-not-copy".utf8).write(to: live.appendingPathComponent("unrelated.txt"))
        let journal = Data("""
            {"entries":[{"id":"demo","date":"2026-01-02","fields":[]}],"fixtureExtension":{"preserve":true},
            "photoAttachments":{"version":1,"entries":{"demo":{"items":{"\(photo.hash)":{"state":"active","rev":{"counter":1,"deviceID":"test"}}}}},"gearGroups":{}}}
            """.utf8)
        try journal.write(to: live.appendingPathComponent("journal.json"))
        return Fixture(root: root, live: live, backup: root.appendingPathComponent("backup", isDirectory: true),
                       restored: root.appendingPathComponent("restored", isDirectory: true),
                       journal: journal, logo: logo, photo: photo.data, detached: detached.data)
    }
    private func export(_ f: Fixture) throws -> PortableJournalBackup.Receipt {
        try PortableJournalBackup.export(journal: f.journal, from: f.live, to: f.backup)
    }
    private func restore(_ f: Fixture) throws -> PortableJournalBackup.Receipt {
        try PortableJournalBackup.restore(from: f.backup, to: f.restored, protecting: f.live)
    }
    private func assertNoPartial(_ f: Fixture, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(fm.fileExists(atPath: f.restored.path), file: file, line: line)
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: f.root.path).filter { $0.hasPrefix(".wsj-stage-") }.isEmpty, file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: f.live.appendingPathComponent("journal.json")), f.journal, file: file, line: line)
    }

    func testVerifiedRoundTripToFreshFolderWithPhotosLogosAndUnknownJournalFields() throws {
        let f = try fixture()
        let first = try export(f)
        XCTAssertEqual([first.entries, first.photos, first.logos], [1, 2, 1])
        let second = try restore(f)
        XCTAssertEqual([second.entries, second.photos, second.logos], [1, 2, 1])
        XCTAssertEqual(try Data(contentsOf: f.restored.appendingPathComponent("journal.json")), f.journal)
        XCTAssertEqual(try Data(contentsOf: f.restored.appendingPathComponent(f.photoPath)), f.photo)
        XCTAssertEqual(try Data(contentsOf: f.restored.appendingPathComponent(f.detachedPath)), f.detached)
        XCTAssertEqual(try Data(contentsOf: f.restored.appendingPathComponent("CustomLogos/示例.png")), f.logo)
        XCTAssertFalse(fm.fileExists(atPath: f.restored.appendingPathComponent("unrelated.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: f.restored.appendingPathComponent("backup-manifest.json").path))
        XCTAssertEqual(try JournalRepository(dataDirectoryURL: f.restored).load()?.entries.map(\.id), ["demo"])
    }
    func testMissingReferencedPhotoCannotPublishFullBackup() throws {
        let f = try fixture()
        try fm.removeItem(at: f.live.appendingPathComponent(f.photoPath))
        XCTAssertThrowsError(try export(f))
        XCTAssertFalse(fm.fileExists(atPath: f.backup.path))
        try assertNoPartial(f)
    }
    func testMissingAndCorruptAssetsLeaveNoRestoredFolder() throws {
        for mode in ["missing", "corrupt-photo", "corrupt-logo", "corrupt-journal"] {
            let f = try fixture()
            _ = try export(f)
            switch mode {
            case "missing": try fm.removeItem(at: f.backup.appendingPathComponent(f.photoPath))
            case "corrupt-photo": try Data("x".utf8).write(to: f.backup.appendingPathComponent(f.photoPath))
            case "corrupt-logo": try Data("z".utf8).write(to: f.backup.appendingPathComponent("CustomLogos/示例.png"))
            default: try Data("{\"entries\":[]}".utf8).write(to: f.backup.appendingPathComponent("journal.json"))
            }
            XCTAssertThrowsError(try restore(f), mode)
            try assertNoPartial(f)
        }
    }
    func testPathAndLinkValidation() throws {
        let f = try fixture()
        _ = try export(f)
        let document = f.backup.appendingPathComponent("backup-manifest.json")
        let data = try Data(contentsOf: document)
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try XCTUnwrap(manifest["assets"] as? [[String: Any]])
        rows[0]["path"] = "../outside.json"
        manifest["assets"] = rows
        try JSONSerialization.data(withJSONObject: manifest).write(to: document)
        XCTAssertThrowsError(try restore(f))
        try assertNoPartial(f)
        try data.write(to: document)
        let logo = f.backup.appendingPathComponent("CustomLogos/示例.png")
        try fm.removeItem(at: logo)
        try fm.createSymbolicLink(at: logo, withDestinationURL: f.live.appendingPathComponent("CustomLogos/示例.png"))
        XCTAssertThrowsError(try restore(f))
        try assertNoPartial(f)
    }
    func testExistingOrLiveDestinationNeverReplacedAndEmptyLibrarySupported() throws {
        let f = try fixture()
        _ = try export(f)
        try fm.createDirectory(at: f.restored, withIntermediateDirectories: true)
        let sentinel = f.restored.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: sentinel)
        XCTAssertThrowsError(try restore(f))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
        let inside = f.live.appendingPathComponent("copy")
        XCTAssertThrowsError(try PortableJournalBackup.restore(from: f.backup, to: inside, protecting: f.live))
        XCTAssertFalse(fm.fileExists(atPath: inside.path))
        let empty = f.root.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        let emptyBackup = f.root.appendingPathComponent("empty-backup", isDirectory: true)
        _ = try PortableJournalBackup.export(journal: Data("{\"entries\":[]}".utf8), from: empty, to: emptyBackup)
        let emptyCopy = f.root.appendingPathComponent("empty-copy", isDirectory: true)
        let receipt = try PortableJournalBackup.restore(from: emptyBackup, to: emptyCopy, protecting: f.live)
        XCTAssertEqual([receipt.entries, receipt.photos, receipt.logos], [0, 0, 0])
    }
    func testQuickBackupDoesNotResaveJournalAndCannotBackUpLostFile() throws {
        let f = try fixture()
        let r = JournalRepository(dataDirectoryURL: f.live)
        let db = try XCTUnwrap(r.load())
        let file = try r.createVerifiedBackup(fallbackDatabase: db)
        XCTAssertEqual(try Data(contentsOf: file), f.journal)
        XCTAssertEqual(try Data(contentsOf: r.journalFileURL), f.journal)
        try fm.removeItem(at: r.journalFileURL)
        XCTAssertThrowsError(try r.createVerifiedBackup(fallbackDatabase: db))
        XCTAssertFalse(fm.fileExists(atPath: r.journalFileURL.path))
    }
}
