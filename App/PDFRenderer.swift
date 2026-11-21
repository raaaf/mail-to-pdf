import AppKit
import WebKit
import os

/// Renders a parsed email as a paginated A4 PDF via an offscreen WKWebView + NSPrintOperation.
/// Not unit-testable headlessly (needs a live WebKit render + print pipeline); correctness is
/// verified by compilation and manual testing.
@MainActor
final class PDFRenderer: NSObject, WKNavigationDelegate {

    enum RenderError: Error {
        case printFailed
    }

    private static let a4Size = NSSize(width: 595.28, height: 841.89)

    /// UserDefaults key of the "Externe Bilder laden" setting (SettingsView uses the same key).
    static let loadRemoteContentKey = "loadRemoteContent"

    private static let remoteBlockRules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
    private static let contentSecurityPolicyMeta =
        #"<meta http-equiv="Content-Security-Policy" content="img-src data: cid:; style-src 'unsafe-inline'; default-src 'none'">"#
    private static var remoteBlockRuleList: WKContentRuleList?
    private static let logger = Logger(subsystem: "de.rafaelalex.MailToPDF", category: "render")

    private var webView: WKWebView?
    private var loadContinuation: (() -> Void)?
    private var printContinuation: ((Bool) -> Void)?
    /// The operation whose completion may resume `printContinuation`; a late didRun of an older one is ignored.
    private var currentPrintOperation: ObjectIdentifier?
    private var hasStartedMainNavigation = false

    func render(message: EmailMessage, to url: URL) async throws {
        let loadRemoteContent = UserDefaults.standard.bool(forKey: Self.loadRemoteContentKey)
        var html = composeHTML(for: message)
        let webPreferences = WKWebpagePreferences()
        webPreferences.allowsContentJavaScript = false // invoices never need JS; untrusted input
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences = webPreferences
        configuration.websiteDataStore = .nonPersistent()
        if !loadRemoteContent {
            // Belt and braces: a content rule list blocks http(s) loads, the CSP meta covers a failed compile.
            if let ruleList = await remoteBlockRuleList() {
                configuration.userContentController.add(ruleList)
            }
            html = Self.insertCSPMeta(into: html)
        }
        let webView = WKWebView(frame: NSRect(origin: .zero, size: Self.a4Size), configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        hasStartedMainNavigation = false

        await waitForLoad(timeout: .seconds(10)) {
            webView.loadHTMLString(html, baseURL: nil)
        }
        if loadRemoteContent, referencesRemoteContent(html) {
            try? await Task.sleep(for: .seconds(1.5)) // grace period for images to finish loading
        }

        // The print operation writes to its own scratch file: if it outlives the 60 s watchdog it
        // must never share a path with the fallback writer.
        let printURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailToPDF-print-\(UUID().uuidString).pdf")
        var success = await runPrintOperation(webView: webView, url: printURL)
        if success, FileManager.default.fileExists(atPath: printURL.path) {
            do {
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: printURL, to: url)
            } catch {
                success = false
            }
        } else {
            success = false
        }
        if !success {
            success = await fallbackCreatePDF(webView: webView, url: url)
        }
        self.webView = nil

        guard success else { throw RenderError.printFailed }
    }

    // MARK: - HTML composition

    private func composeHTML(for message: EmailMessage) -> String {
        let header = headerBlock(for: message)
        if let html = message.htmlBody {
            return insertHeader(header, into: EmailParser.resolveInlineImages(in: html, parts: message.inlineParts))
        }
        let escaped = escapeHTML(message.plainBody ?? "")
        let body = "<pre style=\"font: 12px -apple-system; white-space: pre-wrap\">\(escaped)</pre>"
        return wrapDocument(header + body)
    }

