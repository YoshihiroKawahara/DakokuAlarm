import Security
import SwiftUI
import WebKit

/// セッション Cookie（期限なしで、アプリ終了時に消えるもの）をキーチェーンに退避する。
/// 期限つきの Cookie は WKWebView が自分で保持するので対象外。
enum SessionCookieVault {
    private struct Saved: Codable {
        var name, value, domain, path: String
        var secure, httpOnly: Bool
    }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dakoku.cookies",
        kSecAttrAccount as String: "session",
    ]

    @MainActor
    static func save(from store: WKHTTPCookieStore) async {
        let cookies = await store.allCookies().filter { $0.isSessionOnly && !isForPunchSite($0) }
        let saved = cookies.map {
            Saved(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                  secure: $0.isSecure, httpOnly: $0.isHTTPOnly)
        }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    @MainActor
    static func restore(into store: WKHTTPCookieStore) async {
        var get = query
        get[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(get as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        for s in saved {
            var props: [HTTPCookiePropertyKey: Any] = [.name: s.name, .value: s.value, .domain: s.domain, .path: s.path]
            if s.secure { props[.secure] = "TRUE" }
            if s.httpOnly { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let cookie = HTTPCookie(properties: props) { await store.setCookie(cookie) }
        }
    }

    /// 打刻サイト自身の Cookie を消す。古いセッション ID が残っていると、サイトはログインへ回さずに
    /// 「タイムアウト」の画面を出す。UTokyo アカウント側の Cookie は残す。
    @MainActor
    static func dropPunchSiteCookies(from store: WKHTTPCookieStore) async {
        for cookie in await store.allCookies() where isForPunchSite(cookie) {
            await store.deleteCookie(cookie)
        }
    }

    /// 打刻サイトへ送られる Cookie か。
    private static func isForPunchSite(_ cookie: HTTPCookie) -> Bool {
        guard let host = Settings.punchURL.host else { return false }
        let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        return host == domain || host.hasSuffix("." + domain)
    }
}

/// 打刻ページを表示し、打刻ボタンが押されたことを検知する。
@MainActor
final class PunchWebModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    /// 打刻ボタンが押されたと判断したら、その種類が入る。
    @Published var punched: PunchTime.Kind?
    @Published var loadError: String?
    @Published var retrying = false
    /// いまのページが、パソコン用の幅を画面に縮めて表示するものか。
    @Published var shrunk = false
    /// 縮めずに等倍で見せるか。はみ出す分は指で動かして見る。
    @Published var zoomed = Settings.webZoomed {
        didSet {
            Settings.webZoomed = zoomed
            applyZoom(animated: true)
        }
    }
    let webView: WKWebView

    private var pendingPunch: PunchTime.Kind?
    private var retries = 0
    private var target = Settings.punchURL
    /// 打刻サイトにログイン済みのページが一度でも出たか。
    private var sessionReady = false
    /// ログインが済んだら開くページ。
    private var afterLogin: URL?
    private var dialogOpen = false

    private static let hook = """
    (function(){
      if (window.__dakokuHooked) return; window.__dakokuHooked = true;
      document.addEventListener('click', function(e){
        var el = e.target && e.target.closest ? e.target.closest('button,input,a,[onclick],[role=button]') : null;
        if (!el) return;
        var img = el.querySelector ? el.querySelector('img') : null;
        var t = (el.innerText || el.value || el.title || (img && img.alt) || '').trim().slice(0, 40);
        if (t) window.webkit.messageHandlers.dakoku.postMessage(t);
      }, true);
    })();
    """

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.addUserScript(
            WKUserScript(source: Self.hook, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "dakoku")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func load(_ url: URL) {
        target = url
        punched = nil
        pendingPunch = nil
        Task {
            // 最初の1回だけ、古いセッションを捨ててログインからやり直す。
            // @SID=null の直リンクは、セッションがないとログインへ回らず「タイムアウト」になるので、
            // 先に就労メインページでログインを済ませてから開く。
            afterLogin = nil
            if !sessionReady {
                await SessionCookieVault.restore(into: cookieStore)
                await SessionCookieVault.dropPunchSiteCookies(from: cookieStore)
                if url.absoluteString.contains("@SID=") { afterLogin = url }
            }
            loadError = nil
            retrying = false
            retries = 0
            webView.load(URLRequest(url: afterLogin == nil ? url : Settings.mainPage))
        }
    }

    func reload() { load(target) }

    func saveCookies() async {
        await SessionCookieVault.save(from: cookieStore)
    }

    func teardown() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "dakoku")
    }

    private var cookieStore: WKHTTPCookieStore { webView.configuration.websiteDataStore.httpCookieStore }

    // MARK: 打刻の検知

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // 自己申告のページにも「出勤」「退勤」の文字があるので、打刻ページでだけ検知する。
        guard let text = message.body as? String,
              webView.url?.absoluteString.contains("srwtimerec") == true else { return }
        if ["出勤", "出社"].contains(where: text.contains) {
            pendingPunch = .start
        } else if ["退勤", "退社"].contains(where: text.contains) {
            pendingPunch = .end
        } else {
            return
        }
        confirmPunchSoon()
    }

    /// 押してから3秒待つ。その間に確認ダイアログでキャンセルされたら取り消す。
    private func confirmPunchSoon() {
        Task {
            try? await Task.sleep(for: .seconds(3))
            if let kind = pendingPunch, !dialogOpen {
                pendingPunch = nil
                punched = kind
            }
        }
    }

    // MARK: 表示の大きさ

    private func applyZoom(animated: Bool) {
        let scroll = webView.scrollView
        // 打刻ページはスマホ用に作られているので、拡大しない。
        if webView.url?.absoluteString.contains("srwtimerec") == true {
            shrunk = false
            scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
            return
        }
        // 最小倍率が1未満なら、幅の広いページを縮めて表示している。
        shrunk = scroll.minimumZoomScale < 0.99
        guard shrunk else { return }
        scroll.setZoomScale(zoomed ? 1 : scroll.minimumZoomScale, animated: animated)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        retries = 0
        retrying = false
        Task {
            // 表示倍率が決まるのを少し待ってから、左上を起点に拡大する。
            try? await Task.sleep(for: .milliseconds(300))
            applyZoom(animated: false)
            let scroll = webView.scrollView
            scroll.setContentOffset(CGPoint(x: -scroll.adjustedContentInset.left, y: -scroll.adjustedContentInset.top),
                                    animated: false)
        }
        if webView.url?.host == Settings.punchURL.host {
            sessionReady = true
            if let next = afterLogin {
                afterLogin = nil
                webView.load(URLRequest(url: next))
            }
        }
        Task { await SessionCookieVault.save(from: cookieStore) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        // VPN がつながった直後は通信がまだ通らないことがあるので、2秒おきに5回まで試す。
        if retries < 5 {
            retries += 1
            retrying = true
            let url = target
            Task {
                try? await Task.sleep(for: .seconds(2))
                if url == target && retrying {
                    webView.load(URLRequest(url: afterLogin == nil ? url : Settings.mainPage))
                }
            }
        } else {
            retrying = false
            loadError = error.localizedDescription
        }
    }

    // MARK: WKUIDelegate（別ウィンドウと JavaScript のダイアログ）

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        present(message, cancellable: false) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        present(message, cancellable: true) { [weak self] ok in
            if let self, self.pendingPunch != nil {
                if ok { self.confirmPunchSoon() } else { self.pendingPunch = nil }
            }
            completionHandler(ok)
        }
    }

    private func present(_ message: String, cancellable: Bool, done: @escaping (Bool) -> Void) {
        var top = webView.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top else { done(!cancellable); return }
        dialogOpen = true
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if cancellable {
            alert.addAction(UIAlertAction(title: String(localized: "キャンセル"), style: .cancel) { [weak self] _ in
                self?.dialogOpen = false
                done(false)
            })
        }
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.dialogOpen = false
            done(true)
        })
        top.present(alert, animated: true)
    }
}

struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
