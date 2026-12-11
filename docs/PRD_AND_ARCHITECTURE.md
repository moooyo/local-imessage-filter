# Product Requirements & Technical Architecture (MVP v0.1)

## 1. Product Goal & Dual-Track Offer Model

### Positioning

A native macOS desktop utility (**DealRadar**) that monitors user-authorized macOS Messages (including known senders, unknown senders, and spam/junk buckets) and accepts quick manual text/image drops. Using on-device **Apple Intelligence** (default) or a **user-configured AI API**, DealRadar filters for valuable **bank/card-network**, **payment-platform**, and **airline** offers, organizing them into two distinct actionable tracks:

1. **Campaigns (`活动`) — Periodic, Condition-Gated, Progress-Tracked**:
   - Have an active window or recurring cadence (`one_time`, `daily`, `weekly`, `monthly` with period keys and one-click `Start Next Period`).
   - Progress through four stages: `Pending Enrollment` (`待报名`) → `In Progress` (`进行中`) → `Awaiting Payout` (`待发奖`) → `Completed` (`已完成`).
   - Support multi-tier targets across `CNY (¥)`, `USD ($)`, `Transaction Count (笔)`, `Miles / Points (里程/分)`, or simple `Checklist` milestones, plus structured **Reward Description** and **Payout Timing / Rules**.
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
| **Target Offer Scope** | Focused strictly on **four domains**: **Banks**, **Card Networks** (Amex / Visa / Mastercard / JCB / UnionPay), **All Payment Platforms** (WeChat Pay, Alipay, UnionPay Cloud QuickPass, Douyin Pay, JD Pay, Meituan Pay, Apple Pay, etc.), and **Airlines** | High signal-to-noise ratio; sidebar dynamically adds/removes institution tabs (`issuerName`) under each domain section based on discovered deals. |
| **AI Attribution Philosophy** | **First-principles AI-first full-text reasoning** (zero hardcoded merchant regexes or closed benefit wordlists) | Full message text (plus image & Vision OCR) goes straight to the AI to evaluate real actionable user value (including unseen perk formats and partner-delivered perks like DragonPass bank lounge passes) and assign ownership, domain, and Campaign vs. Reward classification. |
| **AI Engine & Throughput** | On-device **Apple Intelligence (`FoundationModels`)** by default (**direct Stage-2 extraction** for live SMS/imports for 100% recall; **dense 6-item / ≤1,200-char batch triage** for historical backfills), plus Apple PCC and user-configured Cloud/LAN APIs (**compact `hits` batch triage**, configurable `1–24` items/batch × `1–32` concurrency over a 32-connection `URLSession`) | 100% recall on live messages, ~216 ms/msg on-device historical batch triage, and up to **50+ msg/s** on LAN GPU endpoints with automatic retries, per-item fallback, and `NSAllowsLocalNetworking` support. |
| **Privacy & Scope** | **Scan all incoming messages** (no default contact exclusion). Prominent privacy risk disclosure + confirmation alert before enabling public Cloud AI APIs; automatic local/LAN endpoint detection (`localhost`, `10.x`, `192.168.x`, `172.16-31.x`, `.local`) with optional empty API key. | Default on-device Apple AI keeps all message contents strictly offline; LAN endpoints keep data on the local network; public Cloud API keys are stored in **macOS Keychain**. |
| **UI Stack & System Integration** | **Native Swift + SwiftUI (macOS 26+)** with **strictly standard Apple Liquid Glass controls** and native `SMAppService.mainApp` Launch at Login | First-party macOS appearance and motion; zero custom shaders or web-style card clutter. |

---

## 3. Implemented MVP (v0.1) Architecture

### Data Ingestion (`MessagesReaderService`)

- Strictly read-only SQLite WAL access (`SQLITE_OPEN_READONLY` + `busy_timeout`) to `~/Library/Messages/chat.db`.
- Queries all incoming rows (`is_from_me = 0` and `COALESCE(associated_message_type, 0) = 0`) with **no** `is_spam` or `is_filtered` exclusions, covering unknown senders and junk/filtered folders once synced via Apple **Messages in iCloud** + iPhone **Text Message Forwarding**.
- Parses both `text` and legacy typedstream / `NSAttributedString` `attributedBody` blobs plus linked image attachments.
- Monitors `~/Library/Messages` via `DispatchSourceFileSystemObject` + low-frequency WAL polling; date-range rescans support up to **500,000 messages** per run (`24h`, `7d`, `30d`, `90d`, `1 Year`, `All Time`, `Custom`, plus `--scan-1y` and `--scan-all` launch flags).

### AI Processing Pipeline (`AIAnalyzerService` + `VisionOCRService`)

