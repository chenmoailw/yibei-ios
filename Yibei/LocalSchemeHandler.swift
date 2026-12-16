import Foundation
import WebKit

/// yibei://app/... —— 把内置 / 已缓存的网页资源以固定 origin 提供给 WKWebView，
/// 这样 localStorage 才能长期稳定地保存（file:// 的 origin 不可靠）。
final class LocalSchemeHandler: NSObject, WKURLSchemeHandler {

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFinish(); return }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let name = path.hasPrefix("/") ? String(path.dropFirst()) : path

        let fm = FileManager.default
        let candidates = [WebContent.storeDir.appendingPathComponent(name),
                          WebContent.bundleDir.appendingPathComponent(name)]
        guard let file = candidates.first(where: { fm.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: file) else {
            respond(task, url: url, status: 404, mime: "text/plain; charset=utf-8", data: Data("Not Found".utf8))
            return
        }
        respond(task, url: url, status: 200, mime: mimeType(file.pathExtension), data: data)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func respond(_ task: WKURLSchemeTask, url: URL, status: Int, mime: String, data: Data) {
        let headers = ["Content-Type": mime,
                       "Content-Length": "\(data.count)",
                       "Cache-Control": "no-store"]
        guard let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFinish()
            return
        }
        task.didReceive(resp)
        task.didReceive(data)
        task.didFinish()
    }

    private func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "webmanifest": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "svg": return "image/svg+xml"
        default: return "application/octet-stream"
        }
    }
}

enum WebContent {
    /// App 包内置的 1.37 网页（离线兜底、首次启动用）
    static var bundleDir: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("web", isDirectory: true)
    }
    /// 在线更新下载到本机的网页（优先使用）
    static var storeDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("web", isDirectory: true)
    }
    /// 每次启动都从这个地址检查有没有新版网页（不用重装 App，PWA 一更新这里自动跟着更新）
    static let remoteURL = URL(string: "https://chenmoailw.github.io/index.html")!

    static var storeFile: URL { storeDir.appendingPathComponent("index.html") }

    /// 后台拉取线上最新 index.html；若与当前使用的版本不同则原子写入并回调 true（主线程）
    static func refreshIfNeeded(completion: @escaping (Bool) -> Void) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 12
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: cfg)
        session.dataTask(with: remoteURL) { data, resp, _ in
            var changed = false
            if let data = data, (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000,
               let text = String(data: data, encoding: .utf8), text.contains("yibei-mobile-adapt") {
                let fm = FileManager.default
                let old = (try? Data(contentsOf: storeFile)) ?? (try? Data(contentsOf: bundleDir.appendingPathComponent("index.html")))
                if old != data {
                    if (try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)) != nil,
                       (try? data.write(to: storeFile, options: .atomic)) != nil {
                        changed = true
                    }
                }
            }
            DispatchQueue.main.async { completion(changed) }
        }.resume()
    }
}
