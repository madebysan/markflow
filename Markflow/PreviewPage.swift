import UIKit
import WebKit

/// The rules shared by the two web views that show a document, the preview
/// and the PDF exporter: how the page is set up, and that it is the only page
/// they ever show.
///
/// A Markdown file can contain HTML that tries to move the page elsewhere (a
/// meta refresh, for example). The document's text goes to whatever page is
/// loaded, so any other page must never get in.
final class PreviewPage {
    enum Decision {
        case allow
        case cancel
        /// A link the reader tapped that belongs in another app.
        case openOutside(URL)
    }

    let imageHandler = DocumentImageSchemeHandler()
    /// True from the moment the app asks for a load until WebKit starts it.
    private var expectsLoad = false
    private var lastRecovery: Date?

    func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.setURLSchemeHandler(imageHandler, forURLScheme: DocumentImageSchemeHandler.scheme)
        return config
    }

    @discardableResult
    func load(in webView: WKWebView) -> WKNavigation? {
        expectsLoad = true
        // Grant read access to the whole Documents folder so images saved
        // under Documents/images/ can be loaded by the page.
        return webView.loadFileURL(PreviewAssets.previewHTMLURL, allowingReadAccessTo: PreviewAssets.documentsURL)
    }

    /// Loads the page again after its web process died, as WebKit does by
    /// itself when nobody handles it. Gives up when it dies again right away,
    /// unless that is iOS taking back memory while the app is in the background.
    func recover(_ webView: WKWebView) -> WKNavigation? {
        if let lastRecovery, Date().timeIntervalSince(lastRecovery) < 30,
           UIApplication.shared.applicationState != .background { return nil }
        lastRecovery = Date()
        return load(in: webView)
    }

    func decision(for action: WKNavigationAction) -> Decision {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .linkActivated {
            guard url.isFileURL else { return .openOutside(url) }
            return Self.isPreviewPage(url) && url.fragment != nil ? .allow : .cancel
        }
        guard expectsLoad, action.targetFrame?.isMainFrame == true, Self.isPreviewPage(url) else { return .cancel }
        expectsLoad = false
        return .allow
    }

    static func isPreviewPage(_ url: URL?) -> Bool {
        guard let url, url.isFileURL, url.query == nil else { return false }
        return url.resolvingSymlinksInPath().path == PreviewAssets.previewHTMLURL.resolvingSymlinksInPath().path
    }

    /// Run once the page has loaded, before render().
    static func setupScript(font: DocumentFont, fontSize: Double) -> String {
        // Relative image paths load through DocumentImageSchemeHandler:
        // from the document's folder when Markflow may read it, then from
        // Documents/, where images inserted in the app live.
        """
        window.imageBasePath = \(jsonString(from: DocumentImageSchemeHandler.basePath));
        \(fontScript(font: font, fontSize: fontSize));
        """
    }

    static func fontScript(font: DocumentFont, fontSize: Double) -> String {
        // jsonString returns a string already wrapped in JS quotes —
        // interpolate it directly, do not add extra surrounding quotes.
        "setFontPreferences(\(jsonString(from: font.cssFamily)), \(jsonString(from: font.cssStretch)), \(Int(fontSize)))"
    }

    static func renderScript(_ markdown: String) -> String {
        "render(\(jsonString(from: markdown)))"
    }

    private static func jsonString(from value: String) -> String {
        guard let data = try? JSONEncoder().encode([value]),
              let json = String(data: data, encoding: .utf8),
              json.count >= 2
        else {
            return "\"\""
        }
        return String(json.dropFirst().dropLast())
    }
}
