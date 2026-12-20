import SwiftUI
import WebKit

struct WebLoginView: NSViewRepresentable {
    let site: RelaySite
    let sessionKeys: WebSessionKeys
    /// 已记住的登录账号密码；非空时在登录页加载完成后自动填入并提交。
    let autoLoginCredential: RememberedLogin?
    /// 用户在登录页输入账号密码时实时回传，用于登录成功后按勾选状态保存。
    let onCredentialChange: (String, String) -> Void
    let onSession: (String) -> Void
    let onLoading: (Bool) -> Void
    let onFailure: (String) -> Void

    private static let credentialHandlerName = "relayLoginCredential"

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let controller = WKUserContentController()
        controller.add(context.coordinator, name: Self.credentialHandlerName)
        controller.addUserScript(
            WKUserScript(
                source: Coordinator.captureScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        context.coordinator.webView = webView

        if let url = site.loginURL {
            onLoading(true)
            webView.load(URLRequest(url: url))
        } else {
            onFailure("站点登录地址无效，请检查站点地址是否正确。")
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attemptAutoFill(autoLoginCredential)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: credentialHandlerName)
        nsView.stopLoading()
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: WebLoginView
        weak var webView: WKWebView?
        private var pollTask: Task<Void, Never>?
        private var finished = false
        private var pageLoaded = false
        private var autoFillStarted = false
        /// Cookie 已出现但 localStorage 用户信息尚未写入时的等待计数（Veloera 登录后先写 Cookie 再写 localStorage.user）。
        private var cookieFallbackPolls = 0

        init(_ parent: WebLoginView) {
            self.parent = parent
        }

        deinit {
            pollTask?.cancel()
        }

        func stop() {
            finished = true
            pollTask?.cancel()
            pollTask = nil
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            pageLoaded = false
            autoFillStarted = false
            parent.onLoading(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageLoaded = true
            parent.onLoading(false)
            startPolling()
            attemptAutoFill(parent.autoLoginCredential)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.onLoading(false)
            report(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.onLoading(false)
            report(error)
        }

        func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            parent.onLoading(true)
        }

        private func report(_ error: Error) {
            let nsError = error as NSError
            // 页面内重定向或取消旧导航时会返回 -999 / 102，不算失败。
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
            if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
            parent.onFailure(error.localizedDescription)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme != "https" && scheme != "http" && scheme != "about" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // 把 target=_blank 的登录/跳转放在同一个非持久化 WebView 中打开。
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        // MARK: Credential capture

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == WebLoginView.credentialHandlerName,
                  let body = message.body as? [String: Any],
                  let username = body["username"] as? String,
                  let password = body["password"] as? String else { return }
            let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !password.isEmpty else { return }
            parent.onCredentialChange(trimmed, password)
        }

        // MARK: Auto fill

        func attemptAutoFill(_ credential: RememberedLogin?) {
            guard !finished, !autoFillStarted, pageLoaded,
                  let credential,
                  !credential.username.isEmpty, !credential.password.isEmpty,
                  let webView, let url = webView.url, isSameSite(url) else { return }
            guard let data = try? JSONEncoder().encode(credential),
                  let json = String(data: data, encoding: .utf8) else { return }
            autoFillStarted = true
            webView.evaluateJavaScript(Self.autoFillScript(credentialJSON: json), completionHandler: nil)
        }

        private func isSameSite(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased() else { return false }
            let siteHost = parent.site.host.lowercased()
            guard !siteHost.isEmpty else { return false }
            return host == siteHost || host.hasSuffix("." + siteHost)
        }

        // MARK: Session polling

        private func startPolling() {
            guard !finished else { return }
            pollTask?.cancel()
            cookieFallbackPolls = 0
            pollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, !self.finished, let webView = self.webView else { return }
                    let token: String?
                    let sessionKeys = self.parent.sessionKeys
                    if let cookieName = sessionKeys.cookieName, !cookieName.isEmpty {
                        // 会话 Cookie 家族（New API / Veloera / One API 系）：登录态在 HttpOnly Cookie 里。
                        let cookie = await Self.readCookie(named: cookieName, from: webView, siteHost: self.parent.site.host)
                        if let cookie {
                            if let userKey = sessionKeys.localUserKey, !userKey.isEmpty {
                                // Veloera 等面板还要求携带用户 ID 头，登录成功后前端会把用户信息写进 localStorage。
                                let user = await Self.readLocalUser(from: webView, key: userKey)
                                if user.userId != nil || self.cookieFallbackPolls >= 4 {
                                    let credential = SessionCookieCredential(cookie: cookie, userId: user.userId, username: user.username)
                                    token = credential.encodedString
                                } else {
                                    // 给前端脚本一点时间写入 localStorage.user，再读取一次。
                                    self.cookieFallbackPolls += 1
                                    try? await Task.sleep(nanoseconds: 600_000_000)
                                    continue
                                }
                            } else {
                                token = cookie
                            }
                        } else {
                            token = nil
                        }
                    } else {
                        token = await Self.readRefreshToken(from: webView, key: sessionKeys.refreshToken)
                    }
                    if let token {
                        guard !self.finished else { return }
                        self.finished = true
                        self.parent.onSession(token)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
        }

        /// 从 WKWebView 的 Cookie 存储中读取指定名称的 Cookie（HttpOnly 也可读取）。
        private static func readCookie(named name: String, from webView: WKWebView, siteHost: String) async -> String? {
            let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                    continuation.resume(returning: cookies)
                }
            }
            let host = siteHost.lowercased()
            let candidates = cookies.filter { cookie in
                guard cookie.name == name else { return false }
                let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { return false }
                let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                if domain.isEmpty || host.isEmpty { return true }
                return host == domain || host.hasSuffix("." + domain) || domain.hasSuffix("." + host)
            }
            // 优先路径更贴近接口的 Cookie（new_api_refresh 的 Path=/api/user）。
            let preferred = candidates.first { $0.path.hasPrefix("/api") } ?? candidates.first
            return preferred?.value
        }

        private static func readRefreshToken(from webView: WKWebView, key: String) async -> String? {
            let escapedKey = key.replacingOccurrences(of: "'", with: "\\'")
            let script = "window.localStorage.getItem('\(escapedKey)')"
            return await withCheckedContinuation { continuation in
                webView.evaluateJavaScript(script) { result, _ in
                    if let token = result as? String, !token.isEmpty {
                        continuation.resume(returning: token)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }

        /// 读取 localStorage 中由前端保存的当前用户 JSON，只取用户 ID 与用户名用于请求头。
        private static func readLocalUser(from webView: WKWebView, key: String) async -> (userId: Int?, username: String?) {
            let escapedKey = key.replacingOccurrences(of: "'", with: "\\'")
            let script = "window.localStorage.getItem('\(escapedKey)')"
            return await withCheckedContinuation { continuation in
                webView.evaluateJavaScript(script) { result, _ in
                    guard let raw = result as? String,
                          let data = raw.data(using: .utf8),
                          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continuation.resume(returning: (nil, nil))
                        return
                    }
                    var userId: Int?
                    if let id = object["id"] as? Int {
                        userId = id
                    } else if let number = object["id"] as? NSNumber {
                        userId = number.intValue
                    } else if let text = object["id"] as? String {
                        userId = Int(text)
                    }
                    let username = (object["username"] as? String) ?? (object["display_name"] as? String)
                    continuation.resume(returning: (userId, username))
                }
            }
        }

        // MARK: Injected JavaScript

        /// 在页面脚本运行前安装监听：只要账号与密码输入框都有值，就把最新值回传给原生侧。
        /// 不主动读取或上传到外部，仅用于登录成功后按用户勾选保存到本机凭证库。
        static let captureScript = """
        (function() {
          if (window.__relayCredentialWatcherInstalled) return;
          window.__relayCredentialWatcherInstalled = true;
          var last = '';

          function isVisible(el) {
            if (!el) return false;
            var style = window.getComputedStyle(el);
            if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
            return el.getClientRects().length > 0;
          }

          function findUsername(pwd) {
            var scope = pwd.form || document;
            var selectors = [
              '#email',
              'input[autocomplete="email"]',
              'input[autocomplete="username"]',
              'input[type="email"]',
              'input[name*="email" i]',
              'input[name*="user" i]',
              'input[id*="email" i]',
              'input[id*="user" i]',
              'input[type="text"]',
              'input:not([type])'
            ];
            for (var s = 0; s < selectors.length; s++) {
              var list = scope.querySelectorAll(selectors[s]);
              for (var i = 0; i < list.length; i++) {
                var el = list[i];
                if (el !== pwd && el.type !== 'hidden' && !el.disabled && isVisible(el)) return el;
              }
            }
            return null;
          }

          function report() {
            var pwds = document.querySelectorAll('input[type="password"]');
            var pwd = null;
            for (var i = 0; i < pwds.length; i++) {
              if (isVisible(pwds[i])) { pwd = pwds[i]; break; }
            }
            if (!pwd) return;
            var user = findUsername(pwd);
            if (!user) return;
            var u = (user.value || '').trim();
            var p = pwd.value || '';
            if (!u || !p) return;
            var key = u + '|' + p;
            if (key === last) return;
            last = key;
            try {
              window.webkit.messageHandlers.relayLoginCredential.postMessage({ username: u, password: p });
            } catch (e) {}
          }

          document.addEventListener('input', report, true);
          document.addEventListener('change', report, true);
          document.addEventListener('click', report, true);
          document.addEventListener('submit', report, true);
          setInterval(report, 700);
        })();
        """

        /// 自动填入账号密码并触发页面框架（React/Vue）能识别的 input/change 事件；
        /// 若提交按钮因验证码暂时 disabled，则等待其可用后再点击提交。
        static func autoFillScript(credentialJSON: String) -> String {
            """
            (function(payload) {
              if (window.__relayAutoLoginStarted) return 'already';
              window.__relayAutoLoginStarted = true;

              function isVisible(el) {
                if (!el || el.disabled || el.readOnly) return false;
                var style = window.getComputedStyle(el);
                if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
                return el.getClientRects().length > 0;
              }

              function findPassword() {
                var nodes = document.querySelectorAll('input[type="password"]');
                for (var i = 0; i < nodes.length; i++) {
                  if (isVisible(nodes[i])) return nodes[i];
                }
                return null;
              }

              function findUsername(pwd) {
                var scope = pwd.form || document;
                var selectors = [
                  '#email',
                  'input[autocomplete="email"]',
                  'input[autocomplete="username"]',
                  'input[type="email"]',
                  'input[name*="email" i]',
                  'input[name*="user" i]',
                  'input[id*="email" i]',
                  'input[id*="user" i]',
                  'input[type="text"]',
                  'input:not([type])'
                ];
                for (var s = 0; s < selectors.length; s++) {
                  var list = scope.querySelectorAll(selectors[s]);
                  for (var i = 0; i < list.length; i++) {
                    var el = list[i];
                    if (el !== pwd && el.type !== 'hidden' && !el.disabled && !el.readOnly && isVisible(el)) return el;
                  }
                }
                return null;
              }

              function setValue(el, value) {
                var proto = Object.getPrototypeOf(el);
                var desc = Object.getOwnPropertyDescriptor(proto, 'value');
                if (desc && desc.set) {
                  desc.set.call(el, value);
                } else {
                  el.value = value;
                }
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
              }

              function isDisplayed(el) {
                if (!el) return false;
                var style = window.getComputedStyle(el);
                if (!style || style.display === 'none' || style.visibility === 'hidden') return false;
                return el.getClientRects().length > 0;
              }

              function findSubmit(pwd) {
                var scope = pwd.form || document;
                var buttons = scope.querySelectorAll('button, input[type="submit"]');
                var textMatch = null;
                for (var i = 0; i < buttons.length; i++) {
                  var b = buttons[i];
                  if (!isDisplayed(b)) continue;
                  var t = (b.type || '').toLowerCase();
                  if (t === 'submit') return b;
                  var label = (b.innerText || b.value || '').trim();
                  if (/登录|登入|登陆|sign in|log in|login/i.test(label)) textMatch = b;
                }
                return textMatch;
              }

              var fillTries = 0;
              var fillTimer = setInterval(function() {
                fillTries++;
                var pwd = findPassword();
                var user = pwd ? findUsername(pwd) : null;
                if (!pwd || !user) {
                  if (fillTries > 80) clearInterval(fillTimer);
                  return;
                }
                clearInterval(fillTimer);
                setValue(user, payload.username);
                setValue(pwd, payload.password);

                var submitTries = 0;
                var submitTimer = setInterval(function() {
                  submitTries++;
                  var btn = findSubmit(pwd);
                  if (btn) {
                    if (!btn.disabled && btn.getAttribute('aria-disabled') !== 'true') {
                      clearInterval(submitTimer);
                      btn.click();
                    } else if (submitTries > 240) {
                      // 验证码超过约 84 秒仍未完成：保留已填入的账号密码，让用户手动完成验证并提交。
                      clearInterval(submitTimer);
                    }
                    return;
                  }
                  if (submitTries > 20) {
                    clearInterval(submitTimer);
                    if (pwd.form && pwd.form.requestSubmit) pwd.form.requestSubmit();
                  }
                }, 350);
              }, 250);

              return 'started';
            })(\(credentialJSON));
            """
        }
    }
}
