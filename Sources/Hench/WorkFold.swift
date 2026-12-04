import HenchLink
import Foundation

/// One piece of Hench's work on this computer: a message it answered by taking steps here (or by asking first), read
/// the way the phone reads its work bubble (Mobile/src/state/fold.ts).
struct WorkRecord: Identifiable, Equatable {
    enum State: Equatable {
        case working
        /// Working, and waiting for the person to allow something.
        case waiting
        /// Waiting for this computer to be unlocked: it needs the screen, and goes on by itself once unlocked.
        case locked
        case done
        case stopped
        case failed
    }

    /// A step, or an approval it asked for, in the order they happened.
    enum Entry: Equatable, Identifiable {
        case step(LinkEvent)
        case approval(LinkEvent)

        var event: LinkEvent {
            switch self {
            case .step(let event), .approval(let event): event
            }
        }

        var id: String { event.id }
    }

    let taskID: String
    let threadID: String
    var id: String { taskID }
    /// What they asked: the messages it answered, in order.
    var request: String
    /// What Hench said before its first step.
    var opening: String?
    var entries: [Entry]
    var state: State
    /// The apps its steps worked in, in order of first use.
    var apps: [LinkApp]
    var startedAt: Int64
    /// Known once it ended.
    var endedAt: Int64?
    /// While it works: what Hench said since its latest step, if anything (it reads better than the step).
    var note: String?
    /// Once it ended: what Hench said after its last step.
    var reply: String?
    /// Why it couldn't finish.
    var error: String?
    /// An approval waiting for the person.
    var pending: LinkEvent?
    /// What Hench warned about while doing it (a missing permission, a locked screen).
    var notices: [LinkEvent]

    var steps: [LinkEvent] {
        entries.compactMap { entry in
            if case .step(let step) = entry { return step }
            return nil
        }
    }

    var isLive: Bool { state == .working || state == .waiting || state == .locked }

    /// The step running now, or else the latest.
    var current: LinkEvent? { steps.last { $0.status == "running" } ?? steps.last }

    var durationMs: Int64? { endedAt.map { max(0, $0 - startedAt) } }
}

enum WorkFold {
    /// Hench's work on this computer across threads: what is live first, then the newest. `interrupted` are tasks
    /// whose events still say they run, though Hench quit while they did.
    static func records(in threads: [LinkThread], interrupted: Set<String> = []) -> [WorkRecord] {
        threads.flatMap { records(in: $0, interrupted: interrupted) }.sorted { a, b in
            a.isLive != b.isLive ? a.isLive : a.startedAt > b.startedAt
        }
    }

