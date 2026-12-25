import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// 医背 1.52 · 灵动岛实时活动数据模型（宿主 App 与 Widget Extension 共用）
@available(iOS 16.2, *)
struct YibeiLiveAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// 本次实时活动开始时间
        var startedAt: Date
        /// 1.52：到期待办模式（全部为 nil 时展示应用图标空闲态）
        var todoId: String? = nil
        var todoText: String? = nil
        var dueAt: Date? = nil
        var dueCount: Int? = nil

        var hasDueTodo: Bool {
            guard let id = todoId, !id.isEmpty,
                  let text = todoText, !text.isEmpty else { return false }
            return true
        }
    }

    /// 应用名称，供 Widget 展示兜底文案
    var appName: String
}
#endif
