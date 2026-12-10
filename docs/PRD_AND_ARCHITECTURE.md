# Product Requirements & Technical Architecture (MVP v0.1)

## 1. Product Goal & Core User Scenarios

### Positioning

A native macOS desktop utility (**DealRadar**) that monitors user-authorized macOS Messages (including known senders, unknown senders, and spam/junk buckets) and accepts quick manual text/image drops. Whenever new content arrives, the app uses on-device **Apple Intelligence** (default) or a **user-configured AI API** to identify valuable bank, payment-platform, and airline promotions, archiving them into dynamically grouped institution tabs with actionable redemption entries.

### Core User Scenarios

- **Cutting Through SMS / iMessage Promotional Noise**: Banks, card networks, payment platforms, and airlines send high volumes of alerts mixed with rare, high-value promotions (cashback milestones, instant-discount vouchers, milestone rewards, half-price dining coupons, mileage bonuses). The app scans all incoming messages in the background, surfaces genuine deals, and ignores OTPs, transaction/balance alerts, delivery notices, and loan ads.
- **Dynamic Institution Grouping**: Instead of fixed generic buckets, the sidebar automatically grows and shrinks tabs per discovered bank, payment platform, or airline (`招商银行`, `中国银行`, `兴业银行`, `美国运通`, `云闪付`, `中国国航`, etc.).
- **Zero-Friction Capture from Any Channel**: Users can press `⌘⇧V` or drag text/promotional posters from WeChat groups, Xiaohongshu, or browsers directly into the app or menu bar popover for instant extraction.
- **Anti-Disturbance Redemption Tracking**: Once a user redeems an offer, a single click on **Mark as Used (`标为已使用`)** archives it into the `Used` (`已使用`) view, clears it from active views and the menu bar, and cancels any scheduled expiry notifications.
- **Deep Historical Backfill (Up to 1 Year) & Targeted Re-Analysis**: Users can scan recent history (`24h`, `7d`, `30d`, `90d`, `1 Year`, or custom range) with resumable SQLite progress tracking, re-analyze individual entries with optional model/hint overrides, or highlight an excerpt in raw text to extract a standalone deal.

---

## 2. Finalized Product Decisions

| Area | Final Decision | Architectural Impact |
|---|---|---|
| **Distribution** | Standalone Developer ID–signed and Apple-notarized DMG (not Mac App Store); local dev builds auto-sign with `Developer ID Application` or `Apple Development` | Allows requesting **Full Disk Access (FDA)** to read macOS Messages `chat.db`, and keeps TCC FDA permissions intact across local rebuilds (no ad-hoc `cdhash` churn). |
| **MVP Sources** | macOS Messages full auto-monitoring (all incoming rows including unknown senders and spam/junk) + manual paste/drag-and-drop (text & images) | Covers iMessage and iPhone-synced/forwarded SMS automatically; third-party IM/browser content enters via quick paste/drop. |
| **Target Offer Scope** | Focused strictly on **three domains**: **Banks & Card Networks** (including Amex/Visa/Mastercard/JCB), **Four Payment Platforms** (`微信支付`, `支付宝`, `抖音支付`, `云闪付`), and **Airlines** | High signal-to-noise ratio; sidebar groups dynamically by discovered `issuerName` under these three domains. |
| **AI Attribution Philosophy** | **Pure AI-first full-text reasoning** (zero hardcoded merchant regexes or alias dictionaries) | Full raw message text (plus image & local Vision OCR text when applicable) is passed to the AI so the model decides ownership and domain semantically (e.g., a bank issuing a WeChat voucher stays under that bank). |
| **AI Engine** | On-device **Apple Intelligence (`FoundationModels`)** by default (two-stage fast triage → full extraction), plus optional **Apple Private Cloud Compute (PCC)** and **user-configured Cloud APIs** (OpenAI-compatible, Anthropic, Gemini) | Out-of-the-box offline operation with ~0.48s non-deal triage speed; zero external runtime dependencies or bundled model downloads. |
| **Scanning Scope & Privacy** | **Scan all incoming messages** (no contact-list exclusion). Prominent privacy warning + confirmation alert when enabling Cloud AI APIs. | Default on-device Apple AI keeps all message content strictly local; Settings explicitly discloses third-party data exposure risks before Cloud API activation. |
| **Cross-Device Scope** | **macOS-only** (no iOS companion app, no cross-device QR handoff) | Detail view optimizes purely for Mac actions: copy coupon code/passphrase, open link with domain/short-link check, read numbered steps. |
| **UI Stack** | **Native Swift + SwiftUI** targeting **macOS 26+** using **strictly standard Apple Liquid Glass controls** | Authentic first-party macOS look & motion (`NavigationSplitView`, `.windowToolbarStyle(.unified)`, `.glassEffect`, `.buttonStyle(.glass)` / `.glassProminent`); zero custom shaders or flashy web-style overlays. |