Verified on **Apple M5 Pro · 48 GB RAM · macOS 27.3 · Xcode 27.2** (`SystemLanguageModel.default` = `AFM 3 Core Advanced`, 8,192-token context, `.vision = true`, `.guidedGeneration = true`, `Guardrails.permissiveContentTransformations`, `GenerationOptions(samplingMode: .greedy)`):

```mermaid
flowchart LR
    A["Messages (chat.db) / Manual Paste & Drop"] --> B{"Live Single or Historical Backfill?"}
    B -->|"Live Message / Manual Import"| E["Vision OCR + QR Decode + Direct Stage 2 Full Extraction (messageType CoT + JSON Quote Repair)"]
    B -->|"Historical (Apple AI)"| C2["Stage 1: Dense 6-Item / <=1200-Char Batch (2-way, Per-Item Fallback)"]
    B -->|"Historical (Cloud / LAN API)"| C3["Stage 1: Compact Hits Batch (1-24/batch, Unified 1-32 Pool, Per-Item Fallback)"]
    C2 & C3 -->|"Not a Deal"| D1["SQLite Scan Log (Batch Tx, Recoverable)"]
    C2 & C3 -->|"Hit / Image / Hint"| E
    E -->|"Non-Actionable (Card/Limit/Installment/Insurance/Receipt)"| D1
    E -->|"Actionable Offer"| F["Post-Validation (Time Guard + Reward/Unit/Month Sanity + Substring Verification)"]
    F --> G["Distinct-Voucher-Safe Deduplication + Active Campaign Auto-Completion"]
    G --> H["SQLite Archive + Dynamic Sidebar Tabs + Anti-Disturbance Notifications"]
```

- **First-Principles Wide-Triage / Strict-Extraction Design**:
  - Rather than matching a closed whitelist of reward terms, Stage 1 evaluates a single user-value question (*"Does this message notify the user of any actionable benefit, perk, rebate, bonus points, lounge pass, voucher, or draw from a bank/card network, four payment platforms, airline, or their partner benefit operator?"*), erring on the side of recall so unseen perk formats pass into Stage 2.
  - **Engine-Adaptive Batching**:
    - On-device **Apple AI (3B)** uses **dense local-indexed (`1..N`) batching capped at `maxCount = 6` and `maxChars = 1200`** (2-way concurrency), preventing small-model attention dilution while accelerating historical scans by **2.2×** (`480 ms → 216 ms/msg`, 100% recall) with automatic per-item guardrail fallback.
    - **Cloud & LAN OpenAI-compatible APIs** use **compact `{"hits":[...]}` batching** (configurable `1–24` items/batch, default `16`, character-capped at `batchSize × 280`) inside a **decoupled unified worker pool** (configurable `1–32` concurrent workers over a dedicated 32-connection `URLSession`) so Stage-1 triage batches and Stage-2 extractions share all worker slots with priority for Stage-2 deals and zero head-of-line blocking.
- **Stage-2 `@Generable` / JSON `messageType` Chain-of-Thought & Resilience**:
  - Places `messageType` (`actionable_deal`, `card_or_limit_ad`, `enrollment_receipt`, `auto_credited_notice`, `insurance_or_wealth`, `other_noise`) *before* `isDeal`, enforcing a unified **Net-Incremental-Value Principle**: rejecting card-application/upgrade ads, temporary/fixed limit increases, fee/interest-discounted installment & loan ads where the user still pays net interest (while keeping genuinely 0-interest or net-positive cashback installment promos), routine points-burn ads (`积分抵现`, `积分抵扣`, high-points grocery redemptions with no extra subsidy), insurance/wealth ads, pure enrollment receipts, and passive auto-credited notices while preserving 100% of genuine actionable offers, bonus-point campaigns, expiry warnings, and partner-delivered perks.
  - OpenAI-compatible requests disable thinking tokens on LAN endpoints (`chat_template_kwargs: {"enable_thinking": false}`), seamlessly retry text-only if a text-only server rejects `image_url`, retry once without `response_format` on HTTP 502 `structured_output_failed`, run a deterministic state-machine **JSON quote repair** (`repairUnescapedQuotesInJSON`) if an LLM emits unescaped inner quotes, and perform up to **2 automatic exponential-backoff retries** (3 attempts total, 90s request timeout) on transient timeouts, 429/5xx, or malformed responses.
  - Any message that still fails after automatic retries is persisted as `outcome = .failed` and surfaced in a dedicated **`识别失败` (`Failed Logs`)** sidebar tab with an exact full-table SQLite badge count, one-click **`全部重试`** (`retryAllFailedLogs`), per-item engine/hint re-analysis, manual recovery, and explicit dismiss (`标为已核对`) so no message is ever silently dropped.
