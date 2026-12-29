@testable import DanaKit
import Foundation
import LoopKit
import LoopKitUI
import SwiftUI
import Testing

@MainActor
struct DeletePumpTests {
    private let colorPalette = LoopUIColorPalette(
        guidanceColors: GuidanceColors(),
        carbTintColor: .green,
        glucoseTintColor: .teal,
        insulinTintColor: .orange,
        loopStatusColorPalette: StateColorPalette(unknown: .gray, normal: .green, warning: .yellow, error: .red),
        chartColorPalette: ChartColorPalette(
            axisLine: .gray,
            axisLabel: .gray,
            grid: .gray,
            presetTint: .gray,
            glucoseTint: .gray,
            insulinTint: .gray,
            carbTint: .gray
        )
    )

    /// The view model that the coordinator made for the settings screen
    private func settingsViewModel(of coordinator: DanaUICoordinator) -> DanaKitSettingsViewModel? {
        func search(_ value: Any, depth: Int) -> DanaKitSettingsViewModel? {
            if let viewModel = value as? DanaKitSettingsViewModel {
                return viewModel
            }
            guard depth > 0 else {
                return nil
            }
            return Mirror(reflecting: value).children.lazy.compactMap { search($0.value, depth: depth - 1) }.first
        }

        return (coordinator.viewControllers.first as? RootViewProvider).flatMap { search($0.anyRootView, depth: 6) }
    }

    @Test(.timeLimit(.minutes(1))) func deletingFromTheSettingsDeletesOnceAndCloses() async throws {
        let host = FakeHost()
        let pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState())
        pumpManager.state.isOnBoarded = true
        pumpManager.pumpManagerDelegate = host

        let coordinator = DanaUICoordinator(
            pumpManager: pumpManager,
            colorPalette: colorPalette,
            allowDebugFeatures: false,
            allowedInsulinTypes: [.novolog]
        )
        coordinator.completionDelegate = host
        coordinator.loadViewIfNeeded()
        let viewModel = try #require(settingsViewModel(of: coordinator))

        await withCheckedContinuation { continuation in
            host.onClose = { continuation.resume() }
            viewModel.stopUsingDana()
        }

        #expect(host.events == ["delete", "close"])
    }
}

@MainActor
private protocol RootViewProvider {
    var anyRootView: Any { get }
}

extension UIHostingController: RootViewProvider {
    fileprivate var anyRootView: Any { rootView }
}

/// Keeps the order in which the pump is deleted and the screen is closed
private nonisolated final class FakeHost: PumpManagerDelegate, CompletionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [String] = []
    var onClose: (() -> Void)?

    var events: [String] { lock.withLock { _events } }

    func pumpManagerWantsDeletion(_: PumpManager) async { lock.withLock { _events.append("delete") } }

    func completionNotifyingDidComplete(_: CompletionNotifying) {
        lock.withLock { _events.append("close") }
        onClose?()
    }

    func deviceManager(
        _: DeviceManager,
        logEventForDeviceIdentifier _: String?,
        type _: DeviceLogEntryType,
        message _: String,
        completion _: ((Error?) -> Void)?
    ) {}
    func deviceManagerControlDidBecomeReady(_: DeviceManager) {}
    func deviceManager(_: DeviceManager, recordAnalyticsEvent _: String, properties _: [AnyHashable: Any]?) {}
    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {}
    func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool { false }
    func pumpManagerPumpWasReplaced(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents _: Bool) {}
    func pumpManager(_: PumpManager, didError _: PumpManagerError) {}
    func pumpManager(_: PumpManager, didAdjustPumpClockBy _: TimeInterval) {}
    func pumpManagerDidUpdateState(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdate _: PumpManagerStatus, oldStatus _: PumpManagerStatus) {}
    func pumpManager(
        _: PumpManager,
        hasNewPumpEvents _: [NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents _: Bool,
        completion _: @escaping (Error?) -> Void
    ) {}
    func pumpManager(
        _: PumpManager,
        didReadReservoirValue _: Double,
        at _: Date,
        completion _: @escaping (
            Result<(newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool), Error>
        ) -> Void
    ) {}
    func pumpManager(
        _: PumpManager,
        didRequestBasalRateScheduleChange _: BasalRateSchedule,
        completion _: @escaping (Error?) -> Void
    ) {}
    @MainActor func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date { .distantPast }
    var detectedSystemTimeOffset: TimeInterval { 0 }
    @MainActor var automaticDosingEnabled: Bool { false }
    @MainActor var automatedTreatmentState: AutomatedTreatmentState? { nil }

    @MainActor func issueAlert(_: LoopKit.Alert) async {}
    @MainActor func retractAlert(identifier _: LoopKit.Alert.Identifier) async {}
    func doesIssuedAlertExist(identifier _: LoopKit.Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_: LoopKit.Alert, at _: Date) async throws {}
}
