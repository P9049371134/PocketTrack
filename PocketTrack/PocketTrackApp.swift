//
//  PocketTrackApp.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

@main
struct PocketTrackApp: App {
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.dark.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @State private var bootstrapController = PersistenceBootstrapController.shared
    @State private var appLockController = AppLockController.shared
    @State private var deepLinkRouter = DeepLinkRouter.shared

    private var preferredColorScheme: ColorScheme? {
        (AppAppearance(rawValue: appAppearanceRaw) ?? .dark).colorScheme
    }

    private var shouldShowPrivacyOverlay: Bool {
        appLockController.isLocked
            || (scenePhase != .active && appLockController.hideFinancialInfoInAppSwitcher)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                switch bootstrapController.state {
                case .ready(let container):
                    ContentView()
                        .modelContainer(container)
                        .onOpenURL { url in
                            deepLinkRouter.handleIncomingURL(
                                url,
                                in: container.mainContext,
                                isAppLocked: appLockController.isAppLockEnabled && appLockController.isLocked
                            )
                        }

                case .failed(let report):
                    DatabaseRecoveryView(
                        bootstrapController: bootstrapController,
                        report: report
                    )
                }

                if shouldShowPrivacyOverlay {
                    AppLockOverlayView(
                        controller: appLockController,
                        isLockedOverlay: appLockController.isLocked,
                        isActiveScene: scenePhase == .active
                    )
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    .zIndex(100)
                }
            }
            .defaultAppStorage(AppRuntimeIdentity.userDefaults)
            .preferredColorScheme(preferredColorScheme)
            .tint(AppTheme.brandEmerald)
            .onChange(of: scenePhase, initial: true) { _, newPhase in
                AmbientRuntimeObserver.shared.updateScenePhase(newPhase)
                appLockController.handleScenePhaseChange(newPhase)
                if newPhase == .background {
                    MicrophoneOwnershipController.shared.suspendForSecurityOrBackground()
                    Task {
                        await LocalModelManager.shared.unloadCurrentModel()
                    }
                }
                if newPhase == .active {
                    deepLinkRouter.consumePendingPostUnlockRouteIfUnlocked(
                        isAppLocked: appLockController.isAppLockEnabled && appLockController.isLocked
                    )
                }
            }
            .onChange(of: appLockController.isLocked) { _, isLocked in
                if isLocked {
                    MicrophoneOwnershipController.shared.suspendForSecurityOrBackground()
                    AIChatStorageService.shared.bumpAuthorizationRevision()
                    Task {
                        await LocalModelManager.shared.handlePrivacyOrLockRevocation()
                    }
                } else {
                    deepLinkRouter.consumePendingPostUnlockRouteIfUnlocked(isAppLocked: false)
                }
            }
        }
    }
}
