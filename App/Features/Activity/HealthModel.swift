import Foundation
import Observation
import SwiftUI
import TrackerDomain

/// Totals read from Apple Health. Only read, never written, and never part of the diary.
///
/// Nothing is requested before the person taps "Connect". Energy and weight are two separate choices.
@Observable
final class HealthModel: DiaryService {
    enum Problem: Hashable {
        /// The device has no Health, or Health is restricted on it.
        case unavailable
        /// Health stays encrypted until the phone is unlocked.
        case locked
        case diskFull
        case failed(code: Int)
    }

    /// What can be said about energy and movement.
    enum State: Hashable {
        case notConnected
        /// The first read is still running.
        case reading
        /// Health answered with nothing. It never says whether nothing was recorded or reading is switched off.
        case nothingReadable
        case problem(Problem)
        case ready(refreshed: Date)
    }

    /// The only things kept outside the encrypted cache: what the person agreed to read. Never any data.
    private enum Choice {
        static let activity = "health.readsActivity"
        static let weight = "health.readsWeight"
    }

    private static let activityMetrics: Set<HealthMetric> = [
        .activeEnergy, .restingEnergy, .steps, .exerciseMinutes, .workouts,
    ]
    private static let pauses: (first: Duration, longest: Duration) = (.seconds(5), .seconds(300))

    /// What was read so far. `nil` until the person connected Health.
    private(set) var snapshot: HealthSnapshot?
    /// Why the last attempt failed. Numbers read earlier stay on screen with their time.
    private(set) var problem: Problem?
    private(set) var readsActivity = false
    private(set) var readsWeight = false
    private(set) var isAvailable = true
    /// Zone and metrics behind the snapshot. When it changes, every day on screen has to be read again.
    private(set) var basis: HealthSnapshot.Basis?
    private var runningReads = 0

    @ObservationIgnored private var source: HealthSource?
    @ObservationIgnored private var sync: HealthSync?
    @ObservationIgnored private var feed: Task<Void, Never>?
    /// The feed broke. It starts again after a pause, or at once when the app comes to the front.
    @ObservationIgnored private var isFeedBroken = false
    /// Days on screen that could not be read. They are read as soon as anything else could be.
    @ObservationIgnored private var missed: Set<DayRange> = []
    /// Answers Health whenever it wakes the app.
    @ObservationIgnored private var listening: Task<Void, Never>?

    /// Health can start the app in the background, without a window and long before the diary is open. It waits for an
    /// answer from the first moment, and stops waking an app that does not give one.
    init() {
        let launch = LaunchConfiguration.current()
        guard !launch.usesFakeServices else { return }
        use(HealthSource.current(usesFakeServices: false), clock: launch.clock)
    }

    var isReading: Bool { runningReads > 0 }
    /// Totals of energy and movement, as long as the person wants them.
    var activity: HealthSnapshot? { readsActivity ? snapshot : nil }
    /// Weights from Health, as long as the person wants them.
    var weights: [WeightEntry] { readsWeight ? snapshot?.weightEntries ?? [] : [] }

    var state: State {
        guard readsActivity else { return isAvailable ? .notConnected : .problem(.unavailable) }
        if let snapshot, let refreshed = snapshot.lastRefresh, snapshot.hasActivity { return .ready(refreshed: refreshed) }
        if let problem { return .problem(problem) }
        // What was read for an earlier choice says nothing about this one.
        return snapshot?.lastRefresh == nil || snapshot?.basis != basis ? .reading : .nothingReadable
    }

    /// What is connected, in a word or two.
    var connection: String { tr(readsActivity ? "health.connected" : readsWeight ? "health.weightOnly" : "health.notConnected") }

    /// Says so while weights of these days may exist that nobody has read. Nothing else can be said about them then.
    func unreadWeights(in days: DayRange) -> String? {
        guard readsWeight, snapshot?.basis != basis || days.days.contains(where: { snapshot?[$0] == nil }) else { return nil }
        return tr(problem == nil ? "health.reading" : "health.notRead")
    }

    /// The same for one day. Numbers of other days do not mean that this one has been read.
    func state(on day: LocalDate) -> State {
        guard case .ready = state, snapshot?[day] == nil else { return state }
        return problem.map(State.problem) ?? .reading
    }

    // MARK: Service

    func start(in app: AppModel) async {
        // Looked up again when the launch found no choice. iOS can prepare the app before the phone was ever unlocked,
        // and then nothing can be read yet.
        if sync == nil { use(HealthSource.current(usesFakeServices: app.usesFakeServices), clock: app.clock) }
        await open(in: app)
    }

