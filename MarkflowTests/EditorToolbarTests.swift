import SwiftUI
import XCTest
@testable import Markflow

/// Taps the real toolbar buttons above a real editor.
@MainActor
final class EditorToolbarTests: XCTestCase {
    private var window: UIWindow!
    private var text = ""

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    /// Selects `selection` in `before` (or puts the cursor at `cursor`), taps
    /// the button, and returns the editor.
    private func tap(_ button: String, in before: String, selecting selection: String? = nil, cursor: Int = 0) throws -> UITextView {
        text = before
        window?.isHidden = true
        window = UIWindow(windowScene: try activeScene())
        window.rootViewController = UIHostingController(
            rootView: EditView(text: Binding(get: { self.text }, set: { self.text = $0 }))
        )
        window.isHidden = false
        window.layoutIfNeeded()
        let editor = try XCTUnwrap(window.firstSubview(of: UITextView.self))
        if let selection {
            editor.selectedRange = (before as NSString).range(of: selection, options: .literal)
            XCTAssertEqual((before as NSString).substring(with: editor.selectedRange), selection)
        } else {
            editor.selectedRange = NSRange(location: cursor, length: 0)
        }
        let control = try XCTUnwrap(editor.inputAccessoryView?.buttons.first { $0.accessibilityLabel == button })
        control.sendActions(for: .touchUpInside)
        XCTAssertEqual(text, editor.text, "The document and the editor differ")
        return editor
    }

    private let samples = ["let a = 1\nlet b = 2", "🙂", "👩‍👩‍👧‍👦 🇨🇦 👍🏽", "cafe\u{301} e\u{301}", "a\r\nb", "日本語"]

    func testCodeBlockKeepsTheSelection() throws {
        for sample in samples {
            let editor = try tap("Code block", in: "🇨🇦é before \(sample) after", selecting: sample)
            XCTAssertEqual(editor.text, "🇨🇦é before \n```\n\(sample)\n```\n after")
        }
    }

    func testCodeBlockDoesNotAddABlankLineAfterAWholeLine() throws {
        let editor = try tap("Code block", in: "one\ntwo\n", selecting: "one\n")
        XCTAssertEqual(editor.text, "\n```\none\n```\ntwo\n")
    }

    func testRuleGoesAfterTheSelection() throws {
        for sample in samples {
            let editor = try tap("Horizontal rule", in: "🇨🇦é before \(sample) after", selecting: sample)
            XCTAssertEqual(editor.text, "🇨🇦é before \(sample)\n\n---\n\n after")
            XCTAssertEqual(editor.selectedRange, NSRange(location: "🇨🇦é before \(sample)\n\n---\n\n".utf16.count, length: 0))
        }
    }

    func testWithoutASelectionNothingChanged() throws {
        var editor = try tap("Code block", in: "ab", cursor: 1)
        XCTAssertEqual(editor.text, "a\n```\n\n```\nb")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 6, length: 0))
        editor = try tap("Horizontal rule", in: "ab", cursor: 1)
        XCTAssertEqual(editor.text, "a\n\n---\n\nb")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 8, length: 0))
    }

    /// iPad turned the dashes into one long dash. Run this on an iPad simulator too.
    func testDashesStayAsTyped() throws {
        let rule = try tap("Horizontal rule", in: "ab", cursor: 1)
        XCTAssertEqual(rule.text, "a\n\n---\n\nb")
        rule.undoManager?.undo()
        XCTAssertEqual(rule.text, "ab")
        XCTAssertEqual(try tap("Code block", in: "x -- y --- z", selecting: "-- y ---").text, "x \n```\n-- y ---\n```\n z")
        XCTAssertEqual(try tap("Bold", in: "a -- b", selecting: "--").text, "a **--** b")
    }

    func testUndoRestoresTheText() throws {
        let editor = try tap("Code block", in: "a 🙂 b", selecting: "🙂")
        editor.undoManager?.undo()
        XCTAssertEqual(editor.text, "a 🙂 b")
    }
}

private extension UIView {
    var buttons: [UIButton] {
        subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? $0.buttons }
    }
}
