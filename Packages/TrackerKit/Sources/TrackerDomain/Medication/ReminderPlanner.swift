import Foundation

/// How many alerts may wait in the system at once.
public struct ReminderCapacity: Sendable, Hashable {
    public var total: Int
    /// Kept free, so that an alert can still be snoozed while the app has no chance to tidy up.
    public var snoozeReserve: Int

    public init(total: Int, snoozeReserve: Int) {
        self.total = total
        self.snoozeReserve = snoozeReserve
    }

    /// iOS keeps the 64 soonest requests of an app and drops the others silently.
    public static let iOS = ReminderCapacity(total: 64, snoozeReserve: 6)
}

/// How far ahead doses have an alert.
public enum ReminderCoverage: Sendable, Hashable {
    /// Every planned dose has one.
    case complete
    /// Doses from this moment on need the app to be opened first.
    case until(Date)
    /// Notifications are off. The in-app list still works.
    case off
}

/// The alerts that should be waiting right now.
public struct ReminderPlan: Sendable, Equatable {
    /// In time order and within capacity.
    public let requests: [ReminderRequest]
    public let coverage: ReminderCoverage
    /// Alerts that may still be on the lock screen although their dose is answered, closed, paused or snoozed.
    /// The refresh notice is always among them: when this plan exists, the app has been opened.
    public let outdatedDelivered: [String]
    /// Whether alerts may name their product.
    let showsNames: Bool

    /// Compares the plan with what the system holds, waiting and already shown. Requests of other features are left
    /// alone.
    public func changes(
        from pending: [PendingReminder], delivered: [PendingReminder] = [], authorization: ReminderAuthorization
    ) -> ReminderChanges {
        let wanted = authorization.canDeliver ? requests : []
        let waiting = Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(wanted.map(\.id))
        // Names were allowed when these were shown. The doses stay in the list of the app.
        let revealing = delivered.filter { !showsNames && ReminderIntent.owns($0.id) && !ReminderIntent.isPrivate($0.fingerprint) }
        return ReminderChanges(
            cancel: waiting.keys.filter { ReminderIntent.owns($0) && !ids.contains($0) }.sorted(),
            add: wanted.filter { waiting[$0.id]?.fingerprint != $0.fingerprint },
            clearDelivered: Set(outdatedDelivered + revealing.map(\.id)).sorted()
        )
    }
}

public struct ReminderChanges: Sendable, Equatable {
    public let cancel: [String]
    /// A request with a known identifier replaces the waiting one.
    public let add: [ReminderRequest]
    public let clearDelivered: [String]
}

/// Works out alerts from open doses. Each alert belongs to exactly one dose; repeating triggers are not used,
/// because they could not tell one day from the next.
public struct ReminderPlanner {
    /// The refresh notice comes this long before the first dose without an alert.
    static let refreshLead: TimeInterval = 24 * 3600

    public let reader: RecordReading
    public let clock: TimeSource
    public let deviceZone: TimeZone
    public let preferences: Preferences
    public let capacity: ReminderCapacity

    public init(
        reader: RecordReading, clock: TimeSource, deviceZone: TimeZone, preferences: Preferences,
        capacity: ReminderCapacity = .iOS
    ) {
        self.reader = reader
        self.clock = clock
        self.deviceZone = deviceZone
        self.preferences = preferences
        self.capacity = capacity
    }

    /// Run after every change to products, schedules or doses, and after a restore, travel or a permission change.
    /// `OccurrencePlanner.refresh` comes first.
    public func plan() throws -> ReminderPlan {
        let now = clock.now
        let products = Dictionary(
            try reader.fetch(MedicationProduct.self, .all).map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first }
        )
        let schedules = try reader.fetch(ScheduleRevision.self, .all).map(\.value)
        let latest = ScheduleRevision.latest(in: schedules), versions = Dictionary(grouping: schedules, by: \.scheduleID)
        // A snooze ends within a day of the planned time. The other days clear alerts of doses answered late.
        let lookBack = now.addingTimeInterval(-3 * 24 * 3600)
        let occurrences = try reader.fetch(Occurrence.self, RecordQuery(instants: lookBack..<Date.distantFuture))
            .map(\.value)

