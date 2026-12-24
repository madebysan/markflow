import XCTest
@testable import Markflow

/// Cleaning a document must not change how an ordinary one looks.
@MainActor
final class RenderingTests: XCTestCase {
    private var host: PreviewHost!

    override func tearDown() async throws {
        host?.close()
        host = nil
    }

    private func html(_ markdown: String, documentURL: URL? = nil) async throws -> String {
        host?.close()
        host = try PreviewHost(markdown + "\n\nENDMARK", documentURL: documentURL)
        await host.waitFor("ENDMARK")
        let result = try await host.js("document.getElementById('content').innerHTML") as? String
        return try XCTUnwrap(result)
    }

    func testOrdinaryMarkdownAndHTML() async throws {
        for (markdown, expected) in [
            ("- [x] done\n- [ ] open", "<ul class=\"contains-task-list\">\n<li class=\"task-list-item\"><input checked=\"\" disabled=\"\" type=\"checkbox\"> done</li>\n<li class=\"task-list-item\"><input disabled=\"\" type=\"checkbox\"> open</li>\n</ul>"),
            ("| a |\n|--:|\n| 1 |", "<td align=\"right\">1</td>"),
            ("```swift\nlet a = 1\n```", "<code class=\"language-swift hljs\" data-highlighted=\"yes\"><span class=\"hljs-keyword\">let</span>"),
            ("<details open><summary>More</summary>\n\nHidden **bold**\n\n</details>", "<details open=\"\"><summary>More</summary>\n\n<p>Hidden <strong>bold</strong></p>\n</details>"),
            ("H<sub>2</sub>O <span style=\"color:red\">red</span>", "H<sub>2</sub>O <span style=\"color:red\">red</span>"),
            ("<svg width=\"9\" height=\"9\"><style>.k{fill:red}</style><rect class=\"k\" width=\"9\" height=\"9\"/></svg>", "<svg width=\"9\" height=\"9\"><style>.k{fill:red}</style><rect class=\"k\" width=\"9\" height=\"9\"></rect></svg>"),
            ("[a](https://example.com \"T\")", "<a href=\"https://example.com\" title=\"T\" rel=\"noreferrer noopener\">a</a>"),
            ("![a](pic.png \"T\")", "<img src=\"markflow-file://image/pic.png\" alt=\"a\" title=\"T\">"),
        ] {
            let result = try await html(markdown)
            XCTAssertTrue(result.contains(expected), "\(markdown)\ngave\n\(result)")
        }
    }

    func testBlockedElementsAreRemoved() async throws {
        let result = try await html("""
        a <script>1</script><style>p{}</style><iframe></iframe><form><button>b</button></form><meta charset="x"><base href="x"><link rel="x"> <b onclick="x()">c</b> <a href="javascript:x()">d</a>
        """)
        for piece in ["<script", "<style", "<iframe", "<form", "<button", "<meta", "<base", "<link", "onclick", "javascript:"] {
            XCTAssertFalse(result.contains(piece), piece)
        }
        XCTAssertTrue(result.contains("<b>c</b>"))
    }

    /// They act as soon as they are in the page, so removing them there is too late.
    func testBlockedElementsNeverEnterThePage() async throws {
        host = try PreviewHost("FIRST")
        await host.waitFor("FIRST")
        _ = try await host.js("""
        window.removed = [];
        const remove = Element.prototype.remove;
        Element.prototype.remove = function() {
            window.removed.push(this.tagName + (this.isConnected ? ' from the page' : ''));
            remove.call(this);
        }; 1
        """)
        host.show("SECOND <meta name=\"x\"><base target=\"y\"><iframe></iframe> **bold**")
        await host.waitFor("SECOND")
        let removed = try await host.js("window.removed") as? [String]
        XCTAssertEqual(removed, ["META", "BASE", "IFRAME"])
    }

    func testNoscriptContentStaysHidden() async throws {
        _ = try await html("SHOWN <noscript><p>HIDDEN <img src=\"pic.png\"></p></noscript> TAIL")
        let text = await host.text
        XCTAssertTrue(text.contains("SHOWN"))
        XCTAssertTrue(text.contains("TAIL"))
        XCTAssertFalse(text.contains("HIDDEN"))
    }

    func testMermaidStillDraws() async throws {
        _ = try await html("```mermaid\ngraph TD; A-->B\n```")
        let drawn = await eventually {
            (try? await self.host.js("document.querySelectorAll('pre.mermaid svg .node').length") as? Int) == 2
        }
        XCTAssertTrue(drawn)
    }

    func testEmptyDocumentShowsItsHint() async throws {
        host = try PreviewHost("")
        await host.waitFor("Nothing here yet")
    }
}
