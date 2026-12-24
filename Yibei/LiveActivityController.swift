import Foundation
import UIKit

#if canImport(ActivityKit)
import ActivityKit
#endif

/// 医背 1.51 · 灵动岛 Live Activity 控制器
/// - 只负责启动 / 更新 / 结束实时活动，并回传当前系统是否支持
/// - 不控制灵动岛展开/收起（由用户手势与系统决定）
final class LiveActivityController {
    static let shared = LiveActivityController()
    static let enabledKey = "yibei.live.enabled"

    private init() {}

    var storedEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// 网页开关或启动时调用：enabled=true 启动/更新，enabled=false 结束全部医背实时活动
    func handle(enabled: Bool, reply: @escaping ([String: Any]) -> Void) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if #available(iOS 16.2, *) {
            if enabled {
                startOrUpdate(reply: reply)
            } else {
                endAll(reply: reply)
            }
        } else {
            reply([
                "supported": false,
                "enabled": enabled,
                "active": false,
                "message": "灵动岛实时活动需要 iOS 16.2 及以上系统"
            ])
        }
    }

    /// App 进入前台 / 网页加载完成后调用：若用户此前开启则确保实时活动存在并回传状态
    func syncIfStored(reply: @escaping ([String: Any]) -> Void) {
        guard storedEnabled else {
            reply(["supported": true, "enabled": false, "active": false, "message": "已关闭灵动岛显示"])
            return
        }
        handle(enabled: true, reply: reply)
    }

    /// App 启动恢复（不主动把关闭状态写回去）
    func restoreIfNeeded() {
        guard storedEnabled else { return }
        if #available(iOS 16.2, *) {
            startOrUpdate { _ in }
        }
    }

    @available(iOS 16.2, *)
    private func startOrUpdate(reply: @escaping ([String: Any]) -> Void) {
        let info = ActivityAuthorizationInfo()
        guard info.areActivitiesEnabled else {
            reply([
                "supported": false,
                "enabled": true,
                "active": false,
                "message": "系统未允许实时活动，请在 iPhone「设置 → 医背 → 实时活动」中开启"
            ])
            return
        }
        let state = YibeiLiveAttributes.ContentState(startedAt: Date())
        if let existing = Activity<YibeiLiveAttributes>.activities.first {
            Task {
                await existing.update(ActivityContent(state: state, staleDate: nil))
                reply([
                    "supported": true,
                    "enabled": true,
                    "active": true,
                    "activityId": existing.id,
                    "message": "灵动岛正在显示医背应用图标"
                ])
            }
            return
        }
        do {
            let activity = try Activity<YibeiLiveAttributes>.request(
                attributes: YibeiLiveAttributes(appName: "医背"),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            reply([
                "supported": true,
                "enabled": true,
                "active": true,
                "activityId": activity.id,
                "message": "灵动岛正在显示医背应用图标"
            ])
        } catch {
            reply([
                "supported": true,
                "enabled": true,
                "active": false,
                "message": "启动实时活动失败：" + error.localizedDescription
            ])
        }
    }

    @available(iOS 16.2, *)
    private func endAll(reply: @escaping ([String: Any]) -> Void) {
        let list = Activity<YibeiLiveAttributes>.activities
        if list.isEmpty {
            reply(["supported": true, "enabled": false, "active": false, "message": "已关闭灵动岛显示"])
            return
        }
        Task {
            for activity in list {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            reply(["supported": true, "enabled": false, "active": false, "message": "已关闭灵动岛显示"])
        }
    }
}