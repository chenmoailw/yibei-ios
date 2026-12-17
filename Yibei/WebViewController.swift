import UIKit
import WebKit

/// 弱引用代理，避免 userContentController 强引用 WebViewController 形成循环引用
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {

    private var webView: WKWebView!
    private var saveHandler: WeakScriptMessageHandler?

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.953, green: 0.933, blue: 0.890, alpha: 1) // #f3eee3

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
        webView.scrollView.keyboardDismissMode = .interactive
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
    }

    private func loadLocal() {
        guard let url = URL(string: "yibei://app/index.html") else { return }
        webView.load(URLRequest(url: url))
    }

    // MARK: - 导出备份：接收网页传来的 dataURL，写临时文件后弹出系统分享/“存储到文件”

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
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
