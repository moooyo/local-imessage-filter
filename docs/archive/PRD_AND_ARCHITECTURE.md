# Product Requirements & Technical Architecture (v0.2)

> **Superseded.** See the [Rewards Filter PRD](PRD.md) for current product requirements. The dual-track model and technical assumptions below are preserved for historical context.

## 1. Product Goal & Dual-Track Offer Model

### Positioning

A native macOS desktop utility (**DealRadar**) that monitors user-authorized macOS Messages (including known senders, unknown senders, and spam/junk buckets) and accepts quick manual text/image drops. Using on-device **Apple Intelligence** (default) or a **user-configured AI API**, DealRadar filters for valuable **bank**, **card-network**, **payment-platform**, and **airline** offers, organizing them into two distinct actionable tracks:

1. **Campaigns (`活动`) — Periodic, Condition-Gated, Progress-Tracked**:
   - Have an active window or recurring cadence (`one_time`, `daily`, `weekly`, `monthly` with period keys and one-click `Archive & Start Next Period` that records each finished period into a persistent `CampaignCycleRecord` earnings ledger).
   - Progress through four stages: `Pending Enrollment` (`待报名`) → `In Progress` (`进行中`) → `Awaiting Payout` (`待发奖`) → `Completed` (`已完成`).
   - Support multi-tier targets across `CNY (¥)`, `USD ($)`, `Transaction Count (笔)`, `Miles / Points (里程/分)`, or simple `Checklist` milestones, plus structured **Reward Description** and **Payout Timing / Rules**.
   - **Two Progress Update Workflows** (because bank SMS rarely tracks cumulative spend):
     - *Manual or AI-Parsed Screenshot/Paste*: Users either edit/add progress directly, click a milestone tier chip, or paste/drop a Bank App progress screenshot/text (`analyzeProgressUpdate`) to extract `currentValue`, `targetValue`, and `isCompleted`.
     - *Automatic Completion on Milestone/Reward Arrival*: When a new SMS or pasted message announces campaign achievement (`isCompletionNotice = true`, e.g., *"reached Tier 2, won ¥5 WeChat voucher"*), DealRadar automatically matches the active campaign from the same canonical institution, fills progress to 100%, advances stage to `Awaiting Payout` or `Completed`, and links the delivered Reward card directly to the Campaign.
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

## 3. Implemented Architecture (v0.2)

### Data Ingestion (`MessagesReaderService`)

- Strictly read-only SQLite WAL access (`SQLITE_OPEN_READONLY` + `busy_timeout`) to `~/Library/Messages/chat.db`.
- Queries all incoming rows (`is_from_me = 0` and `COALESCE(associated_message_type, 0) = 0`) with **no** `is_spam` or `is_filtered` exclusions, covering unknown senders and junk/filtered folders once synced via Apple **Messages in iCloud** + iPhone **Text Message Forwarding**.
- Parses both `text` and legacy typedstream / `NSAttributedString` `attributedBody` blobs plus linked image attachments using **500-row batched `IN (...)` attachment queries** (zero N+1 SQLite overhead) and **off-main-thread async fetch APIs** (`fetchMessagesAsync`).
- Monitors `~/Library/Messages` via `DispatchSourceFileSystemObject` + low-frequency WAL polling with **paginated catch-up** (draining >50 messages seamlessly after Mac sleep/iCloud sync); date-range rescans support up to **500,000 messages** per run (`24h`, `7d`, `30d`, `90d`, `1 Year`, `All Time`, `Custom`, plus `--scan-1y` and `--scan-all` launch flags).

### AI Processing Pipeline (`OfferIntelligenceEngine` + `OfferStateMachine` + `PolicyCompiler` + `PosterVisionAnalyzer` + `IssuerRegistry` + `SemanticFeedbackStore`)

> For the full V2 module topology, spatial OCR/QR perception, Active-Deal RAG State Machine, 6-stage audited validation pipeline, and self-improving feedback loop, see [AI Pipeline V2 Architecture](ai-pipeline-v2.md).

Verified on **Apple M5 Pro · 48 GB RAM · macOS 27.3 · Xcode 27.2** (`SystemLanguageModel.default` = `AFM 3 Core Advanced`, 8,192-token context, `.vision = true`, `.guidedGeneration = true`, `Guardrails.permissiveContentTransformations`, `GenerationOptions(samplingMode: .greedy)`):

