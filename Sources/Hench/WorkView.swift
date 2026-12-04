import HenchLink
import AppKit
import SwiftUI

/// One piece of Hench's work in full: what they asked, how it went (live while it goes on), what it asks to be allowed,
/// the latest picture of the window it worked in, and its steps.
struct WorkView: View {
    @ObservedObject var work: WorkLog
    let record: WorkRecord

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(record.apps.prefix(3), id: \.name) { AppIcon(app: $0, size: 16) }
                Text(WorkText.title(record.request)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                if record.isLive {
                    Button(work.stopping.contains(record.id) ? "Stopping…" : "Stop") { work.stop(record) }
                        .buttonStyle(PillButtonStyle()).disabled(work.stopping.contains(record.id))
                        .help("Stops what Hench is doing on this computer")
                        .transition(.opacity)
                }
            }
            .moves(with: record.isLive, within: record.id)
            .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 12)
            .frame(height: 52, alignment: .bottom)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            // Over the list: on macOS 26 a scroll view draws its content past its top edge, into the toolbar's area.
            .background(Theme.background)
            .zIndex(1)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    asked
                    OutcomeCard(record: record)
                    if let pending = record.pending {
                        ApprovalCard(approval: pending, deciding: pending.approvalID.map(work.deciding.contains) ?? false,
                                     answer: { work.answer(pending, allow: $0) })
                            .id(pending.id)
                            .arrives()
                    }
                    ForEach(record.notices, id: \.id) { notice in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.attention)
                            Text(notice.text ?? "").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .arrives()
                    }
                    if let picture = work.picture(for: record) { PictureView(picture: picture, live: record.isLive).transition(.opacity) }
                    steps
                }
                .moves(with: record.pending?.id, within: record.id)
                .moves(with: record.notices.count, within: record.id)
                .moves(with: work.picture(for: record) != nil, within: record.id)
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            .clipped()
        }
    }

    private var asked: some View {
        VStack(alignment: .leading, spacing: 8) {
            label("You asked")
            Text(record.request).font(.display(19)).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let opening = record.opening {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Hench").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
                    Text(opening).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineSpacing(2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            label(WorkText.stepCount(record.steps.count))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(record.entries.enumerated()), id: \.element.id) { index, entry in
                    VStack(alignment: .leading, spacing: 0) {
                        if index > 0 { Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 42) }
                        switch entry {
                        case .step(let step): StepRow(step: step, look: StepLook(step, in: record.state))
                        case .approval(let approval): ApprovalRow(approval: approval)
                        }
                    }
                    .arrives(from: .bottom)
                }
            }
            .background(Theme.shape.fill(Theme.surface))
            .overlay(Theme.shape.stroke(Theme.border))
        }
        .moves(with: record.entries.count, within: record.id)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.tertiary)
    }
}

/// How it is going or how it ended, and Hench's words about it.
private struct OutcomeCard: View {
    let record: WorkRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack { icon }
                Text(WorkText.outcome(record)).font(.system(size: 13, weight: .semibold)).contentTransition(.opacity)
                Spacer()
                timing.font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.tertiary)
            }
            if let words = record.isLive ? (record.note ?? record.current?.title) : (record.reply ?? record.error) {
                Text(MarkdownText.attributed(words)).font(.system(size: 14)).lineSpacing(2).textSelection(.enabled)
                    .foregroundStyle(record.isLive ? Theme.secondary : Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.shape.fill(Theme.surface))
        .overlay(Theme.shape.stroke(record.isLive ? Theme.accent.opacity(0.4) : Theme.border))
        .moves(with: record.wordsChange, within: record.id)
    }

    @ViewBuilder private var icon: some View {
        switch record.state {
        case .working: ProgressView().controlSize(.small).swaps()
        case .waiting: Image(systemName: "hand.raised.fill").font(.system(size: 12)).foregroundStyle(Theme.attention).swaps()
        case .locked: Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.secondary).swaps()
        case .done: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.success).swaps()
        case .failed: Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.failure).swaps()
        case .stopped: Image(systemName: "stop.fill").font(.system(size: 10)).foregroundStyle(Theme.tertiary).swaps()
        }
    }

    @ViewBuilder private var timing: some View {
        let started = Date(milliseconds: record.startedAt)
        if record.isLive {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(WorkText.clock(Int64(context.date.timeIntervalSince(started) * 1000)))
            }
        } else if let duration = record.durationMs {
            Text("\(WorkText.when(started)) · took \(WorkText.duration(duration))")
        } else {
            Text(WorkText.when(started))
        }
    }
}

