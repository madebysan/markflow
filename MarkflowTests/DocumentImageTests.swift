import WebKit
import XCTest
@testable import Markflow

/// Which file a relative image in a document resolves to.
@MainActor
final class DocumentImageTests: XCTestCase {
    private var granted: URL!
    private var savedGrants: Any?
    private let grantsKey = "grantedImageFolders"

    override func setUp() async throws {
        savedGrants = UserDefaults.standard.object(forKey: grantsKey)
        UserDefaults.standard.removeObject(forKey: grantsKey)
        // Outside Markflow's Documents, like a folder picked in Files.
        granted = try makeFolder(in: FileManager.default.temporaryDirectory, for: self)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedGrants, forKey: grantsKey)
    }

    /// The width each image in `markdown` is shown at; 0 when it is missing.
    private func imageWidths(_ markdown: String, documentURL: URL) async throws -> [Int] {
        let host = try PreviewHost("SHOWN\n\n" + markdown, documentURL: documentURL)
        defer { host.close() }
        await host.waitFor("SHOWN")
        let settled = await eventually {
            (try? await host.js("[...document.images].every(i => i.complete)") as? Bool) == true
        }
        XCTAssertTrue(settled)
        let widths = try await host.js("[...document.images].map(i => i.naturalWidth)") as? [Int]
        return try XCTUnwrap(widths)
    }

    func testParentFolderGrantShowsTheImageBesideTheDocument() async throws {
        try write(png(width: 40), "2026/pic.png", in: granted)
        try write(png(width: 77), "pic.png", in: granted)
        try write(png(width: 41), "2026/only here.png", in: granted)
        try write(png(width: 42), "2026/img/deep.png", in: granted)
        FolderAccess.grant(granted)
        let document = granted.appendingPathComponent("2026/a.md")
        let widths = try await imageWidths(
            "![](pic.png) ![](<only here.png>) ![](img/deep.png) ![](./pic.png) ![](missing.png)",
            documentURL: document
        )
        XCTAssertEqual(widths, [40, 41, 42, 40, 0])
    }

    func testParentSegmentsReachTheFolderAboveButNotOutsideTheGrant() async throws {
        try write(png(width: 77), "pic.png", in: granted)
        try write(png(width: 50), "2026/pic.png", in: granted)
        try write(png(width: 78), "2026/assets/logo.png", in: granted)
        try write(png(width: 40), "2026/may/pic.png", in: granted)
        let outside = granted.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).png")
        try png(width: 99).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        FolderAccess.grant(granted)
        let name = outside.lastPathComponent
        let widths = try await imageWidths(
            "![](../pic.png) ![](../../pic.png) ![](../assets/logo.png) ![](../may/../may/pic.png) ![](../../../\(name)) ![](..%2F..%2F..%2F\(name))",
            documentURL: granted.appendingPathComponent("2026/may/a.md")
        )
        XCTAssertEqual(widths, [50, 77, 78, 40, 0, 0])
    }

    func testDocumentFolderGrantStillWorks() async throws {
        try write(png(width: 40), "pic.png", in: granted)
        FolderAccess.grant(granted)
        let widths = try await imageWidths("![](pic.png)", documentURL: granted.appendingPathComponent("a.md"))
        XCTAssertEqual(widths, [40])
    }

    /// Images inserted in the app live in Documents/images until the file is saved.
    func testInsertedImagesShowForAnyDocument() async throws {
        let name = "test-\(UUID().uuidString).png"
        try write(png(width: 55), "images/\(name)", in: PreviewAssets.documentsURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: ImageStore.folderURL.appendingPathComponent(name)) }
        let widths = try await imageWidths("![](images/\(name))", documentURL: granted.appendingPathComponent("a.md"))
        XCTAssertEqual(widths, [55])
        FolderAccess.grant(granted)
        let grantedWidths = try await imageWidths("![](images/\(name))", documentURL: granted.appendingPathComponent("2026/a.md"))
        XCTAssertEqual(grantedWidths, [55])
    }

    /// Everything the preview could already draw as an image still shows.
    func testEveryKindOfPictureStillShows() async throws {
        let folder = try makeFolder(for: self)
        try write(png(width: 31), "a.png", in: folder)
        try write(png(width: 32), "noextension", in: folder)
        try write(png(width: 33), "odd.bin", in: folder)
        let page = CGRect(x: 0, y: 0, width: 34, height: 34)
        try write(UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage(); $0.fill(page) }, "p.pdf", in: folder)
        try write(Data("<svg xmlns='http://www.w3.org/2000/svg' width='35' height='9'><rect width='35' height='9'/></svg>".utf8), "v.svg", in: folder)
        let widths = try await imageWidths(
            "![](a.png) ![](noextension) ![](odd.bin) ![](p.pdf) ![](v.svg)",
            documentURL: folder.appendingPathComponent("a.md")
        )
        XCTAssertEqual(widths, [31, 32, 33, 34, 35])
    }
}
