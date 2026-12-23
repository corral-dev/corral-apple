// swift-tools-version: 6.0
// Portable SPM validation entry: macOS `swift test` runs Foundation-only product-logic
// regressions over Shared/Core. App shells and SwiftUI views (Shared/UI, iOS, macOS)
// stay on the Xcode path (project.yml); this manifest is never used by the Xcode build.
import PackageDescription

let package = Package(
    name: "Corral",
    platforms: [
        .iOS("17.5"),
        .macOS("14.5"),
    ],
    products: [
        .library(name: "Corral", targets: ["Corral"]),
    ],
    dependencies: [
        .package(url: "https://github.com/x0c/subswap-kit-swift.git", from: "0.1.2"),
        .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0"),
    ],
    targets: [
        .target(
            name: "Corral",
            dependencies: [
                .product(name: "SubswapQuotaCore", package: "subswap-kit-swift"),
                .product(name: "IrohLib", package: "iroh-ffi"),
            ],
            // Shared/Core is the Foundation-only layer compiled into every Apple
            // client (iOS and macOS app targets); SwiftUI shells and views stay on
            // the Xcode path (project.yml).
            path: "Shared/Core",
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .unsafeFlags(["-default-isolation", "MainActor"], .when(platforms: [.iOS, .macOS])),
            ]
        ),
        .testTarget(
            name: "CorralTests",
            dependencies: [
                "Corral",
                .product(name: "SubswapQuotaCore", package: "subswap-kit-swift"),
            ],
            path: "Tests",
            exclude: [
                // Xcode-only tests (UIKit/SwiftUI/AppModel/iOS-gated sources).
                // AppModelIdentityTests drives the real AppModel and runs
                // under Xcode only.
                "Fixtures",
                "AppModelIdentityTests.swift",
                "ChatActivityStateTests.swift",
                "ChatFileViewerTests.swift",
                "ChatKeyboardLayoutTests.swift",
                "ChatMarkdownTests.swift",
                "ChatScrollMomentumTests.swift",
                "ChatTopAlignmentLayoutTests.swift",
                "ChatWorkingLayoutTests.swift",
                "ConversationLoadEarlierLifecycleTests.swift",
                "ConversationProvisionalWorkingTests.swift",
                "FloatingImagePreviewTests.swift",
                "FulltextSearchStoreTests.swift",
                "HostConnectionTests.swift",
                "MessageBubbleLayoutTests.swift",
                "NewSessionChoiceLayoutTests.swift",
                "RuntimeLogoTests.swift",
                "SessionActionsMenuTests.swift",
                "SessionDeletionPresentationTests.swift",
                "SessionTextSizeTests.swift",
                "TerminalFunctionKeypadTests.swift",
                "UserPromptsLayoutTests.swift",
            ],
            sources: [
                "ChatDiagramBlockTests.swift",
                "ChatComposerPolicyTests.swift",
                "CocoCoreTests.swift",
                "ComposerCompletionsTests.swift",
                "SessionRestartTrackerTests.swift",
                "HapticFeedbackPolicyTests.swift",
                "ChatHistoryPullTests.swift",
                "ChatImageReferenceTests.swift",
                "ChatFileReferenceTests.swift",
                "ConversationPresentationTests.swift",
                "ConversationRetentionTests.swift",
                "ConversationSendCoordinatorTests.swift",
                "FollowUpQueueStoreTests.swift",
                "ConversationEchoAttachmentTests.swift",
                "ComposerDraftStoreTests.swift",
                "ConversationTailCacheTests.swift",
                "ConversationStreamingTests.swift",
                "ConversationTimelineTests.swift",
                "ConversationTimePolicyTests.swift",
                "DataReviewSafetyTests.swift",
                "HandshakeRaceTests.swift",
                "HostCustomNameTests.swift",
                "HostQuotaTests.swift",
                "PluginModelsTests.swift",
                "LanDiscoveryTests.swift",
                "NativeQuestionTests.swift",
                "NotificationLedgerTests.swift",
                "NotificationSoundTests.swift",
                "SessionNotificationTextTests.swift",
                "NotificationPreviewTests.swift",
                "NotificationReplyTests.swift",
                "NotificationTapRoutingTests.swift",
                "OneShotThrowingContinuationTests.swift",
                "PairingCancellationTests.swift",
                "PendingCommandStoreTests.swift",
                "PushEnvironmentTests.swift",
                "RecentSessionComboStoreTests.swift",
                "NewSessionOptionsTests.swift",
                "RuntimeCatalogTests.swift",
                "SessionCreationCoordinatorTests.swift",
                "RemoteClientLifecycleTests.swift",
                "ConnectionRecoveryTests.swift",
                "RemoteConnectionStabilityTests.swift",
                "RemoteCryptoTests.swift",
                "RemotePQCryptoTests.swift",
                "SessionListStoreTests.swift",
                "SessionNavigationHistoryTests.swift",
                "SessionListFilteringTests.swift",
                "SessionQuickFilterTests.swift",
                "SessionPresentationTests.swift",
                "DesktopSidebarProjectionTests.swift",
                "SessionListStructureMotionTests.swift",
                "DesktopSidebarSectionDockTests.swift",
                "SessionUserPromptsTests.swift",
                "ComposerHistoryTests.swift",
                "ConnectionFailureTextTests.swift",
                "CLIVersionSyncPolicyTests.swift",
                "CorralIDTests.swift",
                "SessionDetailModeStoreTests.swift",
                "ChatDisplayPreferencesTests.swift",
                "MobileZoomPreferencesTests.swift",
                "TerminalColorSchemeTests.swift",
                "TerminalInputPassiveTests.swift",
                "ClientPerformanceTests.swift",
                "LegacyDefaultsMigrationTests.swift",
                "NearbyHostDiscoveryTests.swift",
                "MarkdownConformanceAndTortureTests.swift",
                "P2PTransportTests.swift",
                "PushGatewayTests.swift",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
