import ActivityKit
import SwiftUI
import WidgetKit

struct TranslationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TranslationActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 4) {
                Text("屏幕翻译").font(.caption).foregroundStyle(.secondary)
                Text(context.state.translation)
                    .font(.body.weight(.semibold))
                    .lineLimit(4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.translation)
                        .font(.body.weight(.semibold))
                        .lineLimit(4)
                }
            } compactLeading: {
                Text("译").font(.caption.weight(.bold))
            } compactTrailing: {
                Image(systemName: "character.bubble")
            } minimal: {
                Text("译").font(.caption.weight(.bold))
            }
        }
    }
}

@main
struct LiveActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        TranslationLiveActivity()
    }
}
