import HenchLink
import AppKit

/// What Hench's window shows: the work Hench does on this computer, as the conversation phones see goes on. It follows
/// that conversation in this process (`LinkCoordinator.watch`), and stops work or answers approvals for the person
/// at the computer. Texting Hench happens on the iPhone.
@MainActor
final class WorkLog: ObservableObject {
    struct Picture {
        let image: NSImage
        let app: String
        let window: String
        let at: Date
        /// Taken while the work went on, not when it asked to be allowed something.
        let live: Bool
    }

    @Published private(set) var records: [WorkRecord] = []
    /// A message Hench is answering without working on this computer (yet): it may only reply in words.
    @Published private(set) var answering: String?
    @Published private(set) var status: LinkStatus?
    /// The record the person picked; nil follows the newest.
    @Published private(set) var selection: String?
    /// The latest picture of the window each piece of work was in, taken while it worked and this window was open.
    @Published private(set) var pictures: [String: Picture] = [:]
    /// Work being stopped, and approvals being answered, until Hench says how it went.
    @Published private(set) var stopping: Set<String> = []
    @Published private(set) var deciding: Set<String> = []
    /// Why the last stop or answer didn't go through.
    @Published var problem: String?

    /// Whether the window is on screen, so pictures are taken only while someone can see them.
    var isShowing: () -> Bool = { false }

    private var link: LinkCoordinator?
    private var threads: [String: LinkThread] = [:]
    /// Tasks still marked running when this window started following, though none ran: Hench quit while they did.
    private var interrupted: Set<String> = []
    private var folding: Task<Void, Never>?
    private var loops: [Task<Void, Never>] = []
    /// Pictures that came with approvals, decoded once.
    private var approvalPictures: [String: Picture] = [:]

    static let pictureInterval: TimeInterval = 1.5

    var selected: WorkRecord? { records.first { $0.id == selection } ?? records.first }

    func select(_ id: String) {
        // Picking the newest goes back to following it, so new work shows as it starts.
        selection = id == records.first?.id ? nil : id
    }

    func follow(_ link: LinkCoordinator) {
        guard self.link == nil else { return }
        self.link = link
        loops = [
            Task { [weak self] in
                let (threads, status, changes) = await link.watch()
                self?.begin(threads, status)
                for await change in changes {
                    guard let self else { return }
                    self.apply(change)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.takePicture()
                    try? await Task.sleep(nanoseconds: UInt64(Self.pictureInterval * 1_000_000_000))
                }
            },
        ]
    }

    private func begin(_ threads: [LinkThread], _ status: LinkStatus) {
        self.threads = Dictionary(threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.status = status
        interrupted = WorkFold.interrupted(in: threads, running: status.runningTask?.taskID)
        fold()
    }

    private func apply(_ change: LinkChange) {
        switch change {
        case .event(let threadID, let event, let summary):
            var thread = threads[threadID] ?? LinkThread(id: threadID, title: summary.title, kind: summary.kind, parent: summary.parent,
                                                         now: summary.createdAt)
            if let index = thread.events.lastIndex(where: { $0.id == event.id }) {
                thread.events[index] = event
            } else {
                thread.events.append(event)
            }
            threads[threadID] = thread
        case .threadDeleted(let id):
            threads[id] = nil
        case .status(let status):
            self.status = status
            return
        case .frame:
            return
        }
        // Words stream in many small changes: fold once they settle for a moment.
        guard folding == nil else { return }
        folding = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            self?.folding = nil
            self?.fold()
        }
    }

    private func fold() {
        let all = Array(threads.values)
        records = WorkFold.records(in: all, interrupted: interrupted)
        answering = WorkFold.answering(in: all, records: records, interrupted: interrupted)
        let ids = Set(records.map(\.id))
        if let selection, !ids.contains(selection) { self.selection = nil }
        stopping.formIntersection(records.filter(\.isLive).map(\.id))
        deciding.formIntersection(records.compactMap { $0.pending?.approvalID })
        // The newest pictures are kept, for what is still listed.
        let kept = records.prefix(40).map(\.id)
        pictures = pictures.filter { kept.contains($0.key) }
    }

    // MARK: Pictures

    /// The latest picture of the window it worked in: one taken while it worked, or the one it showed when it asked.
    func picture(for record: WorkRecord) -> Picture? {
        let asked = record.entries.last { $0.event.kind == "approval" && $0.event.image != nil }?.event
        if let live = pictures[record.id], asked.map({ live.at.timeIntervalSince1970 * 1000 >= Double($0.at) }) ?? true { return live }
        guard let asked, let image = asked.image else { return pictures[record.id] }
        if let decoded = approvalPictures[asked.id] { return decoded }
        guard let data = Data(base64Encoded: image), let decoded = NSImage(data: data) else { return pictures[record.id] }
        let picture = Picture(image: decoded, app: asked.app?.name ?? "", window: "", at: Date(milliseconds: asked.at), live: false)
        approvalPictures[asked.id] = picture
        return picture
    }

    private func takePicture() async {
        guard let link, isShowing(), records.contains(where: \.isLive) else { return }
        guard let frame = await link.livePicture(), let image = NSImage(data: frame.jpeg) else { return }
        pictures[frame.taskID] = Picture(image: image, app: frame.app, window: frame.window, at: Date(milliseconds: frame.at), live: true)
    }

    // MARK: Acting from this computer

    func stop(_ record: WorkRecord) {
        guard let link, record.isLive, !stopping.contains(record.id) else { return }
        stopping.insert(record.id)
        Task {
            do {
                try await link.stopTask(record.taskID)
            } catch {
                stopping.remove(record.id)
                problem = "Hench had already finished this."
            }
        }
    }

    func answer(_ approval: LinkEvent, allow: Bool) {
        guard let link, let id = approval.approvalID, !deciding.contains(id) else { return }
        deciding.insert(id)
        Task {
            // A purchase or a deletion: Touch ID or the password first, as Face ID on the iPhone.
            if allow, OwnerCheck.needed(approval.risks ?? []) {
                guard await OwnerCheck.confirm(approval.title ?? "this") else {
                    deciding.remove(id)
                    return
                }
            }
            do {
                try await link.answerApproval(id, approve: allow)
            } catch {
                deciding.remove(id)
                problem = (error as? LinkError)?.message ?? "That didn’t go through. Try again."
            }
        }
    }
}

extension Date {
    init(milliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}
