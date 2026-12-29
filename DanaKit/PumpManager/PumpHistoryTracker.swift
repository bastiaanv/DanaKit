import Foundation

/// Finds out which records of the pump's history still have to be reported to the app.
///
/// The pump also stores what the app told it to do. The app already knows about those events, so each of them
/// has to be recognised and left out once. All dates are in the clock of the pump
struct PumpHistoryTracker: Codable, Equatable {
    private enum Kind: String, Codable {
        case bolus
        case suspend
        case resume
    }

    private struct OwnEvent: Codable, Equatable {
        let kind: Kind
        /// The app did not see the end of this bolus yet
        var isRunning = false
        /// When the app started this bolus, in the clock of the phone
        var startedAt: Date?

        var earliestDate: Date
        var expectedDate: Date
        var latestDate: Date

        var lowestUnits: Double = 0
        var expectedUnits: Double = 0
        var highestUnits: Double = 0
    }

    private struct SeenRecord: Codable, Equatable {
        let date: Date
        let raw: Data
    }

    /// Bolus records only have whole minutes, so look back a bit further than the last read
    static let overlap = TimeInterval.minutes(1)
    /// The clocks are compared in whole seconds, and the answer of the pump takes a moment
    private static let startMargin = TimeInterval.seconds(10)
    private static let bolusMargin = TimeInterval.minutes(1)
    private static let commandMargin = TimeInterval.seconds(30)
    /// How long a bolus can take longer than estimated
    private static let durationMargin = TimeInterval.minutes(2)
    /// Longer than the overlap, so records are also recognised after the clock of the pump is put back
    private static let seenRecordsAge = TimeInterval.hours(6)
    private static let unitsMargin = 0.011

    private var ownEvents: [OwnEvent] = []
    private var seenRecords: [SeenRecord] = []
    private var hasReadHistory = false

    /// The last read failed, or the app does not know how a bolus ended. The history has to be read soon
    var needsRead = false

    // MARK: - The app's own events

    /// The dates of a bolus are in the clock of the phone. `clockOffset` is how far the pump is ahead of it
    mutating func bolusStarted(units: Double, duration: TimeInterval, at date: Date, clockOffset: TimeInterval) {
        bolusLost()

        let expectedDate = date + clockOffset + duration
        ownEvents.append(OwnEvent(
            kind: .bolus,
            isRunning: true,
            startedAt: date,
            earliestDate: Self.earliestRecordDate(startedAt: date + clockOffset),
            expectedDate: expectedDate,
            latestDate: expectedDate + Self.durationMargin,
            expectedUnits: units,
            highestUnits: units
        ))
    }

    /// The bolus is complete or cancelled.
    /// After a cancel, the pump can have delivered a bit more than it last reported
    mutating func bolusEnded(deliveredUnits: Double, at date: Date, clockOffset: TimeInterval) {
        updateRunningBolus { bolus in
            bolus.lowestUnits = min(deliveredUnits, bolus.highestUnits)
            bolus.expectedUnits = deliveredUnits
            bolus.highestUnits = max(deliveredUnits, bolus.highestUnits)
            bolus.expectedDate = date + clockOffset
            bolus.latestDate = date + clockOffset + Self.bolusMargin
            // The difference between the clocks can be more accurate now than at the start
            if let startedAt = bolus.startedAt {
                bolus.earliestDate = Self.earliestRecordDate(startedAt: startedAt + clockOffset)
            }
        }
    }

    /// A bolus does not end before it starts, but its record only has the minute in which it ended
    private static func earliestRecordDate(startedAt date: Date) -> Date {
        Date(timeIntervalSince1970: ((date.timeIntervalSince1970 - startMargin) / 60).rounded(.down) * 60)
    }

    /// The app cannot see how the bolus ends, and assumes that all of it is delivered
    mutating func bolusLost(deliveredUnits: Double = 0) {
        updateRunningBolus { bolus in
            bolus.lowestUnits = min(deliveredUnits, bolus.highestUnits)
        }
    }

