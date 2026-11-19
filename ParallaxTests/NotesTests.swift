import JavaScriptCore
import XCTest
@testable import Parallax

/// Notes: the folder of Markdown pages, the Markdown reader/writer the editor uses, and parallax://notes.
@MainActor
final class NotesTests: XCTestCase {
    private var root: URL!
    private var library: NotesLibrary!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)", isDirectory: true)
        let defaults = UserDefaults(suiteName: "notes-tests-\(UUID().uuidString)")!
        library = NotesLibrary(defaults: defaults, root: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Folder

    func testPagesNestUnderSameNameFolders() throws {
        let parent = try library.createPage(title: "Projects")
        let node = try XCTUnwrap(library.node(for: parent))
        let child = try library.createPage(in: node, title: "Ideas")
        XCTAssertEqual(child.path, root.appendingPathComponent("Projects/Ideas.md").path)
        let tree = library.tree
        XCTAssertEqual(tree.map(\.name), ["Projects"])
        XCTAssertEqual(tree.first?.children.map(\.name), ["Ideas"])
        XCTAssertEqual(tree.first?.kind, .page)
    }

    func testNewPagesGetUniqueNames() throws {
        let a = try library.createPage()
        let b = try library.createPage()
        XCTAssertEqual(a.lastPathComponent, "Untitled.md")
        XCTAssertEqual(b.lastPathComponent, "Untitled 2.md")
    }

    func testRenameMovesSubpages() throws {
        let parent = try library.createPage(title: "Old")
        _ = try library.createPage(in: library.node(for: parent), title: "Child")
        let renamed = try library.rename(XCTUnwrap(library.node(for: parent)), to: "New: Name")
        XCTAssertEqual(renamed.lastPathComponent, "New- Name.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("New- Name/Child.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Old").path))
    }

    func testMoveIntoAnotherPageAndBack() throws {
        let a = try library.createPage(title: "A")
        let b = try library.createPage(title: "B")
        let moved = try library.move(XCTUnwrap(library.node(for: b)), into: library.node(for: a))
        XCTAssertEqual(moved.path, root.appendingPathComponent("A/B.md").path)
        let back = try library.move(XCTUnwrap(library.node(for: moved)), into: nil)
        XCTAssertEqual(back.path, root.appendingPathComponent("B.md").path)
        // The emptied subpage folder goes away.
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("A").path))
    }

    func testPageCannotMoveIntoItself() throws {
        let a = try library.createPage(title: "A")
        let child = try library.createPage(in: library.node(for: a), title: "Child")
        let node = try XCTUnwrap(library.node(for: a))
        XCTAssertEqual(try library.move(node, into: library.node(for: child)), a)
    }

    func testAttachmentsAreHiddenAndLinkedRelatively() throws {
        let parent = try library.createPage(title: "Trip")
        let note = try library.createPage(in: library.node(for: parent), title: "Day One")
        let link = try library.saveAttachment(Data([1, 2, 3]), name: "beach photo.png", for: note)
        XCTAssertEqual(link, "../Attachments/beach%20photo.png")
        XCTAssertFalse(library.tree.contains { $0.name == NotesLibrary.attachmentsFolder })
    }

    func testSearchFindsTitlesThenText() throws {
        try library.createPage(title: "Groceries", content: "milk")
        try library.createPage(title: "Recipes", content: "Buy milk and eggs")
        let hits = library.search("milk")
        XCTAssertEqual(hits.map(\.node.name), ["Groceries", "Recipes"])
        XCTAssertNotNil(hits[1].snippet)
    }

    func testClippingsAppend() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/a"))
        let note = try library.appendClipping(title: "Example [x]", url: url, selection: "One\nTwo")
        try library.appendClipping(title: "Second", url: url, selection: "")
        let text = try XCTUnwrap(library.read(note))
        XCTAssertTrue(text.hasPrefix("## [Example \\[x\\]](https://example.com/a)\n"))
        XCTAssertTrue(text.contains("> One\n> Two\n"))
        XCTAssertTrue(text.contains("\n\n## [Second](https://example.com/a)\n"))
    }

    func testSafeNames() {
        XCTAssertEqual(NotesLibrary.safeName("  a/b:c  "), "a-b-c")
        XCTAssertEqual(NotesLibrary.safeName("..hidden"), "hidden")
        XCTAssertEqual(NotesLibrary.safeName(""), "Untitled")
    }

    // MARK: Pages and files

    func testInternalPages() throws {
        XCTAssertEqual(InternalPage(url: URL(string: "parallax://notes")!), .notes)
        let file = URL(fileURLWithPath: "/tmp/a.md")
        XCTAssertTrue(InternalPage.markdownFile(file).isSameKind(as: .markdownFile(URL(fileURLWithPath: "/tmp/./a.md"))))
        XCTAssertFalse(InternalPage.markdownFile(file).isSameKind(as: .notes))
        XCTAssertEqual(InternalPage.markdownFile(file).title, "a")
        XCTAssertTrue(NoteFiles.isMarkdown(file))
        XCTAssertFalse(NoteFiles.isMarkdown(URL(fileURLWithPath: "/tmp/a.txt")))
        XCTAssertFalse(NoteFiles.isMarkdown(URL(string: "https://example.com/a.md")!))
    }

    // MARK: Markdown (the editor's NoteMarkdown.js)

    private func markdownContext() throws -> JSContext {
        let url = try XCTUnwrap(Bundle(for: NotesLibrary.self).url(forResource: "NoteMarkdown", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail("JS: \(String(describing: error))") }
        context.evaluateScript("var window = this;")
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        return context
    }

    func testUntouchedMarkdownIsWrittenBackExactly() throws {
        let context = try markdownContext()
        let sample = """
        ---
        title: Test
        ---
        # Heading

        Some *emphasis*, **bold**, `code` and a [link](https://x.com "t").
        A second line.

        - one
          - nested
        - [ ] todo
        - [x] done

        1. first
        2. second

        > quote

        ```swift
        let x = 1
        ```

        | A | B |
        |:--|--:|
        | 1 | 2 \\| 3 |

        ![alt](images/pic.png)

        ***
        <div align="center">hi</div>

        Paragraph right before a list
        * star

        """
        context.setObject(sample, forKeyedSubscript: "sample" as NSString)
        let out = context.evaluateScript("NoteMarkdown.serialize(NoteMarkdown.parse(sample), function () { throw 'edited' })")?.toString()
        XCTAssertEqual(out, sample)
        let types = context.evaluateScript("NoteMarkdown.parse(sample).map(function (b) { return b.type }).join(' ')")?.toString()
        XCTAssertEqual(types, "raw h1 p bullet bullet todo todo number number quote code table image divider raw p bullet")
    }

    func testInlineMarkdown() throws {
        let context = try markdownContext()
        let html = context.evaluateScript("NoteMarkdown.inlineToHTML('a **b** *c* `d*e` [l](u) ~~s~~ snake_case \\\\*lit\\\\*')")?.toString()
        XCTAssertEqual(html, "a <strong>b</strong> <em>c</em> <code>d*e</code> <a href=\"u\">l</a> <del>s</del> snake_case *lit*")
    }

    func testEditedListIsRenumberedAndNested() throws {
        let context = try markdownContext()
        let out = context.evaluateScript("""
        (function () {
          var b = NoteMarkdown.parse('1. a\\n2. b\\n');
          b.push({ type: 'number', html: 'c', indent: 1, dirty: true });
          b.push({ type: 'todo', html: 'd', indent: 0, checked: true, dirty: true });
          return NoteMarkdown.serialize(b, function (x) { return x.html; });
        })()
        """)?.toString()
        XCTAssertEqual(out, "1. a\n2. b\n    1. c\n- [x] d\n")
    }
}
