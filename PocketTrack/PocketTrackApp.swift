//
//  PocketTrackApp.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

@main
struct PocketTrackApp: App {
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.system.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @State private var bootstrapController = PersistenceBootstrapController.shared
    @State private var appLockController = AppLockController.shared
    @State private var deepLinkRouter = DeepLinkRouter.shared

    private var preferredColorScheme: ColorScheme? {
        (AppAppearance(rawValue: appAppearanceRaw) ?? .system).colorScheme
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
                    .transition(.opacity)
                    .zIndex(100)
                }
            }
            .defaultAppStorage(AppRuntimeIdentity.userDefaults)
            .preferredColorScheme(preferredColorScheme)
            .onChange(of: scenePhase) { _, newPhase in
                appLockController.handleScenePhaseChange(newPhase)
                if newPhase == .background {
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
