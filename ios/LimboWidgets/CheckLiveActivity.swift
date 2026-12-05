import ActivityKit
import SwiftUI
import WidgetKit

struct CheckLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CheckActivityAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Ink.page)
                .activitySystemActionForegroundColor(Ink.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("LIMBO")
                        .font(.mono(11))
                        .tracking(1.1)
                        .foregroundStyle(Ink.muted)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(CheckStage.name(context.state.stage))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Ink.text)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        StageTrack(stage: context.state.stage)
                        Text(context.state.detail)
                            .font(.system(size: 13))
                            .foregroundStyle(Ink.muted)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Mark()
            } compactTrailing: {
                Text(CheckStage.name(context.state.stage))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Ink.text)
            } minimal: {
                Mark()
            }
            .keylineTint(Ink.lilac)
        }
    }
}

private struct Mark: View {
    var body: some View {
        Text("L")
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Ink.lilac)
    }
}

private struct LockScreenView: View {
    let context: ActivityViewContext<CheckActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LIMBO · NOW")
                    .font(.mono(11))
                    .tracking(1.1)
                    .foregroundStyle(Ink.muted)
                Spacer()
                Text(context.attributes.topic)
                    .font(.system(size: 13))
                    .foregroundStyle(Ink.muted)
                    .lineLimit(1)
            }
            StageTrack(stage: context.state.stage)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Text(CheckStage.names[i])
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(i <= context.state.stage ? Ink.text : Ink.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(context.state.detail)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Ink.text)
                .lineLimit(2)
        }
        .padding(16)
    }
}
