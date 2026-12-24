import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.2, *)
struct YibeiLiveWidgetEntryView: View {
    let context: ActivityViewContext<YibeiLiveAttributes>

    var body: some View {
        HStack(spacing: 12) {
            Image("LiveIcon")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("医背")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                Text("应用图标已显示在灵动岛")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.72))
            }
            Spacer(minLength: 0)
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
                DynamicIslandExpandedRegion(.center) {
                    Image("LiveIcon")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("医背 · 学习中")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.86))
                }
            } compactLeading: {
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } compactTrailing: {
                Image("LiveIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    .opacity(0.86)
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