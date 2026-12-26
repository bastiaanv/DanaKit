import Foundation
import LoopKit

// MARK: - History / pump data sync

extension DanaKitPumpManager {
    public func syncPump(_ completion: ((Date?) -> Void)?) {
        delegateQueue.async {
            let this = self
            self.log.info("Syncing pump data")
            self.logDeviceCommunication("Syncing pump data", type: .delegate)

            self.bluetooth.ensureConnected { result in
                switch result {
                case .success:
                    self.syncUserOptions()
                    let newEvents = self.readHistory()
                    var events = newEvents ?? []

                    if let tempBasalEvent = self.getTempBasalEvent() {
                        events.append(contentsOf: tempBasalEvent)
                    }
                    if let pendingBolus = self.state.bolusDose {
                        events.append(NewPumpEvent.bolus(
                            dose: pendingBolus.toDoseEntry(endDate: nil),
                            date: pendingBolus.startDate
                        ))
                    }

                    // Keep the clock as it is until the history is read, so the dates still match
                    if newEvents != nil, self.shouldSyncTime() {
                        self.syncTime()
                    }

                    let pumpTime = self.fetchPumpTime()
                    if let pumpTime = pumpTime {
                        self.state.pumpTimeSyncedAt = Date.now
                        self.state.pumpTime = pumpTime
                    }

                    self.state.lastStatusDate = Date.now
                    self.disconnect()

                    self.issueHeartbeatIfNeeded()
                    self.notifyStateDidChange()

                    self.pumpDelegate.notify { delegate in
                        guard let delegate = delegate else {
                            this.log.error("Reservoir level & last check could not be reported -> Missing delegate")
                            return
                        }

                        delegate.pumpManager(
                            this,
                            hasNewPumpEvents: events,
                            lastReconciliation: this.state.lastStatusDate,
                            replacePendingEvents: true,
                        ) { error in
                            if let error = error {
                                this.handlePumpDelegateError(method: "hasNewPumpEvents", error)
                            }
                        }
                        delegate.pumpManager(
                            this,
                            didReadReservoirValue: this.state.reservoirLevel,
                            at: this.state.lastStatusDate,
                        ) { result in
                            switch result {
                            case let .failure(error):
                                this.handlePumpDelegateError(method: "didReadReservoirValue", error)
                            case .success:
                                break
                            }
                        }
                        delegate.pumpManagerDidUpdateState(this)
                    }

                    self.log.info("Sync successful!")
                    completion?(Date.now)
                default:
                    completion?(nil)
                    return
                }
            }
        }
    }

    private func syncTime() {
        syncPumpTime { error in
            if let error = error {
                self.log.error("Failed to automaticly sync pump time: \(error.localizedDescription)")
            }
        }
    }

    private func shouldSyncTime() -> Bool {
        guard state.allowAutomaticTimeSync else {
            return false
        }
        guard let pumpTime = state.pumpTime else {
            return false
        }

        let pumpTimeComp = Calendar.current.dateComponents([.day], from: pumpTime)
        let nowComp = Calendar.current.dateComponents([.day], from: Date.now)
        return pumpTimeComp.day != nowComp.day
    }

    private func syncUserOptions() {
        do {
            let userOptionResult = try bluetooth.writeMessage(DanaGeneralGetUserOption())
            guard userOptionResult.success else {
                log.error("Failed to fetch user options...")
                return
            }

            guard let dataUserOption = userOptionResult.data as? PacketGeneralGetUserOption else {
                log.error("Received unexpected data while fetching user options...")
                return
            }

            state.lowReservoirRate = dataUserOption.lowReservoirRate
            state.isTimeDisplay24H = dataUserOption.isTimeDisplay24H
            state.isButtonScrollOnOff = dataUserOption.isButtonScrollOnOff
            state.beepAndAlarm = dataUserOption.beepAndAlarm
            state.lcdOnTimeInSec = dataUserOption.lcdOnTimeInSec
            state.backlightOnTimInSec = dataUserOption.backlightOnTimInSec
            state.selectedLanguage = dataUserOption.selectedLanguage
            state.units = dataUserOption.units
            state.shutdownHour = dataUserOption.shutdownHour
            state.cannulaVolume = dataUserOption.cannulaVolume
            state.refillAmount = dataUserOption.refillAmount
            state.targetBg = dataUserOption.targetBg
            state.autoLock = dataUserOption.autoLock
            state.units = dataUserOption.units
        } catch {
            log.error("Failed to sync user options: \(error.localizedDescription)")
        }
    }

    /// The time as shown on the pump
    func fetchPumpTime() -> Date? {
        fetchPumpClock()?.time
    }

