import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchHabitStore: NSObject {
    private(set) var snapshot: HabitWatchSnapshot
    fileprivate(set) var isReachable: Bool = false

    @ObservationIgnored
    private var engine: WatchHabitStoreEngine

    @ObservationIgnored
    private let isPreviewInstance: Bool

    @ObservationIgnored
    private lazy var sessionProxy = SessionDelegateProxy(owner: self)

    override init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("HabitsWatchStore", isDirectory: true)
        let engine = WatchHabitStoreEngine(storageDirectoryURL: dir)
        self.engine = engine
        self.snapshot = engine.snapshot
        self.isPreviewInstance = false
        super.init()

        activateConnectivity()
    }

    init(previewHabits: [WatchHabitRecord], referenceDate: Date = Date()) {
        let engine = WatchHabitStoreEngine(previewHabits: previewHabits, referenceDate: referenceDate)
        self.engine = engine
        self.snapshot = engine.snapshot
        self.isPreviewInstance = true
        super.init()
    }

    var orderedHabits: [WatchHabitRecord] {
        snapshot.orderedHabits
    }

    func summary(for date: Date) -> HabitWidgetSummary {
        snapshot.summary(referenceDate: date)
    }

    // MARK: - User Actions

    @discardableResult
    func toggleToday(habitID: UUID, now: Date = Date()) -> Bool {
        guard let result = engine.toggleToday(habitID: habitID, now: now) else {
            return false
        }
        snapshot = engine.snapshot
        sendMutationToPhone(result.mutation)
        return result.newState
    }

    func requestSnapshotFromPhone() {
        guard !isPreviewInstance, WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        // First inspect any latest receivedApplicationContext delivered in background
        if let contextData = session.receivedApplicationContext[HabitWatchConstants.contextSnapshotKey] as? Data {
            ingestIncomingSnapshotData(contextData)
        }

        guard session.isReachable else { return }
        Self.sendSnapshotRequest(owner: self)
    }

    // MARK: - Connectivity

    private func activateConnectivity() {
        guard !isPreviewInstance, WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = sessionProxy
        session.activate()
    }

    private func sendMutationToPhone(_ mutation: WatchHabitToggleMutation) {
        guard !isPreviewInstance, WCSession.isSupported() else { return }

        let mutationData: Data
        do {
            mutationData = try mutation.encodedData()
        } catch {
            HabitsLog.sync.error("Failed to encode Watch toggle mutation: \(error.localizedDescription, privacy: .public)")
            return
        }

        Self.sendMutationPayload(mutationData, owner: self)
    }

    /// Invokes `WCSession.sendMessage` from a `nonisolated` context so Swift 6 does not infer
    /// `@MainActor` isolation on WatchConnectivity's unannotated Objective-C completion blocks,
    /// which always execute on a background delegate queue.
    private nonisolated static func sendSnapshotRequest(owner: WatchHabitStore) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }

        session.sendMessage(
            [HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageRequestSnapshot],
            replyHandler: { [weak owner] reply in
                guard let data = reply[HabitWatchConstants.replySnapshotDataKey] as? Data else { return }
                Task { @MainActor [weak owner] in
                    owner?.ingestIncomingSnapshotData(data)
                }
            },
            errorHandler: { error in
                HabitsLog.sync.debug("Watch snapshot request failed: \(error.localizedDescription, privacy: .public)")
            }
        )
    }

    private nonisolated static func sendMutationPayload(_ mutationData: Data, owner: WatchHabitStore) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let payload: [String: Any] = [
            HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageMutation,
            HabitWatchConstants.messageMutationDataKey: mutationData
        ]

        if session.isReachable {
            session.sendMessage(
                payload,
                replyHandler: { [weak owner] reply in
                    guard let snapshotData = reply[HabitWatchConstants.replySnapshotDataKey] as? Data else { return }
                    Task { @MainActor [weak owner] in
                        owner?.ingestIncomingSnapshotData(snapshotData)
                    }
                },
                errorHandler: { error in
                    HabitsLog.sync.debug(
                        "Reachable Watch mutation sendMessage failed, falling back to transferUserInfo: \(error.localizedDescription, privacy: .public)"
                    )
                    WCSession.default.transferUserInfo([
                        HabitWatchConstants.messageTypeKey: HabitWatchConstants.messageMutation,
                        HabitWatchConstants.messageMutationDataKey: mutationData
                    ])
                }
            )
        } else {
            session.transferUserInfo(payload)
        }
    }

    fileprivate func handleActivation(isReachable: Bool, contextData: Data?) {
        self.isReachable = isReachable
        if let contextData {
            ingestIncomingSnapshotData(contextData)
        }
        // Flush any offline pending mutations queued before activation completed
        for mutation in engine.pendingMutations {
            sendMutationToPhone(mutation)
        }
        requestSnapshotFromPhone()
    }

    fileprivate func ingestIncomingSnapshotData(_ data: Data) {
        if engine.ingestIncomingSnapshotData(data) {
            snapshot = engine.snapshot
        }
    }
}

private final class SessionDelegateProxy: NSObject, WCSessionDelegate {
    weak var owner: WatchHabitStore?

    init(owner: WatchHabitStore) {
        self.owner = owner
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        if let error {
            HabitsLog.sync.error("Watch WCSession activation error: \(error.localizedDescription, privacy: .public)")
        }
        guard activationState == .activated else { return }
        let reachable = session.isReachable
        let contextData = session.receivedApplicationContext[HabitWatchConstants.contextSnapshotKey] as? Data
        Task { @MainActor [weak owner] in
            owner?.handleActivation(isReachable: reachable, contextData: contextData)
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor [weak owner] in
            owner?.isReachable = reachable
            if reachable {
                owner?.requestSnapshotFromPhone()
            }
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext[HabitWatchConstants.contextSnapshotKey] as? Data else { return }
        Task { @MainActor [weak owner] in
            owner?.ingestIncomingSnapshotData(data)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let data = message[HabitWatchConstants.replySnapshotDataKey] as? Data else { return }
        Task { @MainActor [weak owner] in
            owner?.ingestIncomingSnapshotData(data)
        }
    }
}
