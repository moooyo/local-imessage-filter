# DealRadar AI Pipeline V2 — Zero-Compromise Architecture Specification

> **Implementation-era reference.** The status below concerns Pipeline V2 only. The [Rewards Filter PRD](PRD.md) defines the target behavior independently of model topology.

**Status:** Complete (M1–M4 Shipped on `main`)
**Date:** 2026-12-14
**Scope:** Complete decoupling of AI inference from UI and storage, native multimodal document IR with spatial OCR clustering, unified Active-Deal RAG state machine with RTT-adaptive execution topology, declarative policy compilation, and closed-loop feedback-to-recall optimization.

---

## 1. Guiding Principles

1. **No backward-compatibility drag:** DealRadar is pre-release. Legacy god objects, duplicated prompt clauses, and obsolete heuristics are deleted outright rather than wrapped.
2. **Symmetric hexagonal decoupling:** `DealRadarAI` and `DealRadarCore` are sibling modules that never import each other. Both depend solely on a zero-heavy-dependency `DealRadarDomain` layer.
3. **Privacy by construction:** Local wallet cards (`user_cards`), transaction alerts (`transaction_events`), and unredacted personal SMS never leave the device. AI modules perform zero Keychain or environment lookups; all execution parameters enter via an immutable `AIExecutionConfig`.
4. **Evidence-driven evolution:** Every heuristic rule, prompt change, and backend swap is gated against `DealRadarEval bench`, `compare`, and offline zero-variance `ablate`.

---

## 2. Target Module Topology

```text
DealRadarDomain (zero external deps; replaces DealRadarExtensionKit)
  ├─ Pure domain value types (DealItem DTOs, OfferKind, DealDomain, CampaignDetails, ActionEntry)
  ├─ IssuerRegistry, RegionExtractor, QRCodeRenderer (CoreImage), OfferActionVerifier
  ├─ NormalizedMessageDocument, SpatialOCR / AnalyzedPosterImage DTOs
  ├─ OfferDecision (state machine output), RuleAuditEvent, PostValidationPolicy, AIExecutionConfig
  └─ protocol OfferAIPipeline: Sendable

DealRadarCore (GRDB 7 + SQLite; ZERO Vision, ZERO FoundationModels, ZERO LLM HTTP)
  ├─ DealRepository, ActiveDealContextRetriever (<1ms SQLite Top-4 D1..D4)
  ├─ TransactionIngestionService, MileageOperationsService, KeychainService
  ├─ SemanticFeedbackStore (NLEmbedding retrieval + ai_feedback_records v2)
  └─ IngestionEngine (single unified real-time + batch ingestion orchestrator accepting `any OfferAIPipeline`)

DealRadarAI (Vision + FoundationModels + Cloud HTTP; ZERO GRDB, ZERO Keychain, ZERO SwiftUI)
  ├─ PosterVisionAnalyzer (single-pass VNImageRequestHandler OCR + QR) & PosterLayoutClusterer
  ├─ DocumentPreprocessor (structured zero-LLM multi-card split + GroundedMessageFacts)
  ├─ PolicyCompiler (single source of truth compiling Triage / Router / Extractor prompts)
  ├─ protocol AIInferenceBackend
  │    ├─ AppleOnDeviceBackend (session prewarm + SystemLanguageModel.Adapter LoRA hook)
  │    ├─ ApplePCCBackend
  │    ├─ OpenAICompatibleBackend / AnthropicBackend / GeminiBackend
  │    └─ CascadeRoutingBackend (Tier 0 deterministic → Tier 1 Apple 3B → Tier 2 35B/Cloud)
  ├─ StateRouter + TypedActionExtractor (RTT-adaptive: Two-Stage for Edge/LAN, Single-Pass for Public Cloud)
  ├─ OfferValidationPipeline (6-stage auditable deterministic guardrails)
  └─ OfferIntelligenceEngine: OfferAIPipeline (replaces monolithic AIAnalyzerService)

DealRadarSync (CloudKit E2EE; depends on DealRadarCore)
DealRadarMacIngestion (iMessage chat.db + WeChat SQLCipher/zstd; depends on DealRadarCore)
Widgets & Share Extension (depends ONLY on DealRadarDomain)
App / Eval / Ops Entrypoints (sole composition roots wiring OfferIntelligenceEngine into IngestionEngine)
```

