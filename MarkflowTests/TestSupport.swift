import Network
import SwiftUI
import WebKit
import XCTest
@testable import Markflow

/// A web server on 127.0.0.1 that records what the app sends it.
final class LocalServer {
    struct Request {
        let line: String
        let body: String
    }

    struct Reply {
        var type = "text/html"
        var body = Data()
        var delay: TimeInterval = 0
        /// Leaves the request open for as long as the server lives.
        var neverAnswers = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalServer")
    private var connections: [NWConnection] = []
    private var recorded: [Request] = []
    private var replies: [String: Reply] = [:]

    init(_ replies: [String: Reply] = [:]) throws {
        self.replies = replies
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
    var requests: [Request] { queue.sync { recorded } }

    func stop() {
        listener.cancel()
        queue.sync { connections.forEach { $0.cancel() } }
    }

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self, error == nil else { return }
            let buffer = buffer + (data ?? Data())
            guard let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if !done { self.read(connection, buffer) }
                return
            }
            let head = String(decoding: buffer[..<headEnd.lowerBound], as: UTF8.self)
            let length = head.components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = buffer[headEnd.upperBound...]
            guard body.count >= length else { return self.read(connection, buffer) }
            let line = head.components(separatedBy: "\r\n")[0]
            self.recorded.append(Request(line: line, body: String(decoding: body, as: UTF8.self)))
            self.answer(connection, path: String(line.split(separator: " ")[1]))
        }
    }

    private func answer(_ connection: NWConnection, path: String) {
        let reply = replies[path] ?? Reply()
        guard !reply.neverAnswers else { return }
        let head = "HTTP/1.1 200 OK\r\nContent-Type: \(reply.type)\r\nContent-Length: \(reply.body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        queue.asyncAfter(deadline: .now() + reply.delay) {
            connection.send(content: Data(head.utf8) + reply.body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// Copies the page files again, once per run: the simulator may still hold
/// those of an earlier build with the same version.
enum FreshPreviewAssets {
    static let ready: Void = {
        UserDefaults.standard.removeObject(forKey: "previewAssetsBuildVersion")
        PreviewAssets.ensure()
    }()
}

/// The real PreviewView in a window of the running app.
@MainActor
final class PreviewHost {
    let window: UIWindow
    private let controller: UIHostingController<PreviewView>

    init(_ markdown: String, documentURL: URL? = nil) throws {
        FreshPreviewAssets.ready
        controller = UIHostingController(rootView: PreviewView(markdown: markdown, documentURL: documentURL))
        window = UIWindow(windowScene: try activeScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
    }

    func show(_ markdown: String, documentURL: URL? = nil) {
        controller.rootView = PreviewView(markdown: markdown, documentURL: documentURL)
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    var webView: WKWebView {
        get throws { try XCTUnwrap(window.firstSubview(of: WKWebView.self)) }
    }

    func js(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    var text: String {
        get async { (try? await js("document.body.innerText") as? String) ?? "" }
    }

    /// Waits until the page shows `marker`.
    func waitFor(_ marker: String, file: StaticString = #filePath, line: UInt = #line) async {
        let shown = await eventually { await self.text.contains(marker) }
        XCTAssertTrue(shown, "The page never showed \(marker)", file: file, line: line)
    }

    var showsPreviewPage: Bool {
        (try? webView.url)?.standardizedFileURL.path == PreviewAssets.previewHTMLURL.standardizedFileURL.path
    }
}

@MainActor
func activeScene() throws -> UIWindowScene {
    try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive })
}

@MainActor
func eventually(within seconds: TimeInterval = 10, _ condition: () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return false
}

extension UIView {
    func firstSubview<T: UIView>(of type: T.Type) -> T? {
        if let match = self as? T { return match }
        for view in subviews {
            if let match = view.firstSubview(of: type) { return match }
        }
        return nil
    }
}

/// A single-colour PNG, so a test can tell images apart by their width.
func png(width: Int, height: Int = 10, color: UIColor = .red) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData {
        color.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
}

/// A folder inside Markflow's Documents that is removed when the test ends.
func makeFolder(in parent: URL = PreviewAssets.documentsURL, for test: XCTestCase) throws -> URL {
    let folder = parent.appendingPathComponent("test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
}

func write(_ data: Data, _ path: String, in folder: URL) throws {
    let url = folder.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}