---

## 3. Implemented MVP (v0.1) Architecture

### Data Ingestion (`MessagesReaderService`)

- **Read-Only WAL Access**: Opens `~/Library/Messages/chat.db` strictly with `SQLITE_OPEN_READONLY` and short busy timeout.
- **Full Coverage (Including Unknown Senders & Junk/Spam)**: Queries the `message` table directly with `is_from_me = 0` and `COALESCE(associated_message_type, 0) = 0` (excluding only sent messages and iMessage tapback reactions), intentionally applying **no** `is_spam` or `is_filtered` exclusion so unknown-sender and filtered/junk messages synced to Mac are fully scanned.
- **Rich Body & Attachment Parsing**: Reads both `text` and legacy typedstream / `NSAttributedString` `attributedBody` binary blobs, plus linked image attachments (`message_attachment_join`).
- **Incremental Monitoring & High-Volume Backfill**: Monitors `~/Library/Messages` via `DispatchSourceFileSystemObject` + low-frequency WAL polling using a persisted `ROWID` cursor; date-range rescans support up to **50,000 messages** per run.
- **iPhone Historical & Live Sync Prerequisite**: Historical SMS sync from iPhone to Mac relies on Apple's **Messages in iCloud** (*Sync Now* on both devices); real-time forwarding of new SMS relies on iPhone **Text Message Forwarding**.

### AI Processing Pipeline (`AIAnalyzerService` + `VisionOCRService`)

Verified on **Apple M5 Pro · 48 GB RAM · macOS 27.3 · Xcode 27.2** (`SystemLanguageModel.default` = `AFM 3 Core Advanced`, 8,192-token context, `.vision = true`, `.guidedGeneration = true`, `Guardrails.permissiveContentTransformations`, `GenerationOptions(samplingMode: .greedy)`):

```mermaid
flowchart LR
    A["Messages (chat.db) / Manual Paste & Drop"] --> B["Batch Partition (Skip Persisted Processed IDs/Hashes)"]
    B --> C{"Has Image or User Hint?"}
    C -->|"No (Text-Only)"| D["Stage 1: Fast AI Triage (2 fields, <=60 tok, ~0.48s)"]
    D -->|"Not a Deal (~90%)"| D1["Log in SQLite Scan Log (Recoverable)"]
    D -->|"Deal Hit"| E["Stage 2: Full Structured Extraction (14 fields, <=420 tok)"]
    C -->|"Yes (Poster / Hint)"| F["Vision OCR + Image Attachment"] --> E
    E --> G["Post-Validation (Explicit-Time Guard + URL/Code Dedup & Substring Check)"]
    G --> H["Two-Level Deduplication & Merge"]
    H --> I["Local SQLite Archive + Dynamic Sidebar Tab + Notifications"]
```

- **Two-Stage Pure-AI Speed Optimization**:
  - *Stage 1 (Fast Triage)*: Compact `@Generable` `AFMTriageResult` (`isDeal`, short `reason`, `maximumResponseTokens: 60`) rejects non-deal messages in **~0.48s** on-device (~7× faster than 14-field generation) while still letting the AI read the full raw message.
  - *Stage 2 (Full Extraction)*: Runs full `@Generable` `AFMDealExtraction` (`maximumResponseTokens: 420`) only on positive hits, image imports, or hinted single-item re-analyses.
  - *Bounded Concurrency*: Batch rescans run a **3-way concurrent `TaskGroup`** off `@MainActor` with responsive Pause/Resume/Cancel gates.
