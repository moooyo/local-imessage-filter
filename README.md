# DealRadar (Local iMessage Filter)

A native macOS application built with SwiftUI and standard macOS Liquid Glass controls that monitors user-authorized macOS Messages (`chat.db`) and manual text/image imports, separates valuable bank, payment-platform, and airline offers into **Campaigns** (progress-tracked) and **Rewards** (ready to redeem) using on-device Apple Intelligence or user-configured AI APIs, and archives them into dynamically grouped institution tabs.

## Requirements

- macOS 26.0+ (macOS 27.0+ recommended for on-device Apple Intelligence `.vision` and Private Cloud Compute)
- Xcode 26+ / 27+ (Swift 6.2+)
- **Full Disk Access (FDA)** in *System Settings → Privacy & Security* for automatic macOS Messages monitoring (manual paste/drag-and-drop works without FDA)

## Build, Test & Run

```bash
# Run unit tests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test

# Build and package dist/DealRadar.app
# Automatically signs with your local Developer ID / Apple Development certificate (or CODESIGN_IDENTITY=...)
# so macOS Full Disk Access (TCC) persists across rebuilds.
./scripts/build-app.sh debug   # or: ./scripts/build-app.sh release

# Launch the app (optional --scan-1y or --scan-all triggers an immediate resumable backfill)
open dist/DealRadar.app
```

## Architecture Overview

DealRadar uses a symmetric hexagonal module layout separating pure domain rules, SQLite storage, AI inference, CloudKit sync, and platform ingestion:

- `Sources/DealRadarExtensionKit/` — Lightweight shared kit linked by WidgetKit and Share Extension (`QRCodeRenderer`, `IssuerBrandBadge`, widget snapshots).
- `Sources/DealRadarDomain/` — Pure Swift models, deterministic services, and AI pipeline contracts (`DealModels`, `DealLifecycleAndLedger`, `NormalizedMessageDocument`, `OfferStateMachineModels`, `AIContracts`, `OfferAIPipeline`, `IssuerRegistry`, `DeduplicationService`, `TriageBatchChunker`, `UserFeedbackMemory`, `TransactionModels`, `AirlineMileageModels`, `WeChatModels`). Zero GRDB, Vision, FoundationModels, Keychain, or SwiftUI dependencies.
- `Sources/DealRadarCore/` — GRDB 7 SQLite WAL + FTS5 storage and application services (`DealRepository`, `IngestionEngine` + `IngestionEngine+BatchPool`, `ActiveDealContextRetriever`, `SemanticFeedbackStore`, `MileageOperationsService`, `TransactionIngestionService`, `CloudAPIKeyResolver`, `KeychainService`, `NotificationService`). Zero `Vision` or `FoundationModels` imports.
- `Sources/DealRadarAI/` — Sibling AI inference module (`OfferIntelligenceEngine`, `OfferStateMachine`, `PolicyCompiler`, `PosterVisionAnalyzer`, `PosterLayoutClusterer`, `DocumentPreprocessor`, 6-stage `OfferValidationPipeline` incl. `StateTransitionGuardStage`, `AppleOnDeviceBackend`, `ApplePCCBackend`, `CloudAPIBackend`, `CascadeRoutingBackend`). Zero GRDB, Keychain, `ProcessInfo.environment`, or SwiftUI dependencies.
- `Sources/DealRadarSync/` — Private-database CloudKit sync layer (`CloudKitSyncCoordinator`, `DealRecordCodec` v2 with `encryptedValues` & manifest diffing, `RemoteInboxCodec`, `SharedInboxQueue`).
- `Sources/DealRadarMacIngestion/` — macOS-only local ingestion adapters (`MessagesReaderService`, WeChat SQLCipher VFS/zstd/image decoder, `WeChatMessageBundler`, `WeChatGapResilientSyncService`, `IngestionEngine+WeChatPool`).
- `Sources/DealRadarEval/` — Offline AI evaluation harness CLI (`validate`, `sanitize`, `harvest`, `ablate`, `run`, `bench`, `compare`, `diff`) covering 8 suites (`triage`, `extraction`, `multi_offer`, `gray_zone`, `progress`, `state_machine`) across Apple On-Device, LAN, and Cloud models.
- `Sources/DealRadarOps/` — Diagnostic CLI utilities for WeChat replay, scan-log recovery, and deal rechecks.
- `Sources/DealRadar/` — Native macOS SwiftUI Liquid Glass app (`DealRadarApp` composition root, `@Observable @MainActor` `DealStore`, `NavigationSplitView`, `MenuBarExtra`, `SettingsView`, `ScanLogView`, `QuickImportSheet`, `RescanSheet`, `OnboardingView`).
- `ios/` — Native iOS companion app (`DealRadarIOS`), Share Extension (`DealRadarShareExtension`), and lightweight snapshot-driven WidgetKit extension (`DealRadarWidgets`).

## Documents

- [AI Pipeline V2 Architecture](docs/ai-pipeline-v2.md)
- [Product Requirements & Technical Architecture](docs/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/UI_DESIGN_SPEC.md)
- [AI Offline Evaluation Harness Design](docs/AI_EVAL_HARNESS_DESIGN.md)
- [Sync & Storage Refactor Design](docs/SYNC_AND_STORAGE_REFACTOR_DESIGN.md)
- [Transaction Auto-Progress Design](docs/TRANSACTION_AUTO_PROGRESS_DESIGN.md)
