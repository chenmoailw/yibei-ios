import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.2, *)
struct YibeiLiveWidgetEntryView: View {
    let context: ActivityViewContext<YibeiLiveAttributes>

    private var isTodo: Bool { context.state.hasDueTodo }

    var body: some View {
        HStack(spacing: 12) {
            Image("LiveIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if isTodo {
                    HStack(spacing: 6) {
                        Text("待办到期")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.45))
                        if let due = context.state.dueAt {
                            Text(due, style: .time)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white.opacity(0.78))
                        }
                    }
                    Text(context.state.todoText ?? "")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    if let n = context.state.dueCount, n > 1 {
                        Text("另有 \(n - 1) 项待办已到期")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.72))
                    }
                } else {
                    Text("医背")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                    Text("应用图标已显示在灵动岛")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(0.72))
                }
            }
            Spacer(minLength: 0)
            if isTodo {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.45))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .activityBackgroundTint(Color(red: 0.13, green: 0.39, blue: 0.34))
        .activitySystemActionForegroundColor(.white)
        .widgetURL(URL(string: "yibei://app/index.html"))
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
                    Image("LiveIcon")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.hasDueTodo {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.fill")
                                .font(.system(size: 10, weight: .semibold))
                            if let due = context.state.dueAt {
                                Text(due, style: .time)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                        }
                        .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.45))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.hasDueTodo {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(context.state.todoText ?? "")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                            if let n = context.state.dueCount, n > 1 {
                                Text("另有 \(n - 1) 项待办已到期")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("医背 · 学习中")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.86))
                    }
                }
            } compactLeading: {
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } compactTrailing: {
                if context.state.hasDueTodo {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(Color(red: 0.98, green: 0.80, blue: 0.45))
                } else {
                    Image("LiveIcon")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        .opacity(0.86)
                }
            } minimal: {
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .widgetURL(URL(string: "yibei://app/index.html"))
            .keylineTint(Color(red: 0.22, green: 0.72, blue: 0.62))
        }
    }
}

@main
struct YibeiLiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        YibeiLiveWidget()
    }
}
