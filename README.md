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

- `Sources/DealRadar/Models/` — Core models covering **Campaigns vs. Rewards** (`OfferKind`, `CampaignDetails`, `CampaignRecurrence`, `CampaignStage`, `ProgressUnit`, `CampaignTier`, `ProgressEntry`), target domains (`DealDomain`: Banks / Card Networks / Payment Platforms / Airlines), `ActionEntry` (codes, passphrases, links, QR/poster images, concise participation guide), `ScanLogEntry`, `AppSettings`, and dynamic `SidebarDestination`.
- `Sources/DealRadar/Services/`:
  - `MessagesReaderService` — Read-only SQLite WAL reader for `~/Library/Messages/chat.db` covering all incoming messages (including unknown senders and spam/junk) with `attributedBody` typedstream extraction, attachment resolution, and directory monitoring.
  - `AIAnalyzerService` — First-principles AI-first full-text attribution and hybrid pipeline: **direct Stage-2 full extraction** (skipping Stage-1 triage) for live incoming messages and manual imports to guarantee 100% recall even on 3B on-device models; **dense 6-item / ≤1,200-char batch triage** (~216 ms/msg, per-item guardrail fallback) for on-device Apple AI historical backfills; **compact `hits` batch triage** (configurable 1–24 items/batch, up to 32 concurrent workers over a dedicated `URLSession` with `httpMaximumConnectionsPerHost = 32`) for Cloud and LAN OpenAI-compatible APIs; Stage-2 `messageType` chain-of-thought filtering + structured Campaign/Reward extraction (with small-model reward guard, automatic unescaped-quote JSON repair, exponential-backoff retries, and HTTP 502/text-only fallback); and **screenshot/text campaign progress parsing** (`analyzeProgressUpdate`). Supports on-device Apple Intelligence (`FoundationModels`), Apple Private Cloud Compute, and user-configured Cloud/LAN APIs (OpenAI-compatible, Anthropic, Google Gemini).
  - `VisionOCRService` — Local `VNRecognizeTextRequest` OCR, `VNDetectBarcodesRequest` QR decoding for posters/screenshots, and native `CIQRCodeGenerator` QR rendering for links (displayed inline on single-link detail cards and via popover on multi-link cards).
  - `URLMetadataService` — Two-tier native URL metadata resolver for bare-link manual imports (fast HTTP `<title>` / OpenGraph parser + offscreen `WKWebView` JS render fallback + opaque App deep-link wrapper detection).
  - `DeduplicationService` — Anti-hallucination substring verification, short-URL tagging, distinct-voucher-safe deduplication, and automatic active-campaign completion matching (`findMatchingActiveCampaign`).
  - `DatabaseService`, `KeychainService`, & `NotificationService` — Local SQLite WAL archive (`PRAGMA synchronous = NORMAL` + transactional batch log writes + full-table resumable scan indexing), JSON/Markdown export, macOS Keychain API key storage, and automatic reminder cancellation on completion/redemption.
- `Sources/DealRadar/Store/` — `@Observable` `DealStore` coordinating auto-monitoring, decoupled unified Stage-1/Stage-2 concurrent batch rescan (2-way dense batch on-device; configurable 1–32 concurrency × 1–24 items/batch for Cloud/LAN APIs; up to 500,000 all-time messages), progress tracking & auto-completion, undoable delete, `SMAppService` Launch at Login, and quick paste/drop import.
- `Sources/DealRadar/Views/` — Standard Apple macOS 26/27 SwiftUI Liquid Glass views (`NavigationSplitView` at root with isolated column/overlay/menu-bar observers, `MenuBarExtra`, `Settings`, `QuickImportSheet`, `RescanSheet`, `ScanLogView`, `OnboardingView`).

## Documents

- [Product Requirements & Technical Architecture](docs/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/UI_DESIGN_SPEC.md)
