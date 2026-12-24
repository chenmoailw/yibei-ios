import Foundation

#if canImport(ActivityKit)
import ActivityKit

/// 医背 1.51 · 灵动岛实时活动数据模型（宿主 App 与 Widget Extension 共用）
@available(iOS 16.2, *)
struct YibeiLiveAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// 本次实时活动开始时间（暂时只展示应用图标，不展示计时内容）
        var startedAt: Date
    }

    /// 应用名称，供 Widget 展示兜底文案
    var appName: String
}
#endif