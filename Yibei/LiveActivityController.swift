import Foundation
import UIKit

#if canImport(ActivityKit)
import ActivityKit
#endif

/// 医背 1.51/1.52 · 灵动岛 Live Activity 控制器
/// - 空闲态：显示应用图标；到期待办存在时：切换为该待办内容
/// - 待办全部完成 / 删除 / 清除提醒：立即结束实时活动（灵动岛同步关闭）
/// - 不控制灵动岛展开/收起（由用户手势与系统决定）
final class LiveActivityController {
    static let shared = LiveActivityController()
    static let enabledKey = "yibei.live.enabled"

    private struct DueTodo {
        let id: String
        let text: String
        let at: Date
    }

    /// 网页最近一次同步过来的未完成且已到期的待办（按到期时间升序）
    private var dueTodos: [DueTodo] = []
    /// 到期待办全部完成后自动关闭；本次运行内不再被 restore/syncIfStored 重新拉起空闲图标
    private var endedAfterTodo = false

    /// 状态回传网页（设置页灵动岛卡片实时刷新）
    var onStateChange: (([String: Any]) -> Void)?

    private init() {}

    var storedEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    private func statePayload(active: Bool,
                              mode: String? = nil,
                              todo: DueTodo? = nil,
                              dueCount: Int = 0,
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
            dict["dueCount"] = max(1, dueCount)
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

    /// 网页开关或启动时调用：enabled=true 启动/更新，enabled=false 结束全部医背实时活动
    func handle(enabled: Bool, reply: @escaping ([String: Any]) -> Void) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if #available(iOS 16.2, *) {
            if enabled {
                endedAfterTodo = false
                startOrUpdate(reply: reply)
            } else {
                endAll(message: "已关闭灵动岛显示", reply: reply)
            }
        } else {
            reply(unsupportedPayload(enabled: enabled))
        }
    }

    /// App 进入前台 / 网页加载完成后调用：若用户此前开启则确保实时活动存在并回传状态
    func syncIfStored(reply: @escaping ([String: Any]) -> Void) {
        guard storedEnabled else {
            reply(statePayload(active: false, message: "已关闭灵动岛显示"))
            return
        }
        if #available(iOS 16.2, *) {
            if endedAfterTodo {
                reply(statePayload(active: false, message: "到期待办已全部完成，灵动岛已自动关闭"))
                return
            }
            startOrUpdate(reply: reply)
        } else {
            reply(unsupportedPayload(enabled: true))
        }
    }

    /// App 启动恢复（不主动把关闭状态写回去；待办完成后不自动重启空闲图标）
    func restoreIfNeeded() {
        guard storedEnabled, !endedAfterTodo else { return }
        if #available(iOS 16.2, *) {
            startOrUpdate(reply: nil)
        }
    }

    /// 网页同步待办状态时调用（yibeiTodoNotify 的 due 列表）
    func syncDueTodos(_ raw: [[String: Any]]) {
        guard #available(iOS 16.2, *) else { return }
        var parsed: [DueTodo] = []
        for item in raw {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let atMs = (item["at"] as? NSNumber)?.doubleValue ?? 0
            guard atMs > 0 else { continue }
            let clean = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            parsed.append(DueTodo(id: id,
                                  text: clean.isEmpty ? "待办事项已到期" : clean,
                                  at: Date(timeIntervalSince1970: atMs / 1000.0)))
        }
        parsed.sort { $0.at < $1.at }
        dueTodos = parsed

        guard storedEnabled else { return }

        if let primary = dueTodos.first {
            endedAfterTodo = false
            startOrUpdateTodo(primary: primary, reply: nil)
            return
        }

        // 没有到期待办：如果当前实时活动是待办模式，说明已完成 / 删除 / 清除提醒 → 立即关闭
        Task { [weak self] in
            guard let self = self else { return }
            let activities = Activity<YibeiLiveAttributes>.activities
            let todoActivities = activities.filter { $0.content.state.hasDueTodo }
            if todoActivities.isEmpty {
                let dict: [String: Any]
                if activities.isEmpty {
                    dict = self.statePayload(active: false, message: "暂无到期待办，有到期待办时会显示在灵动岛")
                } else {
                    dict = self.statePayload(active: true, mode: "idle", message: "灵动岛正在显示医背应用图标（实时活动已启动）")
                }
                self.emit(dict)
                return
            }
            for activity in todoActivities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            self.endedAfterTodo = true
            self.emit(self.statePayload(active: false, message: "到期待办已全部完成，灵动岛已自动关闭"))
        }
    }

    @available(iOS 16.2, *)
    private func startOrUpdate(reply: (([String: Any]) -> Void)?) {
        let info = ActivityAuthorizationInfo()
        guard info.areActivitiesEnabled else {
            let dict: [String: Any] = [
                "supported": false,
                "enabled": true,
                "active": false,
                "error": true,
                "message": "系统未允许实时活动，请在 iPhone「设置 → 医背 → 实时活动」中开启"
            ]
            emitAndReply(dict, reply: reply)
            return
        }
        if let primary = dueTodos.first {
            endedAfterTodo = false
            startOrUpdateTodo(primary: primary, reply: reply)
            return
        }

        let state = YibeiLiveAttributes.ContentState(startedAt: Date())
        if let existing = Activity<YibeiLiveAttributes>.activities.first {
            Task { [weak self] in
                await existing.update(ActivityContent(state: state, staleDate: nil))
                guard let self = self else { return }
                var dict = self.statePayload(active: true, mode: "idle", message: "灵动岛正在显示医背应用图标（实时活动已启动）")
                dict["activityId"] = existing.id
                self.emitAndReply(dict, reply: reply)
            }
            return
        }
        do {
            let activity = try Activity<YibeiLiveAttributes>.request(
                attributes: YibeiLiveAttributes(appName: "医背"),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            var dict = statePayload(active: true, mode: "idle", message: "灵动岛正在显示医背应用图标（实时活动已启动）")
            dict["activityId"] = activity.id
            emitAndReply(dict, reply: reply)
        } catch {
            let dict: [String: Any] = [
                "supported": true,
                "enabled": true,
                "active": false,
                "error": true,
                "message": "启动实时活动失败：" + error.localizedDescription
            ]
            emitAndReply(dict, reply: reply)
        }
    }

    @available(iOS 16.2, *)
    private func startOrUpdateTodo(primary: DueTodo, reply: (([String: Any]) -> Void)?) {
        let info = ActivityAuthorizationInfo()
        guard info.areActivitiesEnabled else {
            let dict: [String: Any] = [
                "supported": false,
                "enabled": true,
                "active": false,
                "error": true,
                "message": "系统未允许实时活动，请在 iPhone「设置 → 医背 → 实时活动」中开启"
            ]
            emitAndReply(dict, reply: reply)
            return
        }
        let count = max(1, dueTodos.count)
        let state = YibeiLiveAttributes.ContentState(
            startedAt: Date(),
            todoId: primary.id,
            todoText: primary.text,
            dueAt: primary.at,
            dueCount: count
        )
        let message = "灵动岛正在显示到期待办：" + primary.text + (count > 1 ? "（另有 \(count - 1) 项已到期）" : "")
        if let existing = Activity<YibeiLiveAttributes>.activities.first {
            Task { [weak self] in
                await existing.update(ActivityContent(state: state, staleDate: nil))
                guard let self = self else { return }
                var dict = self.statePayload(active: true, mode: "todo", todo: primary, dueCount: self.dueTodos.count, message: message)
                dict["activityId"] = existing.id
                self.emitAndReply(dict, reply: reply)
            }
            return
        }
        do {
            let activity = try Activity<YibeiLiveAttributes>.request(
                attributes: YibeiLiveAttributes(appName: "医背"),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            var dict = statePayload(active: true, mode: "todo", todo: primary, dueCount: count, message: message)
            dict["activityId"] = activity.id
            emitAndReply(dict, reply: reply)
        } catch {
            let dict: [String: Any] = [
                "supported": true,
                "enabled": true,
                "active": false,
                "error": true,
                "message": "启动实时活动失败：" + error.localizedDescription
            ]
            emitAndReply(dict, reply: reply)
        }
    }

    @available(iOS 16.2, *)
    private func endAll(message: String, reply: (([String: Any]) -> Void)?) {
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