```mermaid
flowchart LR
    A["Messages (chat.db Async Batched) / Manual Paste & Drop"] --> G["Deterministic Grounder (SMS Shortcode / 【Signature】 / URLs) + UserFeedbackMemory"]
    G --> B{"Live Single or Historical Backfill?"}
    B -->|"Live Message / Manual Import"| E["Vision OCR (Head+Tail Budget) + QR Decode + Two-Stage Kind-Specific Extraction"]
    B -->|"Historical (Apple AI)"| C2["Stage 1: Dense 6-Item / <=1200-Char Batch (2-way, Per-Item Fallback)"]
    B -->|"Historical (Cloud / LAN API)"| C3["Stage 1: Compact Hits Batch (1-24/batch, Unified 1-32 Pool, Anthropic Prompt Caching)"]
    C2 & C3 -->|"Not a Deal"| D1["SQLite Scan Log (Batch Tx, Recoverable)"]
    C2 & C3 -->|"Hit / Image / Hint"| E
    E -->|"Non-Actionable (Early Exit in 2A)"| D1
    E -->|"Actionable Offer"| F["IssuerRegistry Canonicalization + Post-Validation"]
    F --> P["Unified DealIngestionPipeline (Exact/Similar Dedup + Gray-Zone LLM Judge + Campaign Auto-Complete)"]
    P --> H["Relational SQLite + FTS5 Trigram Search + CampaignCycle Ledger + Anti-Disturbance Notifications"]
```

- **Open-World Canonical Issuer Registry & Deterministic Grounding (`IssuerRegistry`)**:
  - Normalizes aliases and regional branches (e.g., `招行信用卡` → `招商银行`, `深圳农行` → `中国农业银行`, `运通` → `美国运通`) across all four domains so sidebar tabs and deduplication never fragment, while passing unseen real institutions through untouched.
  - Maps official bank/airline/payment SMS shortcodes (`95555`, `95533`, `95599`, `95583`, `95516`, etc., including `1069/1065` carrier gateways while ignoring random phone numbers) and extracts `【signature】` tags and exact URLs before LLM inference.
- **Local Few-Shot Calibration (`UserFeedbackMemory`)**:
  - Retrieves the top 1–2 most similar user-edited or user-ignored deals via character bigram overlap and injects them into the prompt so attribution and classification converge toward personal preferences.
- **Two-Stage Kind-Specific On-Device Schema**:
  - On-device Apple AI splits Stage-2 into **Pass 2A (`AFMIntentAndKind`)** (short-circuiting non-deals immediately to save ~75% output tokens) and **Pass 2B** reusing the prefilled KV-cached session with a dedicated **`AFMRewardExtraction`** or **`AFMCampaignExtraction`** schema, eliminating cross-field bleed between reward amounts and spend thresholds.
  - Multi-image vision support attaches up to 3 images on Apple AI, Apple PCC, and Cloud APIs; head+tail OCR truncation (`truncateOCRText`) prevents long promotional posters from overflowing the 8,192-token on-device context window.
- **Cloud/LAN Throughput & Security Hardening**:
  - Anthropic API requests enable `ephemeral` Prompt Caching on the system instructions for low-cost batch scans.
  - Gemini requests pass API keys exclusively via the `x-goog-api-key` HTTP header (never in URL query strings).
  - `URLMetadataService` enforces an SSRF & scheme guard (`isSafeExternalURL`) before HTTP fetch, before offscreen `WKWebView` load, and inside `WKNavigationDelegate` redirect policy to block `file://`, `localhost`, RFC 1918 private LANs, and cloud metadata IPs.

### Unified Ingestion, Deduplication, Relational SQLite & FTS5 (`DealIngestionPipeline`, `DeduplicationService`, `DatabaseService`, `NotificationService`)

- **Unified `DealIngestionPipeline`**: Live monitoring, historical batch rescans, failed-log retries, scan-log re-analysis, and manual quick imports all execute the exact same ingestion, deduplication, campaign auto-completion, and reminder scheduling rules.
- **Distinct Voucher Protection + Gray-Zone LLM Adjudication**: Offers carrying **different coupon/voucher codes** are never merged. Non-code offers from the same canonical issuer falling into the semantic gray zone (title Jaccard `0.18–0.55` or benefit overlap `≥ 0.30`, such as SMS vs. WeChat poster wording differences) are adjudicated by a lightweight `judgeSameOffer` LLM check (safely defaulting to keep separate on error).
- **Relational SQLite (Schema v3) + Native FTS5 Trigram Search**:
  - Additive, non-destructive migration upgrades `deals` with indexed columns (`offer_kind`, `domain`, `issuer_name`, `title`, `benefit_summary`, `campaign_stage`, `expire_time`, `updated_at`, `user_edited`, `source_kind`) and cascading child tables (`deal_action_entries`, `deal_progress_entries`, `deal_campaign_cycles`).
  - Native `deals_fts` (`fts5` with `tokenize='trigram'`) powers fast CJK + ASCII full-text search with automatic `LIKE` fallback for 1–2 character queries.
  - `CampaignCycleRecord` archives each completed recurring period with final progress, close stage, and optional actual CNY earnings into a persistent campaign ledger (exported in Markdown/JSON).
- **Anti-Disturbance Notifications & macOS 26/27 SwiftUI Stability**: Marking a Reward `Used` or a Campaign `Completed` cancels pending and delivered reminders immediately; `NavigationSplitView` stays directly at root with isolated progress/menu-bar observers and 250 ms UI throttling.
