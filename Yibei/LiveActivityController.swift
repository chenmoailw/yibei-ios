import Foundation
import UIKit

#if canImport(ActivityKit)
import ActivityKit
#endif

/// 医背 1.54 · 灵动岛 Live Activity 控制器（T-5 显示规则）
/// - 只显示「已进入到期前 5 分钟窗口（含已到期）且仍未完成」的提醒待办，多条命中取最早到期一条，其余计入底部橙条。
/// - 全部完成 / 删除 / 清除提醒 / 关闭开关，或当前没有任何待办处于 T-5 窗口内：立即关闭灵动岛，不显示空闲图标。
/// - 对尚未进入 T-5 窗口的待办挂一个到点 Timer（前台 / 后台未被挂起时生效），进入窗口自动弹出，无需 APNs 推送权限。
final class LiveActivityController {
    static let shared = LiveActivityController()
    static let enabledKey = "yibei.live.enabled"
    static let pendingKey = "yibei.live.pending.v153"

    private struct PendingTodo {
        let id: String
        let text: String
        let at: Date
    }

    /// 网页最近一次同步过来的全部「未完成且设了提醒」的待办（按到期时间升序）
    private var pendingTodos: [PendingTodo] = []
    /// 本次运行内是否同步到过至少一条待办
    private var hadPendingSinceLaunch = false
    /// 串行化实时活动更新，避免并发 request/update 造成重复活动
    private var isReconciling = false
    private var needsReconcile = false
    private var windowTimer: Timer?

    /// 状态回传网页（设置页灵动岛卡片实时刷新）
    var onStateChange: (([String: Any]) -> Void)?

    private init() {
        pendingTodos = Self.loadStoredTodos()
    }

    var storedEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    // MARK: - 持久化待办与 T-5 窗口计算

    private static func loadStoredTodos() -> [PendingTodo] {
        guard let raw = UserDefaults.standard.array(forKey: pendingKey) as? [[String: Any]] else { return [] }
        return parseTodos(raw)
    }

    private static func parseTodos(_ raw: [[String: Any]]) -> [PendingTodo] {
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
        return sortTodos(list)
    }

