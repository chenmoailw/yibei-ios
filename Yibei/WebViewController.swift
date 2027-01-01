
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

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UNUserNotificationCenterDelegate {

    private var webView: WKWebView!
    private var saveHandler: WeakScriptMessageHandler?
    private let storageBridge154 = StorageBridge154()
    private let backupBridge154 = BackupBridge154()
    private var cameraBridge154: CameraBridge154?
    private var audioBridge154: AudioBridge154?
    private var speechBridge154: SpeechBridge154?
    private var splashHidesStatusBar = true
    private var splashFallbackWorkItem: DispatchWorkItem?
    private var notifyEnabled = true
    private var notifyTime = "20:00"
    private var notifyDue = 0
    private var notifyTotal = 0
    private var notifySchedule: [[String: Any]] = []
    private var todoItems: [[String: Any]] = []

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
          window.__ybNativeShell = { ver: "1.58", build: 212, bridges: ["yibeiSave","yibeiStorage","yibeiDataBackup","yibeiNotify","yibeiNotifyTest","yibeiLiveActivity","yibeiTodoNotify","yibeiOpenSettings","yibeiCamera","yibeiAudio","yibeiSpeech"] };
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
        config.userContentController.add(handler, name: "yibeiNotifyTest")
        config.userContentController.add(handler, name: "yibeiLiveActivity")
        config.userContentController.add(handler, name: "yibeiTodoNotify")
        config.userContentController.add(handler, name: "yibeiOpenSettings")
        config.userContentController.add(handler, name: "yibeiSplash")

        // 1.54：原生文件存储（含 WithReply 存储桥与备份桥）、原生拍照、录音与语音识别
        config.userContentController.addScriptMessageHandler(storageBridge154, contentWorld: .page, name: "yibeiStorage")
        config.userContentController.add(backupBridge154, name: "yibeiDataBackup")
        let camBridge = CameraBridge154(presenter: self)
        let audBridge = AudioBridge154()
        let spBridge = SpeechBridge154()
        cameraBridge154 = camBridge
        audioBridge154 = audBridge
        speechBridge154 = spBridge
        config.userContentController.add(camBridge, name: "yibeiCamera")
        config.userContentController.add(audBridge, name: "yibeiAudio")
        config.userContentController.add(spBridge, name: "yibeiSpeech")
        backupBridge154.snapshotWebKitDataAfterVersionChangeIfNeeded()

        // 1.49：系统本地通知——权限在设置开启/用户点「允许通知」时申请；
        // 网页把未来 30 天逐日安排（含 due=0 保底提醒）{schedule:[{date,due}]} 发来后按每日时间一次性排期。
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        webView = WKWebView(frame: .zero, configuration: config)
        camBridge.webView = webView
        audBridge.webView = webView
        spBridge.webView = webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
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

        LiveActivityController.shared.onStateChange = { [weak self] dict in
            self?.sendLiveStateToWeb(dict)
        }
        loadLocal()
        // 1.51：WebView 已创建后再同步通知配置；didFinish 时还会再重发一次，避免初始化回调发到 nil webView
        applyNotificationConfig(requestAuthIfNeeded: false)
        LiveActivityController.shared.restoreIfNeeded()

        // 启动后静默检查线上新版网页并写入本地缓存：不在用户使用中打断重载，下一次冷启动自动生效
        WebContent.refreshIfNeeded { changed in
            if changed { print("[医背] 新版网页已缓存，下次启动生效") }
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

    // 1.55：WebContent 进程异常终止或被系统回收时自动恢复重载，避免白屏假死
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        print("[医背] WebContent 进程终止，自动重载恢复")
        loadLocal()
    }

    deinit {
        splashFallbackWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
        LiveActivityController.shared.onStateChange = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSave")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiNotify")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiNotifyTest")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiLiveActivity")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiTodoNotify")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiOpenSettings")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSplash")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiStorage", contentWorld: .page)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiDataBackup")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiCamera")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiAudio")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "yibeiSpeech")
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
        var loaded: [[String: Any]] = []
        if let raw = d.array(forKey: "yibei.notify.schedule") as? [[String: Any]] {
            for item in raw {
                guard let date = item["date"] as? String, !date.isEmpty else { continue }
                let count = max(0, (item["due"] as? NSNumber)?.intValue ?? 0)
                /* 1.51：保留 due=0 的每日保底提醒 */
                loaded.append(["date": date, "due": count])
            }
        }
        notifySchedule = loaded
    }

    private func saveStoredNotificationConfig() {
        let d = UserDefaults.standard
        d.set(notifyEnabled, forKey: "yibei.notify.enabled")
        d.set(normalizedTime(notifyTime), forKey: "yibei.notify.time")
        d.set(notifyDue, forKey: "yibei.notify.due")
        d.set(notifyTotal, forKey: "yibei.notify.total")
        d.set(notifySchedule, forKey: "yibei.notify.schedule")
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
        var parsed: [[String: Any]] = []
        if let raw = body["schedule"] as? [[String: Any]] {
            for item in raw {
                guard let date = item["date"] as? String, !date.isEmpty else { continue }
                let count = max(0, (item["due"] as? NSNumber)?.intValue ?? 0)
                /* 1.51：保留 due=0 的每日保底提醒 */
                parsed.append(["date": date, "due": count])
            }
        }
        notifySchedule = parsed
        saveStoredNotificationConfig()
        let needsAuth = (body["requestAuth"] as? Bool) ?? false
        applyNotificationConfig(requestAuthIfNeeded: needsAuth)
    }

    private func authStatusText(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized, .provisional, .ephemeral:
            return "authorized"
        case .denied:
            return "denied"
        case .notDetermined:
            return "notDetermined"
        @unknown default:
            return "unknown"
        }
    }

    private func isAllowed(_ status: UNAuthorizationStatus) -> Bool {
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    private func sendNotificationStatusToWeb(status: String, pending: Int) {
        let time = normalizedTime(notifyTime)
        let js = "window.__yb149ApplyNotifyStatus && window.__yb149ApplyNotifyStatus({status:'\(status)',pending:\(pending),time:'\(time)'});"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func replaceReviewNotifications(_ center: UNUserNotificationCenter, completion: @escaping (Int) -> Void) {
        center.getPendingNotificationRequests { [weak self] existing in
            guard let self = self else { return }
            // 注意：这里只清理旧的复习排期，绝不能删除 yibei-test-*；
            // 测试通知发出成功后网页会在 400ms 后重排复习通知，若一并删除会把 5 秒测试通知提前取消。
            let old = existing.map { $0.identifier }.filter {
                $0.hasPrefix("yibei-review-") || $0 == "yibei-due" || $0 == "yibei-review-daily"
            }
            if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
            guard self.notifyEnabled else {
                DispatchQueue.main.async { completion(0) }
                return
            }
            let parts = self.normalizedTime(self.notifyTime).split(separator: ":")
            let hour = min(23, max(0, parts.first.flatMap { Int($0) } ?? 20))
            let minute = min(59, max(0, parts.count > 1 ? (Int(parts[1]) ?? 0) : 0))
            let cal = Calendar.current
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = cal.timeZone
            let now = Date()
            let group = DispatchGroup()
            for item in self.notifySchedule {
                guard let ds = item["date"] as? String, let dayDate = df.date(from: ds) else { continue }
                let due = max(0, (item["due"] as? NSNumber)?.intValue ?? 0)
                var comps = cal.dateComponents([.year, .month, .day], from: dayDate)
                comps.hour = hour
                comps.minute = minute
                comps.second = 0
                guard let fire = cal.date(from: comps), fire > now else { continue }
                let content = UNMutableNotificationContent()
                content.title = "医背 · 复习提醒"
                if due > 0 {
                    content.body = "今天有\(due)个知识点到期，记得打开医背抽背。"
                    content.badge = NSNumber(value: due)
                } else {
                    /* 1.51：每日保底提醒，避免当天无到期就整天没有通知 */
                    content.body = "今天暂无到期知识点，可以提前复习或整理笔记。"
                }
                content.sound = .default
                content.userInfo = ["date": ds]
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let req = UNNotificationRequest(identifier: "yibei-review-\(ds)", content: content, trigger: trigger)
                group.enter()
                center.add(req) { _ in group.leave() }
            }
            group.notify(queue: .main) {
                center.getPendingNotificationRequests { reqs in
                    let pending = reqs.filter { $0.identifier.hasPrefix("yibei-review-") }.count
                    completion(pending)
                }
            }
        }
    }

    private func applyNotificationConfig(requestAuthIfNeeded: Bool) {
        let center = UNUserNotificationCenter.current()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            UIApplication.shared.applicationIconBadgeNumber = self.notifyEnabled ? self.notifyDue : 0
        }
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            let status = self.authStatusText(settings.authorizationStatus)
            if !self.notifyEnabled {
                self.replaceReviewNotifications(center) { _ in
                    self.sendNotificationStatusToWeb(status: status, pending: 0)
                }
                return
            }
            if self.isAllowed(settings.authorizationStatus) {
                self.replaceReviewNotifications(center) { pending in
                    self.sendNotificationStatusToWeb(status: status, pending: pending)
                }
                return
            }
            if settings.authorizationStatus == .notDetermined && requestAuthIfNeeded {
                center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    center.getNotificationSettings { s2 in
                        let st2 = self.authStatusText(s2.authorizationStatus)
                        if granted && self.notifyEnabled {
                            self.replaceReviewNotifications(center) { pending in
                                self.sendNotificationStatusToWeb(status: st2, pending: pending)
                            }
                        } else {
                            self.sendNotificationStatusToWeb(status: st2, pending: 0)
                        }
                    }
                }
                return
            }
            // 未授权：清掉陈旧排期并回传状态，网页显示“允许通知 / 去 iPhone 设置开启”
            self.replaceReviewNotifications(center) { _ in
                self.sendNotificationStatusToWeb(status: status, pending: 0)
            }
        }
    }

    // MARK: - 待办事项提醒（1.49：一次性本地通知）

    private func handleTodoNotify(_ body: [String: Any]) {
        let items = (body["items"] as? [[String: Any]]) ?? []
        let due = (body["due"] as? [[String: Any]]) ?? []
        let liveOnly = (body["liveOnly"] as? Bool) ?? false
        if !liveOnly {
            todoItems = items
            applyTodoNotifications(requestAuthIfNeeded: true)
        }
        /* 1.53：灵动岛只显示「未完成且设了提醒」的待办 = items + due；
           没有这类待办时不启动/立即结束实时活动，全部完成后同步关闭 */
        LiveActivityController.shared.syncTodos(items: items, due: due)
    }

    private func syncTodoStateToNative() {
        webView?.evaluateJavaScript("window.__v149RescheduleTodo && window.__v149RescheduleTodo();", completionHandler: nil)
    }

    private func applyTodoNotifications(requestAuthIfNeeded: Bool) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            if self.isAllowed(settings.authorizationStatus) {
                self.replaceTodoNotifications(center)
                return
            }
            if settings.authorizationStatus == .notDetermined && requestAuthIfNeeded {
                center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    if granted { self.replaceTodoNotifications(center) }
                }
            }
        }
    }

    private func replaceTodoNotifications(_ center: UNUserNotificationCenter) {
        let items = todoItems
        center.getPendingNotificationRequests { existing in
            let old = existing.map { $0.identifier }.filter { $0.hasPrefix("yibei-todo-") }
            if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
            let now = Date()
            for item in items {
                guard let id = item["id"] as? String, !id.isEmpty else { continue }
                let atMs = (item["at"] as? NSNumber)?.doubleValue ?? 0
                if atMs <= 0 { continue }
                let fire = Date(timeIntervalSince1970: atMs / 1000.0)
                let delay = fire.timeIntervalSince(now)
                if delay <= 1 { continue }
                let text = (item["text"] as? String) ?? "待办事项即将到期"
                let content = UNMutableNotificationContent()
                content.title = "医背 · 待办提醒"
                content.body = text
                content.sound = .default
                content.userInfo = ["todoId": id]
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
                let req = UNNotificationRequest(identifier: "yibei-todo-\(id)", content: content, trigger: trigger)
                center.add(req, withCompletionHandler: nil)
            }
        }
    }

    @objc private func appDidEnterBackground() {
        // 进入后台前同步一次到期数量与排期，原生壳据此重排系统通知
        webView?.evaluateJavaScript("window.__ybV149 && window.__ybV149.sendNotify ? window.__ybV149.sendNotify() : (window.__yb140 && window.__yb140.notifyDue && window.__yb140.notifyDue());",
                                    completionHandler: nil)
        syncTodoStateToNative()
    }

    @objc private func appWillEnterForeground() {
        webView?.evaluateJavaScript("window.__ybV149 && window.__ybV149.sendNotify ? window.__ybV149.sendNotify() : (window.__yb140 && window.__yb140.notifyDue && window.__yb140.notifyDue()); try { window.__v154SyncLive154 && window.__v154SyncLive154(); } catch (e) {} try { window.__ybStorage154 && window.__ybStorage154.flushNow && window.__ybStorage154.flushNow(); } catch (e) {}",
                                    completionHandler: nil)
        syncTodoStateToNative()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.applyNotificationConfig(requestAuthIfNeeded: false)
        }
        LiveActivityController.shared.syncIfStored { [weak self] dict in
            self?.sendLiveStateToWeb(dict)
        }
    }

    // MARK: - 1.51 WebView 加载完成：重发通知排期与状态（修复首次授权后不回传）

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("window.__ybV149 && window.__ybV149.sendNotify ? window.__ybV149.sendNotify() : (window.__yb140 && window.__yb140.notifyDue && window.__yb140.notifyDue());",
                                   completionHandler: nil)
        syncTodoStateToNative()
        LiveActivityController.shared.restoreIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.applyNotificationConfig(requestAuthIfNeeded: false)
            LiveActivityController.shared.syncIfStored { [weak self] dict in
                self?.sendLiveStateToWeb(dict)
            }
        }
    }

    // MARK: - 1.51 测试通知 / 灵动岛桥接

    private func handleNotifyTest(_ body: [String: Any]?) {
        let raw = (body?["seconds"] as? NSNumber)?.doubleValue ?? 5
        let seconds = max(1.0, min(60.0, raw))
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            if self.isAllowed(settings.authorizationStatus) {
                self.scheduleTestNotification(center, seconds: seconds)
                return
            }
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                    if granted {
                        self.scheduleTestNotification(center, seconds: seconds)
                    } else {
                        self.sendNotifyTestResult(ok: false, message: "通知权限未允许，请到 iPhone 设置中开启后再测试。")
                    }
                }
                return
            }
            self.sendNotifyTestResult(ok: false, message: "系统通知已被关闭，请到 iPhone 设置 → 医背 → 通知中开启。")
        }
    }

    private func scheduleTestNotification(_ center: UNUserNotificationCenter, seconds: Double) {
        center.getPendingNotificationRequests { existing in
            let old = existing.map { $0.identifier }.filter { $0.hasPrefix("yibei-test-") }
            if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
            let content = UNMutableNotificationContent()
            content.title = "医背 · 测试通知"
            content.body = "系统通知已就绪：到点会提醒今日复习。"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
            let ident = "yibei-test-\(Int(Date().timeIntervalSince1970))"
            let req = UNNotificationRequest(identifier: ident, content: content, trigger: trigger)
            center.add(req) { [weak self] error in
                if let error = error {
                    self?.sendNotifyTestResult(ok: false, message: "测试通知添加失败：" + error.localizedDescription)
                } else {
                    self?.sendNotifyTestResult(ok: true, message: "")
                }
            }
        }
    }

    private func sendNotifyTestResult(ok: Bool, message: String) {
        let payload: [String: Any] = ["ok": ok, "message": message]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            let js = "window.__yb151TestNotifyResult && window.__yb151TestNotifyResult(\(json))"
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func sendLiveStateToWeb(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            let js = "window.__yb151ApplyLiveState && window.__yb151ApplyLiveState(\(json))"
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func openNotificationSettings() {
        DispatchQueue.main.async {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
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
        if message.name == "yibeiOpenSettings" {
            openNotificationSettings()
            return
        }
        if message.name == "yibeiTodoNotify" {
            if let body = message.body as? [String: Any] { handleTodoNotify(body) }
            return
        }
        if message.name == "yibeiNotify" {
            if let body = message.body as? [String: Any] { handleNotify(body) }
            return
        }
        if message.name == "yibeiNotifyTest" {
            handleNotifyTest(message.body as? [String: Any])
            return
        }
        if message.name == "yibeiLiveActivity" {
            let body = message.body as? [String: Any]
            let enabled = (body?["enabled"] as? Bool) ?? false
            LiveActivityController.shared.handle(enabled: enabled) { [weak self] dict in
                self?.sendLiveStateToWeb(dict)
            }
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

    // 1.54：移除 runOpenPanelWith PHPicker 强制拦截，交回 WKWebView 原生文件选择面板：
    // <input type="file" accept="image/*" capture="environment"> 正常弹系统相机拍照；相册选图与 .json 备份导入也走原生面板。
    // 同时声明网页内 getUserMedia 音视频权限（仅限本 App yibei://app 域），供网页降级录音/听写使用。
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        if origin.protocol == "yibei" && origin.host == "app" {
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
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
