import Foundation
import LoopKit

// MARK: - History / pump data sync

extension DanaKitPumpManager {
    public func syncPump(_ completion: ((Date?) -> Void)?) {
        syncQueue.async {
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
                    self.settleUnansweredBolus(&events)
                    if let pendingBolus = self.state.bolusDose {
                        events.append(NewPumpEvent.bolus(
                            dose: pendingBolus.toDoseEntry(endDate: nil),
                            date: pendingBolus.startDate
                        ))
                    }

                    if self.shouldSyncTime() {
                        self.syncTime()
                    }

                    let pumpTime = self.fetchPumpTime()
                    if let pumpTime = pumpTime {
                        self.state.pumpTimeSyncedAt = Date.now
                        self.state.pumpTime = pumpTime
                    }

                    self.state.lastStatusPumpDateTime = pumpTime ?? Date.now
                    self.state.lastStatusDate = Date.now
                    self.disconnect()

                    self.issueHeartbeatIfNeeded()
                    self.notifyStateDidChange()

                    self.pumpDelegate.notify { delegate in
                        guard let delegate = delegate else {
                            this.log.error("Reservoir level & last check could not be reported -> Missing delegate")
                            return
                        }

                        do {
                            try await delegate.pumpManager(
                                this,
                                hasNewPumpEvents: events,
                                lastReconciliation: this.state.lastStatusDate,
                                replacePendingEvents: true
                            )
                        } catch {
                            this.handlePumpDelegateError(method: "hasNewPumpEvents", error)
                        }
                        do {
                            _ = try await delegate.pumpManager(
                                this,
                                didReadReservoirValue: this.state.reservoirLevel,
                                at: this.state.lastStatusDate
                            )
                        } catch {
                            this.handlePumpDelegateError(method: "didReadReservoirValue", error)
                        }
                        await delegate.pumpManagerDidUpdateState(this)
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

    func fetchPumpTime() -> Date? {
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
            }

            let date = state.usingUtc ? (timeResult.data as? PacketGeneralGetPumpTimeUtcWithTimezone)?
                .time : (timeResult.data as? PacketGeneralGetPumpTime)?.time
            guard let date = date else {
                return nil
            }

            return date
        } catch {
            log.error("Failed to sync time: \(error.localizedDescription)")
            return nil
        }
    }

    /// Replaces the record of an unanswered bolus in `events`, which come from the history of the pump, by the finished
    /// dose. Without a record the bolus is assumed to be delivered in full once it would have ended, as is done for a
    /// bolus during which the connection is lost: IOB can then be too high, but never too low.
    func settleUnansweredBolus(_ events: inout [NewPumpEvent]) {
        guard state.hasUnansweredBolus, let bolus = state.bolusDose else {
            return
        }

        if let index = events.lastIndex(where: {
            guard let dose = $0.dose, dose.type == .bolus else {
                return false
            }
            return abs(dose.programmedUnits - bolus.value) < 0.01
        }) {
            log.info("Unanswered bolus of \(bolus.value)U was found in the history of the pump")
            events.remove(at: index)
        } else if Date.now > bolus.expectedEndDate.addingTimeInterval(.minutes(1)) {
            log.warning("Unanswered bolus of \(bolus.value)U was not found in the history of the pump, assuming it was delivered")
        } else {
            // Can still be running, so it stays pending until the next sync
            return
        }

        bolus.deliveredUnits = bolus.value
        let dose = bolus.toDoseEntry(endDate: bolus.expectedEndDate)
        events.append(NewPumpEvent.bolus(dose: dose, date: dose.startDate))
        state.bolusDose = nil
    }

    private func syncHistory() -> [NewPumpEvent] {
        var hasHistoryModeBeenActivate = false
        do {
            let activateHistoryModePacket =
                DanaGeneralSetHistoryUploadMode(options: PacketGeneralSetHistoryUploadMode(mode: 1))
            let activateHistoryModeResult = try bluetooth.writeMessage(activateHistoryModePacket)
            guard activateHistoryModeResult.success else {
                return []
            }

            hasHistoryModeBeenActivate = true

            // Another command can have moved the date past an unanswered bolus, which still has to be found
            let historyStart = min(
                state.bolusDose?.unansweredHistoryStart ?? state.lastStatusPumpDateTime,
                state.lastStatusPumpDateTime
            )
            let fetchHistoryPacket =
                DanaHistoryAll(options: PacketHistoryBase(from: historyStart, usingUtc: state.usingUtc))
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
                            startDate: item.timestamp,
                            wasProgrammedByPumpUI: true
                        ),
                        date: item.timestamp
                    ))

                case HistoryCode.RECORD_TYPE_SUSPEND:
                    if item.value! == 1 {
                        events.append(NewPumpEvent.suspend(dose: DoseEntry.suspend(suspendDate: item.timestamp)))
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
                        raw: item.raw,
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
                        raw: item.raw,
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