    func diaryChanged(in app: AppModel) async {
        guard let basis, basis.zoneID != app.calendar.zoneID else { return }
        // Totals grouped into the days of another zone belong to other days.
        snapshot = nil
        await open(in: app)
    }

    func becameActive(in app: AppModel) async {
        guard let sync, let basis else { return }
        // Normally `diaryChanged` has seen a new zone already.
        guard basis.zoneID == app.calendar.zoneID else { return await diaryChanged(in: app) }
        // The phone is open now, whatever the last attempt met.
        if problem == .locked { problem = nil }
        // Reading can take a while, and reminders and shared pictures wait behind this.
        if isFeedBroken { follow(sync, startingWith: .foreground) } else { Task { await read(.foreground) } }
    }

    func erase() async throws {
        forget()
        try await source?.erase()
    }

    // MARK: Choices

    /// Shows the system sheet, then reads. Health does not report the answer: only the numbers can tell.
    func connectActivity(in app: AppModel) async throws { try await choose(activity: true, weight: readsWeight, in: app) }

    func setReadsWeight(_ reads: Bool, in app: AppModel) async throws {
        try await choose(activity: readsActivity, weight: reads, in: app)
    }

    /// Forgets the imported totals. Apple Health keeps its own data and its own permission.
    func disconnectActivity(in app: AppModel) async throws { try await choose(activity: false, weight: readsWeight, in: app) }

    private func choose(activity: Bool, weight: Bool, in app: AppModel) async throws {
        guard let source else { return }
        let wanted = Self.metrics(activity: activity, weight: weight)
        let current = metrics
        if wanted.isSuperset(of: current) {
            try await source.reader.requestAccess(to: wanted.subtracting(current))
        } else {
            // Withdrawn numbers go at once, from the screen and from the disk. What is still wanted is read again.
            close()
            try await source.erase()
            self.source = HealthSource.current(usesFakeServices: app.usesFakeServices)
        }
        remember(activity: activity, weight: weight)
        await open(in: app)
        listen()
    }

    private func forget() {
        close()
        remember(activity: false, weight: false)
        listen()
    }

    private func remember(activity: Bool, weight: Bool) {
        readsActivity = activity
        readsWeight = weight
        for (key, isChosen) in [(Choice.activity, activity), (Choice.weight, weight)] {
            if isChosen { source?.choices.set(true, forKey: key) } else { source?.choices.removeObject(forKey: key) }
        }
    }

    private static func metrics(activity: Bool, weight: Bool) -> Set<HealthMetric> {
        (activity ? activityMetrics : []).union(weight ? [.bodyMass] : [])
    }

    // MARK: Reading

    /// Reads the days of a period that were never read, or may be out of date.
    func show(_ range: DayRange) async { await read(.show(range)) }

    /// Reads a period again because the person asked for it.
    func refresh(_ range: DayRange) async { await read(.refresh(range)) }

    private var metrics: Set<HealthMetric> { Self.metrics(activity: readsActivity, weight: readsWeight) }

    /// Goes on with what was chosen earlier.
    private func use(_ source: HealthSource, clock: any TimeSource) {
        self.source = source
        isAvailable = source.reader.isAvailable
        readsActivity = source.choices.bool(forKey: Choice.activity)
        readsWeight = source.choices.bool(forKey: Choice.weight)
        guard !metrics.isEmpty else { return }
        sync = HealthSync(reader: source.reader, cache: source.cache, clock: clock)
        listen()
    }

    /// Reads for the zone and the choices of this moment, then listens. What is on screen stays until the first answer.
    private func open(in app: AppModel) async {
        guard let source, !metrics.isEmpty else { return }
        let sync = sync ?? HealthSync(reader: source.reader, cache: source.cache, clock: app.clock)
        let basis = HealthSnapshot.Basis(zoneID: app.calendar.zoneID, metrics: metrics)
        self.sync = sync
        self.basis = basis
        // The screens ask again for a new zone or choice.
        missed = []
        await sync.use(basis)
        follow(sync, startingWith: .launch)
    }

    /// Asks Health to wake the app for what is chosen, or not any more when nothing is.
    private func listen() {
        guard let reader = source?.reader else { return }
        let metrics = metrics, last = listening
        last?.cancel()
        listening = Task { [weak self] in
            // One after the other, so that Health never hears the end of the last request after the start of this one.
            await last?.value
            await reader.wakeUps(for: metrics) { [weak self] in await self?.wake() }
        }
    }

