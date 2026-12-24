import Foundation
import WebKit
import UIKit

final class PDFExporter: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    // Strong references to in-flight exporters so they don't get released
    // before createPDF's async completion fires.
    private static var active: [PDFExporter] = []

    /// Seconds an export may take before it fails, not counting time the app
    /// is suspended.
    static var timeLimit: TimeInterval = 120
    /// Seconds to wait for the document's images once it has rendered.
    private static let imageTimeLimit = 10

    private let page = PreviewPage()
    private let webView: WKWebView
    private var pageLoad: WKNavigation?
    private var timer: Timer?
    private let markdown: String
    private let font: DocumentFont
    private let fontSize: Double
    private let title: String
    private let completion: (Result<URL, Error>) -> Void
    private var didFinishOnce = false

    private init(
        markdown: String,
        documentURL: URL?,
        font: DocumentFont,
        fontSize: Double,
        title: String,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        self.markdown = markdown
        self.font = font
        self.fontSize = fontSize
        self.title = title
        self.completion = completion

        page.imageHandler.folder = FolderAccess.imageFolder(for: documentURL)
        let config = page.makeConfiguration()
        let userController = WKUserContentController()
        config.userContentController = userController

        // US Letter at 72dpi.
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        webView = WKWebView(frame: pageRect, configuration: config)

        super.init()
        userController.add(self, name: "renderDone")
        webView.navigationDelegate = self
    }

    static func export(
        markdown: String,
        documentURL: URL?,
        font: DocumentFont,
        fontSize: Double,
        title: String,
        completion: @escaping (Result<URL, Error>) -> Void
    ) {
        let exporter = PDFExporter(
            markdown: markdown,
            documentURL: documentURL,
            font: font,
            fontSize: fontSize,
            title: title,
            completion: completion
        )
        active.append(exporter)
        exporter.start()
    }

    // MARK: - Lifecycle

    private func start() {
        // Park the WKWebView in the key window's view hierarchy (invisible)
        // so rendering actually happens. Off-screen WKWebViews that are not
        // attached can short-circuit layout/JS and produce blank PDFs.
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow }) else {
            // No key window (background, scene transition) — fail fast so
            // the caller's `exportingPDF` flag gets reset and the user can
            // retry.
            finish(.failure(Self.cannotExport))
            return
        }
        webView.alpha = 0
        window.addSubview(webView)

        var secondsLeft = Self.timeLimit
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            secondsLeft -= 1
            if secondsLeft <= 0 { self?.finish(.failure(Self.cannotExport)) }
        }

        pageLoad = page.load(in: webView)
    }

    private static let cannotExport = NSError(
        domain: "PDFExporter",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Markflow can't export PDF right now. Try again."]
    )

    private func finish(_ result: Result<URL, Error>) {
        // Guard against double-completion: didFail + renderDone races, or
        // the same race firing across the createPDF main-queue dispatch.
        guard !didFinishOnce else { return }
        didFinishOnce = true
        timer?.invalidate()
        webView.removeFromSuperview()
        completion(result)
        Self.active.removeAll(where: { $0 === self })
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard PreviewPage.isPreviewPage(webView.url) else { return }

        // Images below the fold may be lazy, which here means never: ask for
        // them all, then wait until each has loaded or failed.
        let js = """
        \(PreviewPage.setupScript(font: font, fontSize: fontSize))
        \(PreviewPage.renderScript(markdown)).then(function() {
            const images = Array.from(document.images);
            images.forEach(function(image) { image.loading = 'eager'; });
            // Pictures in inline SVG and CSS can't say whether they have
            // loaded, so load the same addresses as images too.
            const addresses = Array.from(document.querySelectorAll('svg image'), function(image) { return image.href.baseVal; });
            document.querySelectorAll('#content [style]').forEach(function(node) {
                for (const match of node.style.cssText.matchAll(/url\\("(.*?)"\\)/g)) { addresses.push(match[1]); }
            });
            new Set(addresses).forEach(function(address) {
                if (!address || address.startsWith('#')) return;
                const image = new Image();
                image.src = address;
                images.push(image);
            });
            const loads = images.filter(function(image) { return !image.complete; }).map(function(image) {
                return new Promise(function(done) { image.onload = image.onerror = done; });
            });
            const limit = new Promise(function(done) { setTimeout(done, \(Self.imageTimeLimit * 1000)); });
            return Promise.race([Promise.all(loads), limit]);
        }).catch(function() {}).then(function() {
            window.webkit.messageHandlers.renderDone.postMessage('done');
        });
        """

        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if case .allow = page.decision(for: navigationAction) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pageLoadFailed(navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        pageLoadFailed(navigation, error)
    }

    /// A navigation the document tried and was refused also ends up here. It
    /// changes nothing on the page, so the export goes on.
    private func pageLoadFailed(_ navigation: WKNavigation?, _ error: Error) {
        guard navigation === pageLoad else { return }
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageLoad = page.recover(webView)
        if pageLoad == nil { finish(.failure(Self.cannotExport)) }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "renderDone" else { return }
        // Small delay so any async resources (mermaid SVGs, lazy images)
        // settle before snapshotting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.generatePDF()
        }
    }

    // MARK: - PDF generation

    private func generatePDF() {
        let pdfConfig = WKPDFConfiguration()
        webView.createPDF(configuration: pdfConfig) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let data):
                do {
                    let url = try self.writeTempPDF(data: data)
                    DispatchQueue.main.async {
                        self.finish(.success(url))
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.finish(.failure(error))
                    }
                }
            case .failure(let error):
                DispatchQueue.main.async {
                    self.finish(.failure(error))
                }
            }
        }
    }

    private func writeTempPDF(data: Data) throws -> URL {
        let baseName = (title as NSString).deletingPathExtension
        let safeTitle = sanitize(baseName.isEmpty ? "Document" : baseName)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle).pdf")
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        try data.write(to: url)
        return url
    }

    private func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "Document" : cleaned
    }
}
