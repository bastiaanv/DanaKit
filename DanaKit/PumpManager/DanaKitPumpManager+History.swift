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
                    var events = self.syncHistory()

                    if let tempBasalEvent = self.getTempBasalEvent() {
                        events.append(contentsOf: tempBasalEvent)
                    }
                    if let pendingBolus = self.state.bolusDose {
                        events.append(NewPumpEvent.bolus(
                            dose: pendingBolus.toDoseEntry(endDate: nil),
                            date: pendingBolus.startDate
                        ))
                    }

                    let pumpTime = self.shouldSyncTime() ? self.correctClockDrift() : self.fetchPumpTime()
                    if let pumpTime = pumpTime {
                        self.state.pumpTimeSyncedAt = Date.now
                        self.state.pumpTime = pumpTime
                    }

                    self.state.lastStatusPumpDateTime = pumpTime ?? Date.now
                    self.state.lastStatusDate = Date.now
                    self.disconnect()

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
                    return {
                        // The heartbeat makes the app send commands of its own
                        self.issueHeartbeatIfNeeded()
                        completion?(Date.now)
                    }
                default:
                    return { completion?(nil) }
                }
            }
        }
    }

    /// A larger difference is not drift, but another time zone, daylight saving time or a clock set by hand
    private static let maximumClockDrift: TimeInterval = .minutes(2)

    /// Sets the pump to the right time over the open connection, and returns the time of the pump after that.
    /// The basal schedule follows the clock of the pump, so only the user may move it to another time zone
    private func correctClockDrift() -> Date? {
        guard let clock = fetchPumpClock() else {
            return nil
        }

        let drift = clock.date.timeIntervalSinceNow
        guard abs(drift) <= Self.maximumClockDrift else {
            log.warning("Not correcting the pump time, the difference is too large to be drift: \(drift) sec")
            return clock.time
        }

        do {
            guard try setPumpTime(timeZone: state.pumpTimeZone ?? TimeZone.current) else {
                log.error("Failed to correct the pump time: Pump rejected command")
                return clock.time
            }
        } catch {
            log.error("Failed to correct the pump time: \(error.localizedDescription)")
            return clock.time
        }

        log.info("Corrected the pump time by \(-drift) sec")
        notifyClockAdjusted(by: -drift)
        return fetchPumpTime()
    }

    /// Needs an open connection. The time zone is only used by pumps that have one
    func setPumpTime(timeZone: TimeZone) throws -> Bool {
        let packet: DanaKitBasePacket
        if state.usingUtc {
            let offsetInHours = round(Double(timeZone.secondsFromGMT(for: Date.now) / 3600))
            packet = DanaGeneralSetPumpTimeUtcWithTimezone(options: PacketGeneralSetPumpTimeUtcWithTimezone(
                time: Date.now,
                zoneOffset: UInt8(truncatingIfNeeded: Int8(offsetInHours))
            ))
        } else {
            packet = DanaGeneralSetPumpTime(options: PacketGeneralSetPumpTime(time: Date.now))
        }

        return try bluetooth.writeMessage(packet).success
    }

    func notifyClockAdjusted(by offset: TimeInterval) {
        pumpDelegate.notify { delegate in
            guard let delegate = delegate else {
                self.log.error("Clock offset could not be reported -> Missing delegate")
                return
            }

            delegate.pumpManager(self, didAdjustPumpClockBy: offset)
        }
    }

    private func shouldSyncTime() -> Bool {
        guard state.allowAutomaticTimeSync else {
            return false
        }
        guard let lastRead = state.pumpTimeSyncedAt else {
            return false
        }

        // A new day for the pump, which can start at another moment than on the phone
        var calendar = Calendar.current
        if state.usingUtc, let pumpTimeZone = state.pumpTimeZone {
            calendar.timeZone = pumpTimeZone
        }
        return !calendar.isDate(lastRead, inSameDayAs: Date.now)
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

    /// The time as shown on the pump, and the exact moment of its clock
    private func fetchPumpClock() -> (time: Date, date: Date)? {
        do {
            let timePacket: DanaKitBasePacket = state
                .usingUtc ? DanaGeneralGetPumpTimeUtcWithTimezone() : DanaGeneralGetPumpTime()
            let timeResult = try bluetooth.writeMessage(timePacket)

            guard timeResult.success else {
                log.error("Failed to fetch pump time with utc...")
                return nil
            }

            if let data = timeResult.data as? PacketGeneralGetPumpTimeUtcWithTimezone {
                state.pumpTimeZone = TimeZone(secondsFromGMT: data.timezoneOffset * 3600)
                return (data.time, data.date)
            }

            guard let time = (timeResult.data as? PacketGeneralGetPumpTime)?.time else {
                return nil
            }

            return (time, time)
        } catch {
            log.error("Failed to sync time: \(error.localizedDescription)")
            return nil
        }
    }

    func syncHistory() -> [NewPumpEvent] {
        var hasHistoryModeBeenActivate = false
        do {
            let activateHistoryModePacket =
                DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 1))
            let activateHistoryModeResult = try bluetooth.writeMessage(activateHistoryModePacket)
            guard activateHistoryModeResult.success else {
                return []
            }

            hasHistoryModeBeenActivate = true

            let fetchHistoryPacket =
                DanaHistoryAll(options: PacketHistoryBase(from: state.lastStatusPumpDateTime, usingUtc: state.usingUtc))
            let fetchHistoryResult = try bluetooth.writeMessage(fetchHistoryPacket)
            guard fetchHistoryResult.success else {
                return []
            }

            let deactivateHistoryModePacket =
                DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 0))
            _ = try bluetooth.writeMessage(deactivateHistoryModePacket)

            guard let list = fetchHistoryResult.data as? [HistoryItem] else {
                return []
            }

            var events: [NewPumpEvent] = []
            for item in list {
                switch item.code {
                case HistoryCode.RECORD_TYPE_ALARM:
                    events.append(NewPumpEvent(
                        date: item.timestamp,
                        dose: nil,
                        raw: item.raw,
                        title: "Alarm: \(fetchHistoryPacket.getAlarmMessage(param8: item.alarm))",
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
                        date: item.timestamp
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

        } catch {
            log.error("Failed to sync history. Error: \(error.localizedDescription)")
            if hasHistoryModeBeenActivate {
                do {
                    let deactivateHistoryModePacket =
                        DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 0))
                    _ = try bluetooth.writeMessage(deactivateHistoryModePacket)
                } catch {}
            }
            return []
        }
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
