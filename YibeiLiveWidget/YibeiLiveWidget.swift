import ActivityKit
import SwiftUI
import WidgetKit

// MARK: - 医背 1.57 灵动岛配色与文案（T-5 窗口 + 到期红色 + 防重叠布局）

private enum YBWidgetStyle {
    static let background = Color(red: 0.075, green: 0.235, blue: 0.212)   // 深墨绿底
    static let orange = Color(red: 0.965, green: 0.659, blue: 0.271)       // 底部橙条
    static let orangeInk = Color(red: 0.231, green: 0.137, blue: 0.0)      // 橙条上的深色字
    static let gold = Color(red: 1.0, green: 0.824, blue: 0.478)           // 标题金
    static let alertRed = Color(red: 0.86, green: 0.30, blue: 0.18)        // 已到期徽章/底条
    static let alertInk = Color(red: 1.0, green: 0.55, blue: 0.47)         // 深底上的到期红字
}

private let ybClockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "HH:mm"
    return f
}()

private func ybIsOverdue(_ due: Date?, now: Date) -> Bool {
    guard let due = due else { return false }
    return due <= now
}

/// 到期/剩余时间：灵动岛只在到期前 5 分钟内（含已到期）显示，文案保持极短（已到期 / 5分钟内 / 3分钟后）
private func ybDueText(_ due: Date?, now: Date) -> String {
    guard let due = due else { return "提醒" }
    let diff = due.timeIntervalSince(now)
    if diff <= 0 { return "已到期" }
    if diff <= 60 { return "1分钟内" }
    if diff < 3600 {
        return "\(max(1, Int(ceil(diff / 60.0))))分钟后"
    }
    return "即将到期"
}

