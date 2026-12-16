import AppKit
import SwiftUI
import WebKit

@MainActor
enum OpenAIWebsiteSessionStore {
    // Dedicated persistent WebKit storage. This never reads Safari/Chrome/Edge profiles.
    static var store: WKWebsiteDataStore {
        if #available(macOS 14, *) { return WKWebsiteDataStore(forIdentifier: UUID(uuidString: "40C9539B-22A1-484A-B257-72BD03F1AD22")!) }
        return .default()
    }
    static func clear() async {
        let store = store
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                let selected: [WKWebsiteDataRecord]
                if #available(macOS 14, *) { selected = records }
                else { selected = records.filter { $0.displayName == "openai.com" || $0.displayName == "chatgpt.com" || $0.displayName.hasSuffix(".openai.com") } }
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: selected) { continuation.resume() }
            }
        }
    }
}

@MainActor
final class OpenAILoginWindowCoordinator: NSObject, NSWindowDelegate {
    static let shared = OpenAILoginWindowCoordinator()
    private var window: NSWindow?
    private var browser: OpenAILoginBrowser?
    private var model: OpenAILoginViewModel?

    func show(account: AIUsageViewModel, switchAccount: Bool = false) {
        if let window { MacoWindowLayout.recoverIfNeeded(window); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let model = OpenAILoginViewModel { credential in try await account.connectOpenAI(credential) }
        let browser = OpenAILoginBrowser(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.tr("登录 OpenAI 并连接 API 余额")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: OpenAILoginView(model: model, browser: browser, close: { [weak self] in self?.window?.close() }))
        window.delegate = self; self.window = window; self.browser = browser; self.model = model
        model.onConnected = { [weak self] in self?.window?.close() }
        MacoWindowLayout.configure(window, autosaveName: "MacoOpenAILogin", minimumContentSize: NSSize(width: 680, height: 520))
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        if switchAccount {
            Task { [weak self, weak window] in
                await OpenAIWebsiteSessionStore.clear()
                guard let window, self?.window === window else { return }
                browser.start()
            }
        } else { browser.start() }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { model?.connecting != true }
    func windowWillClose(_ notification: Notification) {
        model?.close(); browser?.stop(); window = nil; browser = nil; model = nil
    }
    func prepareDisconnect() -> Bool {
        guard model?.connecting != true else { return false }
        window?.close(); return true
    }
}

private struct OpenAILoginView: View {
    @ObservedObject var model: OpenAILoginViewModel
    let browser: OpenAILoginBrowser
    let close: () -> Void
    @State private var showsBrowserImport = false
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.tr("登录 OpenAI 并连接 API 余额")).font(.system(size: 20, weight: .medium))
                    Spacer()
                    if model.loading || model.connecting { ProgressView().controlSize(.small) }
                    Button(L10n.tr("导入浏览器登录…")) { showsBrowserImport = true }.disabled(model.connecting)
                    Button(L10n.tr("重新加载账单页")) { model.retry(); browser.start() }.disabled(model.connecting)
                }
                Text(model.origin).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Text(L10n.tr("在下方官方网页完成登录和验证，余额加载后会自动连接，无需复制任何会话。"))
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            OpenAIWebView(view: browser.webView)
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr(model.connecting ? "正在验证余额并保存登录状态…" : "密码和验证码仅在网页登录中使用；登录状态用于后台定时查询。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let status = model.importStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
                    if let error = model.error { Text(L10n.tr(error)).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                }
                Spacer(minLength: 8)
                Button(L10n.tr("关闭"), action: close).disabled(model.connecting).keyboardShortcut(.cancelAction)
            }.padding(16)
        }.macoTheme().sheet(isPresented: $showsBrowserImport) { BrowserLoginImportView { try browser.importStorage($0) } }
    }
}
private struct OpenAIWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

@MainActor
private final class OpenAIBridgeProxy: NSObject, WKScriptMessageHandler {
    weak var browser: OpenAILoginBrowser?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) { browser?.receive(message) }
}