- **Hybrid Image, QR, URL Metadata & Multi-Offer Splitting Pipeline**:
  - Runs local `VNRecognizeTextRequest` OCR and `VNDetectBarcodesRequest` (`.qr`) concurrently; passes both original image `Attachment(imageURL:)` and OCR transcript to Apple AI, and promotes decoded QR codes / poster images directly into `Redemption Entries`.
  - When a user pastes a bare HTTP(S) URL (`URLMetadataService`), performs fast HTTP `<title>` / OpenGraph extraction with automatic offscreen `WKWebView` JS-render fallback; if the page is an opaque encrypted App deep-link shell (e.g., `openTagForZHSes`), prompts the user cleanly to add the title or screenshot while preserving the link.
  - Manual imports (`analyzeMultiple`) detect multi-card screenshots (e.g., WeChat forwarded card chains) and multi-item pasted lists, splitting them into independent segments before per-segment extraction so each card preserves its own institution signature, threshold, and conditions without cross-card bleed.
  - Multimodal guardrails drop hallucinated placeholder URLs (`example.com` or unverified screenshot links), reject OCR English logo text or plain Chinese prose misclassified as coupon codes (`BANK OF CHINA`, `返20元`), recognize dot-formatted poster dates (`至12.15`, `2026.12.15`) while ignoring bare screenshot header publish timestamps (`2026/12/10 20:10`), detect `报名` across OCR text, and normalize mileage/points accumulation targets to `ProgressUnit.points`.
- **Anti-Hallucination, Recurrence, Unit & Staleness Rules**:
  - Explicit-time regex guard (covering full dates, single-month cues like `12月消费`, month ranges like `2026年8-12月`, and relative cues) prevents models from echoing the anchor timestamp as a fake expiry date.
  - Single-month or `"本月"` promotions without explicit recurring cues (`每月`/`月月`/`每周`/`每日`) are normalized to `one_time` so past-month offers expire cleanly instead of lingering forever.
  - Campaign progress units normalize missing thresholds (`targetValue == 0`, no tiers) to `checklist` (avoiding `¥0 / ¥0`), small action counts (`1–5` with bill-view/check-in cues) to `count`, and large spend thresholds (`≥ 200`) to `cny`.
  - URLs and URL path suffixes are filtered out of coupon codes; short URLs are flagged clearly.
  - Undated one-time deals older than **30 days** auto-archive to `Expired` unless manually restored (`userEdited = true`); untouched undated recurring campaigns auto-archive after **45 days** so multi-year all-time backfills never resurrect stale multi-year promos (user-edited/tracked recurring campaigns remain active across cycles).

### Deduplication, Auto-Completion & Persistence (`DeduplicationService`, `DatabaseService`, `NotificationService`)

- **Distinct Voucher Protection & Explicit-Expiry Merging**: Offers carrying **different coupon/voucher codes** are **never merged** even if they share the same redemption portal URL (e.g., multiple monthly bank voucher codes), ensuring each voucher can be copied and marked `Used` independently. Non-code offers from the same issuer sharing the same title/link and matching explicit expiry date (±3 days) merge cleanly even when reminder messages arrive months apart, advancing `discoveredAt` to the latest push. Expired prior-period offers (or offers whose `expireTime` predates the target deal's `discoveredAt`) are never merged into active newer deals.
- **Campaign Auto-Completion (`findMatchingActiveCampaign`)**: Matches incoming completion/reward messages against active campaigns from the same `issuerName` via bigram/title/reward overlap, advancing campaign progress to 100% and linking the reward card.
- **Resumable Local SQLite**: Runs in WAL mode with `PRAGMA synchronous = NORMAL` and single-transaction batch log writes (`upsertScanLogs`) to keep `@MainActor` free of per-row `fsync` stalls. `loadProcessedNonFailedKeys()` indexes all non-failed `scan_logs` across the entire table (independent of the 500-item UI view cap) for crash-safe multi-thousand-message resume; supports JSON/Markdown export and 5-second undoable deletion.
- **Anti-Disturbance Notifications**: Marking a Reward `Used` or a Campaign `Completed` immediately cancels pending and delivered notifications via `NotificationService.cancelReminders(for:)`.
- **macOS 26/27 SwiftUI Stability Safeguards**:
  - `NavigationSplitView` sits directly at the root of `MainWorkspaceView` (never wrapped in an animated `ZStack` and never mutated via dynamic `.safeAreaInset` on split columns); status banners render inside the content column `VStack`, and overlays/toast/menu-bar icons observe state in isolated child views so rapid concurrent scanning never triggers blank split panes or `App.body` invalidation.
  - `SidebarFooterView` (`ScanProgressCard`) is isolated outside `List(.sidebar)`'s `NSOutlineView` hierarchy with 250 ms UI progress throttling, and `DealListRow` enforces explicit minimum height (`72pt`) + fixed `18pt` header height to prevent `NSTableView`/`OutlineListCoordinator` row squishing or re-entrant constraint crashes during high-speed scans.
  - Isolated single-item API failures during batch scans log silently to `Scan Log` (raising the global error banner only on `≥ 5` consecutive failures).