    /// A thread's tasks that worked on this computer, oldest first.
    ///
    /// - A task is work here once it takes a step that isn't on the web, or asks to be allowed something. Steps whose
    ///   result Hench says in words (follow-ups, reminders, the weather, places, the iPhone's timers and links) are not
    ///   shown at all; a task that only searched the web is not work here.
    /// - Words before its first step are what Hench said it would do; words between steps narrate the work, and only the
    ///   newest, after its latest step, shows while it works; words after its last step, once it ended, are the reply.
    static func records(in thread: LinkThread, interrupted: Set<String> = []) -> [WorkRecord] {
        let events = thread.events
        var spans: [String: (first: Int, last: Int)] = [:]
        var order: [String] = []
        var tasks: [String: LinkEvent] = [:]
        for (index, event) in events.enumerated() {
            guard let taskID = event.taskID else { continue }
            if event.kind == "task" { tasks[taskID] = event }
            guard isWork(event) else { continue }
            if let span = spans[taskID] {
                spans[taskID] = (span.first, index)
            } else {
                spans[taskID] = (index, index)
                order.append(taskID)
            }
        }

        var requests: [String: [String]] = [:]
        var entries: [String: [WorkRecord.Entry]] = [:]
        var onComputer: Set<String> = []
        var openings: [String: [String]] = [:]
        var replies: [String: [String]] = [:]
        var notes: [String: String] = [:]
        var notices: [String: [LinkEvent]] = [:]
        for (index, event) in events.enumerated() {
            guard let taskID = event.taskID else { continue }
            let text = (event.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch event.kind {
            case "user":
                if !text.isEmpty { requests[taskID, default: []].append(text) }
            case "step", "approval":
                guard isWork(event) else { continue }
                entries[taskID, default: []].append(event.kind == "step" ? .step(event) : .approval(event))
                if event.kind == "approval" || !isWeb(event.tool) { onComputer.insert(taskID) }
            case "assistant":
                guard let span = spans[taskID], !text.isEmpty else { continue }
                // Words between steps narrate them, and the steps show the work; only the newest words, after the
                // latest step, show while it works.
                if index < span.first {
                    openings[taskID, default: []].append(text)
                } else if index > span.last {
                    if tasks[taskID]?.status == "running", !interrupted.contains(taskID) {
                        notes[taskID] = text
                    } else {
                        replies[taskID, default: []].append(text)
                    }
                }
            case "notice":
                notices[taskID, default: []].append(event)
            default:
                break
            }
        }

        return order.compactMap { taskID in
            guard onComputer.contains(taskID), let taskEntries = entries[taskID] else { return nil }
            let task = tasks[taskID]
            let steps = taskEntries.compactMap { entry -> LinkEvent? in
                if case .step(let step) = entry { return step }
                return nil
            }
            let running = isRunning(taskID, task: task, entries: taskEntries, interrupted: interrupted)
            let pending = running ? taskEntries.last { $0.event.kind == "approval" && $0.event.status == "pending" }?.event : nil
            let state: WorkRecord.State
            if running {
                state = pending == nil ? .working : .waiting
            } else {
                switch task?.status {
                case "waiting": state = .locked
                case "failed": state = .failed
                // Still "running": Hench quit while it did.
                case "stopped", "running": state = .stopped
                default: state = .done
                }
            }
            let startedAt = task?.startedAt ?? taskEntries[0].event.at
            let ended = !running && state != .locked
            var endedAt = ended ? task?.endedAt : nil
            if ended, endedAt == nil, task?.status != "running", let last = steps.last {
                endedAt = last.at + Int64(last.elapsedMs ?? 0)
            }
            let fallback = thread.title.isEmpty ? "Something you asked for" : thread.title
            return WorkRecord(taskID: taskID, threadID: thread.id, request: requests[taskID]?.joined(separator: "\n") ?? fallback,
                              opening: openings[taskID]?.joined(separator: "\n\n"), entries: taskEntries, state: state,
                              apps: apps(of: steps), startedAt: startedAt, endedAt: endedAt, note: running ? notes[taskID] : nil,
                              reply: ended ? replies[taskID]?.joined(separator: "\n\n") : nil,
                              error: state == .failed ? task?.error : nil, pending: pending, notices: notices[taskID] ?? [])
        }
    }

    /// What Hench is answering when it runs but hasn't worked on this computer yet (it may only reply in words): the
    /// message it answers.
    static func answering(in threads: [LinkThread], records: [WorkRecord], interrupted: Set<String> = []) -> String? {
        for thread in threads {
            for event in thread.events where event.kind == "task" && event.status == "running" {
                guard let taskID = event.taskID, !interrupted.contains(taskID), !records.contains(where: { $0.taskID == taskID }) else { continue }
                let asked = thread.events.filter { $0.kind == "user" && $0.taskID == taskID }.compactMap { event in
                    event.text?.isEmpty == false ? event.text : (event.images?.isEmpty == false ? "Photo" : nil)
                }
                return asked.isEmpty ? "" : asked.joined(separator: "\n")
            }
        }
        return nil
    }

    /// Tasks whose events say they run when Hench knows of none running: Hench quit while they did.
    static func interrupted(in threads: [LinkThread], running: String?) -> Set<String> {
        Set(threads.flatMap(\.events).filter { $0.kind == "task" && $0.status == "running" && $0.taskID != running }.compactMap(\.taskID))
    }

    /// A step or an approval that shows as work: not one whose result Hench only says in words.
    static func isWork(_ event: LinkEvent) -> Bool {
        event.kind == "approval" || (event.kind == "step" && !isQuiet(event.tool))
    }

    static func isQuiet(_ tool: String?) -> Bool { tool.map(LinkThread.quietTools.contains) ?? false }
    static func isWeb(_ tool: String?) -> Bool { tool.map(LinkThread.webTools.contains) ?? false }

    private static func isRunning(_ taskID: String, task: LinkEvent?, entries: [WorkRecord.Entry], interrupted: Set<String>) -> Bool {
        if interrupted.contains(taskID) { return false }
        if let task { return task.status == "running" }
        // No task event (yet): running while a step runs or an approval waits.
        return entries.contains { $0.event.status == "running" || $0.event.status == "pending" }
    }

    /// The apps steps worked in, in order of first use.
    static func apps(of steps: [LinkEvent]) -> [LinkApp] {
        var apps: [LinkApp] = []
        for step in steps {
            guard let app = step.app, !app.name.isEmpty, !apps.contains(where: { $0.name == app.name }) else { continue }
            apps.append(app)
        }
        return apps
    }
}

// MARK: How work reads

/// How a step reads, given how its work is going. A step that failed in work that still finished was worked around
/// (Hench found another way), so it isn't shown as a failure; while the work goes on it may yet be.
enum StepLook: Equatable {
    case running, done, workedAround, retrying, failed, stopped

