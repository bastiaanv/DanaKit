import Combine
import LoopKit
import LoopKitUI
import SwiftUI
import UIKit

enum DanaUIScreen {
    case firstRunScreen
    case danarsv3Explaination
    case danaiExplaination
    case insulinConfirmationScreen
    case bolusSpeedScreen
    case deviceScanningScreen
    case autoLockScreen
    case setupComplete
    case settings
    case userOptions
    case bolusSpeed
    case insulinType
    case refillCannulaOnly
    case refillFull

    /// hasAutoLock: the paired pump has the auto lock setting (Dana-i2)
    func next(hasAutoLock: Bool) -> DanaUIScreen? {
        switch self {
        case .firstRunScreen:
            return nil
        case .danarsv3Explaination:
            return .insulinConfirmationScreen
        case .danaiExplaination:
            return .insulinConfirmationScreen
        case .insulinConfirmationScreen:
            return .bolusSpeedScreen
        case .bolusSpeedScreen:
            return .deviceScanningScreen
        case .deviceScanningScreen:
            return hasAutoLock ? .autoLockScreen : .setupComplete
        case .autoLockScreen:
            return .setupComplete
        default:
            return nil
        }
    }
}

class DanaUICoordinator: UINavigationController, @MainActor PumpManagerOnboarding, @MainActor CompletionNotifying,
    UINavigationControllerDelegate
{
    var pumpManagerOnboardingDelegate: PumpManagerOnboardingDelegate?

    var completionDelegate: CompletionDelegate?

    var screenStack = [DanaUIScreen]()
    var currentScreen: DanaUIScreen {
        screenStack.last ?? .firstRunScreen
    }

    /// How many screens there were when the last one came into view
    private(set) var shownScreenCount = 0

    private let colorPalette: LoopUIColorPalette

    private var pumpManager: DanaKitPumpManager

    private var allowedInsulinTypes: [InsulinType]

    private var allowDebugFeatures: Bool

    init(
        pumpManager: DanaKitPumpManager? = nil,
        colorPalette: LoopUIColorPalette,
        pumpManagerSettings: PumpManagerSetupSettings? = nil,
        allowDebugFeatures: Bool,
        allowedInsulinTypes: [InsulinType] = []
    )
    {
        if let pumpManager {
            self.pumpManager = pumpManager
        } else if let pumpManagerSettings {
            // Without a schedule, the app cannot set temp basals until the user saves one that the pump supports
            let basal = try? DanaKitPumpManagerState.convertBasal(pumpManagerSettings.basalSchedule.items)
            self.pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(basalSchedule: basal))
        } else {
            self.pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(rawValue: [:]))
        }

        self.colorPalette = colorPalette
        self.allowDebugFeatures = allowDebugFeatures
        self.allowedInsulinTypes = allowedInsulinTypes

        super.init(navigationBarClass: UINavigationBar.self, toolbarClass: UIToolbar.self)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self

        navigationBar.prefersLargeTitles = true // Ensure nav bar text is displayed correctly

        if screenStack.isEmpty {
            screenStack = [getInitialScreen()]
            let viewController = viewControllerForScreen(currentScreen)
            viewController.isModalInPresentation = false
            setViewControllers([viewController], animated: false)
        }
    }

    /// Going back only changes the view controllers. This is not called when a swipe back is cancelled.
    /// A new screen can be added to the view controllers later than to `screenStack`, so that is not seen as going back
    func navigationController(_: UINavigationController, didShow _: UIViewController, animated _: Bool) {
        if viewControllers.count < shownScreenCount {
            screenStack = Array(screenStack.prefix(viewControllers.count))
        }
        shownScreenCount = viewControllers.count
    }

    private func hostingController<Content: View>(
        rootView: Content,
        title: String? = nil,
        largeTitleDisplayMode: UINavigationItem.LargeTitleDisplayMode = .automatic
    ) -> DismissibleHostingController<some View> {
        let rootView = rootView
            .environment(\.appName, Bundle.main.bundleDisplayName)

        let hostedView = DismissibleHostingController(content: rootView, colorPalette: colorPalette)
        hostedView.navigationItem.title = title
        hostedView.navigationItem.largeTitleDisplayMode = largeTitleDisplayMode

        return hostedView
    }

    private func viewControllerForScreen(_ screen: DanaUIScreen) -> UIViewController {
        switch screen {
        case .firstRunScreen:
            return hostingController(
                rootView: DanaKitSetupView(nextAction: goToExplaination),
                title: String(localized: "Welcome!", comment: "Onboarding Header")
            )

        case .danarsv3Explaination:
            return hostingController(
                rootView: DanaRSv3Explaination(nextAction: stepFinished),
                title: String(localized: "Setting up DanaRS v3", comment: "Title for danars v3 explaination")
            )

        case .danaiExplaination:
            return hostingController(
                rootView: DanaIExplainationView(nextAction: stepFinished),
                title: String(localized: "Setting up Dana-i/i2", comment: "Title for dana-i and dana-i2 explaination")
            )

        case .insulinConfirmationScreen:
            let confirm: (InsulinType) -> Void = { confirmedType in
                self.pumpManager.state.insulinType = confirmedType
                self.stepFinished()
            }
            let view = InsulinTypeConfirmation(
                initialValue: allowedInsulinTypes[0],
                supportedInsulinTypes: allowedInsulinTypes,
                didConfirm: confirm
            )
            return hostingController(
                rootView: view,
                title: String(localized: "Insulin Type", comment: "Title for insulin type")
            )

        case .bolusSpeedScreen:
            let next: (BolusSpeed) -> Void = { bolusSpeed in
                self.pumpManager.state.bolusSpeed = bolusSpeed
                self.stepFinished()
            }

            return hostingController(
                rootView: DanaKitPumpSpeed(next: next),
                title: String(localized: "Delivery speed", comment: "Title for delivery speed")
            )

        case .deviceScanningScreen:
            pumpManager.state.isOnBoarded = true
            pumpManager.notifyStateDidChange()
            pumpManagerOnboardingDelegate?.pumpManagerOnboarding(didOnboardPumpManager: pumpManager)

            let viewModel = DanaKitScanViewModel(pumpManager, nextStep: pairingFinished)
            return hostingController(
                rootView: DanaKitScanView(viewModel: viewModel),
                title: String(localized: "Pairing", comment: "Title for DanaKitScanView")
            )

        case .autoLockScreen:
            let viewModel = DanaKitAutoLockViewModel(pumpManager, nextStep: stepFinished)
            return hostingController(
                rootView: DanaKitAutoLock(viewModel: viewModel),
                title: String(localized: "Auto lock", comment: "Title for Dana-i2 auto lock")
            )

        case .setupComplete:
            let nextStep: () -> Void = {
                self.pumpManagerOnboardingDelegate?.pumpManagerOnboarding(didCreatePumpManager: self.pumpManager)
                self.completionDelegate?.completionNotifyingDidComplete(self)

                self.pumpManager.pumpDelegate.notify { delegate in
                    guard let delegate else {
                        return
                    }

                    let dose = DoseEntry.resume(insulinType: self.pumpManager.state.insulinType)
                    delegate.pumpManager(
                        self.pumpManager,
                        hasNewPumpEvents: [NewPumpEvent.resume(dose: dose, date: dose.startDate)],
                        lastReconciliation: Date.now,
                        replacePendingEvents: true
                    ) { _ in }
                }
            }

            let view = DanaKitSetupCompleteView(
                finish: nextStep,
                friendlyPumpModelName: pumpManager.state.getFriendlyDeviceName(),
                imageName: pumpManager.state.getDanaPumpImageName()
            )
            return hostingController(
                rootView: view,
                title: String(localized: "Setup Complete", comment: "Title for setup complete")
            )

        case .settings:
            let viewModel = DanaKitSettingsViewModel(
                pumpManager,
                toUserOptions: { self.navigateTo(.userOptions) },
                toBolusSpeed: { self.navigateTo(.bolusSpeed) },
                toInsulinType: { self.navigateTo(.insulinType) },
                toRefill: { cannulaOnly in self.navigateTo(cannulaOnly ? .refillCannulaOnly : .refillFull) },
                // Not stepFinished: the settings have already deleted the pump
                didFinish: { self.completionDelegate?.completionNotifyingDidComplete(self) }
            )
            let view = DanaKitSettingsView(
                viewModel: viewModel,
                supportedInsulinTypes: allowedInsulinTypes,
                imageName: pumpManager.state.getDanaPumpImageName()
            )
            return hostingController(
                rootView: view,
                title: pumpManager.state.getFriendlyDeviceName()
            )

        case .userOptions:
            let viewModel = DanaKitUserSettingsViewModel(pumpManager)
            return hostingController(
                rootView: DanaKitUserSettingsView(viewModel: viewModel),
                title: String(localized: "User options", comment: "Title for user options")
            )

        case .bolusSpeed:
            let bolusSpeedChanged: (BolusSpeed) -> Void = { bolusSpeed in
                self.pumpManager.state.bolusSpeed = bolusSpeed
                self.pumpManager.notifyStateDidChange()
            }

            return hostingController(
                rootView: DanaKitSettingsPumpSpeed(
                    value: Int(pumpManager.state.bolusSpeed.rawValue),
                    didChange: bolusSpeedChanged
                ),
                title: String(localized: "Delivery speed", comment: "Title for delivery speed")
            )

        case .insulinType:
            let confirmInsulinType: (InsulinType) -> Void = { insulinType in
                self.pumpManager.state.insulinType = insulinType
                self.pumpManager.notifyStateDidChange()
            }
            return hostingController(
                rootView: InsulinTypeView(
                    initialValue: pumpManager.state.insulinType ?? allowedInsulinTypes[0],
                    supportedInsulinTypes: allowedInsulinTypes,
                    didConfirm: confirmInsulinType
                ),
                title: String(localized: "Insulin Type", comment: "Title for insulin type")
            )

        case .refillCannulaOnly:
            let viewModel = DanaKitRefillReservoirCannulaViewModel(pumpManager: pumpManager, cannulaOnly: true)
            return hostingController(
                rootView: DanaKitRefillReservoirAndCannulaView(viewModel: viewModel),
                title: String(localized: "Cannula refill", comment: "Title for reservoir/cannula refill")
            )

        case .refillFull:
            let viewModel = DanaKitRefillReservoirCannulaViewModel(pumpManager: pumpManager, cannulaOnly: false)
            return hostingController(
                rootView: DanaKitRefillReservoirAndCannulaView(viewModel: viewModel),
                title: String(localized: "Reservoir/cannula refill", comment: "Title for reservoir/cannula refill")
            )
        }
    }

    /// Pairing can finish after the user went back, or twice when the user came back to this screen
    func pairingFinished() {
        guard currentScreen == .deviceScanningScreen else {
            return
        }

        stepFinished()
    }

    func stepFinished() {
        if let nextStep = currentScreen.next(hasAutoLock: pumpManager.state.autoLock != nil) {
            navigateTo(nextStep)
        } else {
            Task { @MainActor in
                await pumpManager.delete()
                self.completionDelegate?.completionNotifyingDidComplete(self)
            }
        }
    }

    func getInitialScreen() -> DanaUIScreen {
        if pumpManager.isOnboarded {
            return .settings
        }

        if pumpManager.state.insulinType != nil {
            return .deviceScanningScreen
        }

        return .firstRunScreen
    }

    func goToExplaination(_ index: Int) {
        switch index {
        case 1:
            navigateTo(.danarsv3Explaination)
            return
        case 2:
            navigateTo(.danaiExplaination)
            return
        default:
            return
        }
    }

    func navigateTo(_ screen: DanaUIScreen) {
        screenStack.append(screen)
        let viewController = viewControllerForScreen(screen)
        viewController.isModalInPresentation = false
        pushViewController(viewController, animated: true)
        viewController.view.layoutSubviews()
    }
}