        var snoozed: [ReminderRequest] = [], regular: [ReminderRequest] = [], outdated = [ReminderIntent.refreshID]
        for occurrence in occurrences {
            let schedule = latest[occurrence.slot.scheduleID]
            let alert = schedule.flatMap { alertDate(for: occurrence, in: $0, versions: versions[$0.scheduleID] ?? [], now: now) }
            let isWaiting = occurrence.isOpen && alert == nil && schedule?.isPaused(at: occurrence.instant) == false
            if occurrence.instant <= now, !isWaiting { outdated.append(ReminderIntent.id(for: occurrence.id)) }
            guard let alert, let product = products[occurrence.productID], !product.isArchived else { continue }
            let request = request(for: occurrence, product: product, at: alert)
            if alert == occurrence.instant { regular.append(request) } else { snoozed.append(request) }
        }

        snoozed = Array(Self.sorted(snoozed).prefix(max(0, capacity.total - 1)))
        regular = Self.sorted(regular)
        let room = max(0, capacity.total - 1 - max(capacity.snoozeReserve, snoozed.count))
        let scheduled = Array(regular.prefix(room))
        let uncovered = [regular.dropFirst(room).first?.fireDate, firstUnplanned(schedules, occurrences, now: now)]
            .compactMap { $0 }.min()

        var requests = snoozed + scheduled
        if let uncovered {
            let early = uncovered.addingTimeInterval(-Self.refreshLead)
            // With less than a day covered, the last alert is the best moment to ask.
            if let moment = early > now ? early : scheduled.last?.fireDate { requests.append(refreshNotice(at: moment)) }
        }
        return ReminderPlan(
            requests: Self.sorted(requests), coverage: uncovered.map(ReminderCoverage.until) ?? .complete,
            outdatedDelivered: outdated.sorted(), showsNames: preferences.reminders.showsNamesOnLockScreen
        )
    }

    /// When this dose should ring next, or `nil` when it should not. `schedule` is the latest of the `versions`.
    private func alertDate(
        for occurrence: Occurrence, in schedule: ScheduleRevision, versions: [ScheduleRevision], now: Date
    ) -> Date? {
        guard occurrence.isOpen, ScheduleRevision.wantsAlerts(for: occurrence.instant, in: versions, at: now),
              !schedule.isPaused(at: occurrence.instant) else { return nil }
        let alert = occurrence.snoozedUntil.flatMap { $0 > now ? $0 : nil } ?? occurrence.instant
        return alert > now && !schedule.isPaused(at: alert) ? alert : nil
    }

    /// First dose that the schedules ask for and that is not stored yet.
    private func firstUnplanned(
        _ schedules: [ScheduleRevision], _ occurrences: [Occurrence], now: Date
    ) -> Date? {
        let planner = OccurrencePlanner(reader: reader, clock: clock, deviceZone: deviceZone)
        let active = Dictionary(grouping: occurrences.filter { $0.standing == .active }, by: \.slot.scheduleID)
        return ScheduleWindow.running(in: schedules, at: now).compactMap { window -> Date? in
            guard window.revision.plan.remindersEnabled else { return nil }
            let stored = active[window.revision.scheduleID] ?? []
            let slots = Set(stored.map(\.slot))
            let zone = planner.plannedZone(for: window.revision.plan, after: schedules.filter { $0.scheduleID == window.revision.scheduleID }, open: stored, now: now)
            // Doses are planned without holes, so the search can start at the last one.
            var after = max(now, stored.map(\.instant).max() ?? now)
            while let dose = window.next(1, after: after, in: zone).first {
                // A slot answered early keeps the time it had, which can be before the one asked for now.
                let slot = DoseSlotKey(
                    scheduleID: window.revision.scheduleID, slotID: dose.slot.id, date: dose.date
                )
                if slots.contains(slot) {
                    after = dose.instant
                    continue
                }
                guard let pause = window.revision.pauses.first(where: { $0.contains(dose.instant) }) else {
                    return dose.instant
                }
                guard let end = pause.end else { return nil }
                // Never earlier than the dose just seen, or a pause ending within the same second would repeat it.
                after = max(dose.instant, end.addingTimeInterval(-1))
            }
            return nil
        }.min()
    }

    private static func sorted(_ requests: [ReminderRequest]) -> [ReminderRequest] {
        requests.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }
    }

    // MARK: Requests

    private func request(for occurrence: Occurrence, product: MedicationProduct, at date: Date) -> ReminderRequest {
        let content: ReminderContent = preferences.reminders.showsNamesOnLockScreen
            ? .named(product.label, units: occurrence.units) : .generic
        return ReminderRequest(
            id: ReminderIntent.id(for: occurrence.id), fireDate: date,
            fingerprint: ReminderIntent.fingerprint(fireDate: date, content: content, language: preferences.language),
            content: content
        )
    }

    private func refreshNotice(at date: Date) -> ReminderRequest {
        ReminderRequest(
            id: ReminderIntent.refreshID, fireDate: date,
            fingerprint: ReminderIntent.fingerprint(
                fireDate: date, content: .refreshNeeded, language: preferences.language
            ),
            content: .refreshNeeded
        )
    }
}

