# Product Requirements & Technical Architecture (MVP v0.1)

## 1. Product Goal & Dual-Track Offer Model

### Positioning

A native macOS desktop utility (**DealRadar**) that monitors user-authorized macOS Messages (including known senders, unknown senders, and spam/junk buckets) and accepts quick manual text/image drops. Using on-device **Apple Intelligence** (default) or a **user-configured AI API**, DealRadar filters for valuable **bank/card-network**, **payment-platform**, and **airline** offers, organizing them into two distinct actionable tracks:

1. **Campaigns (`活动`) — Periodic, Condition-Gated, Progress-Tracked**:
   - Have an active window or recurring cadence (`one_time`, `daily`, `weekly`, `monthly` with period keys and one-click `Start Next Period`).
   - Progress through four stages: `Pending Enrollment` (`待报名`) → `In Progress` (`进行中`) → `Awaiting Payout` (`待发奖`) → `Completed` (`已完成`).
   - Support multi-tier targets across `CNY (¥)`, `USD ($)`, `Transaction Count (笔)`, or simple `Checklist` milestones, plus structured **Reward Description** and **Payout Timing / Rules**.
   - **Two Progress Update Workflows** (because bank SMS rarely tracks cumulative spend):
     - *Manual or AI-Parsed Screenshot/Paste*: Users either edit/add progress directly, click a milestone tier chip, or paste/drop a Bank App progress screenshot/text (`analyzeProgressUpdate`) to extract `currentValue`, `targetValue`, and `isCompleted`.
     - *Automatic Completion on Milestone/Reward Arrival*: When a new SMS or pasted message announces campaign achievement (`isCompletionNotice = true`, e.g., *"reached Tier 2, won ¥5 WeChat voucher"*), DealRadar automatically matches the active campaign from the same institution, fills progress to 100%, advances stage to `Awaiting Payout` or `Completed`, and links the delivered Reward card directly to the Campaign.
2. **Rewards (`奖励`) — Instant Claim & Redemption**:
   - Ready-to-use vouchers, instant-discount coupons, cashback links, redemption codes, or scannable QR posters.
   - Minimal lifecycle: `Unused` (`待使用`) → `Used` (`已使用`, one-click archive that cancels pending reminders to eliminate disturbance) / `Ignored` / `Expired`.

---

## 2. Finalized Product Decisions

| Area | Final Decision | Architectural Impact |
|---|---|---|
| **Distribution & Signing** | Standalone signed & Apple-notarized DMG (not Mac App Store); local dev builds auto-sign with `Developer ID Application` or `Apple Development` | Enables **Full Disk Access (FDA)** for `chat.db` and keeps macOS TCC FDA permissions stable across rebuilds. |
| **MVP Sources** | Full macOS Messages auto-monitoring (known, unknown, filtered, and spam/junk) + manual paste/drag-and-drop (text & images) | Covers iMessage and iPhone-synced/forwarded SMS automatically; WeChat/Xiaohongshu/browser offers enter via quick paste/drop. |
| **Target Offer Scope** | Focused strictly on **three domains**: **Banks & Card Networks** (including Amex/Visa/Mastercard/JCB), **Four Payment Platforms** (`微信支付`, `支付宝`, `抖音支付`, `云闪付`), and **Airlines** | High signal-to-noise ratio; sidebar dynamically adds/removes institution tabs (`issuerName`) based on discovered deals. |
| **AI Attribution Philosophy** | **Pure AI-first full-text reasoning** (zero hardcoded merchant regexes or alias dictionaries) | Full message text (plus image & Vision OCR) goes straight to the AI to determine ownership, domain, and Campaign vs. Reward classification. |
| **AI Engine & Throughput** | On-device **Apple Intelligence (`FoundationModels`)** by default (lean single triage for live SMS; **dense 6-item / ≤1,200-char batch triage** for historical backfills), plus optional Apple PCC and user-configured Cloud APIs (6-way concurrency) | ~250 ms live triage, ~216 ms/msg historical batch triage at **100% recall** with automatic per-item guardrail fallback. |
| **Privacy & Scope** | **Scan all incoming messages** (no default contact exclusion). Prominent privacy risk disclosure + confirmation alert before enabling Cloud AI APIs. | Default on-device Apple AI keeps all message contents strictly offline; Cloud API keys are stored in **macOS Keychain**. |
| **UI Stack & System Integration** | **Native Swift + SwiftUI (macOS 26+)** with **strictly standard Apple Liquid Glass controls** and native `SMAppService.mainApp` Launch at Login | First-party macOS appearance and motion; zero custom shaders or web-style card clutter. |

---

## 3. Implemented MVP (v0.1) Architecture

### Data Ingestion (`MessagesReaderService`)

- Strictly read-only SQLite WAL access (`SQLITE_OPEN_READONLY` + `busy_timeout`) to `~/Library/Messages/chat.db`.
- Queries all incoming rows (`is_from_me = 0` and `COALESCE(associated_message_type, 0) = 0`) with **no** `is_spam` or `is_filtered` exclusions, covering unknown senders and junk/filtered folders once synced via Apple **Messages in iCloud** + iPhone **Text Message Forwarding**.
- Parses both `text` and legacy typedstream / `NSAttributedString` `attributedBody` blobs plus linked image attachments.
- Monitors `~/Library/Messages` via `DispatchSourceFileSystemObject` + low-frequency WAL polling; date-range rescans support up to **50,000 messages** per run (`24h`, `7d`, `30d`, `90d`, `1 Year`, `Custom`, and `--scan-1y`).

