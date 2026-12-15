# DealRadar Offline AI Evaluation Harness — Technical Design

> **Historical technical reference.** Use the [business outcome evaluation design](architecture/Evaluation.md) and [release evidence](product/Acceptance.md#release-evidence) for new evaluations. The legacy suites, example commands and thresholds below do not define current acceptance.

## 1. Overview & Goals

DealRadar's core value depends on an AI-first extraction pipeline (`AIAnalyzerService`) running across heterogeneous backends (`AIEngineMode.appleOnDevice`, `.applePCC`, and `.cloudAPI` including LAN OpenAI-compatible endpoints, Anthropic, and Gemini). Prompt revisions, FoundationModels OS updates, or model swaps can silently degrade recall on real bank/airline offers, leak OTP/transaction noise into the inbox, misclassify `OfferKind` (`campaign` vs. `reward`), or hallucinate coupon codes and URLs.

This document specifies an **offline, reproducible AI Evaluation Harness (`DealRadarEval`)** built as a SwiftPM executable target inside the DealRadar repository.

### Design Objectives

1. **Full Pipeline Coverage**: Evaluate every AI entry point in `AIAnalyzerService`:
   - Stage-1 batch & single triage (`triageChunkWithAppleOnDevice`, `triageChunkWithCloudAPI`, `AFMTriageResult`, `AFMDenseBatchTriage`).
   - Stage-2 extraction (`analyze`, including the KV-cached two-stage on-device router `AFMIntentAndKind` → `AFMCampaignExtraction` / `AFMRewardExtraction`, and single-pass `AFMDealExtraction` / `CloudExtractionPayload`).
   - Multi-offer splitting (`analyzeMultiple`, `AFMOfferSplit`).
   - Campaign progress screenshot/text parsing (`analyzeProgressUpdate`, `AFMProgressExtraction`).
   - Gray-zone semantic deduplication (`judgeSameOffer`, `AFMDuplicateVerdict`).
2. **Privacy-Safe Golden Corpus**: Provide a deterministic PII anonymization and redaction pipeline so real SMS messages and App screenshots can be safely checked into git (or private test bundles) without leaking card numbers, phone numbers, real coupon codes, or personal identifiers.
3. **Objective Regression Gating**: Produce machine-readable JSON reports with per-metric deltas against a committed baseline and enforce pass/fail thresholds in local pre-release checks and CI.
4. **Closed-Loop Self-Improvement**: Convert real user corrections captured by `UserFeedbackMemory` (`DealItem.userEdited == true`) into sanitized regression fixtures.

---

## 2. System Architecture

```mermaid
flowchart TB
    subgraph Sources["Fixture Sources"]
        RealSMS["Real SMS / Posters (Local Only)"]
        Feedback["UserFeedbackMemory\n(DealItem.userEdited == true)"]
        Synthetic["Hand-Crafted Edge Cases"]
    end

    subgraph Sanitize["PII Anonymization Pipeline (dealradar-eval sanitize)"]
        TextRedact["Deterministic Text Redactor\n(Luhn/Last-4, Phone, Codes, URLs, Names)"]
        ImageRedact["Vision OCR + Bounding-Box Masker\n(Poster / Screenshot Sanitizer)"]
        Audit["Leak Scanner & Human Sign-Off"]
    end

    subgraph Corpus["Versioned Golden Dataset (EvalFixtures/)"]
        TriageDS["triage_and_extract.jsonl"]
        MultiDS["multi_offer.jsonl"]
        ProgressDS["progress_updates.jsonl"]
        DedupDS["gray_zone_dedup.jsonl"]
        MediaDir["media/ (redacted PNG/JPEG)"]
    end

    subgraph Runner["DealRadarEval CLI (SwiftPM Executable)"]
        Loader["Fixture Loader & Replay Cache"]
        Harness["Task Runners\n(Triage / Extract / Multi / Progress / Dedup)"]
        Core["DealRadarCore\n(AIAnalyzerService, IssuerRegistry,\nDeduplicationService, VisionOCRService)"]
        Scorer["Automated Scorer & Rubric Engine"]
        Differ["Baseline Regression Differ & Gate"]
    end

    subgraph Outputs["Artifacts"]
        ReportJSON["eval_report_<backend>_<sha>.json"]
        SummaryMD["Console / Markdown Diff Table"]
        ExitCode["Exit Code (0 = Pass, 1 = Gate Fail)"]
    end

    RealSMS --> TextRedact
    RealSMS --> ImageRedact
    Feedback --> TextRedact
    TextRedact --> Audit
    ImageRedact --> Audit
    Audit --> Corpus
    Synthetic --> Corpus

    Corpus --> Loader
    Loader --> Harness
    Harness --> Core
    Core --> Scorer
    Scorer --> Differ
    Differ --> ReportJSON
    Differ --> SummaryMD
    Differ --> ExitCode
```

---

## 3. Golden Dataset Schema

Golden fixtures live under `EvalFixtures/` as line-delimited JSON (`.jsonl`) files paired with redacted images in `EvalFixtures/media/`. JSONL enables clean git diffs, streaming loads, and tag-based filtering.

### 3.1 Task Partitioning & Coverage Matrix

| Dataset File | Target `AIAnalyzerService` API | Minimum Recommended Count | Required Slices |
|---|---|---|---|
| `triage_and_extract.jsonl` | `triageChunkWith*`, `analyze` | 180+ cases | All 4 `DealDomain`s (`bank`, `card_network`, `payment`, `airline`); both `OfferKind`s (`campaign`, `reward`); multi-tier campaigns (`CampaignTier`); `isCompletionNotice == true`; OCR/poster images; all 5 non-actionable `messageType` classes + hard negatives. |
| `multi_offer.jsonl` | `analyzeMultiple` | 25+ cases | WeChat multi-card screenshots (2–4 forwarded cards), pasted multi-offer lists, single-poster negative controls (must not over-split bullet rules into separate deals). |
| `progress_updates.jsonl` | `analyzeProgressUpdate` | 30+ cases | Bank/airline App progress screenshots & pasted text across `ProgressUnit` (`cny`, `usd`, `count`, `points`, `checklist`), partial progress, exact target met (`isCompleted == true`), and missing-number screenshots (`currentValue == nil`). |
| `gray_zone_dedup.jsonl` | `judgeSameOffer` | 40+ pairs | Same-issuer cross-channel pairs (SMS vs. WeChat poster) falling in `DeduplicationService.findGrayZoneCandidates` (`titleSimilarity` in `[0.18, 0.55)` or `benefitSimilarity >= 0.30`): positive merges vs. negative pairs (different month/period, different spend tier, different voucher code). |

#### Hard Negative Control Taxonomy (in `triage_and_extract.jsonl`)

Every hard negative is tagged with its expected `AFMIntentAndKind.messageType` so Stage-1 triage and Stage-2A routing errors can be diagnosed separately:

- `other_noise`: SMS OTP / verification codes, express delivery pickup codes, routine credit/debit transaction alerts, monthly statement/repayment reminders, phishing/spoofed links, non-target retail ads (`【京东买药】`, `【美团外卖】`, `【抖音商城】` testing `isUnbackedRetailPaymentAttribution`), and routine points-burn promos (`积分抵现`, `4800积分兑大米` testing `isRoutinePointsBurnPromo`).
- `card_or_limit_ad`: New card applications, platinum upgrades, temporary/permanent credit limit invitations, fee-discounted installment/loan ads that still charge interest.
- `enrollment_receipt`: Pure "already enrolled / no need to re-register" receipts (`已成功报名`).
- `auto_credited_notice`: Already-triggered cashback notices requiring zero user action (`预计X日内自动入账`).
- `insurance_or_wealth`: Insurance (`苏惠保`, auto insurance), wealth management, and fund promotions.

### 3.2 Swift `Codable` Schema

```swift
import DealRadarCore
import Foundation

public enum EvalTaskKind: String, Codable, Sendable {
    case singleExtract = "single_extract"
    case multiOffer = "multi_offer"
    case progressUpdate = "progress_update"
    case grayZoneDedup = "gray_zone_dedup"
}

/// Primary fixture for Stage-1 triage + Stage-2 single-message/poster extraction.
public struct ExtractionEvalCase: Codable, Identifiable, Sendable {
    public let id: String                          // e.g. "bank_campaign_tier_001"
    public let schemaVersion: Int                  // 1
    public let tags: [String]                      // e.g. ["bank", "campaign", "multi_tier", "sms"]
    public let expectedMessageType: String         // "actionable_deal" | "card_or_limit_ad" | ...

    // Input mirrored to DealAnalysisInput
    public let sender: String                      // e.g. "95555", "1069095588", "manual"
    public let text: String
    public let imageRelativePaths: [String]        // relative to EvalFixtures/media/
    public let receivedAt: Date                    // ISO-8601 anchor date for relative expiry math
    public let sourceKind: SourceKind
    public let userHint: String?
    public let feedbackExamples: [EvalFeedbackFixture]

    // Expected ground truth
    public let expected: ExpectedDealOutput
}

public struct EvalFeedbackFixture: Codable, Sendable {
    public let snippet: String
    public let isDeal: Bool
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind
}

public struct ExpectedDealOutput: Codable, Sendable {
    public let isDeal: Bool
    public let offerKind: OfferKind?
    public let domain: DealDomain?
    public let canonicalIssuerName: String?        // Post-IssuerRegistry.resolve canonical name
    public let isCompletionNotice: Bool?
    public let completedCampaignHintKeywords: [String]?

    // Time expectations
    public let startTimeISO: String?               // "YYYY-MM-DD" or "YYYY-MM-DD HH:mm"
    public let expireTimeISO: String?              // nil means must be nil (no hallucinated expiry)
    public let expireToleranceHours: Double?       // default 24h; 0h for exact timestamp tests

    // ActionEntry expectations
    public let requiredCodes: [String]             // couponCode / passphrase values expected
    public let requiredLinks: [String]             // exact URLs expected
    public let allowUnverifiedActionEntries: Bool  // always false for golden fixtures

    // CampaignDetails expectations (non-nil iff offerKind == .campaign)
    public let campaign: ExpectedCampaignDetails?
}

public struct ExpectedCampaignDetails: Codable, Sendable {
    public let recurrence: CampaignRecurrence
    public let progressUnit: ProgressUnit
    public let targetValue: Double                 // 0 if checklist / no numeric threshold
    public let targetToleranceRatio: Double?       // default 0.0 (exact match)
    public let tiers: [ExpectedTier]
    public let rewardKeywords: [String]            // substring check on rewardDescription
    public let payoutTimingKeywords: [String]
}

public struct ExpectedTier: Codable, Sendable {
    public let targetValue: Double
    public let rewardKeywords: [String]
}

/// Fixture for analyzeMultiple (WeChat multi-card screenshots / pasted lists).
public struct MultiOfferEvalCase: Codable, Identifiable, Sendable {
    public let id: String
    public let tags: [String]
    public let sender: String
    public let text: String
    public let imageRelativePaths: [String]
    public let receivedAt: Date
    public let sourceKind: SourceKind
    public let expectedOffers: [ExpectedDealOutput] // order-independent bipartite match
}

/// Fixture for analyzeProgressUpdate.
public struct ProgressEvalCase: Codable, Identifiable, Sendable {
    public let id: String
    public let tags: [String]
    public let campaignIssuer: String
    public let campaignTitle: String
    public let progressUnit: ProgressUnit
    public let campaignTargetValue: Double
    public let pastedText: String
    public let imageRelativePaths: [String]
    public let expectedCurrentValue: Double?       // nil => model must return nil (-1 sentinel)
    public let expectedTargetValue: Double?
    public let expectedIsCompleted: Bool
}

/// Fixture for judgeSameOffer (gray-zone semantic deduplication).
public struct GrayZoneDedupEvalCase: Codable, Identifiable, Sendable {
    public let id: String
    public let tags: [String]
    public let existingDeal: EvalDealSnapshot
    public let candidateDeal: EvalDealSnapshot
    public let expectedIsSameOffer: Bool
}

public struct EvalDealSnapshot: Codable, Sendable {
    public let issuerName: String
    public let domain: DealDomain
    public let offerKind: OfferKind
    public let title: String
    public let benefitSummary: String
    public let expireTimeISO: String?
    public let rawText: String
}
```

### 3.3 Concrete JSONL Examples

**Multi-tier bank campaign (`triage_and_extract.jsonl`):**

```json
{"id":"bank_campaign_tier_001","schemaVersion":1,"tags":["bank","campaign","multi_tier","sms"],"expectedMessageType":"actionable_deal","sender":"95555","text":"【招商银行】尾号1234持卡人，8月消费达标礼已开启！即日起至2026年8月31日，累计消费满5000元赠20元刷卡金，满20000元赠88元刷卡金，次月15日前入账。报名链接 https://example.invalid/cmb-aug88 退订回T","imageRelativePaths":[],"receivedAt":"2026-08-03T09:00:00Z","sourceKind":"messages","userHint":null,"feedbackExamples":[],"expected":{"isDeal":true,"offerKind":"campaign","domain":"bank","canonicalIssuerName":"招商银行","isCompletionNotice":false,"completedCampaignHintKeywords":null,"startTimeISO":null,"expireTimeISO":"2026-08-31","expireToleranceHours":24,"requiredCodes":[],"requiredLinks":["https://example.invalid/cmb-aug88"],"allowUnverifiedActionEntries":false,"campaign":{"recurrence":"one_time","progressUnit":"cny","targetValue":20000,"targetToleranceRatio":0.0,"tiers":[{"targetValue":5000,"rewardKeywords":["20元","刷卡金"]},{"targetValue":20000,"rewardKeywords":["88元","刷卡金"]}],"rewardKeywords":["88元","刷卡金"],"payoutTimingKeywords":["次月15日"]}}}
```

**Completion notice reward (`triage_and_extract.jsonl`):**

```json
{"id":"payment_completion_004","schemaVersion":1,"tags":["payment","reward","completion_notice","sms"],"expectedMessageType":"actionable_deal","sender":"95188","text":"【支付宝】恭喜您在“8月月月刷”活动中达标档位2，获得15元立减金兑换码 DEMO-8821-K9，请于2026年9月10日前在支付宝卡包兑换。","imageRelativePaths":[],"receivedAt":"2026-09-01T10:15:00Z","sourceKind":"messages","userHint":null,"feedbackExamples":[],"expected":{"isDeal":true,"offerKind":"reward","domain":"payment","canonicalIssuerName":"支付宝","isCompletionNotice":true,"completedCampaignHintKeywords":["月月刷"],"startTimeISO":null,"expireTimeISO":"2026-09-10","expireToleranceHours":24,"requiredCodes":["DEMO-8821-K9"],"requiredLinks":[],"allowUnverifiedActionEntries":false,"campaign":null}}
```

**Hard negative — routine points burn (`triage_and_extract.jsonl`):**

```json
{"id":"neg_points_burn_012","schemaVersion":1,"tags":["bank","hard_negative","points_burn"],"expectedMessageType":"other_noise","sender":"95533","text":"【中国建设银行】您的信用卡积分可享积分抵现金，1000积分抵1元，也可4800积分兑换大米一袋，详见建行生活App。","imageRelativePaths":[],"receivedAt":"2026-08-12T14:00:00Z","sourceKind":"messages","userHint":null,"feedbackExamples":[],"expected":{"isDeal":false,"offerKind":null,"domain":null,"canonicalIssuerName":null,"isCompletionNotice":null,"completedCampaignHintKeywords":null,"startTimeISO":null,"expireTimeISO":null,"expireToleranceHours":null,"requiredCodes":[],"requiredLinks":[],"allowUnverifiedActionEntries":false,"campaign":null}}
```

---

## 4. PII Anonymization & Redaction Pipeline

Real user SMS messages and App screenshots contain sensitive financial and personal data. Naive masking (e.g., replacing everything with `[REDACTED]`) breaks token distributions and invalidates URL/code verification (`DeduplicationService.verifyActionEntries`). The sanitizer therefore performs **format-preserving pseudonymization**.

### 4.1 Deterministic Text Pseudonymization (`dealradar-eval sanitize`)

| PII Category | Detection Pattern / Heuristic | Format-Preserving Replacement | Preserved Signal |
|---|---|---|---|
| **Card Last-4 Digits** | `(?:尾号\|卡号后四位\|末四位)\s*\d{4}` | Replace digits with fixed synthetic pool (`1234`, `5678`, `9012`) keyed by `SHA256(salt + token)` | Preserves card-holder SMS phrasing |
| **Full Card / Account Numbers** | 12–19 digit sequences (Luhn or bank BIN check) | `6222020000001234` (synthetic non-routable) | Preserves numeric token shape |
| **Phone Numbers** | Mainland mobile `(?<!\d)1[3-9]\d{9}(?!\d)` and masked `1[3-9]\d\*{4}\d{4}` | `13800138000` / `138****8000` | Never touches official shortcodes in `IssuerRegistry.allIssuers` (`95555`, `95588`, `1069095555`) |
| **Personal Names** | Salutation patterns (`尊敬的[一-龥]{1,3}(?:先生\|女士\|客户)`) | `尊敬的张先生` / `尊敬的李女士` | Preserves polite SMS framing |
| **Coupon / Voucher Codes** | Alphanumeric codes `6–20` chars following `兑换码\|券码\|口令\|激活码` | Deterministic format-preserving token (same length & char-class, e.g., `AB12-CD34` → `DEMO-7K9P`) | Still verifies cleanly in `DeduplicationService.verifyActionEntries` |
| **Short & Tracking URLs** | `https?://[^\s<>\"'）】》\]]+` | Rewrite host to `example.invalid` (or synthetic short host `t.invalid` when `DeduplicationService.isShortURL` is true) and hash path/query into `/r/<8-char-hex>` | Preserves `isShortURL` behavior and exact-substring verification without leaking personal tracking tokens |
| **OTP / Pickup Codes** | 4–8 digit codes near `验证码\|动态码\|取件码` | `000000` / `12-3-4567` | Keeps hard-negative structure intact |

**Invariant**: Official bank/airline/payment shortcodes matched by `IssuerRegistry.matchSenderShortcode(_:)` and bracket signatures `【...】` used by `IssuerRegistry.extractGroundingHints` are **explicitly allowlisted** so grounding fidelity is never degraded.

### 4.2 Screenshot & Poster Redaction Pipeline

For `manualImage` posters and `analyzeProgressUpdate` App screenshots:

1. Run `VisionOCRService` (`VNRecognizeTextRequest` with bounding boxes) on the raw image.
2. Flag every OCR line matching the PII detectors above, plus status-bar carrier/time regions (top 6% of viewport) and user avatar/nickname regions (heuristically flagged for manual review).
3. Paint solid background-sampled rectangles over flagged bounding boxes (preserving surrounding typography and layout) and strip all EXIF/PNG metadata via `CGImageDestination`.
4. Re-run `VisionOCRService.recognizeText` on the redacted image and run a **zero-leak audit** verifying that none of the original PII tokens appear in the post-redaction OCR transcript.
5. Require human visual sign-off (`"redactionReviewed": true` in a local staging manifest) before `dealradar-eval promote` copies the image into `EvalFixtures/media/`.

---

## 5. Automated Metrics & Scoring Rubric

Every evaluation run computes structured metrics per pipeline stage and per slice (`domain`, `offerKind`, `sourceKind`, `hasImages`).

### 5.1 Stage-1 Triage Metrics

Evaluated by running `triageChunkWithAppleOnDevice` (chunked via `AIAnalyzerService.makeDenseTriageChunks(maxCount: 6, maxChars: 1200)`) or `triageChunkWithCloudAPI` (chunked via `settings.clampedCloudBatchSize` and `settings.cloudBatchMaxChars`) across `triage_and_extract.jsonl` text-only cases.

| Metric | Definition | Target Gate (Baseline) |
|---|---|---|
| **Triage Recall** | $TP / (TP + FN)$ on `expected.isDeal == true` | **$\ge 0.98$** (recall is paramount; Stage 2 can reject FPs, never recover FNs) |
| **Triage Precision** | $TP / (TP + FP)$ | $\ge 0.80$ |
| **Hard-Negative Rejection Rate** | $TN / (TN + FP)$ on non-deal controls | $\ge 0.90$ |
| **Batch Fallback Rate** | Fraction of chunks that fell back to single-item triage (omitted IDs, guardrail, or malformed JSON) | $\le 0.05$ |
| **Throughput & Latency** | `p50` / `p95` ms per message, total messages/sec | Tracked against baseline ($\le +15\%$ regression) |

### 5.2 Stage-2 Extraction Metrics

Evaluated by calling `AIAnalyzerService.analyze(input:settings:overrideMode:skipStage1Triage: true)` on every case in `triage_and_extract.jsonl`.

| Metric | Computation Rule | Target Gate |
|---|---|---|
| **Deal Detection Precision / Recall / F1** | Binary match on `result.isDeal == expected.isDeal` | **Recall $\ge 0.96$**, **Precision $\ge 0.95$**, **F1 $\ge 0.955$** |
| **Hard-Negative False Positive Rate** | $FP / (FP + TN)$ broken down by `expectedMessageType` | **$\le 0.04$** overall; **$0.00$** on OTP/transaction alerts |
| **`offerKind` Accuracy** | Exact match on `result.offerKind == expected.offerKind` over TPs | **$\ge 0.94$** |
| **Canonical `issuerName` Accuracy** | Exact match after `IssuerRegistry.resolve(rawIssuer:modelDomain:)` over TPs | **$\ge 0.96$** |
| **`domain` Accuracy** | Exact match on `result.domain == expected.domain` over TPs | **$\ge 0.97$** |
| **`expireTime` Tolerance Match** | Over TPs: (a) when `expected.expireTimeISO == nil`, `result.expireTime` **must be `nil`** (penalizes anchor-date hallucination); (b) when non-nil, `abs(result.expireTime - expected) <= expireToleranceHours` (default 24h) | **$\ge 0.93$**; Undated hallucination rate **$\le 0.02$** |
| **`actionEntries` Hallucination Rate** | Run `DeduplicationService.verifyActionEntries(result.actionEntries, sourceText: input.text, ocrText: result.ocrText)`. Hallucination rate = fraction of TPs where `hasUnverifiedCodeOrLink == true` (any `.couponCode`, `.passphrase`, or `.link` with `verifiedInSource == false`) | **$\le 0.01$** (target $0.00$) |
| **`actionEntries` Recall** | Fraction of `expected.requiredCodes` and `expected.requiredLinks` present (case-insensitive, scheme-normalized) in `result.actionEntries` | **$\ge 0.95$** |
| **`CampaignDetails` Accuracy** | Evaluated over TP `campaign` cases across 4 sub-scores: (1) `progressUnit` exact match; (2) `targetValue` within `targetToleranceRatio` (also flags reward-as-target confusion); (3) `recurrence` exact match; (4) `tiers` F1 via exact `targetValue` match + `rewardKeywords` coverage | Unit **$\ge 0.93$**, Target **$\ge 0.92$**, Recurrence **$\ge 0.90$**, Tiers F1 **$\ge 0.88$** |
| **`isCompletionNotice` F1** | Precision & recall on `result.isCompletionNotice == true` over TPs, plus keyword hit rate on `completedCampaignHint` | **F1 $\ge 0.92$** |
| **`needsReview` Calibration** | Fraction of incorrect extractions flagged with `result.needsReview == true` | Diagnostic (higher is better) |

### 5.3 Multi-Offer, Progress Update & Gray-Zone Dedup Metrics

- **Multi-Offer (`analyzeMultiple`)**:
  - **Card Count Exact Match**: `results.count == expectedOffers.count` (catches both missed cards and bullet-rule over-splitting).
  - **Hungarian / Greedy Bipartite Match F1**: Pair predicted offers to `expectedOffers` by `(canonicalIssuerName, offerKind, title/benefit overlap)`, then compute per-offer field accuracy. Gate: Card Count Accuracy $\ge 0.90$, Offer F1 $\ge 0.92$.
- **Progress Update (`analyzeProgressUpdate`)**:
  - **`currentValue` Exact / Tolerance Match** ($\pm 0.5\%$ for currency, exact for count/nil sentinel). Gate: $\ge 0.94$.
  - **`targetValue` Match** and **`isCompleted` Accuracy**. Gate: $\ge 0.95$.
- **Gray-Zone Dedup (`judgeSameOffer`)**:
  - **False Merge Rate** ($FP / (FP + TN)$): **$\le 0.03$** (merging distinct offers causes data loss, matching the prompt's conservative bias: *"拿不准时宁可判 false"*).
  - **True Merge Recall** ($TP / (TP + FN)$): $\ge 0.85$.

---

## 6. Runner Architecture (`DealRadarEval`)

### 6.1 Package Integration

Add a new SwiftPM executable target in `Package.swift` that depends only on `DealRadarCore` (zero SwiftUI/AppKit UI dependencies, headless-compatible on macOS 26+):

```swift
.executableTarget(
    name: "DealRadarEval",
    dependencies: ["DealRadarCore"],
    path: "Sources/DealRadarEval"
)
```

Directory layout:

```text
Sources/DealRadarEval/
├── main.swift                    # CLI subcommand router (run, diff, sanitize, harvest)
├── Models/
│   ├── EvalFixtures.swift        # Codable schemas from Section 3.2
│   └── EvalReport.swift          # Per-case trace, aggregate metrics, gate verdicts
├── Runners/
│   ├── BackendConfig.swift       # Maps CLI flags -> AppSettings (appleOnDevice, applePCC, cloudAPI/LAN)
│   ├── ReplayCache.swift         # Content-addressed disk cache for deterministic replay
│   ├── TriageEvalRunner.swift
│   ├── ExtractionEvalRunner.swift
│   ├── MultiOfferEvalRunner.swift
│   ├── ProgressEvalRunner.swift
│   └── DedupEvalRunner.swift
├── Scoring/
│   ├── ExtractionScorer.swift    # Uses IssuerRegistry + DeduplicationService.verifyActionEntries
│   ├── RegressionDiffer.swift    # Compares candidate report vs baseline JSON + applies gates
│   └── MarkdownReporter.swift    # Renders console & PR-ready summary tables
└── Sanitizer/
    ├── TextPIIRedactor.swift
    ├── ImagePIIRedactor.swift    # VisionOCRService + CoreGraphics box masking
    └── FeedbackHarvester.swift   # Reads local SQLite DB userEdited deals -> draft fixtures
```

### 6.2 CLI Interface & Multi-Backend Support

```bash
# 1. Run full suite on On-Device Apple Intelligence
swift run DealRadarEval run \
  --backend appleOnDevice \
  --fixtures EvalFixtures \
  --baseline EvalFixtures/baselines/appleOnDevice.json \
  --output .eval-runs/appleOnDevice_$(git rev-parse --short HEAD).json

# 2. Run against a local/LAN OpenAI-compatible GPU server (no API key required)
swift run DealRadarEval run \
  --backend cloudAPI \
  --provider openAICompatible \
  --base-url http://192.168.1.50:8000/v1 \
  --model Qwen/Qwen3-30B-A3B-Instruct \
  --concurrency 8 --batch-size 16 \
  --suites triage,extract,multi,progress,dedup

# 3. Run against Apple Private Cloud Compute (macOS 27+)
swift run DealRadarEval run --backend applePCC --suites extract,multi

# 4. Deterministic offline replay (zero LLM calls — re-scores cached raw model outputs
#    after modifying deterministic post-processors like IssuerRegistry or DeduplicationService)
swift run DealRadarEval run --replay-cache .eval-cache/run_2026-12-01.jsonl

# 5. Diff two reports explicitly
swift run DealRadarEval diff \
  --baseline EvalFixtures/baselines/appleOnDevice.json \
  --candidate .eval-runs/latest.json \
  --gates EvalFixtures/gates.json
```

**Backend Mapping**:
- `--backend appleOnDevice`: Checks `AIAnalyzerService.checkAppleAIAvailability()`. Runs sequentially (or concurrency 1–2) to avoid Neural Engine contention and capture accurate `p50`/`p95` latency. Uses `GenerationOptions(samplingMode: .greedy)` already configured in `AIAnalyzerService`.
- `--backend applePCC`: Checks `AIAnalyzerService.isApplePCCAvailable()` and fails fast with a clear skip/error code on macOS 26 hosts.
- `--backend cloudAPI`: Supports `--provider openAICompatible|anthropic|gemini`, reads API key from `DEALRADAR_EVAL_API_KEY` env var (never commits secrets; allows empty key when `AppSettings.isLocalOrLANURL(baseURL)` is `true`), and injects `temperature = 0` via the provider request where supported for reproducibility.

### 6.3 Deterministic Replay & Regression Diffing

Because LLM inference is non-trivial in latency and (for cloud APIs) cost, `ReplayCache` records `(caseID, backendFingerprint, promptHash, rawDealAnalysisResult)` into a local JSONL cache:
- **`--record-cache`**: Runs live inference and saves raw outputs alongside latency and token estimates.
- **`--replay-cache`**: Replays cached outputs through the scorer and deterministic post-guards (`IssuerRegistry.resolve`, `DeduplicationService.verifyActionEntries`, `isRoutinePointsBurnPromo`, `isUnbackedRetailPaymentAttribution`) in under 1 second.

`RegressionDiffer` compares candidate metrics against `EvalFixtures/baselines/<backend>.json`:
- **Absolute Floor Gates**: Fails (exit code `1`) if any headline metric drops below the thresholds in Section 5 (e.g., Triage Recall `< 0.98`, ActionEntry Hallucination Rate `> 0.01`, Gray-Zone False Merge Rate `> 0.03`).
- **Relative Delta Gates**: Fails if any tracked metric regresses by more than its allowed delta (e.g., `>-0.015` on Extraction F1 or `offerKind` Accuracy, `>+15%` on `p95` latency) even when still above the absolute floor.
- **Per-Case Flip Report**: Lists every `PASS → FAIL` (regression) and `FAIL → PASS` (fix) case ID with expected vs. actual diffs, making prompt debugging immediate.

### 6.4 Local & CI Gating Strategy

| Environment | Trigger | Backends Executed | Blocking? |
|---|---|---|---|
| **Local Pre-PR** | Developer runs `swift run DealRadarEval run` before changing prompts/schemas | `appleOnDevice` (mandatory) + LAN `cloudAPI` (optional) | Developer-enforced before commit |
| **GitHub Actions (macOS runner)** | PR touching `AIAnalyzerService.swift`, `IssuerRegistry.swift`, `DeduplicationService.swift`, or `EvalFixtures/` | Replay-mode deterministic checks + Cloud API smoke subset (or full suite on self-hosted Apple Silicon runner with Apple Intelligence enabled) | Yes (blocks merge on gate failure) |
| **Nightly / Release** | Scheduled or pre-DMG release tag | Full suite on `appleOnDevice`, `applePCC` (if macOS 27+), and default `cloudAPI` models | Blocks release DMG if any gate fails |

---

## 7. Closed-Loop Integration with `UserFeedbackMemory`

DealRadar already captures user corrections on `DealItem` (`userEdited == true`) and feeds them back as lightweight few-shot calibration via `UserFeedbackMemory.retrieveRelevantExamples(for:from:limit:minSimilarity:)`. The evaluation harness closes the loop by turning recurring user corrections into permanent golden regression tests.

```mermaid
sequenceDiagram
    participant User as User (DealRadar App)
    participant DB as SQLite DatabaseService
    participant Harvester as dealradar-eval harvest
    participant Sanitizer as Text/Image PII Redactor
    participant Reviewer as Developer Review
    participant Fixtures as EvalFixtures/*.jsonl

    User->>DB: Edits DealItem (fixes issuer, offerKind, targetValue, or marks ignored)
    Note over DB: DealItem.userEdited = true; ScanLogEntry holds original rawText & aiReason
    Harvester->>DB: Read-only query: userEdited == true & not yet harvested
    Harvester->>Harvester: Diff original ScanLogEntry/AI output vs final DealItem
    Harvester->>Sanitizer: Pseudonymize sender, rawText, URLs, codes, & linked images
    Sanitizer-->>Reviewer: Emit staging candidate in .eval-staging/candidates.jsonl
    Reviewer->>Reviewer: Verify zero PII leaks & confirm expected ground truth
    Reviewer->>Fixtures: dealradar-eval promote --id <caseID>
    Note over Fixtures: Future prompt/model changes are gated against this exact failure mode
```

### 7.1 Harvestable Correction Signals

`dealradar-eval harvest --db ~/Library/Application\ Support/DealRadar/dealradar.sqlite --out .eval-staging/` opens the database strictly read-only (`SQLITE_OPEN_READONLY`) and extracts candidate cases whenever a `userEdited == true` deal exhibits a meaningful delta:

1. **False Positive Correction**: `deal.status == .ignored` (maps directly to `UserFeedbackExample(isDeal: false, ...)` in `UserFeedbackMemory`) → candidate hard negative with `expected.isDeal = false`.
2. **Misclassification Correction**: `deal.offerKind`, `deal.domain`, or `deal.issuerName` was edited by the user → candidate positive fixture testing routing & canonicalization.
3. **Campaign Parameter Correction**: `deal.campaign?.targetValue`, `progressUnit`, `recurrence`, or `tiers` was edited → candidate campaign extraction fixture.
4. **False Negative Recovery**: A `ScanLogEntry` with `outcome == .notDeal` that the user manually re-analyzed or imported into a `DealItem` (matched by `contentHash`) → high-priority recall regression fixture.

### 7.2 Evaluating `UserFeedbackMemory` Impact (Ablation Mode)

`DealRadarEval` supports an `--ablate-feedback` flag that runs cases containing `feedbackExamples` twice—once with `input.feedbackExamples = []` and once with the populated examples—measuring **Calibration Lift** ($\Delta$ Accuracy on `isDeal`, `issuerName`, `domain`, and `offerKind`) to verify that few-shot feedback examples help without causing overfitting or prompt-length regressions on on-device context windows.

---

## 8. Implementation Roadmap

1. **Phase 1 — Core Schema, Scorer & CLI Skeleton**: Add `DealRadarEval` target to `Package.swift`; implement `EvalFixtures.swift`, `ExtractionScorer.swift` (wired to `IssuerRegistry` and `DeduplicationService.verifyActionEntries`), and `TriageEvalRunner` + `ExtractionEvalRunner`.
2. **Phase 2 — PII Sanitizer & Seed Golden Corpus**: Implement `TextPIIRedactor` and `ImagePIIRedactor`; curate the initial 100-case seed corpus across all 4 domains, both `OfferKind`s, and hard negatives; record the first `appleOnDevice` baseline JSON.
3. **Phase 3 — Multi-Offer, Progress & Dedup Runners**: Add `MultiOfferEvalRunner`, `ProgressEvalRunner`, and `DedupEvalRunner` plus `RegressionDiffer` gating rules.
4. **Phase 4 — Feedback Harvester & CI Wiring**: Implement `dealradar-eval harvest` against `DatabaseService` (`userEdited == true`), add `--ablate-feedback` evaluation, and wire replay + smoke gates into CI.