- **Hybrid Multimodal Image Input**: For pasted/dropped/attached images, fast local `VNRecognizeTextRequest` OCR (`zh-Hans`, `zh-Hant`, `en-US`) runs first and **both the original `Attachment(imageURL:)` and OCR text** are provided to Apple AI so poster layout and exact alphanumeric coupon codes are both preserved.
- **Deterministic Anti-Hallucination Guards**:
  - *Explicit-Time Guard*: Prevents small models from echoing the injected anchor timestamp as a fake "Expires Today" deadline when the raw message contains no date or relative-time expression (`containsExplicitTimeExpression`).
  - *URL/Code Deduplication & Substring Verification*: Filters out URLs or URL path fragments from coupon codes, flags short links (`t.cn`, `dpurl.cn`, etc.), and verifies every code/link against raw + OCR text (`verifiedInSource`); unverified or low-confidence items receive an amber `Needs Review` (`待核对`) badge.
- **Multi-Provider Support**: Unified pipeline supports on-device Apple AI, Apple Private Cloud Compute (`PrivateCloudComputeLanguageModel`, macOS 27+), and user-configured Cloud APIs (OpenAI-compatible, Anthropic Messages API, Google Gemini) with API keys stored exclusively in **macOS Keychain**.

### Persistence, Deduplication & Notifications (`DatabaseService`, `DeduplicationService`, `NotificationService`)

- **Local SQLite (`~/Library/Application Support/DealRadar/dealradar.sqlite`)**: Stores deals, scan logs, settings, `last_message_rowid` cursor, and `schema_version`; supports JSON and Markdown export, clearing expired items, and full local data reset.
- **Resumable Multi-Year Scanning**: `loadProcessedNonFailedKeys()` queries all non-failed `source_message_id` and `content_hash` values across the entire `scan_logs` table (decoupled from the 500-item UI log cap), allowing large 1-year scans to pause, quit, and resume without redundant re-analysis.
- **Two-Level Deduplication**: Level 1 deduplicates by `(sourceMessageID, contentHash)`; Level 2 matches cross-source deals by issuer, shared link/code, and title/expiry overlap. Auto-monitored duplicates merge into `associatedSources` without overwriting user edits; manual paste duplicates present a side-by-side merge choice.
- **Anti-Disturbance Notifications**: Marking a deal `used` (`已使用`) or `ignored` (`已忽略`) immediately cancels pending and delivered notifications via `NotificationService.cancelReminders(for:)`.

---

## 4. Rescan & Manual Import Workflows

- **Manual Batch Rescan (`⌘R` / File menu / `--scan-1y`)**: Supports `24 Hours`, `7 Days`, `30 Days`, `90 Days`, `1 Year`, and `Custom` ranges; modes `Unscanned & Failed Only`, `Include Previously Ignored` (default in manual Rescan sheet), and `Full Re-Analysis`; displays pre-scan message count + estimated duration and a transparent completion summary (`analyzed / skipped / newly found`).
- **Single-Item & Selected-Text Rescan**: Detail toolbar popover supports temporary AI engine override + custom user hint + one-click Undo banner; highlighting any substring inside `Original Source` (`原始信息`) reveals a floating `Scan Selection` (`仅扫描选中文本`) pill to extract a separate deal linked to its parent.
- **Paste / Drag-and-Drop Import (`⌘⇧V` / Window Drop / Menu Bar)**: Accepts text and multiple images with an optional source note; resolves inline for new save, side-by-side duplicate merge, or non-deal force-save.

---

## 5. Technical Risks & Mitigations

| Risk | Mitigation |
|---|---|
| **`chat.db` schema / `attributedBody` changes & WAL lock contention** | Strictly read-only SQLite access with `busy_timeout`, dual `text` + typedstream `attributedBody` parser covered by unit tests. |
| **TCC Full Disk Access reset on dev rebuilds** | `scripts/build-app.sh` automatically signs with local `Developer ID Application` or `Apple Development` certificate so the Designated Requirement stays stable across rebuilds. |
| **On-device model false refusals or hallucinated deadlines** | Uses `Guardrails.permissiveContentTransformations`, greedy deterministic sampling, explicit-time regex guard, URL-fragment filter, and full Scan Log recovery. |
| **Cloud API privacy exposure & phishing short links** | Defaults to 100% offline Apple AI; requires explicit privacy disclosure + confirmation alert before enabling Cloud APIs; never pre-fetches URLs and displays hostnames + short-link cautions. |
