# DealRadar (Local iMessage Filter)

A native macOS application built with SwiftUI and standard macOS Liquid Glass controls that monitors user-authorized macOS Messages (`chat.db`) and manual text/image imports, identifies genuine promotions and time-limited offers using on-device Apple Intelligence or user-configured AI APIs, and archives them with actionable redemption entries.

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

# Launch the app (optional --scan-1y triggers an immediate 1-year resumable backfill)
open dist/DealRadar.app
```

## Architecture Overview

- `Sources/DealRadar/Models/` — Core data models (`DealDomain` [Banks / 4 Payment Platforms / Airlines], `DealItem`, `ActionEntry`, `ScanLogEntry`, `AppSettings`, dynamic `SidebarDestination`).
- `Sources/DealRadar/Services/`:
  - `MessagesReaderService` — Read-only SQLite WAL reader for `~/Library/Messages/chat.db` covering all incoming messages (including unknown senders and spam/junk) with `attributedBody` typedstream extraction, attachment resolution, and directory monitoring.
  - `AIAnalyzerService` — Pure AI-first full-text attribution and two-stage pipeline (fast 2-field AI triage ~0.48s → full 14-field extraction only on hits) supporting on-device Apple Intelligence (`FoundationModels` with `@Generable` + `Attachment` vision + local Vision OCR), Apple Private Cloud Compute, and user-configured Cloud APIs (OpenAI-compatible, Anthropic, Google Gemini).
  - `VisionOCRService` — Fast local `VNRecognizeTextRequest` OCR for exact coupon code and URL preservation on poster images.
  - `DeduplicationService` — Anti-hallucination substring validation, short-URL tagging, and two-level deduplication/merging.
  - `DatabaseService`, `KeychainService`, & `NotificationService` — Local SQLite archive with full-table resumable scan indexing (`schema_version`), JSON/Markdown export, macOS Keychain storage for API keys, and automatic reminder cancellation when deals are marked used.
- `Sources/DealRadar/Store/` — `@Observable` `DealStore` coordinating auto-monitoring, 3-way concurrent batch rescan (up to 1 year / 50,000 messages), single/snippet rescan, dynamic institution tabs, and quick paste/drop import.
- `Sources/DealRadar/Views/` — Standard Apple macOS 26/27 SwiftUI Liquid Glass views (`NavigationSplitView`, `MenuBarExtra`, `Settings`, `QuickImportSheet`, `RescanSheet`, `ScanLogView`, `OnboardingView`).

## Documents

- [Product Requirements & Technical Architecture](docs/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/UI_DESIGN_SPEC.md)