@MainActor
private final class OpenAILoginBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    let webView: WKWebView
    private let model: OpenAILoginViewModel
    private let handler = "macoBalance_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var popups: [NSWindow] = []
    private let importHandler = "macoImport_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var pendingImport: (id: String, count: Int)?
    private var active = true
    init(model: OpenAILoginViewModel) {
        self.model = model
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = OpenAIWebsiteSessionStore.store
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        let proxy = OpenAIBridgeProxy(); proxy.browser = self
        configuration.userContentController.add(proxy, name: handler)
        configuration.userContentController.add(proxy, name: importHandler)
        configuration.userContentController.addUserScript(WKUserScript(source: OpenAISessionCapture.script(handler: handler), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.navigationDelegate = self; webView.uiDelegate = self
    }
    func importStorage(_ payload: OpenAIBrowserStorage) throws {
        guard active else { throw BrowserStorageError.unavailable }
        guard !model.connecting else { throw AIUsageError.busy }
        let id = UUID().uuidString
        let script = try OpenAIBrowserStorageScript.source(payload, id: id, handler: importHandler)
        pendingImport = (id, payload.entries.count)
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: OpenAISessionCapture.script(handler: handler), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        model.retry(); start()
    }
    func start() {
        for popup in popups { (popup.contentView as? WKWebView)?.stopLoading(); popup.close() }
        popups.removeAll()
        model.loading = true; webView.load(URLRequest(url: OpenAISessionCapture.billingURL))
    }
    func stop() {
        active = false
        webView.stopLoading(); webView.navigationDelegate = nil; webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: handler)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: importHandler)
        pendingImport = nil
        webView.configuration.userContentController.removeAllUserScripts()
        for popup in popups { (popup.contentView as? WKWebView)?.stopLoading(); popup.close() }
        popups.removeAll()
    }
    func receive(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        if message.name == importHandler {
            guard message.webView === webView,
                  OpenAISessionCapture.isPlatformFrame(frameURL: message.frameInfo.request.url, scheme: origin.protocol, host: origin.host, port: origin.port, main: message.frameInfo.isMainFrame),
                  let body = message.body as? [String: Any], let pending = pendingImport, body["id"] as? String == pending.id else { return }
            pendingImport = nil
            let controller = webView.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(source: OpenAISessionCapture.script(handler: handler), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            if body["ok"] as? Bool == true { model.importedStorage(count: pending.count) }
            else { model.storageImportFailed(restored: body["restored"] as? Bool == true) }
            return
        }
        guard message.name == handler,
              message.webView === webView || popups.contains(where: { $0.contentView === message.webView }),
              let credential = OpenAISessionCapture.credential(body: message.body, frameURL: message.frameInfo.request.url,
                originScheme: origin.protocol, originHost: origin.host, originPort: origin.port, mainFrame: message.frameInfo.isMainFrame) else { return }
        model.accept(credential)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard OpenAISessionCapture.allowsNavigation(navigationAction.request.url, mainFrame: navigationAction.targetFrame?.isMainFrame != false, popup: webView !== self.webView),
              let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame != false {
            model.origin = "https://" + (url.host ?? "") + (url.port.map { ":\($0)" } ?? "")
            popups.first(where: { $0.contentView === webView })?.title = url.host ?? ""
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { model.loading = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { model.loading = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { model.navigationFailed() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { model.navigationFailed() }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil,
              navigationAction.request.url?.scheme == "https" || navigationAction.request.url?.absoluteString == "about:blank",
              popups.count < 2 else { return nil }
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self; child.uiDelegate = self
        let popup = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        popup.title = navigationAction.request.url?.host ?? L10n.tr("OpenAI 登录验证")
        popup.isReleasedWhenClosed = false; popup.contentView = child; popup.delegate = self; popups.append(popup)
        popup.center(); popup.makeKeyAndOrderFront(nil)
        return child
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { model.navigationFailed() }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        (window.contentView as? WKWebView)?.stopLoading()
        popups.removeAll { $0 === window }
    }
    func webViewDidClose(_ webView: WKWebView) {
        if let popup = popups.first(where: { $0.contentView === webView }) { popup.close(); popups.removeAll { $0 === popup } }
    }
}
