import Foundation
import UIKit

#if canImport(ActivityKit)
import ActivityKit
#endif

/// 医背 1.53 · 灵动岛 Live Activity 控制器
/// - 只显示「未完成且设了提醒」的待办：按到期时间升序，已到期自然排最前；最早一条做待办卡片，其余计入底部橙条。
/// - 全部完成 / 删除 / 清除提醒 / 关闭开关：立即结束实时活动，灵动岛同步关闭。
/// - 没有这类待办时不启动、不显示空闲图标、不发系统通知。
final class LiveActivityController {
    static let shared = LiveActivityController()
    static let enabledKey = "yibei.live.enabled"
    static let pendingKey = "yibei.live.pending.v153"

    private struct PendingTodo {
        let id: String
        let text: String
        let at: Date
    }

    /// 网页最近一次同步过来的「未完成且设了提醒」的待办（按到期时间升序）
    private var pendingTodos: [PendingTodo] = []
    /// 本次运行内是否同步到过至少一条待办（用于区分“本来就没有”与“刚刚全部完成”）
    private var hadPendingSinceLaunch = false
    /// 串行化实时活动更新，避免并发 request/update 造成重复活动
    private var isReconciling = false
    private var needsReconcile = false

    /// 状态回传网页（设置页灵动岛卡片实时刷新）
    var onStateChange: (([String: Any]) -> Void)?

    private init() {
        pendingTodos = Self.loadStoredTodos()
    }

    var storedEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    // MARK: - 持久化待办（冷启动时网页尚未同步前，恢复已有实时活动并避免误关）

    private static func loadStoredTodos() -> [PendingTodo] {
        guard let raw = UserDefaults.standard.array(forKey: pendingKey) as? [[String: Any]] else { return [] }
        var list: [PendingTodo] = []
        for item in raw {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let atMs = (item["at"] as? NSNumber)?.doubleValue ?? 0
            guard atMs > 0 else { continue }
            let clean = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            list.append(PendingTodo(id: id,
                                    text: clean.isEmpty ? "待办事项" : clean,
                                    at: Date(timeIntervalSince1970: atMs / 1000.0)))
        }
        list.sort { $0.at < $1.at || ($0.at == $1.at && $0.id < $1.id) }
        return list
    }

    private func persistTodos() {
        let raw: [[String: Any]] = pendingTodos.map { todo in
            [
                "id": todo.id,
                "text": todo.text,
                "at": todo.at.timeIntervalSince1970 * 1000.0
            ]
        }
        UserDefaults.standard.set(raw, forKey: Self.pendingKey)
    }

    private func parseTodoList(_ raw: [[String: Any]]) -> [PendingTodo] {
        var out: [PendingTodo] = []
        for item in raw {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let atMs = (item["at"] as? NSNumber)?.doubleValue ?? 0
            guard atMs > 0 else { continue }
            let clean = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(PendingTodo(id: id,
                                   text: clean.isEmpty ? "待办事项" : clean,
                                   at: Date(timeIntervalSince1970: atMs / 1000.0)))
        }
        return out
    }

    // MARK: - 状态载荷

    private func statePayload(active: Bool,
                              mode: String? = nil,
                              todo: PendingTodo? = nil,
                              pendingCount: Int = 0,
                              message: String = "",
                              error: Bool = false) -> [String: Any] {
        var dict: [String: Any] = [
            "supported": true,
            "enabled": storedEnabled,
            "active": active,
            "message": message,
            "error": error
        ]
        if let mode = mode, !mode.isEmpty { dict["mode"] = mode }
        if let todo = todo {
            dict["todoId"] = todo.id
            dict["todoText"] = todo.text
            dict["dueCount"] = max(1, pendingCount)
            dict["overdue"] = todo.at <= Date()
            dict["dueAtMs"] = todo.at.timeIntervalSince1970 * 1000.0
        }
        return dict
    }

    private func emit(_ dict: [String: Any]) {
        if Thread.isMainThread {
            onStateChange?(dict)
        } else {
            DispatchQueue.main.async { [weak self] in self?.onStateChange?(dict) }
        }
    }