    /// The time as shown on the pump, and the same moment in the clock that the pump uses for its history
    func fetchPumpClock() -> (time: Date, date: Date)? {
        do {
            let timePacket: DanaKitBasePacket = state
                .usingUtc ? DanaGeneralGetPumpTimeUtcWithTimezone() : DanaGeneralGetPumpTime()
            let timeResult = try bluetooth.writeMessage(timePacket)

            guard timeResult.success else {
                log.error("Failed to fetch pump time with utc...")
                return nil
            }

            let clock: (time: Date, date: Date)
            if let data = timeResult.data as? PacketGeneralGetPumpTimeUtcWithTimezone {
                state.pumpTimeZone = TimeZone(secondsFromGMT: data.timezoneOffset * 3600)
                clock = (data.time, data.date)
            } else if let data = timeResult.data as? PacketGeneralGetPumpTime {
                clock = (data.time, data.time)
            } else {
                return nil
            }

            state.pumpClockOffset = clock.date.timeIntervalSinceNow
            return clock
        } catch {
            log.error("Failed to sync time: \(error.localizedDescription)")
            return nil
        }
    }

    /// For when the pump does not answer a request for its time
    var estimatedPumpDate: Date {
        Date.now + state.pumpClockOffset
    }

    /// Reads the history since the last read and reports it. Used after a command, when the app already knows
    /// about the command itself. Commands that are given in the meantime wait until this is done
    func readHistoryAfterCommand() {
        pumpQueue.async {
            guard self.state.bolusState == .noBolus else {
                // A new bolus was given first and needs the connection. The history is read when it is done
                self.state.historyTracker.needsRead = true
                return
            }

            if let events = self.readHistory(), !events.isEmpty {
                self.pumpDelegate.notify { delegate in
                    guard let delegate = delegate else {
                        self.log.error("Pump history could not be reported -> Missing delegate")
                        return
                    }

                    delegate.pumpManager(
                        self,
                        hasNewPumpEvents: events,
                        lastReconciliation: self.state.lastStatusDate,
                        replacePendingEvents: false,
                    ) { error in
                        if let error = error {
                            self.handlePumpDelegateError(method: "hasNewPumpEvents", error)
                        }
                    }
                }
            }

            self.notifyStateDidChange()

            // A new bolus needs the connection
            if self.state.bolusState == .noBolus {
                self.disconnect()
            }
        }
    }

    /// Returns the events the app does not know about yet, or nil when the history could not be read.
    /// The date of the last read only changes when the read succeeded, so nothing is skipped
    func readHistory() -> [NewPumpEvent]? {
        historyLock.lock()
        defer { historyLock.unlock() }

        // Events during the read can be missing from it. So use the time from before the read
        let pumpDate = fetchPumpClock()?.date

        guard !state.historyTracker.isBolusRunning(at: pumpDate ?? estimatedPumpDate) else {
            log.info("Skip reading history. Reason: bolus is running")
            state.historyTracker.needsRead = true
            return nil
        }
        state.historyTracker.bolusLost()

        let startDate = state.historyTracker.startDate(lastRead: state.lastStatusPumpDateTime, pumpTime: pumpDate)
        let items: [HistoryItem]
        do {
            items = try fetchHistory(from: startDate)
        } catch {
            log.error("Failed to read history. Error: \(error.localizedDescription)")
            logDeviceCommunication("Failed to read history: \(error.localizedDescription)", type: .error)
            state.historyTracker.needsRead = true
            return nil
        }

        if let pumpDate {
            state.lastStatusPumpDateTime = pumpDate
        }
        let newItems = state.historyTracker.newItems(in: items, lastRead: state.lastStatusPumpDateTime)
        state.historyTracker.needsRead = false

        return pumpEvents(from: newItems)
    }