// MARK: - Reading alerts back

/// A response to one of this app's own alerts, checked for shape. Whether the dose still exists is decided by
/// `DoseRecorder`, which reads the diary.
public struct ReminderIntent: Sendable, Hashable {
    public enum Target: Sendable, Hashable {
        case dose(UUID)
        case refreshNotice
    }

    public let target: Target
    public let action: ReminderAction
    let fingerprint: String
    /// Moment the alert was made for, in milliseconds. It stays an integer, because it comes from outside and an
    /// absurd one must not trap in a conversion.
    private let moment: Int64

    /// Refuses identifiers, buttons and fingerprints that this app did not write.
    public init(_ response: ReminderResponse) throws(DoseError) {
        guard let action = ReminderAction(rawValue: response.action), let fingerprint = response.fingerprint,
              let target = Self.target(of: response.id), let moment = Self.moment(in: fingerprint) else {
            throw .malformedReminder
        }
        self.target = target
        self.action = action
        self.fingerprint = fingerprint
        self.moment = moment
    }

    /// The alert must have been made for the time the dose has now, or for its current snooze. An alert left over
    /// from before a time change opens the review instead of acting.
    func check(against occurrence: Occurrence?) throws(DoseError) {
        guard let occurrence else { throw .malformedReminder }
        guard [occurrence.instant, occurrence.snoozedUntil].contains(where: { $0.map(Self.milliseconds) == moment }) else {
            throw .staleAlert(occurrence.id)
        }
    }

    /// The alert showed exactly this product and amount, so whoever answered it knew what the answer was about.
    func names(_ label: ProductLabel, units: Rational) -> Bool { Self.shows(.named(label, units: units), fingerprint) }

    // MARK: Format

    static let refreshID = "refresh"
    private static let dosePrefix = "dose."
    /// Notices that a button could not do its work. They belong to one dose, and the planner leaves them alone.
    private static let noticePrefix = "notice."

    static func id(for occurrenceID: UUID) -> String { dosePrefix + occurrenceID.uuidString }

    static func owns(_ id: String) -> Bool { id == refreshID || id.hasPrefix(dosePrefix) }

    public static func isNotice(_ id: String) -> Bool { id.hasPrefix(noticePrefix) }

    /// Notice about the dose that an alert belongs to, or `nil` for anything that is not an alert of a dose.
    static func noticeID(for alertID: String) -> String? {
        guard case .dose(let occurrenceID) = target(of: alertID) else { return nil }
        return noticePrefix + occurrenceID.uuidString
    }

    private static func target(of id: String) -> Target? {
        if id == refreshID { return .refreshNotice }
        for prefix in [dosePrefix, noticePrefix] where id.hasPrefix(prefix) {
            guard let occurrenceID = UUID(uuidString: String(id.dropFirst(prefix.count))),
                  id == prefix + occurrenceID.uuidString else { return nil }
            return .dose(occurrenceID)
        }
        return nil
    }

