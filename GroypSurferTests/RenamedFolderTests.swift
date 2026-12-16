import XCTest
@testable import GroypSurfer

/// The default notes and recordings folders took the app's new name. These run the decision on
/// temporary folders only; the person's real folders are never touched by tests.
final class RenamedFolderTests: XCTestCase {
    private var dir: URL!
    private var legacy: URL { dir.appendingPathComponent("Parallax Notes", isDirectory: true) }
    private var current: URL { dir.appendingPathComponent("Groyp Surfer Notes", isDirectory: true) }
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("groyp-rename-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: dir)
    }

    private func note(_ name: String, in folder: URL, text: String = "# Hello") throws -> URL {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func fileID(_ url: URL) throws -> Int? {
        try fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    }

    func testOldFolderIsRenamedWhenTheNewOneIsMissing() throws {
        let old = try note("Ideas.md", in: legacy)
        try fm.createDirectory(at: legacy.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        let before = try fileID(old)
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .moveLegacy)

        let used = RenamedFolder.resolve(legacy: legacy, current: current, allowMove: true)
        XCTAssertEqual(used, current)
        XCTAssertFalse(fm.fileExists(atPath: legacy.path), "renamed, not copied")
        let moved = current.appendingPathComponent("Ideas.md")
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "# Hello")
        XCTAssertEqual(try fileID(moved), before, "the same file, moved in place")
        XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("Projects").path))
        // Next launch: nothing more to do.
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .useCurrent)
    }

    func testNothingMovesWhenBothFoldersExist() throws {
        _ = try note("Old.md", in: legacy)
        _ = try note("New.md", in: current)
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .useCurrent)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: current, allowMove: true), current)
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("Old.md").path))
        XCTAssertTrue(fm.fileExists(atPath: current.appendingPathComponent("New.md").path))
    }

    func testAnEmptyNewFolderDoesNotHideTheOldNotes() throws {
        _ = try note("Old.md", in: legacy)
        try fm.createDirectory(at: current, withIntermediateDirectories: true)
        try Data().write(to: current.appendingPathComponent(".DS_Store"))
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .useLegacy)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: current, allowMove: true), legacy)
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("Old.md").path))
        XCTAssertTrue(fm.fileExists(atPath: current.path), "the empty folder is not deleted")
    }

    func testACustomFolderLeavesTheOldDefaultAlone() throws {
        _ = try note("Old.md", in: legacy)
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: true), .leaveAlone)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: current, customFolderChosen: true, allowMove: true), current)
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("Old.md").path))
        XCTAssertFalse(fm.fileExists(atPath: current.path))
    }

    func testNoOldFolderUsesTheNewName() throws {
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .useCurrent)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: current, allowMove: true), current)
        XCTAssertFalse(fm.fileExists(atPath: current.path), "deciding creates nothing")
        // A file (not a folder) with the old name is not a notes folder.
        try Data("x".utf8).write(to: legacy)
        XCTAssertEqual(RenamedFolder.plan(legacy: legacy, current: current, customFolderChosen: false), .useCurrent)
    }

    func testWithoutPermissionToMoveTheOldFolderStaysInUse() throws {
        _ = try note("Old.md", in: legacy)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: current, allowMove: false), legacy)
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("Old.md").path))
        XCTAssertFalse(fm.fileExists(atPath: current.path))
    }

    func testAFailedRenameKeepsUsingTheOldFolder() throws {
        _ = try note("Old.md", in: legacy)
        let unreachable = dir.appendingPathComponent("missing/parent/Groyp Surfer Notes", isDirectory: true)
        XCTAssertEqual(RenamedFolder.resolve(legacy: legacy, current: unreachable, allowMove: true), legacy)
        XCTAssertTrue(fm.fileExists(atPath: legacy.appendingPathComponent("Old.md").path))
    }

    func testTestsNeverMoveRealFolders() {
        XCTAssertFalse(RenamedFolder.mayMoveRealFolders)
    }

    @MainActor
    func testDefaultFolderNames() {
        XCTAssertEqual(NotesLibrary.defaultFolder.lastPathComponent, "Groyp Surfer Notes")
        XCTAssertEqual(NotesLibrary.legacyDefaultFolder.lastPathComponent, "Parallax Notes")
        XCTAssertEqual(NotesLibrary.defaultFolder.deletingLastPathComponent(), NotesLibrary.legacyDefaultFolder.deletingLastPathComponent(),
                       "a rename inside Documents, not a move elsewhere")
        XCTAssertEqual(MeetingRecorder.defaultFolder.lastPathComponent, "Groyp Surfer Recordings")
        XCTAssertEqual(MeetingRecorder.legacyDefaultFolder.lastPathComponent, "Parallax Recordings")
    }

    /// The built app's sandbox reaches both names, so the rename is possible.
    func testEntitlementsNameBothNotesFolders() throws {
        let task = try XCTUnwrap(SecTaskCreateFromSelf(nil))
        let key = "com.apple.security.temporary-exception.files.home-relative-path.read-write" as CFString
        let paths = SecTaskCopyValueForEntitlement(task, key, nil) as? [String] ?? []
        XCTAssertTrue(paths.contains("/Documents/Groyp Surfer Notes/"), "\(paths)")
        XCTAssertTrue(paths.contains("/Documents/Parallax Notes/"), "\(paths)")
    }
}