@ViewBuilder
private func ybDueBadge(due: Date?, now: Date, fontSize: CGFloat = 12, paddingH: CGFloat = 8, paddingV: CGFloat = 4) -> some View {
    let overdue = ybIsOverdue(due, now: now)
    HStack(spacing: 4) {
        Image(systemName: overdue ? "exclamationmark.circle.fill" : "clock.fill")
            .font(.system(size: fontSize - 1, weight: .bold))
        Text(ybDueText(due, now: now))
            .font(.system(size: fontSize, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
    }
    .foregroundColor(overdue ? .white : YBWidgetStyle.gold)
    .padding(.horizontal, paddingH)
    .padding(.vertical, paddingV)
    .background(overdue ? YBWidgetStyle.alertRed : Color.white.opacity(0.10))
    .clipShape(Capsule())
}

/// 底条（紧凑单行，绝不溢出）：T−5 至到期前橙黄，now ≥ due 后整体红色
private func ybBottomBar(count: Int, due: Date?, now: Date) -> some View {
    let n = max(1, count)
    let overdue = ybIsOverdue(due, now: now)
    let timeText = due.map { ybClockFormatter.string(from: $0) } ?? "--:--"
    return HStack(spacing: 4) {
        Image(systemName: overdue ? "exclamationmark.circle.fill" : "clock.fill")
            .font(.system(size: 9.5, weight: .bold))
        Text(n > 1 ? "共 \(n) 项 · \(timeText)" : "\(timeText) 到期")
            .font(.system(size: 10.5, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .truncationMode(.tail)
        Spacer(minLength: 0)
    }
    .foregroundColor(overdue ? .white : YBWidgetStyle.orangeInk)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(overdue ? YBWidgetStyle.alertRed : YBWidgetStyle.orange)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .clipped()
}

// MARK: - 锁屏 / 通知中心卡片（方案 A · 待办卡片）

@available(iOS 16.2, *)
private struct YibeiLockCardView: View {
    let state: YibeiLiveAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { timeline in
            let now = timeline.date
            VStack(alignment: .leading, spacing: 10) {
                // 顶部：左「应用图标 + 待办提醒」，右「到期/剩余时间」
                HStack(spacing: 8) {
                    Image("LiveIcon")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    Text("待办提醒")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundColor(ybIsOverdue(state.dueAt, now: now) ? YBWidgetStyle.alertInk : YBWidgetStyle.gold)
                    Spacer(minLength: 6)
                    ybDueBadge(due: state.dueAt, now: now)
                }
                // 中间：待办正文最多 2 行
                Text(state.todoText ?? "待办事项")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(ybIsOverdue(state.dueAt, now: now) ? YBWidgetStyle.alertInk : .white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.80)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // 底部：橙条
                ybBottomBar(count: state.dueCount ?? 1, due: state.dueAt, now: now)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .activityBackgroundTint(YBWidgetStyle.background)
        .activitySystemActionForegroundColor(.white)
        .widgetURL(URL(string: "yibei://app/index.html"))
    }
}

/// 展开态 leading 窄槽：只放一个 22pt 小图标，不放任何文字，避免侵占中央区域造成重叠
@available(iOS 16.2, *)
private struct YibeiExpandedLeading: View {
    var body: some View {
        Image("LiveIcon")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 22, height: 22)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// 展开态 trailing 窄槽：只放一个 16pt 状态小图标（倒计时钟 / 已到期感叹号），宽度严格受限
@available(iOS 16.2, *)
private struct YibeiExpandedTrailing: View {
    let state: YibeiLiveAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 20)) { timeline in
            let overdue = ybIsOverdue(state.dueAt, now: timeline.date)
            Image(systemName: overdue ? "exclamationmark.circle.fill" : "clock.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(overdue ? YBWidgetStyle.alertRed : YBWidgetStyle.orange)
                .frame(width: 20, height: 20)
        }
    }
}

/// 展开态 bottom 区域：所有文字与到期时间统一收在此处，宽度充裕；正文单行截断防撑高
@available(iOS 16.2, *)
private struct YibeiExpandedBottom: View {
    let state: YibeiLiveAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 20)) { timeline in
            let now = timeline.date
            let overdue = ybIsOverdue(state.dueAt, now: now)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("待办提醒")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(overdue ? YBWidgetStyle.alertInk : YBWidgetStyle.gold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text(ybDueText(state.dueAt, now: now))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(overdue ? .white : YBWidgetStyle.gold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(overdue ? YBWidgetStyle.alertRed : Color.white.opacity(0.12))
                        .clipShape(Capsule())
                }
                Text(state.todoText ?? "待办事项")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(overdue ? YBWidgetStyle.alertInk : .white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ybBottomBar(count: state.dueCount ?? 1, due: state.dueAt, now: now)
            }
            .padding(.top, 0)
            .frame(maxWidth: .infinity, maxHeight: 76, alignment: .leading)
            .clipped()
        }
    }
}

@available(iOS 16.2, *)
private struct YibeiCompactTrailing: View {
    let state: YibeiLiveAttributes.ContentState

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { timeline in
            let overdue = ybIsOverdue(state.dueAt, now: timeline.date)
            if overdue {
                // 紧凑态：已到期显示感叹号
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(YBWidgetStyle.alertInk)
            } else {
                // 紧凑态：未到期显示未完成待办数量
                Text("\(max(1, state.dueCount ?? 1))")
                    .font(.system(size: 14, weight: .heavy))
                    .monospacedDigit()
                    .foregroundColor(YBWidgetStyle.orange)
            }
        }
    }
}

// MARK: - Widget

@available(iOS 16.2, *)
struct YibeiLiveWidgetEntryView: View {
    let context: ActivityViewContext<YibeiLiveAttributes>

    private var hasTodo: Bool { context.state.hasTodo }

    var body: some View {
        if hasTodo {
            YibeiLockCardView(state: context.state)
        } else {
            // 1.54 正常不会出现空闲态；仅兜底旧版本残留活动，不展示应用图标空闲文案
            HStack(spacing: 10) {
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("医背 · 暂无未完成待办")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.86))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .activityBackgroundTint(YBWidgetStyle.background)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "yibei://app/index.html"))
        }
    }
}

@available(iOS 16.2, *)
struct YibeiLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: YibeiLiveAttributes.self) { context in
            YibeiLiveWidgetEntryView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    YibeiExpandedLeading()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.hasTodo {
                        YibeiExpandedTrailing(state: context.state)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.hasTodo {
                        YibeiExpandedBottom(state: context.state)
                    } else {
                        Text("医背 · 暂无未完成待办")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.86))
                    }
                }
            } compactLeading: {
                // 紧凑态：图标 + 感叹号/数量（数量在 compactTrailing）
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 21, height: 21)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
            } compactTrailing: {
                if context.state.hasTodo {
                    YibeiCompactTrailing(state: context.state)
                }
            } minimal: {
                // 最小态：仅图标
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .widgetURL(URL(string: "yibei://app/index.html"))
            .keylineTint(ybIsOverdue(context.state.dueAt, now: Date()) ? YBWidgetStyle.alertRed : YBWidgetStyle.orange)
        }
    }
}

@main
struct YibeiLiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        YibeiLiveWidget()
    }
}
