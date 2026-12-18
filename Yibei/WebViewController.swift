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
    private var pendingDue: (due: Int, total: Int)?

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.984, green: 0.965, blue: 0.910, alpha: 1) // #FBF6E8 圆章波普奶油纸底

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(LocalSchemeHandler(), forURLScheme: "yibei")
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        // 注入：把网页的“导出备份”（showSaveFilePicker + Blob）桥接到原生分享/“存储到文件”
        // WKWebView 不支持网页里的 <a download> 下载 blob，原来点了只弹提示、不会保存文件。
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

        // 1.39：状态栏提醒——申请系统通知权限；网页把今日未完成数量发给原生后，
        // 由系统通知中心弹顶部横幅并同步 App 角标。
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .badge, .sound]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if granted, let pending = self.pendingDue {
                    self.scheduleDueNotification(due: pending.due, total: pending.total)
                }
            }
        }

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = view.backgroundColor
        webView.scrollView.backgroundColor = view.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        // 不允许缩放（页面自身也禁了，双保险）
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
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSave")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiNotify")
    }

    private func loadLocal() {
        guard let url = URL(string: "yibei://app/index.html") else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 本地通知 / 角标（1.39 起）

    private func handleNotify(_ body: [String: Any]) {
        let due = (body["due"] as? NSNumber)?.intValue ?? 0
        let total = (body["total"] as? NSNumber)?.intValue ?? 0
        pendingDue = (due, total)
        scheduleDueNotification(due: due, total: total)
    }

    private func scheduleDueNotification(due: Int, total: Int) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral
            guard allowed else { return }
            DispatchQueue.main.async {
                guard self != nil else { return }
                UIApplication.shared.applicationIconBadgeNumber = max(0, due)
                let content = UNMutableNotificationContent()
                if due > 0 {
                    content.title = "医背 · 今日复习提醒"
                    content.body = "今天还有 \(due) 个知识点尚未完成抽背"
                } else {
                    content.title = "医背 · 今日进度"
                    content.body = "今天的抽背已全部完成，做得很棒"
                }
                content.sound = nil
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
                let req = UNNotificationRequest(identifier: "yibei-due", content: content, trigger: trigger)
                center.add(req, withCompletionHandler: nil)
            }
        }
    }

    // 前台也展示系统通知横幅（“手机状态栏推送提示”），而不是被系统吞掉
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    // MARK: - 导出备份：接收网页传来的 dataURL，写临时文件后弹出系统分享/“存储到文件”

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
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