    private func headerBlock(for message: EmailMessage) -> String {
        let dateString = message.date.map {
            DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short)
        } ?? ""
        return """
        <div style="font: 12px -apple-system; color: #333; margin-bottom: 12px;">
          <div><strong>Von:</strong> \(escapeHTML(message.from))</div>
          <div><strong>Betreff:</strong> \(escapeHTML(message.subject))</div>
          <div><strong>Datum:</strong> \(escapeHTML(dateString))</div>
        </div>
        <hr>
        """
    }

    private func insertHeader(_ header: String, into html: String) -> String {
        if let range = html.range(of: "<body[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var result = html
            result.insert(contentsOf: header, at: range.upperBound)
            return result
        }
        return wrapDocument(header + html)
    }

    /// Pure string operation: puts the CSP meta right after `<head>`; without a head, a new head
    /// right after `<html>`; otherwise after a leading doctype (so quirks mode is not forced) or in front.
    static func insertCSPMeta(into html: String) -> String {
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        let meta = contentSecurityPolicyMeta
        var result = html
        if let range = html.range(of: #"<head(\s[^>]*)?>"#, options: options) {
            result.insert(contentsOf: meta, at: range.upperBound)
        } else if let range = html.range(of: #"<html(\s[^>]*)?>"#, options: options) {
            result.insert(contentsOf: "<head>" + meta + "</head>", at: range.upperBound)
        } else if let range = html.range(of: #"^\s*<!doctype[^>]*>"#, options: options) {
            result.insert(contentsOf: meta, at: range.upperBound)
        } else {
            result = meta + html
        }
        return result
    }

    /// Compiles (once) the rule list that blocks every http(s) load. Nil if compiling failed.
    private func remoteBlockRuleList() async -> WKContentRuleList? {
        if let cached = Self.remoteBlockRuleList { return cached }
        do {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "MailToPDFBlockRemote", encodedContentRuleList: Self.remoteBlockRules)
            Self.remoteBlockRuleList = list
            return list
        } catch {
            Self.logger.error("Could not compile remote content block list: \(String(describing: error))")
            return nil
        }
    }

    private func wrapDocument(_ body: String) -> String {
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>"
    }

    private func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func referencesRemoteContent(_ html: String) -> Bool {
        let pattern = #"src\s*=\s*["']https?://|background\s*=\s*["']https?://|url\(\s*["']?https?://"#
        return html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Load waiting (with timeout)

    private func waitForLoad(timeout: Duration, start: () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let resume: () -> Void = { [weak self] in
                guard !resumed else { return }
                resumed = true
                self?.loadContinuation = nil
                continuation.resume()
            }
            loadContinuation = resume
            start()
            Task {
                try? await Task.sleep(for: timeout)
                resume()
            }
        }
    }

    /// Allows only the initial loadHTMLString; later main-frame navigations (meta refresh, links) and
    /// subframe navigations other than about:/data: are cancelled.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame ?? true {
            guard !hasStartedMainNavigation else { return .cancel }
            hasStartedMainNavigation = true
            return .allow
        }
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        return scheme == "about" || scheme == "data" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadContinuation?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadContinuation?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadContinuation?()
    }

    // MARK: - Pagination via NSPrintOperation

    private func runPrintOperation(webView: WKWebView, url: URL) async -> Bool {
        let printInfo = NSPrintInfo()
        printInfo.paperSize = Self.a4Size
        printInfo.topMargin = 36
        printInfo.bottomMargin = 36
        printInfo.leftMargin = 36
        printInfo.rightMargin = 36
        printInfo.horizontalPagination = .automatic
        printInfo.verticalPagination = .automatic
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url

        let op = webView.printOperation(with: printInfo)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = NSRect(origin: .zero, size: printInfo.paperSize)

        let hostWindow = NSApp.keyWindow ?? offscreenWindow()

        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            var resumed = false
            let resume: (Bool) -> Void = { [weak self] success in
                guard !resumed else { return }
                resumed = true
                self?.printContinuation = nil
                self?.currentPrintOperation = nil
                continuation.resume(returning: success)
            }
            printContinuation = resume
            currentPrintOperation = ObjectIdentifier(op)
            op.runModal(for: hostWindow, delegate: self,
                        didRun: #selector(PDFRenderer.printOperationDidRun(_:success:contextInfo:)),
                        contextInfo: nil)
            // If didRun never arrives, give up after 60 s so the createPDF fallback runs.
            Task {
                try? await Task.sleep(for: .seconds(60))
                resume(false)
            }
        }
    }

    // NSPrintOperation may invoke this on a background thread (observed in a crash report), so it
    // cannot be MainActor-isolated like the rest of this class; hop explicitly before touching state.
    @objc private nonisolated func printOperationDidRun(_ printOperation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let operationID = ObjectIdentifier(printOperation)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.currentPrintOperation == operationID else { return }
                self.printContinuation?(success)
                self.printContinuation = nil
                self.currentPrintOperation = nil
            }
        }
    }

    private func offscreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.a4Size),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.setIsVisible(false)
        return window
    }

    // MARK: - Fallback: direct PDF snapshot

    private func fallbackCreatePDF(webView: WKWebView, url: URL) async -> Bool {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Data, Error>, Never>) in
            webView.createPDF(configuration: WKPDFConfiguration()) { result in
                continuation.resume(returning: result)
            }
        }
        guard case .success(let data) = result else { return false }
        do {
            try data.write(to: url)
            return true
        } catch {
            return false
        }
    }
}