    /// The app did not report an amount for this bolus, so its record has to be reported
    mutating func bolusUnknown() {
        ownEvents.removeAll { $0.isRunning }
        needsRead = true
    }

    mutating func suspended(at date: Date) {
        addCommand(.suspend, at: date)
    }

    mutating func resumed(at date: Date) {
        addCommand(.resume, at: date)
    }

    func isBolusRunning(at date: Date) -> Bool {
        ownEvents.contains { $0.isRunning && $0.latestDate >= date }
    }

    private mutating func updateRunningBolus(_ update: (inout OwnEvent) -> Void) {
        for index in ownEvents.indices where ownEvents[index].isRunning {
            update(&ownEvents[index])
            ownEvents[index].isRunning = false
        }
    }

    private mutating func addCommand(_ kind: Kind, at date: Date) {
        ownEvents.append(OwnEvent(
            kind: kind,
            earliestDate: date - Self.commandMargin,
            expectedDate: date,
            latestDate: date + Self.commandMargin
        ))
    }

    // MARK: - Reading the history

    /// The date to read the history from
    func startDate(lastRead: Date, pumpTime: Date?) -> Date {
        // The first read after an update of the app has no list of seen records yet
        guard hasReadHistory else {
            return lastRead
        }

        return min(lastRead, pumpTime ?? lastRead) - Self.overlap
    }

    /// Returns the records that still have to be reported, after a read that succeeded
    mutating func newItems(in items: [HistoryItem], lastRead: Date) -> [HistoryItem] {
        // The same record can exist twice: two boluses of the same amount in the same minute
        var newItems: [HistoryItem] = []
        var otherSeenRecords = seenRecords
        for item in items {
            if let index = otherSeenRecords.firstIndex(where: { $0.raw == item.raw }) {
                otherSeenRecords.remove(at: index)
            } else {
                newItems.append(item)
            }
        }

        ownEvents = ownEvents.filter { event in
            guard !event.isRunning, let index = Self.bestMatch(for: event, in: newItems) else {
                return true
            }

            newItems.remove(at: index)
            return false
        }

        // The records of these are too old to be read again
        ownEvents.removeAll { !$0.isRunning && $0.latestDate < lastRead - Self.overlap }
        seenRecords = (otherSeenRecords + items.map { SeenRecord(date: $0.timestamp, raw: $0.raw) })
            .filter { $0.date > lastRead - Self.seenRecordsAge }
        hasReadHistory = true

        return newItems
    }

    private static func bestMatch(for event: OwnEvent, in items: [HistoryItem]) -> Int? {
        func difference(_ item: HistoryItem) -> (units: Double, time: TimeInterval) {
            let units = event.kind == .bolus ? abs((item.value ?? 0) - event.expectedUnits) : 0
            // Leave out rounding errors, so the time decides between equal amounts
            return ((units * 100).rounded(), abs(item.timestamp.timeIntervalSince(event.expectedDate)))
        }

        return items.indices
            .filter { matches(event, items[$0]) }
            .min { difference(items[$0]) < difference(items[$1]) }
    }

    private static func matches(_ event: OwnEvent, _ item: HistoryItem) -> Bool {
        guard item.timestamp >= event.earliestDate, item.timestamp <= event.latestDate else {
            return false
        }

        switch event.kind {
        case .bolus:
            guard item.code == HistoryCode.RECORD_TYPE_BOLUS, let units = item.value else {
                return false
            }
            return units > event.lowestUnits - unitsMargin && units < event.highestUnits + unitsMargin
        case .suspend:
            return item.code == HistoryCode.RECORD_TYPE_SUSPEND && item.value == 1
        case .resume:
            return item.code == HistoryCode.RECORD_TYPE_SUSPEND && item.value != 1
        }
    }
}
