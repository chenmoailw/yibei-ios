import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// 医背 1.53 · 灵动岛实时活动数据模型（宿主 App 与 Widget Extension 共用）
/// 1.53 起只承载「未完成且设了提醒」的待办卡片；没有这类待办时不创建实时活动。
@available(iOS 16.2, *)
struct YibeiLiveAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// 本次实时活动开始时间
        var startedAt: Date
        /// 最早到期的未完成待办（灵动岛/锁屏主卡片显示）
        var todoId: String? = nil
        var todoText: String? = nil
        var dueAt: Date? = nil
        /// 当前未完成且设了提醒的待办总数（含主卡片这一条）
        var dueCount: Int? = nil
        /// 生成状态时是否已到期（Widget 还会按当前时间实时重算）
        var overdue: Bool? = nil

        var hasTodo: Bool {
            guard let id = todoId, !id.isEmpty,
                  let text = todoText, !text.isEmpty else { return false }
            return true
        }
    }

    /// 应用名称，供 Widget 展示兜底文案
    var appName: String
}
#endif