### Hard Boundary Invariants
- **SwiftUI Views (macOS & iOS):** Zero `import DealRadarAI`, zero `AIAnalyzerService`, zero `VisionOCRService`.
- **`DealRadarCore`:** Zero `import Vision`, zero `import FoundationModels`.
- **`DealRadarAI`:** Zero `import GRDB`, zero `KeychainService`, zero `ProcessInfo.processInfo.environment`, zero `setenv`, zero SwiftUI.

---

## 3. End-to-End Inference Pipeline

```text
Raw SMS / WeChat XML / Poster
  │
  ├─ 1. NormalizedMessageDocument (preserves multi-article, link card, group quote structure)
  ├─ 2. PosterVisionAnalyzer (single CGImage decode -> single VNImageRequestHandler([Text, QR]))
  │       └─ PosterLayoutClusterer (status-bar denoise, column/card split, `|` table restore, 1-to-1 QR binding)
  ├─ 3. DocumentPreprocessor (zero-LLM deterministic split for >=2 structured cards + GroundedMessageFacts)
  ├─ 4. Tier 0 Deterministic Gate (<1ms, 0 tokens: pure-transaction privacy guard & content-hash dedup)
  ├─ 5. Context Retrieval (ActiveDealContextRetriever Top-4 D1..D4 + NLEmbedding SemanticFeedbackStore)
  │       └─ Appended to User Prompt tail (never breaks static System Prompt KV prefix cache)
  ├─ 6. RTT-Adaptive State Machine Inference
  │       ├─ Local / Edge (Apple 3B, LAN oMLX; RTT ≈ 0):
  │       │    Stage A StateRouter (~60 tok, strict: true) -> Stage B TypedActionExtractor (narrow strict schema)
  │       └─ Public Cloud API (Anthropic / OpenAI / Gemini; high RTT):
  │            Single-Pass State Decision + Payload (1 HTTP roundtrip, zero extra RTT)
  ├─ 7. OfferValidationPipeline (6 stages -> DealDecision + [RuleAuditEvent])
  └─ 8. IngestionEngine Atomic Commit (deals, progress_events ledger, scan_logs + auditTrace)
```

---

## 4. Core Subsystem Designs

### 4.1 Native Multimodal Document IR & Spatial OCR Clustering
- **`NormalizedMessageDocument`** replaces flat `"\(text)\n\(ocrText)"` concatenation with typed `DocumentBlock`s (`.smsText`, `.wechatArticle`, `.wechatLinkCard`, `.wechatGroupQuote`, `.plainText`) plus `[AnalyzedPosterImage]`.
- **Single-pass Vision:** `VNImageRequestHandler(cgImage:).perform([textReq, qrReq])` extracts normalized top-left coordinates (`y' = 1 - y - h`) in one decode.
- **`PosterLayoutClusterer` (<5ms pure Swift):**
  1. Drops top status bar (`y' < 0.045` matching clock/battery/signal) and bottom system bar (`y' > 0.96`).
  2. Splits multi-card/two-column layouts via vertical (`> 2.2 * medianLineHeight`) and horizontal whitespace valleys into `[PosterLayoutRegion]`.
  3. Clusters same-row boxes (`|cy1 - cy2| <= 0.55 * min(h1, h2)`), sorts left-to-right, and joins wide horizontal gaps (`> 1.8 * avgLineHeight`) with ` | ` to restore multi-tier tables faithfully.
  4. Binds each `SpatialQRCode` geometrically 1-to-1 to its containing/nearest `PosterLayoutRegion` and emits region-anchored `GroundedActionAnchor`s.
- **Zero-LLM structured split:** Documents containing `>= 2` `.wechatArticle` or `.wechatLinkCard` blocks split deterministically and fan out concurrently to Stage-2, skipping the 5–6s LLM `offer_split` roundtrip.

