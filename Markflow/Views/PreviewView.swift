import SwiftUI
import WebKit
import UIKit

struct PreviewView: UIViewRepresentable {
    let markdown: String
    /// The open file, so relative images can load from its folder.
    var documentURL: URL?
    /// Bumped when the user grants folder access, to reload images.
    var folderAccessVersion: Int = 0

    @AppStorage(AppPreferences.documentFontKey) private var fontRaw: String = DocumentFont.system.rawValue
    @AppStorage(AppPreferences.previewFontSizeKey) private var previewFontSize: Double = 17

    private var font: DocumentFont {
        DocumentFont(rawValue: fontRaw) ?? .system
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.page.imageHandler.folder = FolderAccess.imageFolder(for: documentURL)
        context.coordinator.folderAccessVersion = folderAccessVersion
        context.coordinator.documentURL = documentURL

        let webView = WKWebView(frame: .zero, configuration: context.coordinator.page.makeConfiguration())
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator

        // Pinch-to-zoom
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 5.0
        webView.scrollView.bouncesZoom = true

        context.coordinator.webView = webView

        context.coordinator.page.load(in: webView)
        context.coordinator.pendingMarkdown = markdown

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.pendingMarkdown = markdown
        context.coordinator.pendingFont = font
        context.coordinator.pendingFontSize = previewFontSize
        // The document URL can arrive after the view is made, and a granted
        // folder changes what may be read: refresh where images come from.
        if context.coordinator.folderAccessVersion != folderAccessVersion
            || context.coordinator.documentURL != documentURL {
            context.coordinator.folderAccessVersion = folderAccessVersion
            context.coordinator.documentURL = documentURL
            context.coordinator.page.imageHandler.folder = FolderAccess.imageFolder(for: documentURL)
        }
        if context.coordinator.isReady, PreviewPage.isPreviewPage(webView.url) {
            webView.evaluateJavaScript(PreviewPage.fontScript(font: font, fontSize: previewFontSize), completionHandler: nil)
            webView.evaluateJavaScript(PreviewPage.renderScript(markdown), completionHandler: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var pendingMarkdown: String = ""
        var pendingFont: DocumentFont = .system
        var pendingFontSize: Double = 17
        var isReady: Bool = false
        let page = PreviewPage()
        var folderAccessVersion = 0
        var documentURL: URL?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard PreviewPage.isPreviewPage(webView.url) else { return }
            isReady = true
            webView.evaluateJavaScript(PreviewPage.setupScript(font: pendingFont, fontSize: pendingFontSize), completionHandler: nil)
            webView.evaluateJavaScript(PreviewPage.renderScript(pendingMarkdown), completionHandler: nil)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            isReady = false
            _ = page.recover(webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            switch page.decision(for: navigationAction) {
            case .allow:
                decisionHandler(.allow)
            case .cancel:
                decisionHandler(.cancel)
            case .openOutside(let url):
                decisionHandler(.cancel)
                if UIApplication.shared.canOpenURL(url) {
                    UIApplication.shared.open(url)
                }
            }
        }
    }
}
