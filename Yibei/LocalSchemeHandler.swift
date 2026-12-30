import Foundation
import WebKit

/// yibei://app/... —— 把内置 / 已缓存的网页资源以固定 origin 提供给 WKWebView，
/// 1.55 起按 yb-web-build 比较内置包与热更缓存的新旧，杜绝「装了新 IPA 却加载旧缓存」或旧壳错配。
final class LocalSchemeHandler: NSObject, WKURLSchemeHandler {

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFinish(); return }
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        let name = path.hasPrefix("/") ? String(path.dropFirst()) : path

        let fm = FileManager.default
        let storeFile = WebContent.storeDir.appendingPathComponent(name)
        let bundleFile = WebContent.bundleDir.appendingPathComponent(name)
        let hasStore = fm.fileExists(atPath: storeFile.path)
        let hasBundle = fm.fileExists(atPath: bundleFile.path)

        var chosen: URL? = nil
        if hasStore && hasBundle {
            if name == "index.html" || name.hasSuffix(".html") {
                let storeBuild = WebContent.webBuildNumber(inFile: storeFile)
                let bundleBuild = WebContent.webBuildNumber(inFile: bundleFile)
                if storeBuild > 0 || bundleBuild > 0 {
                    if bundleBuild > storeBuild {
                        chosen = bundleFile
                        // 内置包网页比缓存新（刚覆盖安装了新 IPA）：后台清掉旧缓存，避免每次比较
                        DispatchQueue.global(qos: .utility).async {
                            try? FileManager.default.removeItem(at: storeFile)
                        }
                    } else {
                        chosen = storeFile
                    }
                } else {
                    chosen = storeFile
                }
            } else {
                chosen = storeFile
            }
        } else if hasStore {
            chosen = storeFile
        } else if hasBundle {
            chosen = bundleFile
        }

        guard let file = chosen, let data = try? Data(contentsOf: file) else {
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
    static var bundleDir: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("web", isDirectory: true)
    }
    static var storeDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("web", isDirectory: true)
    }
    static let remoteURL = URL(string: "https://chenmoailw.github.io/index.html")!

    static var storeFile: URL { storeDir.appendingPathComponent("index.html") }

    static func shellBuildNumber() -> Int {
        let s = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return Int(s) ?? 0
    }

    static func extractMetaInt(_ text: String, name: String) -> Int {
        let pattern = "name=\\\"" + name + "\\\"\\s+content=\\\"(\\d+)\\\""
        guard let range = text.range(of: pattern, options: .regularExpression) else { return 0 }
        let sub = String(text[range])
        let digits = sub.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        return Int(digits.last ?? "") ?? 0
    }

    static func webBuildNumber(inFile file: URL) -> Int {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return 0 }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 32768)
        guard let text = String(data: data, encoding: .utf8) else { return 0 }
        return extractMetaInt(text, name: "yb-web-build")
    }

    /// 后台拉取线上最新 index.html；写入缓存前做壳兼容门禁与网页 build 比较（主线程回调）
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
                let minShell = WebContent.extractMetaInt(text, name: "yb-min-shell-build")
                let curShell = WebContent.shellBuildNumber()
                if minShell > curShell {
                    // 线上网页要求更高版本的 App 原生壳：拒绝覆盖本地缓存，避免旧壳热更新后缺少原生桥导致闪退
                    print("[医背] 跳过不兼容热更新：网页要求壳 build >= \(minShell)，当前壳 build = \(curShell)")
                } else {
                    let storeBuild = WebContent.webBuildNumber(inFile: storeFile)
                    let remoteBuild = WebContent.extractMetaInt(text, name: "yb-web-build")
                    // 若本地已缓存的网页 build 比线上还高（CDN 节点延迟/回源不一致），不回退覆盖
                    let remoteNotOlder = (remoteBuild == 0 || storeBuild == 0 || remoteBuild >= storeBuild)
                    let bundleBuild = WebContent.webBuildNumber(inFile: bundleDir.appendingPathComponent("index.html"))
                    let newerThanBundle = (bundleBuild == 0 || remoteBuild >= bundleBuild || remoteBuild == 0)
                    if remoteNotOlder && newerThanBundle {
                        let oldStore = try? Data(contentsOf: storeFile)
                        if oldStore != data {
                            if (try? fm.createDirectory(at: storeDir, withIntermediateDirectories: true)) != nil,
                               (try? data.write(to: storeFile, options: .atomic)) != nil {
                                changed = true
                            }
                        }
                    }
                }
            }
            DispatchQueue.main.async { completion(changed) }
        }.resume()
    }
}
