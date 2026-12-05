import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

/// The countdown of a timer Hench set (or an alarm's snooze) on the Lock Screen and in the Dynamic Island, the Live
/// Activity AlarmKit shows while it counts down. When it rings, the system's own alert takes over, with Stop and Repeat.
/// AlarmKit is iOS 26; before that the extension has nothing to show.

/// Hench's metadata on an alarm: the same type as the app's (modules/hench-device), which is how the system matches them.
@available(iOS 26.0, *)
struct HenchAlarm: AlarmMetadata {
  var kind: String
  var label: String?
}

@main
struct HenchAlarmsWidgets: WidgetBundle {
  var body: some Widget {
    // Work on the Mac (plugins/hench-live).
    WorkActivity()
    if #available(iOS 26.0, *) {
      AlarmCountdown()
    }
  }
}

@available(iOS 26.0, *)
struct AlarmCountdown: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: AlarmAttributes<HenchAlarm>.self) { context in
      LockScreenCountdown(attributes: context.attributes, mode: context.state.mode)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    } dynamicIsland: { context in
      let look = Look(context.attributes)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label(look.title, systemImage: look.symbol)
            .font(.headline)
            .foregroundStyle(look.tint)
            .lineLimit(1)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Remaining(mode: context.state.mode)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(look.tint)
        }
      } compactLeading: {
        Image(systemName: look.symbol).foregroundStyle(look.tint)
      } compactTrailing: {
        Remaining(mode: context.state.mode)
          .monospacedDigit()
          .frame(maxWidth: 56)
          .foregroundStyle(look.tint)
      } minimal: {
        Image(systemName: look.symbol).foregroundStyle(look.tint)
      }
    }
  }
}

/// What it's called, its symbol and Hench's blue.
@available(iOS 26.0, *)
struct Look {
  let title: String
  let symbol: String
  let tint: Color
  let isAlarm: Bool

  init(_ attributes: AlarmAttributes<HenchAlarm>) {
    isAlarm = attributes.metadata?.kind == "alarm"
    title = attributes.metadata?.label ?? (isAlarm ? "Alarm" : "Timer")
    symbol = isAlarm ? "alarm.fill" : "timer"
    tint = attributes.tintColor
  }
}

@available(iOS 26.0, *)
struct LockScreenCountdown: View {
  let attributes: AlarmAttributes<HenchAlarm>
  let mode: AlarmPresentationState.Mode

  var body: some View {
    let look = Look(attributes)
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Label(look.title, systemImage: look.symbol)
          .font(.headline)
          .lineLimit(1)
        if let note {
          Text(note).font(.subheadline).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 8)
      Remaining(mode: mode)
        .font(.system(size: 40, weight: .semibold, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(look.tint)
        .multilineTextAlignment(.trailing)
    }
  }

  private var note: String? {
    switch mode {
    case .paused: return "Paused"
    case .countdown: return Look(attributes).isAlarm ? "Snoozed" : nil
    default: return nil
    }
  }
}

/// The time left, counting down live; still while paused.
@available(iOS 26.0, *)
struct Remaining: View {
  let mode: AlarmPresentationState.Mode

  var body: some View {
    switch mode {
    case .countdown(let countdown):
      Text(timerInterval: countdown.startDate...max(countdown.startDate, countdown.fireDate), countsDown: true)
    case .paused(let paused):
      Text(Self.clock(paused.totalCountdownDuration - paused.previouslyElapsedDuration))
    case .alert:
      Image(systemName: "bell.fill")
    @unknown default:
      EmptyView()
    }
  }

  static func clock(_ interval: TimeInterval) -> String {
    let seconds = max(0, Int(interval.rounded()))
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    return hours > 0
      ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
      : String(format: "%d:%02d", minutes, seconds % 60)
  }
}