    /// Time in milliseconds, then an opaque digest of what is shown. The text itself is not stored anywhere.
    static func fingerprint(fireDate: Date, content: ReminderContent, language: AppLanguage) -> String {
        fingerprint(milliseconds(fireDate), digest(of: content, language))
    }

    private static func fingerprint(_ moment: Int64, _ digest: UUID) -> String { "\(moment)/\(digest.uuidString)" }

    private static func digest(of content: ReminderContent, _ language: AppLanguage) -> UUID {
        let parts = switch content {
        case .generic: ["generic"]
        case .named(let product, let units, let unit, let customUnit):
            ["named", product, units.canonicalText, unit.rawValue, customUnit ?? ""]
        case .refreshNeeded: ["refresh"]
        case .notDone(let action): ["not done", action.rawValue]
        }
        return StableID.make("reminder-content", parts: parts + [language.rawValue])
    }

    /// Nothing on this alert tells which product it is about.
    static func isPrivate(_ fingerprint: String?) -> Bool { fingerprint.map { shows(.generic, $0) || shows(.refreshNeeded, $0) } ?? false }

    private static func shows(_ content: ReminderContent, _ fingerprint: String) -> Bool {
        AppLanguage.allCases.contains { fingerprint.hasSuffix("/" + digest(of: content, $0).uuidString) }
    }

    private static func moment(in fingerprint: String) -> Int64? {
        let parts = fingerprint.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let moment = Int64(parts[0]), let digest = UUID(uuidString: String(parts[1])),
              fingerprint == Self.fingerprint(moment, digest) else { return nil }
        return moment
    }

    private static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

extension ReminderRequest {
    /// Says quietly that a button on an alert did nothing, for someone who will not see the app. It names no product, and
    /// a tap opens the dose. `nil` when the response does not belong to a dose.
    public static func notDone(_ response: ReminderResponse, at date: Date, language: AppLanguage) -> ReminderRequest? {
        guard let id = ReminderIntent.noticeID(for: response.id), let action = ReminderAction(rawValue: response.action) else {
            return nil
        }
        let content = ReminderContent.notDone(action)
        return ReminderRequest(
            id: id, fireDate: date,
            fingerprint: ReminderIntent.fingerprint(fireDate: date, content: content, language: language), content: content
        )
    }
}

// MARK: - Bringing the system in line

/// Outcome of a synchronisation, for the diagnostics screen.
public struct ReminderStatus: Sendable, Equatable {
    public let authorization: ReminderAuthorization
    /// Dose alerts waiting in the system.
    public let scheduled: Int
    public let coverage: ReminderCoverage
    /// Alerts the system refused.
    public let failed: [ReminderRequest]
}

extension ReminderScheduling {
    /// Cancels what is obsolete, then adds what is missing. Safe to repeat at any time.
    public func synchronize(with plan: ReminderPlan) async -> ReminderStatus {
        let authorization = await authorization()
        let changes = plan.changes(from: await pending(), delivered: await delivered(), authorization: authorization)
        // Cancelling first keeps the total within capacity.
        if !changes.cancel.isEmpty { await cancel(changes.cancel) }
        if !changes.clearDelivered.isEmpty { await removeDelivered(changes.clearDelivered) }
        var failed: [ReminderRequest] = []
        for request in changes.add {
            do { try await add(request) } catch { failed.append(request) }
        }
        guard authorization.canDeliver else {
            return ReminderStatus(authorization: authorization, scheduled: 0, coverage: .off, failed: [])
        }
        let doses = plan.requests.filter { $0.content != .refreshNeeded }
        let missing = failed.filter { $0.content != .refreshNeeded }
        var coverage = plan.coverage
        if let first = missing.map(\.fireDate).min() {
            if case .until(let limit) = plan.coverage {
                coverage = .until(min(first, limit))
            } else {
                coverage = .until(first)
            }
        }
        return ReminderStatus(
            authorization: authorization, scheduled: doses.count - missing.count, coverage: coverage, failed: failed
        )
    }
}
