# DealRadar (Local iMessage Filter)

DealRadar is the Swift project for **Rewards Filter**, a personal offer discovery, campaign tracking and benefits app for Mac with an optional iPhone companion.

Start with the [product requirements](docs/PRD.md), [decision register](docs/product/Decisions.md) and [acceptance scenarios](docs/product/Acceptance.md). These describe the target product, not a list of features already shipped. The existing build still contains earlier workflows.

Two documents define the target architecture:

- [Application architecture](docs/ARCHITECTURE.md) — device roles, local storage, business rules, workspaces, planning, notifications, CloudKit sync and recovery.
- [AI recognition pipeline](docs/AI_ARCHITECTURE.md) — source context, discovery, matching, structured fact extraction, visual QR posters, on-demand summaries and evaluation.

Start implementation from their [shared handoff](docs/ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh). Earlier engineering studies are background material, not additional pipeline stages.

## Requirements

- macOS 26.0+ / iOS 26.0+ with local oMLX serving `Qwen3.5-4B-8bit` on Mac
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

## Existing implementation

This source map describes the current project. In particular, legacy local WeChat ingestion and transaction matching are not part of the target workflows. See the [source boundaries](docs/product/Discovery.md#source-boundaries) and [progress rules](docs/product/Participation.md#progress-and-payout).

- `Sources/DealRadarExtensionKit/` — Shared domain primitives, issuer identity and QR rendering helpers.
- `Sources/DealRadarDomain/` — Pure Swift models, deterministic services, and AI pipeline contracts (`DealModels`, `DealLifecycleAndLedger`, `NormalizedMessageDocument`, `OfferStateMachineModels`, `AIContracts`, `OfferAIPipeline`, `IssuerRegistry`, `DeduplicationService`, `TriageBatchChunker`, `UserFeedbackMemory`, `TransactionModels`, `AirlineMileageModels`, `WeChatModels`). Zero GRDB, Vision, FoundationModels, Keychain, or SwiftUI dependencies.
- `Sources/DealRadarCore/` — GRDB 7 SQLite WAL + FTS5 storage and application services (`DealRepository`, `IngestionEngine` + `IngestionEngine+BatchPool`, `ActiveDealContextRetriever`, `SemanticFeedbackStore`, `MileageOperationsService`, `TransactionIngestionService`, `CloudAPIKeyResolver`, `KeychainService`, `NotificationService`). Zero `Vision` or `FoundationModels` imports.
- `Sources/DealRadarAI/` — Sibling AI inference module (`OfferIntelligenceEngine`, `OfferStateMachine`, `PolicyCompiler`, `PosterVisionAnalyzer`, `PosterLayoutClusterer`, `DocumentPreprocessor`, 6-stage `OfferValidationPipeline` incl. `StateTransitionGuardStage`, `AppleOnDeviceBackend`, `ApplePCCBackend`, `CloudAPIBackend`, `CascadeRoutingBackend`). Zero GRDB, Keychain, `ProcessInfo.environment`, or SwiftUI dependencies.
- `Sources/DealRadarSync/` — CloudKit and WebDAV synchronization components.
- `Sources/DealRadarMacIngestion/` — macOS Messages reader and legacy WeChat adapters.
- `Sources/DealRadarEval/` — Offline AI evaluation CLI for fixture validation, model runs, benchmarks and comparisons.
- `Sources/DealRadarOps/` — Diagnostic CLI utilities for WeChat replay, scan-log recovery, and deal rechecks.
- `Sources/DealRadar/` — Native macOS SwiftUI Liquid Glass app (`DealRadarApp` composition root, `@Observable @MainActor` `DealStore`, `NavigationSplitView`, `MenuBarExtra`, `SettingsView`, `ScanLogView`, `QuickImportSheet`, `RescanSheet`, `OnboardingView`).
- `ios/` — Native iPhone companion app (`DealRadarIOS`).

## Archived historical designs

These earlier engineering studies are archived under `docs/archive/` for historical reference only. Where they differ from the [current PRD](docs/PRD.md) and [v1 architecture](docs/ARCHITECTURE.md), the active v1 documents govern.

- [AI Pipeline V2 Architecture](docs/archive/ai-pipeline-v2.md)
- [Product Requirements & Technical Architecture (v0.2)](docs/archive/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/archive/UI_DESIGN_SPEC.md)
- [AI Offline Evaluation Harness Design](docs/archive/AI_EVAL_HARNESS_DESIGN.md)
- [Sync & Storage Refactor Design](docs/archive/SYNC_AND_STORAGE_REFACTOR_DESIGN.md)
- [Transaction Auto-Progress Design](docs/archive/TRANSACTION_AUTO_PROGRESS_DESIGN.md)