### 4.2 Unified Active-Deal RAG State Machine
Replaces separate extraction, bigram dedup, `judgeSameOffer`, `analyzeProgressUpdate`, and fuzzy `completedCampaignHint` matching with one unified `OfferDecision`:
- `.reject(intent:reason:)` — 0 extraction tokens in Two-Stage mode.
- `.createNew(offer:)` — new independent reward or campaign.
- `.mergeInto(targetDealID:delta:)` — merges companion sources, new URLs/codes, extended expiry, or additional conditions directly into `D1..D4`.
- `.progressUpdate(targetDealID:snapshot:)` — writes idempotent `.checkpoint` or `.delta` events into `campaign_progress_events` (unifying bank progress SMS and user-uploaded progress screenshots).
- `.completeAndReward(targetDealID:newReward:)` — advances `D1..D4` to `awaitingPayout`/`completed` and links any newly delivered voucher/code reward bidirectionally via `linkedRewardDealIDs`.

Short aliases `D1..D4` (never 36-char UUIDs) prevent reference hallucinations and stay within `<= 220` tokens in the User Prompt tail.

### 4.3 Six-Stage Auditable `OfferValidationPipeline`
Deletes the 2 ablation-proven redundant semantic-rejection heuristics (`retailPaymentAttributionReject`, `personalCreditedBragReject`) and executes 6 stages emitting `[RuleAuditEvent]`:
1. `IssuerAttributionStage` (shortcode/URL grounding, payment→funding bank, single-bank co-brand card→issuing bank).
2. `SafetyAndPrivacyGateStage` (permanent hard invariants: pure-transaction privacy guard, anti-phishing ungrounded issuer block, anonymous/group/telecom block, gray-market spam, ultra-short fragments, confidence floor, domain scope; plus `.edge3B`-only `routinePointsBurnReject`).
3. `ActionVerificationStage` (source-verbatim URL/passphrase backfill, geometric QR 1-to-1 binding, permanent drop of unverified links & pure-text unverified codes).
4. `TemporalGroundingStage` (strict Gregorian date parsing, explicit deadline alignment, Q4→Q1 cross-year rollover).
5. `OfferKindAndCampaignStage` (`completionNoticeCueGuard`, `campaign <-> reward` normalization, deterministic tier/target/recurrence/unit/payout backfill).
6. `StateTransitionGuardStage` (4 hard anti-corruption invariants: unknown alias, cross-issuer merge, conflicting verified coupon code, or cross-period/conflicting-tier merge all downgrade safely to `.createNew`; low-confidence `progressUpdate` downgrades to pending confirmation).

### 4.4 `CascadeRoutingBackend` (Tier 0 → Tier 1 → Tier 2)
- **Tier 0 (<1ms, 0 tokens):** Deterministic transaction/OTP guard and exact dedup.
- **Tier 1 (Apple On-Device 3B, prewarmed session, optional LoRA adapter):** Handles ~80–85% of routine traffic completely offline.
- **Tier 2 (Local 35B oMLX / Cloud API, opt-in):** Invoked only when Tier 1 lands in gray confidence (`0.35..<0.82`), triggers `needsReview`, or encounters complex multi-region posters. Disagreements between Tier 1 and Tier 2 are logged for `harvest`.

### 4.5 Declarative `PolicyCompiler`
A single `[PolicyRule]` registry defines every policy boundary (`id`, `intent`, `compactClause`, `fullClause`, `minTier`) and compiles Triage, Router, and Extractor prompts from one source of truth. `DealRadarEval validate` enforces that every `PolicyRule.id` has positive and negative fixture coverage.

### 4.6 Closed-Loop Failure Feedback → Recall Optimization
Bridges the missing False-Negative recovery path in `ai_feedback_records v2`:
- New correction kinds: `.rescuedFalseNegative`, `.revertedBadMerge`, `.correctedProgress`, storing `failedStage` (`triage` / `router` / `extractor` / `validationRule`) and `offendingRuleID`.
- **Fast loop (<1ms):** `SemanticFeedbackStore` (`NLEmbedding` cosine similarity) injects `.rescuedFalseNegative` examples into **both** Stage-1 Triage (User Prompt tail) and `StateRouter`, immediately preventing repeat misses without invalidating KV prefix caches.
- **Medium loop:** Flags any `offendingRuleID` with repeated user rescues for targeted `DealRadarEval ablate` narrowing.
- **Slow loop:** `DealRadarEval harvest` sanitizes (text + Vision image redaction) and promotes real failures into `EvalFixtures/regression_v1.jsonl` and future Apple 3B LoRA training sets.

