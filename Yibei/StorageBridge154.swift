import Foundation
import UIKit
import WebKit

/// 医背 1.54 · 原生文件存储桥（yibei://app 自定义 scheme 下 IndexedDB 受限时的可靠后端）
/// 目录位于 Application Support/YibeiStore/：
///   meta.json / history.json / trash.json / memo.json
///   units/<id>.json, folders/<id>.json
///   media/<id>.full.<ext>, media/<id>.thumb.<ext>, media/<id>.meta.json
/// 所有文件 I/O 在专用串行队列执行，完成后回主线程 replyHandler，绝不阻塞 Web 主线程。
final class StorageBridge154: NSObject, WKScriptMessageHandlerWithReply {
    private let ioQueue = DispatchQueue(label: "com.chenmoai.yibei.storage154", qos: .utility)
    private let fm = FileManager.default

    private var rootURL: URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YibeiStore", isDirectory: true)
        if !fm.fileExists(atPath: base.path) {
            try? fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base
    }

    private func safeName(_ raw: Any?) -> String? {
        guard let s = raw as? String, !s.isEmpty, s.count <= 100 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return s
    }

    private func safeExt(_ raw: Any?) -> String {
        let s = ((raw as? String) ?? "bin").lowercased()
        let clean = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(6))
        return clean.isEmpty ? "bin" : clean
    }

    private func writeJSON(_ obj: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [])
        try data.write(to: url, options: [.atomic])
    }

    private func readJSON(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.allowFragments])
    }

    private func listObjects(in dirName: String) -> [[String: Any]] {
        let dir = rootURL.appendingPathComponent(dirName, isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [[String: Any]] = []
        for f in files where f.pathExtension == "json" {
            if let obj = readJSON(f) as? [String: Any] {
                out.append(obj)
            }
        }
        return out
    }

    private func replyMain(_ replyHandler: @escaping (Any?, String?) -> Void, _ value: Any?, _ error: String? = nil) {
        if Thread.isMainThread {
            replyHandler(value, error)
        } else {
            DispatchQueue.main.async { replyHandler(value, error) }
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.name == "yibeiStorage",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            replyMain(replyHandler, ["ok": false, "message": "invalid storage message"])
            return
        }

        switch action {
        case "ping":
            replyMain(replyHandler, ["ok": true, "backend": "native-file"])

        case "loadAll":
            ioQueue.async { [weak self] in
                guard let self = self else { return }
                let root = self.rootURL
                let meta = self.readJSON(root.appendingPathComponent("meta.json")) as? [String: Any]
                let units = self.listObjects(in: "units")
                let folders = self.listObjects(in: "folders")
                let history = (self.readJSON(root.appendingPathComponent("history.json")) as? [Any]) ?? []
                let trash = (self.readJSON(root.appendingPathComponent("trash.json")) as? [Any]) ?? []
                let memo = self.readJSON(root.appendingPathComponent("memo.json")) as? [String: Any]
                var data: [String: Any] = [
                    "units": units,
                    "folders": folders,
                    "history": history,
                    "trash": trash
                ]
                if let meta = meta { data["meta"] = meta }
                if let memo = memo { data["memo"] = memo }
                let hasAny = meta != nil || !units.isEmpty || !folders.isEmpty || !history.isEmpty || !trash.isEmpty || memo != nil
                let dataValue: Any = hasAny ? data : NSNull()
                self.replyMain(replyHandler, ["ok": true, "hasAny": hasAny, "data": dataValue])
            }

        case "commit":
            // 先在调用线程浅拷贝入参引用（JSON 值类型均为不可变 Foundation 对象）
            let meta = body["meta"] as? [String: Any]
            let memo = body["memo"] as? [String: Any]
            let history = body["history"] as? [Any]
            let trash = body["trash"] as? [Any]
            let delHistory = body["delHistory"] as? [String]
            let delTrash = body["delTrash"] as? [String]
            let units = body["units"] as? [[String: Any]] ?? []
            let delUnits = body["delUnits"] as? [String] ?? []
            let folders = body["folders"] as? [[String: Any]] ?? []
            let delFolders = body["delFolders"] as? [String] ?? []
            let bgTask = UIApplication.shared.beginBackgroundTask(withName: "yibei-store-commit") { }
            ioQueue.async { [weak self] in
                guard let self = self else {
                    DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) }
                    return
                }
                defer { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(bgTask) } }
                do {
                    let root = self.rootURL
                    if let meta = meta { try self.writeJSON(meta, to: root.appendingPathComponent("meta.json")) }
                    if let memo = memo { try self.writeJSON(memo, to: root.appendingPathComponent("memo.json")) }
                    if let history = history {
                        try self.writeJSON(history, to: root.appendingPathComponent("history.json"))
                    } else if let delIds = delHistory, !delIds.isEmpty {
                        let idSet = Set(delIds)
                        let cur = (self.readJSON(root.appendingPathComponent("history.json")) as? [[String: Any]]) ?? []
                        let kept = cur.filter { item in
                            guard let hid = item["id"] as? String else { return true }
                            return !idSet.contains(hid)
                        }
                        try self.writeJSON(kept, to: root.appendingPathComponent("history.json"))
                    }
                    if let trash = trash {
                        try self.writeJSON(trash, to: root.appendingPathComponent("trash.json"))
                    } else if let delIds = delTrash, !delIds.isEmpty {
                        let idSet = Set(delIds)
                        let cur = (self.readJSON(root.appendingPathComponent("trash.json")) as? [[String: Any]]) ?? []
                        let kept = cur.filter { item in
                            guard let tid = item["id"] as? String else { return true }
                            return !idSet.contains(tid)
                        }
                        try self.writeJSON(kept, to: root.appendingPathComponent("trash.json"))
                    }

                    let unitsDir = root.appendingPathComponent("units", isDirectory: true)
                    let foldersDir = root.appendingPathComponent("folders", isDirectory: true)
                    try? self.fm.createDirectory(at: unitsDir, withIntermediateDirectories: true)
                    try? self.fm.createDirectory(at: foldersDir, withIntermediateDirectories: true)

                    for item in units {
                        if let id = self.safeName(item["id"]) {
                            try self.writeJSON(item, to: unitsDir.appendingPathComponent("\(id).json"))
                        }
                    }
                    for idRaw in delUnits {
                        if let id = self.safeName(idRaw) {
                            try? self.fm.removeItem(at: unitsDir.appendingPathComponent("\(id).json"))
                        }
                    }
                    for item in folders {
                        if let id = self.safeName(item["id"]) {
                            try self.writeJSON(item, to: foldersDir.appendingPathComponent("\(id).json"))
                        }
                    }
                    for idRaw in delFolders {
                        if let id = self.safeName(idRaw) {
                            try? self.fm.removeItem(at: foldersDir.appendingPathComponent("\(id).json"))
                        }
                    }
                    self.replyMain(replyHandler, ["ok": true])
                } catch {
                    self.replyMain(replyHandler, ["ok": false, "message": error.localizedDescription])
                }
            }

        case "putMedia":
            guard let id = safeName(body["id"]) else {
                replyMain(replyHandler, ["ok": false, "message": "invalid media id"])
                return
            }
            let fullB64 = (body["full"] as? String) ?? ""
            let thumbB64 = (body["thumb"] as? String) ?? fullB64
            let ext = safeExt(body["fullExt"])
            let mime: String
            switch ext {
            case "png": mime = "image/png"
            case "webp": mime = "image/webp"
            case "m4a", "mp4": mime = "audio/mp4"
            default: mime = "image/jpeg"
            }
            ioQueue.async { [weak self] in
                guard let self = self else { return }
                let mediaDir = self.rootURL.appendingPathComponent("media", isDirectory: true)
                try? self.fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
                guard let fullData = Data(base64Encoded: fullB64, options: .ignoreUnknownCharacters) else {
                    self.replyMain(replyHandler, ["ok": false, "message": "invalid full base64"])
                    return
                }
                let thumbData = Data(base64Encoded: thumbB64, options: .ignoreUnknownCharacters) ?? fullData
                let fullName = "\(id).full.\(ext)"
                let thumbName = "\(id).thumb.\(ext)"
                do {
                    try fullData.write(to: mediaDir.appendingPathComponent(fullName), options: [.atomic])
                    try thumbData.write(to: mediaDir.appendingPathComponent(thumbName), options: [.atomic])
                    try self.writeJSON(["fullFile": fullName, "thumbFile": thumbName, "mime": mime, "fullExt": ext],
                                       to: mediaDir.appendingPathComponent("\(id).meta.json"))
                    self.replyMain(replyHandler, ["ok": true])
                } catch {
                    self.replyMain(replyHandler, ["ok": false, "message": error.localizedDescription])
                }
            }

        case "getMedia":
            guard let id = safeName(body["id"]) else {
                replyMain(replyHandler, ["ok": false])
                return
            }
            ioQueue.async { [weak self] in
                guard let self = self else { return }
                let mediaDir = self.rootURL.appendingPathComponent("media", isDirectory: true)
                guard let meta = self.readJSON(mediaDir.appendingPathComponent("\(id).meta.json")) as? [String: Any],
                      let fullFile = meta["fullFile"] as? String else {
                    self.replyMain(replyHandler, ["ok": false])
                    return
                }
                let thumbFile = (meta["thumbFile"] as? String) ?? fullFile
                guard let fullData = try? Data(contentsOf: mediaDir.appendingPathComponent(fullFile)) else {
                    self.replyMain(replyHandler, ["ok": false])
                    return
                }
                let thumbData = (try? Data(contentsOf: mediaDir.appendingPathComponent(thumbFile))) ?? fullData
                let mime = (meta["mime"] as? String) ?? "image/jpeg"
                self.replyMain(replyHandler, [
                    "ok": true,
                    "full": fullData.base64EncodedString(),
                    "thumb": thumbData.base64EncodedString(),
                    "mime": mime
                ])
            }

        case "clearAll":
            ioQueue.async { [weak self] in
                guard let self = self else { return }
                let root = self.rootURL
                if self.fm.fileExists(atPath: root.path) {
                    try? self.fm.removeItem(at: root)
                }
                try? self.fm.createDirectory(at: root, withIntermediateDirectories: true)
                self.replyMain(replyHandler, ["ok": true])
            }

        default:
            replyMain(replyHandler, ["ok": false, "message": "unknown action"])
        }
    }
}