    /// Health reports a change. It has its answer when this returns.
    private func wake() async {
        let arrived = SystemTimeSource().now
        // Every ordinary launch gets here too, a moment before its window does. It reads everything by itself.
        if feed == nil { try? await Task.sleep(for: .seconds(2)) }
        // On screen the feed follows every change already.
        guard let sync, UIApplication.shared.applicationState == .background else { return }
        // A failure is no news for anybody. The phone is locked then, and the next read says so if that still matters.
        if let read = try? await sync.wakeUp(at: arrived) { accept(.success(read), from: sync) }
    }

    private func close() {
        feed?.cancel()
        feed = nil
        isFeedBroken = false
        sync = nil
        basis = nil
        snapshot = nil
        problem = nil
        missed = []
    }

    private func read(_ trigger: HealthSyncTrigger) async {
        guard let sync, basis != nil else { return }
        runningReads += 1
        defer { runningReads -= 1 }
        if await !show(from: sync, { try await sync.sync(trigger) }), sync === self.sync {
            switch trigger {
            case .show(let range), .refresh(let range): missed.insert(range)
            case .launch, .foreground, .change: break
            }
        }
    }

    /// False when reading failed.
    @discardableResult
    private func show(from sync: HealthSync, _ read: () async throws -> HealthSnapshot) async -> Bool {
        do {
            accept(.success(try await read()), from: sync)
            return true
        } catch {
            accept(.failure(error), from: sync)
            return false
        }
    }

    /// Catches up, then stays subscribed. A feed that breaks starts again after a pause that doubles each time, so a
    /// locked phone is not asked over and over.
    private func follow(_ sync: HealthSync, startingWith first: HealthSyncTrigger) {
        feed?.cancel()
        isFeedBroken = false
        feed = Task {
            // What was read earlier is on screen at once.
            if snapshot == nil { await show(from: sync) { try await sync.imported() } }
            var trigger = first, pause = Self.pauses.first
            while true {
                await read(trigger)
                let opened = ContinuousClock.now
                do {
                    try await sync.followChanges { await self.accept($0, from: sync) }
                } catch {
                    if !Task.isCancelled { accept(.failure(error), from: sync) }
                }
                if Task.isCancelled { return }
                isFeedBroken = true
                if problem == .unavailable { return }
                if ContinuousClock.now - opened > Self.pauses.longest { pause = Self.pauses.first }
                try? await Task.sleep(for: pause)
                if Task.isCancelled { return }
                isFeedBroken = false
                pause = min(pause * 2, Self.pauses.longest)
                trigger = .foreground
            }
        }
    }

    private func accept(_ result: Result<HealthSnapshot, any Error>, from sender: HealthSync) {
        // Health was erased or disconnected while this read was running.
        guard sender === sync else { return }
        switch result {
        case .success(let read):
            // Read for a zone or a choice that has changed since.
            guard read.basis == basis else { return }
            snapshot = read
            problem = nil
            let missed = missed
            self.missed = []
            for range in missed { Task { await show(range) } }
        case .failure(HealthReadError.accessNotRequested):
            // The phone does not remember the request, for example after a restore. It has to be made again.
            forget()
        case .failure(let error):
            problem = Problem(error)
        }
    }
}

extension HealthModel.Problem {
    init(_ error: any Error) {
        self = switch error {
        case HealthReadError.unavailable: .unavailable
        case HealthReadError.deviceLocked, CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission: .locked
        case HealthReadError.failed(let code): .failed(code: code)
        case CocoaError.fileWriteOutOfSpace: .diskFull
        default: .failed(code: (error as NSError).code)
        }
    }

    var text: String {
        switch self {
        case .unavailable: tr("health.unavailable")
        case .locked: tr("health.locked")
        case .diskFull: tr("error.diskFull")
        case .failed(let code): tr("health.failed", code)
        }
    }
}

extension HealthSnapshot {
    /// Anything readable about energy or movement. Weight is a separate choice and says nothing about it.
    var hasActivity: Bool { !workouts.isEmpty || days.contains(where: \.hasData) }
}

private struct HealthPeriod: Hashable {
    let range: DayRange?
    let basis: HealthSnapshot.Basis?
}

extension View {
    /// Reads the days on screen from Apple Health, once connected, and again when the diary's zone changes.
    func readsHealth(for range: DayRange?, in app: AppModel) -> some View {
        task(id: HealthPeriod(range: range, basis: app.health.basis)) {
            if let range { await app.health.show(range) }
        }
    }
}