    func fetchHistory(from startDate: Date) throws -> [HistoryItem] {
        let activateResult = try bluetooth.writeMessage(
            DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 1))
        )
        guard activateResult.success else {
            throw NSError(domain: "Pump rejected history upload mode", code: 0, userInfo: nil)
        }

        defer {
            do {
                _ = try bluetooth.writeMessage(
                    DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 0))
                )
            } catch {
                // The history itself was received, so this is no reason to drop it
                log.error("Failed to turn off history upload mode. Error: \(error.localizedDescription)")
            }
        }

        let result = try bluetooth.writeMessage(
            DanaHistoryAll(options: PacketHistoryBase(from: startDate, usingUtc: state.usingUtc))
        )
        guard result.success, let items = result.data as? [HistoryItem] else {
            throw NSError(domain: "Pump rejected history request", code: 0, userInfo: nil)
        }

        return items
    }

    func pumpEvents(from items: [HistoryItem]) -> [NewPumpEvent] {
        let alarmPacket = HistoryPacket(options: PacketHistoryBase(from: nil, usingUtc: state.usingUtc))
        var events: [NewPumpEvent] = []
        for item in items {
            switch item.code {
            case HistoryCode.RECORD_TYPE_ALARM:
                events.append(NewPumpEvent(
                    date: item.timestamp,
                    dose: nil,
                    raw: item.raw,
                    title: "Alarm: \(alarmPacket.getAlarmMessage(param8: item.alarm))",
                    type: .alarm,
                    alarmType: PumpAlarmType.fromParam8(item.alarm)
                ))

            case HistoryCode.RECORD_TYPE_BOLUS:
                if state.isBolusSyncDisabled {
                    break
                }

                // Otherwise it's a bolus the user made directly on the pump.
                events.append(NewPumpEvent.bolus(
                    dose: DoseEntry.bolus(
                        units: item.value!,
                        deliveredUnits: item.value!,
                        duration: item.durationInMin! * 60,
                        activationType: .manualNoRecommendation,
                        insulinType: state.insulinType,
                        startDate: item.bolusStartDate,
                        wasProgrammedByPumpUI: true
                    ),
                    date: item.timestamp,
                    // An app bolus can have the same amount and date, and would then be seen as the same event
                    raw: item.raw
                ))

            case HistoryCode.RECORD_TYPE_SUSPEND:
                if item.value! == 1 {
                    events.append(NewPumpEvent.suspend(
                        dose: DoseEntry.suspend(suspendDate: item.timestamp),
                        date: item.timestamp
                    ))
                } else {
                    events.append(NewPumpEvent.resume(
                        dose: DoseEntry.resume(insulinType: state.insulinType, resumeDate: item.timestamp),
                        date: item.timestamp
                    ))
                }

            case HistoryCode.RECORD_TYPE_PRIME:
                guard let value = item.value, value < 1 else {
                    // This is a tube refill, not a canulla refill
                    break
                }

                if state.cannulaDate == nil {
                    state.cannulaDate = item.timestamp
                } else if let cannulaDate = state.cannulaDate, item.timestamp > cannulaDate {
                    state.cannulaDate = item.timestamp
                }

                events.append(NewPumpEvent(
                    date: item.timestamp,
                    dose: nil,
                    raw: item.raw,
                    title: "Prime \(value)U",
                    type: .replaceComponent(componentType: .infusionSet),
                    alarmType: nil
                ))
                events.append(NewPumpEvent(
                    date: item.timestamp,
                    dose: nil,
                    // LoopKit sees events with the same raw value as duplicates, so this one needs its own
                    raw: item.raw + Data("prime".utf8),
                    title: "Prime \(value)U",
                    type: .prime,
                    alarmType: nil
                ))

            case HistoryCode.RECORD_TYPE_REFILL:
                if state.reservoirDate == nil {
                    state.reservoirDate = item.timestamp
                } else if let reservoirDate = state.reservoirDate, item.timestamp > reservoirDate {
                    state.reservoirDate = item.timestamp
                }

                events.append(NewPumpEvent(
                    date: item.timestamp,
                    dose: nil,
                    raw: item.raw,
                    title: "Rewind \(item.value ?? 0)U",
                    type: .rewind,
                    alarmType: nil
                ))
                events.append(NewPumpEvent(
                    date: item.timestamp,
                    dose: nil,
                    // LoopKit sees events with the same raw value as duplicates, so this one needs its own
                    raw: item.raw + Data("reservoir".utf8),
                    title: "Rewind \(item.value ?? 0)U",
                    type: .replaceComponent(componentType: .reservoir),
                    alarmType: nil
                ))

            default:
                break
            }
        }

        return events
    }

    func getTempBasalEvent(endDate: Date? = nil) -> [NewPumpEvent]? {
        guard state.basalDose.type == .tempBasal else {
            return nil
        }

        let isExpired = endDate == nil && state.basalDose.expectedEndDate <= Date.now
        let dose = state.basalDose.toDoseEntry(endDate: isExpired ? state.basalDose.expectedEndDate : endDate)
        let tempBasalDose = NewPumpEvent.tempBasal(
            dose: dose,
            date: state.basalDose.startDate
        )

        var events = [tempBasalDose]
        if isExpired {
            state.basalDose = UnfinalizedDose(
                basalRate: state.getScheduledBasalRate(date: dose.endDate),
                insulinType: state.insulinType,
                startDate: dose.endDate
            )

            notifyStateDidChange()
            events.append(NewPumpEvent.basal(dose: state.basalDose.toDoseEntry(endDate: nil), date: dose.endDate))
        }

        return events
    }
}