    init(_ step: LinkEvent, in state: WorkRecord.State) {
        let live = state == .working || state == .waiting
        switch step.status {
        case "running":
            self = live ? .running : .stopped
        case "failed":
            switch state {
            case .done: self = .workedAround
            case .working, .waiting, .locked: self = .retrying
            case .stopped: self = .stopped
            case .failed: self = .failed
            }
        default:
            self = .done
        }
    }
}

enum WorkText {
    /// "in Mail", "in Mail and Safari", "in Mail, Safari and one more app", or nothing.
    static func inApps(_ apps: [String]) -> String {
        switch apps.count {
        case 0: return ""
        case 1: return " in \(apps[0])"
        case 2: return " in \(apps[0]) and \(apps[1])"
        default:
            let more = apps.count - 2
            return " in \(apps[0]), \(apps[1]) and \(more == 1 ? "one more app" : "\(more) more apps")"
        }
    }

    /// How it is going or how it ended, and where: "Done in Mail and Safari".
    static func outcome(_ record: WorkRecord) -> String {
        let place = inApps(record.apps.map(\.name))
        switch record.state {
        case .working: return "Working\(place)"
        case .waiting: return "Waiting for you"
        case .locked: return "Waiting for this computer to be unlocked"
        case .done: return "Done\(place)"
        case .failed: return "Couldn’t finish\(place)"
        case .stopped: return "Stopped"
        }
    }

    static func stepCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "step" : "steps")"
    }

    /// One line for the list: "Done in Mail · 4 steps"; the current step while it works.
    static func line(_ record: WorkRecord) -> String {
        switch record.state {
        case .working: return record.note ?? record.current?.title ?? outcome(record)
        case .waiting: return record.pending?.title ?? outcome(record)
        case .locked: return outcome(record)
        default: return "\(outcome(record)) · \(stepCount(record.steps.count))"
        }
    }

    /// The first line of what they asked, for a title.
    static func title(_ request: String) -> String {
        let line = request.split(whereSeparator: \.isNewline).first.map(String.init) ?? request
        return line.isEmpty ? "Something you asked for" : line
    }

    /// "41s", "2m 5s", "1h 4m".
    static func duration(_ ms: Int64) -> String {
        let seconds = Int(max(0, (Double(ms) / 1000).rounded()))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return seconds % 60 == 0 ? "\(minutes)m" : "\(minutes)m \(seconds % 60)s" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// When it happened, as a list says it: "2:41 PM" today, "Yesterday", then "Mar 4".
    static func when(_ date: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "0:07", "12:30": a running clock.
    static func clock(_ ms: Int64) -> String {
        let seconds = Int(max(0, ms / 1000))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// How a decision on an approval reads.
    static func approval(_ status: String?) -> String {
        switch status {
        case "pending": return "Waiting for you"
        case "approved": return "You allowed it"
        case "denied": return "You didn’t allow it"
        default: return "No answer in time"
        }
    }
}
