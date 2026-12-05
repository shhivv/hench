import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Work on the Mac on the Lock Screen and in the Dynamic Island: what they asked, the step Hench is on, how long it's
/// been, and an approval it waits for, with Allow and Don't Allow when iCloud reaches the Mac and it isn't a purchase or
/// a deletion (those open Hench, for Face ID). Black and white, as the app is.
struct WorkActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: HenchWorkAttributes.self) { context in
      WorkLockScreen(context: context)
        .padding(16)
        .activityBackgroundTint(Color.black.opacity(0.8))
        .activitySystemActionForegroundColor(.white)
        .widgetURL(Work.link)
    } dynamicIsland: { context in
      let look = Work.Look(context.state)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack(spacing: 6) {
            HenchMark.sized(15)
            Text("Hench")
          }
          .font(.subheadline.weight(.semibold))
          .padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          if look.active {
            Text(context.attributes.startedAt, style: .timer)
              .font(.subheadline.monospacedDigit())
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.trailing)
              .frame(maxWidth: 64)
          } else if let symbol = look.symbol {
            Image(systemName: symbol).font(.subheadline)
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          WorkDetail(context: context)
            .padding(.horizontal, 4)
        }
      } compactLeading: {
        HenchMark.sized(15)
      } compactTrailing: {
        if context.state.approval != nil {
          Text("Allow?").font(.caption2.weight(.semibold))
        } else if look.active {
          Text(context.attributes.startedAt, style: .timer)
            .monospacedDigit()
            .frame(maxWidth: 44)
        } else if let symbol = look.symbol {
          Image(systemName: symbol)
        }
      } minimal: {
        if context.state.approval != nil {
          Image(systemName: "hand.raised.fill")
        } else {
          HenchMark.sized(14)
        }
      }
      .widgetURL(Work.link)
      .keylineTint(.white)
    }
  }
}

enum Work {
  static let link = URL(string: "hench://work")!

  struct Look {
    /// How it's going, when there's more to say than that Hench is on it: ended, or waiting.
    let symbol: String?
    let active: Bool

    init(_ state: HenchWorkAttributes.ContentState) {
      active = state.status == "running" || state.status == "waiting"
      switch state.status {
      case "done": symbol = "checkmark.circle.fill"
      case "failed": symbol = "exclamationmark.triangle.fill"
      case "stopped": symbol = "stop.circle.fill"
      case "waiting": symbol = state.approval != nil ? "hand.raised.fill" : "lock.fill"
      default: symbol = nil
      }
    }
  }
}

struct WorkLockScreen: View {
  let context: ActivityViewContext<HenchWorkAttributes>

  var body: some View {
    let look = Work.Look(context.state)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        HenchMark.sized(15)
        Text("Hench").fontWeight(.semibold)
        if let app = context.state.app {
          Text("· \(app)").foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 8)
        if look.active {
          Text(context.attributes.startedAt, style: .timer)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 64, alignment: .trailing)
        } else if let symbol = look.symbol {
          Image(systemName: symbol)
        }
      }
      .font(.subheadline)
      Text(context.attributes.title)
        .font(.headline)
        .lineLimit(1)
      WorkDetail(context: context)
    }
    .foregroundStyle(.white)
  }
}

/// The step, or the approval and its buttons.
struct WorkDetail: View {
  let context: ActivityViewContext<HenchWorkAttributes>

  var body: some View {
    if let approval = context.state.approval {
      VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(approval.title).font(.subheadline.weight(.semibold))
          if let detail = approval.detail, !detail.isEmpty {
            Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        if context.attributes.cloud, !approval.inApp, !context.isStale {
          HStack(spacing: 8) {
            Button(intent: answer(approval, allow: false)) {
              Text("Don’t Allow").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .tint(Color(white: 0.25))
            Button(intent: answer(approval, allow: true)) {
              Text("Allow").font(.subheadline.weight(.semibold)).foregroundStyle(.black).frame(maxWidth: .infinity)
            }
            .tint(.white)
          }
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
        } else {
          Link(destination: Work.link) {
            Label(approval.inApp ? "Open Hench to answer, with Face ID" : "Open Hench to answer", systemImage: "arrow.up.forward.app")
              .font(.subheadline.weight(.semibold))
          }
        }
      }
    } else {
      Text(context.isStale && Work.Look(context.state).active ? "Open Hench to see how it’s going" : context.state.line)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(2)
    }
  }

  private func answer(_ approval: HenchWorkAttributes.Approval, allow: Bool) -> AnswerHenchIntent {
    AnswerHenchIntent(approval: approval.id, task: context.attributes.task, mac: context.attributes.mac, allow: allow)
  }
}
