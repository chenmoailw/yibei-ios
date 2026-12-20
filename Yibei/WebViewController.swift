
import UIKit
import WebKit
import UserNotifications

/// 弱引用代理，避免 userContentController 强引用 WebViewController 形成循环引用
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler, UNUserNotificationCenterDelegate {

    private var webView: WKWebView!
    private var saveHandler: WeakScriptMessageHandler?
    private var splashHidesStatusBar = true
    private var splashFallbackWorkItem: DispatchWorkItem?
    private var notifyEnabled = true
    private var notifyTime = "20:00"
    private var notifyDue = 0
    private var notifyTotal = 0

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }
    override var prefersStatusBarHidden: Bool { splashHidesStatusBar }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 1.45：与夜航开机图同色，避免 LaunchScreen → WebView 之间闪白/闪奶油底
        let nightBg = UIColor(red: 0.047, green: 0.114, blue: 0.102, alpha: 1) // #0c1d1a
        view.backgroundColor = nightBg
        loadStoredNotificationConfig()

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(LocalSchemeHandler(), forURLScheme: "yibei")
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        // 注入：把网页的“导出备份”（showSaveFilePicker + Blob）桥接到原生分享/“存储到文件”
        let bridgeJS = """
        (function(){
          if (!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.yibeiSave)) return;
          window.showSaveFilePicker = function(options){
            options = options || {};
            var name = options.suggestedName || '备份.json';
            var pending = null;
            return Promise.resolve({
              createWritable: function(){
                return Promise.resolve({
                  write: function(blob){
                    return new Promise(function(resolve, reject){
                      var reader = new FileReader();
                      reader.onload = function(){ pending = reader.result; resolve(); };
                      reader.onerror = function(){ reject(reader.error || new Error('read failed')); };
                      reader.readAsDataURL(blob);
                    });
                  },
                  close: function(){
                    return new Promise(function(resolve, reject){
                      window.__yibeiSaveResolve = function(ok){
                        if (ok) { resolve(); }
                        else { var e = new Error('cancelled'); e.name = 'AbortError'; reject(e); }
                      };
                      window.webkit.messageHandlers.yibeiSave.postMessage({ name: name, dataUrl: pending });
                    });
                  },
                  abort: function(){ return Promise.resolve(); }
                });
              }
            });
          };
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let handler = WeakScriptMessageHandler(self)
        saveHandler = handler
        config.userContentController.add(handler, name: "yibeiSave")
        config.userContentController.add(handler, name: "yibeiNotify")
        config.userContentController.add(handler, name: "yibeiSplash")

        // 1.45：系统定时通知——权限在设置开启/首次收到 enabled payload 时申请；
        // 网页把 {enabled,time,due,total} 发来后按每日固定时间重排。
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        applyNotificationConfig(requestAuthIfNeeded: false)

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = nightBg
        webView.scrollView.backgroundColor = nightBg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        // 1.40：禁止滑动网页/编辑区收起键盘，只能点键盘自带的收起键
        webView.scrollView.keyboardDismissMode = .none
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        loadLocal()

        // 启动后静默检查线上新版网页：PWA 更新了，这里下一次启动自动生效，不用重新安装 App
        WebContent.refreshIfNeeded { [weak self] changed in
            guard changed, let self = self else { return }
            self.loadLocal()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(appDidEnterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillEnterForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)

        // 网页若因旧缓存/脚本异常没发 yibeiSplash(false)，4 秒后兜底恢复状态栏
        let fallback = DispatchWorkItem { [weak self] in self?.handleSplashVisible(false) }
        splashFallbackWorkItem = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: fallback)
    }

    deinit {
        splashFallbackWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSave")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiNotify")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSplash")
    }

    private func loadLocal() {
        guard let url = URL(string: "yibei://app/index.html") else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 冷启动开机图：隐藏/恢复状态栏

    private func handleSplashVisible(_ visible: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if visible {
                self.splashHidesStatusBar = true
                self.setNeedsStatusBarAppearanceUpdate()
                return
            }
            self.splashFallbackWorkItem?.cancel()
            self.splashFallbackWorkItem = nil
            guard self.splashHidesStatusBar else { return }
            self.splashHidesStatusBar = false
            UIView.animate(withDuration: 0.22) {
                self.setNeedsStatusBarAppearanceUpdate()
            }
        }
    }

    // MARK: - 系统定时通知 / 角标（1.45）

    private func normalizedTime(_ raw: String) -> String {
        let parts = raw.split(separator: ":")
        let h = min(23, max(0, parts.first.flatMap { Int($0) } ?? 20))
        let m = min(59, max(0, parts.count > 1 ? (Int(parts[1]) ?? 0) : 0))
        return String(format: "%02d:%02d", h, m)
    }

    private func loadStoredNotificationConfig() {
        let d = UserDefaults.standard
        if d.object(forKey: "yibei.notify.enabled") != nil {
            notifyEnabled = d.bool(forKey: "yibei.notify.enabled")
        } else {
            notifyEnabled = true
        }
        if let t = d.string(forKey: "yibei.notify.time"), !t.isEmpty {
            notifyTime = normalizedTime(t)
        } else {
            notifyTime = "20:00"
        }
        notifyDue = max(0, d.integer(forKey: "yibei.notify.due"))
        notifyTotal = max(0, d.integer(forKey: "yibei.notify.total"))
    }

    private func saveStoredNotificationConfig() {
        let d = UserDefaults.standard
        d.set(notifyEnabled, forKey: "yibei.notify.enabled")
        d.set(normalizedTime(notifyTime), forKey: "yibei.notify.time")
        d.set(notifyDue, forKey: "yibei.notify.due")
        d.set(notifyTotal, forKey: "yibei.notify.total")
    }

    private func handleNotify(_ body: [String: Any]) {
        let enabled = (body["enabled"] as? Bool) ?? true
        let rawTime = (body["time"] as? String) ?? "20:00"
        let due = max(0, (body["due"] as? NSNumber)?.intValue ?? 0)
        let total = max(0, (body["total"] as? NSNumber)?.intValue ?? 0)
        notifyEnabled = enabled
        notifyTime = normalizedTime(rawTime)
        notifyDue = due
        notifyTotal = total
        saveStoredNotificationConfig()
        applyNotificationConfig(requestAuthIfNeeded: true)
    }

    private func applyNotificationConfig(requestAuthIfNeeded: Bool) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["yibei-due", "yibei-review-daily"])
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            UIApplication.shared.applicationIconBadgeNumber = self.notifyEnabled ? self.notifyDue : 0
        }
        guard notifyEnabled else { return }
        let due = notifyDue
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            let allowed = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral
            if allowed {
                if due > 0 { self.scheduleDailyNotification(due: due, time: self.notifyTime) }
                return
            }
            if settings.authorizationStatus == .notDetermined && requestAuthIfNeeded {
                center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    guard granted, self.notifyEnabled, self.notifyDue > 0 else { return }
                    self.scheduleDailyNotification(due: self.notifyDue, time: self.notifyTime)
                }
            }
        }
    }

    private func scheduleDailyNotification(due: Int, time: String) {
        guard notifyEnabled, due > 0 else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["yibei-due", "yibei-review-daily"])
        let parts = normalizedTime(time).split(separator: ":")
        let hour = min(23, max(0, parts.first.flatMap { Int($0) } ?? 20))
        let minute = min(59, max(0, parts.count > 1 ? (Int(parts[1]) ?? 0) : 0))
        let content = UNMutableNotificationContent()
        content.title = "医背"
        content.body = "今日尚未复习，还有\(due)个知识点等着你"
        content.sound = .default
        content.badge = NSNumber(value: due)
        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let req = UNNotificationRequest(identifier: "yibei-review-daily", content: content, trigger: trigger)
        center.add(req, withCompletionHandler: nil)
    }

    @objc private func appDidEnterBackground() {
        // 进入后台前同步一次到期数量，原生壳据此重排下一次系统通知
        webView?.evaluateJavaScript("window.__yb140 && window.__yb140.notifyDue && window.__yb140.notifyDue();",
                                    completionHandler: nil)
    }

    @objc private func appWillEnterForeground() {
        webView?.evaluateJavaScript("window.__yb140 && window.__yb140.notifyDue && window.__yb140.notifyDue();",
                                    completionHandler: nil)
    }

    // 前台也展示系统通知横幅，而不是被系统吞掉
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    // MARK: - 导出备份：接收网页传来的 dataURL，写临时文件后弹出系统分享/“存储到文件”

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "yibeiSplash" {
            let body = message.body as? [String: Any]
            let visible = (body?["visible"] as? Bool) ?? false
            handleSplashVisible(visible)
            return
        }
        if message.name == "yibeiNotify" {
            if let body = message.body as? [String: Any] { handleNotify(body) }
            return
        }
        guard message.name == "yibeiSave",
              let body = message.body as? [String: Any],
              let dataUrl = body["dataUrl"] as? String,
              let range = dataUrl.range(of: "base64,"),
              let data = Data(base64Encoded: String(dataUrl[range.upperBound...])) else {
            callSaveDone(false)
            return
        }
        let rawName = (body["name"] as? String) ?? "医背备份.json"
        let safeName = rawName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(safeName.isEmpty ? "医背备份.json" : safeName)
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            callSaveDone(false)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let av = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            av.completionWithItemsHandler = { [weak self] _, completed, _, _ in
                self?.callSaveDone(completed)
            }
            self.present(av, animated: true)
        }
    }

    private func callSaveDone(_ ok: Bool) {
        DispatchQueue.main.async { [weak self] in
            let js = "window.__yibeiSaveResolve && window.__yibeiSaveResolve(\(ok ? "true" : "false"))"
            self?.webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    // 固定只在本应用内加载；外部链接交给系统浏览器
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "yibei" {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }
}