    private func emitAndReply(_ dict: [String: Any], reply: (([String: Any]) -> Void)?) {
        emit(dict)
        reply?(dict)
    }

    private func unsupportedPayload(enabled: Bool) -> [String: Any] {
        ["supported": false,
         "enabled": enabled,
         "active": false,
         "error": true,
         "message": "灵动岛实时活动需要 iOS 16.2 及以上系统"]
    }

    private func noPendingPayload(enabled: Bool) -> [String: Any] {
        ["supported": true,
         "enabled": enabled,
         "active": false,
         "error": false,
         "message": storedEnabled
            ? "当前没有未完成且设了提醒的待办，灵动岛不会弹出"
            : "已关闭灵动岛显示"]
    }

    // MARK: - 网页桥接入口

    /// 网页开关调用：enabled=true 时仅在存在「未完成且设了提醒」的待办时启动/更新；enabled=false 立即关闭
    func handle(enabled: Bool, reply: @escaping ([String: Any]) -> Void) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        guard #available(iOS 16.2, *) else {
            reply(unsupportedPayload(enabled: enabled))
            return
        }
        if enabled {
            if let primary = pendingTodos.first {
                reconcile(primary: primary, count: pendingTodos.count, reply: reply)
            } else {
                // 开启时没有待办：不启动、不显示空闲图标；并清掉可能残留的旧活动
                endAll(message: "当前没有未完成且设了提醒的待办，灵动岛不会弹出", reply: reply)
            }
        } else {
            endAll(message: "已关闭灵动岛显示", reply: reply)
        }
    }

    /// App 进入前台 / 网页加载完成后调用：有待办则确保实时活动是最新状态；无待办则不弹出并关闭残留活动
    func syncIfStored(reply: @escaping ([String: Any]) -> Void) {
        guard storedEnabled else {
            reply(noPendingPayload(enabled: false))
            return
        }
        guard #available(iOS 16.2, *) else {
            reply(unsupportedPayload(enabled: true))
            return
        }
        if let primary = pendingTodos.first {
            reconcile(primary: primary, count: pendingTodos.count, reply: reply)
        } else {
            endAll(message: "当前没有未完成且设了提醒的待办，灵动岛不会弹出", reply: reply)
        }
    }

    /// App 冷启动恢复：只用本地缓存的待办恢复已有实时活动；缓存为空时不启动（等网页同步后再判断）
    func restoreIfNeeded() {
        guard storedEnabled else { return }
        guard #available(iOS 16.2, *) else { return }
        guard let primary = pendingTodos.first else { return }
        reconcile(primary: primary, count: pendingTodos.count, reply: nil)
    }

    /// 网页同步待办状态（yibeiTodoNotify）：
    /// items = 尚未到期的提醒，due = 已到期仍未完成的提醒；
    /// 1.53 灵动岛统一取二者并集 = 全部「未完成且设了提醒」的待办，按到期时间升序（已到期优先）。
    func syncTodos(items: [[String: Any]], due: [[String: Any]]) {
        let merged = parseTodoList(items) + parseTodoList(due)
        var byId: [String: PendingTodo] = [:]
        for todo in merged { byId[todo.id] = todo }
        let sorted = byId.values.sorted { $0.at < $1.at || ($0.at == $1.at && $0.id < $1.id) }
        let hadBefore = !pendingTodos.isEmpty
        pendingTodos = sorted
        persistTodos()
        if !sorted.isEmpty { hadPendingSinceLaunch = true }

        guard storedEnabled else { return }
        guard #available(iOS 16.2, *) else { return }

        if let primary = sorted.first {
            reconcile(primary: primary, count: sorted.count, reply: nil)
            return
        }

        // 没有未完成且设提醒的待办：不显示空闲图标；若此前在显示则立即关闭
        let wasShowing = hadBefore || hadPendingSinceLaunch
        hadPendingSinceLaunch = false
        let message = wasShowing ? "未完成待办已全部完成，灵动岛已自动关闭" : "当前没有未完成且设了提醒的待办，灵动岛不会弹出"
        endAll(message: message, reply: nil)
    }

    // MARK: - ActivityKit

    @available(iOS 16.2, *)
    private func authorizationAllowed(reply: (([String: Any]) -> Void)?) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            let dict: [String: Any] = [
                "supported": false,
                "enabled": true,
                "active": false,
                "error": true,
                "message": "系统未允许实时活动，请在 iPhone「设置 → 医背 → 实时活动」中开启"
            ]
            emitAndReply(dict, reply: reply)
            return false
        }
        return true
    }

    @available(iOS 16.2, *)
    private func reconcile(primary: PendingTodo, count: Int, reply: (([String: Any]) -> Void)?) {
        guard authorizationAllowed(reply: reply) else { return }
        if isReconciling {
            needsReconcile = true
            if let reply = reply {
                // 当前正在更新：稍后按最新待办重新同步一次，再把真实结果回传网页
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    self?.syncIfStored(reply: reply)
                }
            }
            return
        }
        isReconciling = true

        let n = max(1, count)
        let state = YibeiLiveAttributes.ContentState(
            startedAt: Date(),
            todoId: primary.id,
            todoText: primary.text,
            dueAt: primary.at,
            dueCount: n,
            overdue: primary.at <= Date()
        )
        let message = "灵动岛正在显示未完成待办：" + primary.text + (n > 1 ? "（共 \(n) 项未完成）" : "")
        let existing = Activity<YibeiLiveAttributes>.activities

        Task { [weak self] in
            guard let self = self else { return }
            var activityId: String? = nil
            if let current = existing.first {
                await current.update(ActivityContent(state: state, staleDate: nil))
                activityId = current.id
                for extra in existing.dropFirst() {
                    await extra.end(nil, dismissalPolicy: .immediate)
                }
            } else {
                do {
                    let created = try Activity<YibeiLiveAttributes>.request(
                        attributes: YibeiLiveAttributes(appName: "医背"),
                        content: ActivityContent(state: state, staleDate: nil),
                        pushType: nil
                    )
                    activityId = created.id
                } catch {
                    let dict: [String: Any] = [
                        "supported": true,
                        "enabled": true,
                        "active": false,
                        "error": true,
                        "message": "启动实时活动失败：" + error.localizedDescription
                    ]
                    self.finishReconcile()
                    self.emitAndReply(dict, reply: reply)
                    return
                }
            }

            // 期间开关被关闭或待办已变化：以最新状态为准，不把旧卡片回传给网页
            if !self.storedEnabled {
                self.finishReconcile()
                self.endAll(message: "已关闭灵动岛显示", reply: reply)
                return
            }
            if self.pendingTodos.first?.id != primary.id || self.pendingTodos.count != n {
                let latest = self.pendingTodos.first
                let latestCount = self.pendingTodos.count
                self.finishReconcile()
                if let latest = latest {
                    self.reconcile(primary: latest, count: latestCount, reply: reply)
                } else {
                    self.endAll(message: "当前没有未完成且设了提醒的待办，灵动岛不会弹出", reply: reply)
                }
                return
            }

            var dict = self.statePayload(active: true, mode: "todo", todo: primary, pendingCount: n, message: message)
            if let activityId = activityId { dict["activityId"] = activityId }
            self.finishReconcile()
            self.emitAndReply(dict, reply: reply)
        }
    }

    private func finishReconcile() {
        isReconciling = false
        guard needsReconcile else { return }
        needsReconcile = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, self.storedEnabled else { return }
            if #available(iOS 16.2, *) {
                if let latest = self.pendingTodos.first {
                    self.reconcile(primary: latest, count: self.pendingTodos.count, reply: nil)
                } else {
                    self.endAll(message: "当前没有未完成且设了提醒的待办，灵动岛不会弹出", reply: nil)
                }
            }
        }
    }

    @available(iOS 16.2, *)
    private func endAll(message: String, reply: (([String: Any]) -> Void)?) {
        needsReconcile = false
        let list = Activity<YibeiLiveAttributes>.activities
        if list.isEmpty {
            emitAndReply(statePayload(active: false, message: message), reply: reply)
            return
        }
        Task { [weak self] in
            for activity in list {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            guard let self = self else { return }
            self.emitAndReply(self.statePayload(active: false, message: message), reply: reply)
        }
    }
}