### 4.7 One-Command Model Matrix & Leaderboard (`DealRadarEval bench` & `compare`)
- Declarative `EvalFixtures/models.json` profile registry (zero hardcoded keys).
- `DealRadarEval bench --models ... --suites ... --record-raw --gate` runs strictly serial across models with built-in macOS `IOPMAssertion` sleep prevention and isolated child processes.
- `DealRadarEval compare <dir|files...>` generates cross-suite Markdown/Text/JSON leaderboards and exact per-case Disagreement Matrices.

---

## 5. Execution Milestones

### M1 — Symmetric Decoupling & Deleting the God Object
- Evolve `DealRadarExtensionKit` → `DealRadarDomain` (pure value types, `QRCodeRenderer`, `OfferActionVerifier`, `AIExecutionConfig`, `protocol OfferAIPipeline`).
- Create zero-GRDB / zero-Keychain / zero-UI `DealRadarAI` target in `Package.swift` and `ios/project.yml`.
- Delete `AIAnalyzerService` god object; replace with `OfferIntelligenceEngine` + `AIInferenceBackend` implementations (`AppleOnDeviceBackend`, `ApplePCCBackend`, `CloudAPIBackend`).
- Remove all UI/View direct AI calls and consolidate macOS historical SMS & WeChat batch pools into `IngestionEngine.ingestBatch`.
- **Acceptance:** Zero `AIAnalyzerService`/`VisionOCRService` in Views; zero `Vision`/`FoundationModels` in `DealRadarCore`; zero `GRDB`/`Keychain` in `DealRadarAI`; `MockOfferAIPipeline` end-to-end tests; full `swift test` + macOS + iOS builds green.

### M2 — Multimodal Perception Engine
- Implement `PosterVisionAnalyzer` (single-pass OCR + QR) and `PosterLayoutClusterer` (status-bar denoise, `|` table restore, region split, 1-to-1 QR geometric binding).
- Implement `NormalizedMessageDocument` across `WeChatMessageBundler` and `IngestionEngine`, enabling deterministic zero-LLM multi-card splitting.
- **Acceptance:** Synthetic poster unit tests for spatial clustering & QR binding; `DealRadarEval bench --gate` green on `Apple 3B` and `Qwen4-35B` with lower `multi_offer` latency.

### M3 — Unified State Machine & Cascade Routing
- Implement `<1ms` SQLite `ActiveDealContextRetriever` (Top-4 `D1..D4`).
- Implement RTT-adaptive `StateRouter → TypedActionExtractor` (Two-Stage for Edge/LAN, Single-Pass for Public Cloud), 6th-stage `StateTransitionGuardStage`, deletion of obsolete standalone `judgeSameOffer` & 2 redundant heuristics, and `CascadeRoutingBackend`.
- Add `EvalFixtures/state_machine_v1.jsonl` suite + 3-model baselines.
- **Acceptance:** State-machine unit tests + `state_machine_v1` baselines + zero regression across existing 21 baselines.

### M4 — Policy Compilation, Failure-to-Recall Loop & Observability
- Upgrade `OfferPolicySpec` into single-source `PolicyCompiler` + `Eval validate` coverage enforcement.
- Upgrade `ai_feedback_records` (`.rescuedFalseNegative`, `failedStage`, `offendingRuleID`) + `NLEmbedding` `SemanticFeedbackStore` injecting FN rescues into Stage-1 Triage and `StateRouter`.
- Surface `stateAction`, `routingTier`, and `RuleAuditEvent` trace badges in `ScanLogEntry` and macOS `ScanLogView`.
- **Acceptance:** End-to-end FN rescue → Triage recall unit test, full `DealRadarEval bench --gate` green across local models.
