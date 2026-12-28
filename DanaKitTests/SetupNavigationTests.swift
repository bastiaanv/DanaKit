@testable import DanaKit
import LoopKit
import LoopKitUI
import SwiftUI
import Testing
import UIKit

@MainActor struct SetupNavigationTests {
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    private let coordinator: DanaUICoordinator

    init() async throws {
        UIView.setAnimationsEnabled(false)
        coordinator = DanaUICoordinator(colorPalette: EnvironmentValues().colorPalette, allowDebugFeatures: false, allowedInsulinTypes: [.novolog])
        window.rootViewController = coordinator
        window.makeKeyAndVisible()

        for screen in [DanaUIScreen.danaiExplaination, .insulinConfirmationScreen, .bolusSpeedScreen, .deviceScanningScreen] {
            coordinator.navigateTo(screen)
            try await waitForScreen(screen, count: coordinator.screenStack.count)
        }
    }

    @Test func nextAfterGoingBackOpensPairingAgain() async throws {
        coordinator.popViewController(animated: false)
        try await waitForScreen(.bolusSpeedScreen, count: 4)

        coordinator.stepFinished()

        try await waitForScreen(.deviceScanningScreen, count: 5)
    }

    @Test func pairingThatFinishesAfterGoingBackIsIgnored() async throws {
        coordinator.popViewController(animated: false)
        try await waitForScreen(.bolusSpeedScreen, count: 4)

        coordinator.pairingFinished()

        #expect(coordinator.currentScreen == .bolusSpeedScreen)
    }

    /// A step after the last screen deletes the pump and closes the setup
    @Test func pairingThatFinishesTwiceMovesOnOnce() async throws {
        let delegate = CompletionSpy()
        coordinator.completionDelegate = delegate

        coordinator.pairingFinished()
        coordinator.pairingFinished()
        try await Task.sleep(for: .milliseconds(300))

        #expect(!delegate.isCompleted)
        try await waitForScreen(.setupComplete, count: 6)
    }

    private final class CompletionSpy: CompletionDelegate {
        private(set) var isCompleted = false

        func completionNotifyingDidComplete(_: CompletionNotifying) {
            isCompleted = true
        }
    }

    private struct NotShown: Error {}

    private func waitForScreen(_ screen: DanaUIScreen, count: Int) async throws {
        for _ in 0 ..< 200 {
            coordinator.view.layoutIfNeeded()
            if coordinator.currentScreen == screen, coordinator.shownScreenCount == count {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NotShown()
    }
}