    private static func sortTodos(_ list: [PendingTodo]) -> [PendingTodo] {
        list.sorted { $0.at < $1.at || ($0.at == $1.at && $0.id < $1.id) }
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

    /// 当前应显示在灵动岛上的待办：已进入「到期前 5 分钟 ~ 已到期未完成」区间
    private func visibleWindowTodos(now: Date = Date()) -> [PendingTodo] {
        pendingTodos.filter { $0.at.timeIntervalSince(now) <= 300.5 }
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

    private func noPendingMessage() -> String {
        storedEnabled
            ? "已开启：仅当待办距到期不足 5 分钟或已到期时，灵动岛才会显示"
            : "已关闭灵动岛显示"
    }

    // MARK: - T-5 窗口边界定时器（前台准点弹出，不依赖推送权限）

    private func scheduleWindowTimer() {
        if Thread.isMainThread {
            scheduleWindowTimerOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in self?.scheduleWindowTimerOnMain() }
        }
    }

    private func scheduleWindowTimerOnMain() {
        windowTimer?.invalidate()
        windowTimer = nil
        guard storedEnabled else { return }
        let now = Date()
        // 下一个尚未进入 T-5 窗口的待办，距离进入窗口（at - 300s）的秒数
        var intervals: [TimeInterval] = []
        for todo in pendingTodos {
            let remain = todo.at.timeIntervalSince(now)
            let entryWait = remain - 300.0
            if entryWait > 0.5 { intervals.append(entryWait) }
            if remain > 0.05 { intervals.append(remain + 0.15) }
        }
        guard let nextWait = intervals.min() else { return }
        let timer = Timer(timeInterval: max(0.5, nextWait), repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.windowTimer = nil
            self.refreshDisplay(reply: nil)
        }
        RunLoop.main.add(timer, forMode: .common)
        windowTimer = timer
    }

    private func refreshDisplay(reply: (([String: Any]) -> Void)?) {
        scheduleWindowTimer()
        guard storedEnabled else {
            if #available(iOS 16.2, *) {
                endAll(message: "已关闭灵动岛显示", reply: reply)
            }
            return
        }
        guard #available(iOS 16.2, *) else {
            emitAndReply(unsupportedPayload(enabled: true), reply: reply)
            return
        }
        let visible = visibleWindowTodos()
        if let primary = visible.first {
            reconcile(primary: primary, count: visible.count, reply: reply)
        } else {
            endAll(message: noPendingMessage(), reply: reply)
        }
    }

    // MARK: - 网页桥接入口（签名保持与既有 WebViewController 调用一致）

    func handle(enabled: Bool, reply: @escaping ([String: Any]) -> Void) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        guard #available(iOS 16.2, *) else {
            reply(unsupportedPayload(enabled: enabled))
            return
        }
        if enabled {
            refreshDisplay(reply: reply)
        } else {
            scheduleWindowTimer()
            endAll(message: "已关闭灵动岛显示", reply: reply)
        }
    }

    func syncIfStored(reply: @escaping ([String: Any]) -> Void) {
        guard storedEnabled else {
            scheduleWindowTimer()
            reply(noPendingPayload(enabled: false))
            return
        }
        guard #available(iOS 16.2, *) else {
            reply(unsupportedPayload(enabled: true))
            return
        }
        refreshDisplay(reply: reply)
    }

    private func noPendingPayload(enabled: Bool) -> [String: Any] {
        ["supported": true,
         "enabled": enabled,
         "active": false,
         "error": false,
         "message": noPendingMessage()]
    }

    func restoreIfNeeded() {
        guard storedEnabled else { return }
        guard #available(iOS 16.2, *) else { return }
        refreshDisplay(reply: nil)
    }

    /// 网页同步待办状态（yibeiTodoNotify）：
    /// 合并 items（未到期提醒）与 due（已到期未完成提醒）= 全部未完成提醒，再按 T-5 窗口过滤决定显示与否。
    func syncTodos(items: [[String: Any]], due: [[String: Any]]) {
        let merged = Self.parseTodos(items) + Self.parseTodos(due)
        var byId: [String: PendingTodo] = [:]
        for todo in merged { byId[todo.id] = todo }
        let sorted = Self.sortTodos(Array(byId.values))
        let hadBefore = !pendingTodos.isEmpty
        pendingTodos = sorted
        persistTodos()
        if !sorted.isEmpty { hadPendingSinceLaunch = true }

        guard storedEnabled else {
            scheduleWindowTimer()
            return
        }
        guard #available(iOS 16.2, *) else { return }

        let visible = visibleWindowTodos()
        if !visible.isEmpty {
            reconcile(primary: visible[0], count: visible.count, reply: nil)
            scheduleWindowTimer()
            return
        }

        // 当前没有任何待办进入 T-5 窗口：关闭灵动岛并挂上下一次进入窗口的定时器
        let message = (hadBefore || hadPendingSinceLaunch)
            ? "当前没有处于到点前 5 分钟内的待办，灵动岛暂不显示"
            : noPendingMessage()
        endAll(message: message, reply: nil)
        scheduleWindowTimer()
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
        let message = "灵动岛正在显示临近/到期待办：" + primary.text + (n > 1 ? "（窗口内共 \(n) 项）" : "")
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

            // 期间开关被关闭或 T-5 窗口内待办已变化：以最新窗口状态为准
            if !self.storedEnabled {
                self.finishReconcile()
                self.endAll(message: "已关闭灵动岛显示", reply: reply)
                return
            }
            let visNow = self.visibleWindowTodos()
            if visNow.first?.id != primary.id || visNow.count != n {
                let latest = visNow.first
                let latestCount = visNow.count
                self.finishReconcile()
                self.scheduleWindowTimer()
                if let latest = latest {
                    self.reconcile(primary: latest, count: latestCount, reply: reply)
                } else {
                    self.endAll(message: self.noPendingMessage(), reply: reply)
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
                let vis = self.visibleWindowTodos()
                if let latest = vis.first {
                    self.reconcile(primary: latest, count: vis.count, reply: nil)
                } else {
                    self.endAll(message: self.noPendingMessage(), reply: nil)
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
