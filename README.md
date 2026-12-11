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

- `Sources/DealRadarCore/` — Shared cross-platform domain library (macOS + iOS):
  - `Models/` — Core models covering **Campaigns vs. Rewards** (`OfferKind`, `CampaignDetails`, `CampaignRecurrence`, `CampaignStage`, `ProgressUnit`, `CampaignTier`, `ProgressEntry`, `CampaignCycleRecord`), target domains (`DealDomain`), `ActionEntry`, `ScanLogEntry`, `AppSettings`, and local-only transaction auto-progress models (`UserCard`, `TransactionEvent`, `CampaignAutoMatchRules`, `TransactionMatchRecord`).
  - `Services/AI/` — Modularized AI analysis pipeline (`AIAnalysisTypes`, `AIAnalyzerService`, `+AppleFM`, `+CloudAPI`, `+PromptingAndValidation`) supporting on-device Apple Intelligence (`FoundationModels`), Apple Private Cloud Compute, and Cloud/LAN APIs (OpenAI-compatible, Anthropic with prompt caching, Google Gemini).
  - `Services/` — `DatabaseService` (SQLite WAL + FTS5 trigram + SQL-pushed summary/sidebar queries + local wallet/transaction tables), `DealIngestionPipeline`, `DeduplicationService`, `CrossDeviceDedupService`, `HybridLogicalClock`, `SyncMergeService`, `IssuerRegistry`, `UserFeedbackMemory`, `VisionOCRService`, `URLMetadataService`, `WidgetSnapshotStore`, `TransactionExtractorService`, `TransactionCampaignMatcher`, `KeychainService`, & `NotificationService`.
- `Sources/DealRadarSync/` — Private-database CloudKit sync layer (`CloudKitSyncCoordinator`, `DealRecordCodec` v2 with `encryptedValues` & manifest diffing, `RemoteInboxCodec`, `SharedInboxQueue`).
- `Sources/DealRadarEval/` — Offline AI evaluation harness CLI (`validate`, `sanitize`, `run`, `diff`) backed by `EvalFixtures/golden_v1.jsonl`.
- `Sources/DealRadar/` — Native macOS SwiftUI Liquid Glass app:
  - `Services/MessagesReaderService.swift` — Read-only SQLite WAL reader for `~/Library/Messages/chat.db` with `attributedBody` extraction, batched attachment loading, and directory monitoring.
  - `Store/` — Modularized `@Observable @MainActor` `DealStore` (`DealStore`, `+Mutations`, `+Scanning`, `+ImportAndRescan`).
  - `Views/` — Standard Apple macOS 26/27 SwiftUI Liquid Glass views (`NavigationSplitView`, `MenuBarExtra`, `Settings`, `QuickImportSheet`, `RescanSheet`, `ScanLogView`, `OnboardingView`).
- `ios/` — Native iOS companion app (`DealRadarIOS`), Share Extension (`DealRadarShareExtension`), and lightweight snapshot-driven WidgetKit extension (`DealRadarWidgets`).

## Documents

- [Product Requirements & Technical Architecture](docs/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/UI_DESIGN_SPEC.md)
- [AI Offline Evaluation Harness Design](docs/AI_EVAL_HARNESS_DESIGN.md)
- [Sync & Storage Refactor Design](docs/SYNC_AND_STORAGE_REFACTOR_DESIGN.md)
- [Transaction Auto-Progress Design](docs/TRANSACTION_AUTO_PROGRESS_DESIGN.md)