/// What Hench asks to be allowed, answered here as on the iPhone.
private struct ApprovalCard: View {
    let approval: LinkEvent
    let deciding: Bool
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 12)).foregroundStyle(Theme.attention)
                Text(approval.title ?? "Allow this?").font(.system(size: 14, weight: .semibold))
            }
            if let detail = approval.detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Allow") { answer(true) }.buttonStyle(PillButtonStyle(prominent: true))
                Button("Don’t Allow") { answer(false) }.buttonStyle(PillButtonStyle())
                Spacer()
                ZStack(alignment: .trailing) {
                    if deciding {
                        ProgressView().controlSize(.small).transition(.opacity)
                    } else if let expires = approval.expiresAt {
                        Text("Waits until \(Date(milliseconds: expires).formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 11)).foregroundStyle(Theme.tertiary)
                            .transition(.opacity)
                    }
                }
            }
            .disabled(deciding)
            .moves(with: deciding)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.shape.fill(Theme.surface))
        .overlay(Theme.shape.stroke(Theme.attention.opacity(0.5)))
    }
}

private struct PictureView: View {
    let picture: WorkLog.Picture
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Image(nsImage: picture.image).resizable().aspectRatio(contentMode: .fit)
                    .id(picture.at)
                    .transition(.opacity)
            }
            .frame(maxHeight: 360)
            .clipShape(Theme.shape)
            .overlay(Theme.shape.stroke(Theme.border))
            .animation(Motion.picture, value: picture.at)
            HStack(spacing: 6) {
                if live && picture.live {
                    Circle().fill(Theme.failure).frame(width: 6, height: 6)
                    Text("Live").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                }
                Text(caption).font(.system(size: 11)).foregroundStyle(Theme.tertiary).lineLimit(1)
            }
        }
    }

    private var caption: String {
        let place = [picture.app, picture.window].filter { !$0.isEmpty }.joined(separator: " — ")
        let time = picture.at.formatted(date: .omitted, time: .shortened)
        return place.isEmpty ? time : "\(place) · \(time)"
    }
}

private struct StepRow: View {
    let step: LinkEvent
    let look: StepLook

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if WorkFold.isWeb(step.tool) {
                    Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(Theme.secondary).frame(width: 18, height: 18)
                } else {
                    AppIcon(app: step.app, size: 18)
                }
            }
            .opacity(quiet ? 0.55 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title ?? "A step").font(.system(size: 13, weight: look == .running ? .semibold : .regular))
                    .foregroundStyle(quiet ? Theme.secondary : Theme.text)
                if let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(look == .failed ? Theme.failure : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let detail = step.detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            ZStack { status }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .moves(with: look)
    }

    private var quiet: Bool { look == .workedAround || look == .retrying || look == .stopped }

    private var note: String? {
        switch look {
        case .workedAround: "Tried another way"
        case .retrying: "Trying another way"
        case .failed, .stopped: step.error
        default: nil
        }
    }

    @ViewBuilder private var status: some View {
        switch look {
        case .running: ProgressView().controlSize(.mini).swaps()
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.success).swaps()
        case .workedAround, .retrying:
            Image(systemName: "arrow.turn.down.right").font(.system(size: 11)).foregroundStyle(Theme.tertiary).swaps()
        case .failed: Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.failure).swaps()
        case .stopped: Image(systemName: "minus.circle.fill").font(.system(size: 13)).foregroundStyle(Theme.tertiary).swaps()
        }
    }
}

private struct ApprovalRow: View {
    let approval: LinkEvent

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint).replacesSymbol()
                .frame(width: 18, height: 18).background(Theme.smallShape.fill(Theme.raised))
            VStack(alignment: .leading, spacing: 2) {
                Text((approval.title ?? "Allow this?").replacingOccurrences(of: #"\?+\s*$"#, with: "", options: .regularExpression))
                    .font(.system(size: 13))
                Text(WorkText.approval(approval.status)).font(.system(size: 11))
                    .foregroundStyle(approval.status == "pending" ? Theme.attention : Theme.secondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .moves(with: approval.status)
    }

    private var symbol: String {
        switch approval.status {
        case "pending": "hand.raised.fill"
        case "approved": "checkmark.shield.fill"
        case "denied": "xmark.shield.fill"
        default: "clock.badge.xmark"
        }
    }

    private var tint: Color {
        switch approval.status {
        case "pending": Theme.attention
        case "approved": Theme.success
        case "denied": Theme.failure
        default: Theme.tertiary
        }
    }
}