### AI Processing Pipeline (`AIAnalyzerService` + `VisionOCRService`)

Verified on **Apple M5 Pro · 48 GB RAM · macOS 27.3 · Xcode 27.2** (`SystemLanguageModel.default` = `AFM 3 Core Advanced`, 8,192-token context, `.vision = true`, `.guidedGeneration = true`, `Guardrails.permissiveContentTransformations`, `GenerationOptions(samplingMode: .greedy)`):

```mermaid
flowchart LR
    A["Messages (chat.db) / Manual Paste & Drop"] --> B{"Live Single or Historical Backfill?"}
    B -->|"Live Message"| C1["Stage 1: Lean Bool Triage (~250ms)"]
    B -->|"Historical Batch (Apple AI)"| C2["Stage 1: Dense 6-Item / <=1200-Char Batch Triage (~216ms/msg, 2-way, Per-Item Fallback)"]
    C1 & C2 -->|"Not a Deal"| D1["SQLite Scan Log (Recoverable)"]
    C1 & C2 -->|"Hit / Image / Hint"| E["Vision OCR + QR Decode + Stage 2 Full Extraction (messageType CoT + Campaign/Reward Schema)"]
    E -->|"Non-Actionable (Card Ad / Receipt / Auto-Credited)"| D1
    E -->|"Actionable Offer"| F["Post-Validation (Time Guard + URL/Code Dedup + Substring Verification)"]
    F --> G["Distinct-Voucher-Safe Deduplication + Active Campaign Auto-Completion"]
    G --> H["SQLite Archive + Dynamic Sidebar Tabs + Anti-Disturbance Notifications"]
```

- **Why Dense 6-Item Batching Over Sparse `hitIndices`**:
  - Empirical stress testing across 30 long bank/payment/airline SMS (60–500 chars) proved that sparse `hitIndices`-only batching drops URL-less text offers (e.g., bank dining/cashback promos) and degrades sharply above ~2,000 tokens.
  - **Dense local-indexed (`1..N`) batching capped at `maxCount = 6` and `maxChars = 1200`** forces the model to emit an explicit verdict per item, maintaining **8/8 (100%) recall** while accelerating historical scans by **2.2×** (`480 ms → 216 ms/msg`), with automatic per-item fallback if a chunk triggers a safety guardrail or omits an index.
- **Stage-2 `@Generable` `messageType` Chain-of-Thought**:
  - Places `messageType` (`actionable_deal`, `card_apply_ad`, `enrollment_receipt`, `auto_credited_notice`, `other_noise`) *before* `isDeal`, enabling the on-device model to reject card-application ads, pure enrollment receipts, and auto-credited cashback notices while keeping 100% of genuine actionable deals and voucher codes.
- **Hybrid Image & QR Pipeline**:
  - Runs local `VNRecognizeTextRequest` OCR and `VNDetectBarcodesRequest` (`.qr`) concurrently; passes both original image `Attachment(imageURL:)` and OCR transcript to Apple AI, and promotes decoded QR codes / poster images directly into `Redemption Entries`.
- **Anti-Hallucination & Staleness Rules**:
  - Explicit-time regex guard (covering full dates, month ranges like `2026年8-12月`, and relative cues) prevents small models from echoing the anchor timestamp as a fake expiry date.
  - URLs and URL path suffixes are filtered out of coupon codes; short URLs are flagged clearly.
  - Undated one-time deals older than **30 days** auto-archive to `Expired` unless manually restored (`userEdited = true`); recurring campaigns stay active across cycles.

### Deduplication, Auto-Completion & Persistence (`DeduplicationService`, `DatabaseService`, `NotificationService`)

- **Distinct Voucher Protection**: Offers carrying **different coupon/voucher codes** are **never merged** even if they share the same redemption portal URL (e.g., multiple monthly bank voucher codes), ensuring each voucher can be copied and marked `Used` independently.
- **Campaign Auto-Completion (`findMatchingActiveCampaign`)**: Matches incoming completion/reward messages against active campaigns from the same `issuerName` via bigram/title/reward overlap, advancing campaign progress to 100% and linking the reward card.
- **Resumable Local SQLite**: `loadProcessedNonFailedKeys()` indexes all non-failed `scan_logs` across the entire table (independent of the 500-item UI view cap) for crash-safe multi-thousand-message resume; supports JSON/Markdown export and 5-second undoable deletion.
- **Anti-Disturbance Notifications**: Marking a Reward `Used` or a Campaign `Completed` immediately cancels pending and delivered notifications via `NotificationService.cancelReminders(for:)`.
- **Stability Safeguards**: `SidebarFooterView` (`ScanProgressCard`) is isolated outside `List(.sidebar)`'s `NSOutlineView` hierarchy with 250 ms UI progress throttling and fixed list row header heights, preventing AppKit `OutlineListCoordinator` re-entrant constraint crashes during multi-thousand-message scans.