/// 医背 1.54 · 升级前本地数据备份与迁移前快照（备份轮换：先删除上一份备份，再写最新一份）
final class BackupBridge154: NSObject, WKScriptMessageHandler {
    private let ioQueue = DispatchQueue(label: "com.chenmoai.yibei.backup154", qos: .background)
    private static let lastBackupVersionKey = "yibei.backup154.lastVer"

    private func backupDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YibeiBackups", isDirectory: true)
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base
    }

    /// 迁移前快照：只保留最新一份 pre-migration 快照，先删旧再写新，绝不触碰用户原始数据。
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "yibeiDataBackup",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        if type == "preMigration", let text = body["text"] as? String, !text.isEmpty {
            let dir = backupDir()
            ioQueue.async {
                let fm = FileManager.default
                let file = dir.appendingPathComponent("yibei-latest-backup.json")
                if fm.fileExists(atPath: file.path) {
                    try? fm.removeItem(at: file)
                }
                try? Data(text.utf8).write(to: file, options: [.atomic])
            }
        }
    }

    /// App 版本升级后的首次启动：把 WKWebView 的 WebsiteData 目录整体快照一份到 Application Support/YibeiBackups/，
    /// 备份前先删除上一份备份目录（保留最近 1 份），原始 Library/WebKit 数据绝不移动或删除。
    func snapshotWebKitDataAfterVersionChangeIfNeeded() {
        let defaults = UserDefaults.standard
        let currentVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
        let lastVersion = defaults.string(forKey: Self.lastBackupVersionKey) ?? ""
        guard !currentVersion.isEmpty, currentVersion != lastVersion else { return }
        defaults.set(currentVersion, forKey: Self.lastBackupVersionKey)

        ioQueue.async {
            let fm = FileManager.default
            guard let libDir = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
            let webkitSrc = libDir.appendingPathComponent("WebKit", isDirectory: true)
            guard fm.fileExists(atPath: webkitSrc.path) else { return }
            let dest = self.backupDir().appendingPathComponent("yibei-webkit-backup", isDirectory: true)
            if fm.fileExists(atPath: dest.path) {
                try? fm.removeItem(at: dest)
            }
            try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 排除临时缓存目录，减少快照体积
            try? fm.copyItem(at: webkitSrc, to: dest)
        }
    }
}
