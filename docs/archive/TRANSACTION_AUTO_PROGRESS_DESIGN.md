# Transaction-Driven Automatic Campaign Progress Design

> **Retired proposal.** The [Rewards Filter PRD](PRD.md) excludes automatic progress from ordinary payment and refund alerts. See [progress and payout](product/Participation.md#progress-and-payout) for the manual and personal official evidence rules.

- **Target Modules:** `DealRadarCore` (models, parsers, matcher, SQLite schema v6), `DealRadar` (macOS `MessagesReaderService` hook, Wallet & Review UI), `DealRadarIOS` (read-only synced progress & optional Shortcuts/Mail ingestion)
- **Privacy Posture:** Local-only by default; raw transaction SMS text never leaves the device, even when `AppSettings.aiEngineMode == .cloudAPI` or `cloudKitSyncEnabled == true`.

---

## 1. Motivation & Problem Statement

DealRadar already tracks bank, card-network, payment-platform, and airline spend campaigns (`OfferKind.campaign` with `CampaignDetails`). Today, however, `MessagesReaderService` reads every incoming SMS from `~/Library/Messages/chat.db`, and the offer triage pipeline (`AIAnalyzerService`) explicitly discards transaction alerts (`普通动账提醒` → `other_noise` / `isDeal = false`). Users must manually update `CampaignDetails.currentValue` or paste progress screenshots (`ProgressUpdateResult`).

This design repurposes those already-read transaction alerts into a **fast, deterministic-first, strictly local Transaction Auto-Progress Pipeline** that:

1. Extracts structured `TransactionEvent` records from bank and payment SMS alerts with sub-millisecond regex templates and an on-device `FoundationModels` fallback.
2. Resolves card ambiguity through a local **My Wallet** (`UserCard`) profile.
3. Matches qualifying transactions against active `CampaignDetails`, supporting multi-campaign fan-out, recurring period boundaries (`CampaignRecurrence.currentPeriodKey`), refunds/reversals, and strict idempotency.
4. Preserves user trust via **Pending Confirm** vs **Auto-Applied** modes, one-click undo/exclude on any `ProgressEntry`, per-campaign rule overrides, and an enforced local-only privacy boundary.

---

## 2. End-to-End Architecture & Data Flow

### 2.1 Dual-Track Message Routing

Incoming messages from `MessagesReaderService` (and future local adapters such as Mail.app rules or Apple Shortcuts) enter a **Message Router** before hitting the Offer AI pipeline. The Transaction Track runs in parallel or immediately ahead of Offer Triage on a dedicated background actor (`TransactionIngestionActor`) so it never blocks or slows down `DealIngestionPipeline`.

```mermaid
flowchart TD
    A["Sources<br/>• chat.db (MessagesReaderService)<br/>• Future: Mail / Shortcuts / Apple Pay Automation"] --> B["MessageRouter<br/>(Deterministic Fast-Gate, <1ms)"]

    B -->|"Offer candidate<br/>(or ambiguous)"| C["Existing Offer Pipeline<br/>AIAnalyzerService → DealIngestionPipeline"]
    B -->|"Transaction alert candidate<br/>(Issuer shortcode / signature + txn verbs)"| D["TransactionIngestionActor<br/>(Local-Only Privacy Boundary)"]

    D --> E["Stage 1: Deterministic Template Parser<br/>(Bank / Payment Regex Suite)"]
    E -->|"Matched (confidence >= 0.90)"| G["Normalized TransactionEvent"]
    E -->|"Unmatched / Partial"| F["Stage 2: On-Device FoundationModels Fallback<br/>(@Generable AFMTransactionExtraction)"]
    F -->|"Valid txn"| G
    F -->|"Not a txn"| H["Discard (no Offer impact)"]

    G --> I["Deduplication & Persistence<br/>(SQLite: transaction_events)"]
    I --> J["Wallet Resolution<br/>(UserCard lookup by issuer + cardLast4)"]
    J --> K["CampaignMatcher<br/>(Evaluate active DealItem.campaign rules)"]

    K -->|"Auto-Applied Mode"| L["Apply Delta → ProgressEntry<br/>Update CampaignDetails.currentValue & stage"]
    K -->|"Pending Confirm Mode<br/>(or Low Confidence)"| M["Insert PendingMatch<br/>(transaction_matches.state = pending)"]

    M -->|"User Confirms"| L
    M -->|"User Excludes"| N["Mark Excluded<br/>(Never re-applied on rescan)"]
    L -->|"User Undoes"| O["Reversal / Exclude<br/>Recalculate CampaignDetails.currentValue"]
```

### 2.2 Why Dual-Track Does Not Break the Offer Pipeline

- **Zero Offer-pipeline latency overhead:** `MessagesReaderService` already fetches batches via `fetchMessages(afterRowID:limit:)` (kqueue watcher + 8s WAL poll). The router inspects `IncomingMessage` in memory using `IssuerRegistry.extractGroundingHints(sender:text:ocrText:)` and a compiled keyword prefilter (<0.2 ms/message).
- **Non-exclusive routing for hybrid SMS:** Some bank SMS messages carry *both* a spend alert and a promotional footer (e.g., `"您尾号8848的招行信用卡消费人民币128.00元……【活动】本月消费满3000元领50元刷卡金"`). The router **does not suppress** the Offer track when promotional markers (`活动`, `满`, `返现`, `领`, `抽奖`, `立减金`, URL) coexist with transaction markers. Only pure transaction alerts (no promo markers) can optionally short-circuit Offer LLM triage to save tokens and latency.
- **Independent cursor & rescan safety:** Live monitoring shares the `IncomingMessage` stream from `MessagesReaderService`, while historical backfills for transactions use an independent `last_txn_rowid` cursor in `kv_store`. Re-running `RescanMode.full` for offers never duplicates transaction deltas because every `TransactionEvent` is guarded by a deterministic `dedupHash` and `(transaction_id, deal_id, period_key)` uniqueness constraint.
- **Future ingestion adapters:** All sources normalize into a shared `TransactionRawInput` struct:

```swift
public enum TransactionSourceKind: String, Codable, Sendable {
    case messages      // macOS chat.db via MessagesReaderService
    case mail          // Future: local Mail.app / EML bank statements
    case shortcuts     // Future: iOS/macOS Apple Pay / Wallet Shortcuts automation
    case manual        // User-entered correction or import
}

public struct TransactionRawInput: Sendable {
    public let sourceKind: TransactionSourceKind
    public let sourceMessageID: String   // e.g. "messages:<guid>"
    public let sender: String
    public let rawText: String
    public let receivedAt: Date
}
```

---

## 3. Data Models

### 3.1 `TransactionEvent`

`TransactionEvent` represents a single canonical financial movement parsed from a local alert. It lives in `DealRadarCore` and is persisted in a dedicated local SQLite table (`transaction_events`).

```swift
public enum TransactionDirection: String, Codable, CaseIterable, Sendable {
    case debit     // Spend / purchase / payment (positive progress delta)
    case refund    // Merchant refund / return (negative progress delta)
    case reversal  // Void / chargeback / cancellation (negative progress delta)
}

public enum PaymentChannel: String, Codable, CaseIterable, Hashable, Sendable {
    case wechatPay = "wechat_pay"
    case alipay    = "alipay"
    case unionPay  = "union_pay"     // Cloud QuickPass / UnionPay QR / online
    case applePay  = "apple_pay"
    case jdPay     = "jd_pay"
    case meituanPay = "meituan_pay"
    case douyinPay = "douyin_pay"
    case pos       = "pos"           // Physical card swipe / chip / tap
    case online    = "online"        // Generic internet / e-commerce gateway
    case unknown   = "unknown"
}

public enum TransactionExtractionMethod: String, Codable, Sendable {
    case deterministicTemplate
    case onDeviceFoundationModel
    case manual
}

public struct TransactionEvent: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Canonical institution name from `IssuerRegistry.canonicalName(for:)` (e.g. "招商银行", "支付宝").
    public var issuerName: String
    public var issuerDomain: DealDomain
    /// Last 4 digits of the card/account if present in the alert (e.g. "8848").
    public var cardLast4: String?
    /// Resolved `UserCard.id` if matched against My Wallet.
    public var matchedCardID: UUID?
    /// Exact transaction time parsed from SMS body, falling back to `receivedAt`.
    public var transactionTime: Date
    /// Always non-negative magnitude; sign is determined by `direction`.
    public var amount: Double
    /// ISO-4217 uppercase currency code: "CNY", "USD", "HKD", "JPY", "EUR", etc.
    public var currency: String
    public var direction: TransactionDirection
    public var channel: PaymentChannel
    /// Cleaned merchant/counterparty name (e.g. "星巴克", "京东商城", "美团").
    public var merchantName: String?
    /// True when the SMS explicitly indicates a credit card vs debit card; nil if unknown.
    public var isCreditCard: Bool?
    public var sourceKind: TransactionSourceKind
    /// Stable upstream ID (e.g. `IncomingMessage.sourceMessageID` = `"messages:<guid>"`).
    public var sourceMessageID: String
    /// SHA-256 over normalized `(issuerName, cardLast4 ?? "", minuteBucket, amountCents, currency, direction)`
    /// to prevent duplicate counting when both bank SMS and payment-app SMS arrive for the same spend.
    public var dedupHash: String
    public var extractionMethod: TransactionExtractionMethod
    public var confidence: Double
    /// Redacted or full raw text kept strictly local; never synced to CloudKit.
    public var rawSnippet: String
    public var createdAt: Date
}
```

### 3.2 Audit Link to `ProgressEntry`

Extend the existing `ProgressEntry` in `Sources/DealRadarCore/Models/DealModels.swift` with optional backward-compatible audit metadata (all `decodeIfPresent` defaults):

```swift
public enum ProgressEntryOrigin: String, Codable, Hashable, Sendable {
    case manual
    case screenshotAI
    case completionNotice
    case autoTransaction
    case confirmedTransaction
    case transactionReversal
}

// Additive fields on existing `ProgressEntry`:
public var origin: ProgressEntryOrigin        // default: .manual
public var transactionEventID: UUID?          // links to TransactionEvent.id
public var transactionMatchID: UUID?          // links to TransactionCampaignMatch.id
public var isExcluded: Bool                   // default: false (soft undo / audit trail)
```

Keeping `isExcluded` on `ProgressEntry` preserves a transparent audit trail: when a user clicks **Undo / Exclude**, the entry remains visible (struck-through or collapsed under "Excluded") and `CampaignDetails.currentValue` is recomputed without it, preventing re-ingestion from silently adding it back.

### 3.3 Card & Membership Profile ("My Wallet")

Many users hold multiple cards under the same issuer (e.g., a CMB UnionPay Classic Debit `*1024`, a CMB Visa Signature `*8848`, and a CMB Amex Centurion `*3391`). Bank campaigns frequently restrict eligibility to a specific card network, tier, or credit-only product.

```swift
public enum CardKind: String, Codable, CaseIterable, Sendable {
    case credit
    case debit
    case prepaid
}

public enum CardNetwork: String, Codable, CaseIterable, Hashable, Sendable {
    case unionPay   = "中国银联"
    case visa       = "Visa"
    case mastercard = "万事达"
    case amex       = "美国运通"
    case jcb        = "JCB"
    case dual       = "双标卡"
    case other      = "其他"
}

public struct UserCard: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Canonical bank name via `IssuerRegistry` (e.g. "招商银行").
    public var issuerName: String
    /// Exactly 4 digits (e.g. "8848").
    public var cardLast4: String
    public var cardKind: CardKind
    public var network: CardNetwork
    /// Optional product/tier label (e.g. "经典白金卡", "百夫长白金", "AE白").
    public var productName: String
    /// User-friendly nickname shown in UI chips (e.g. "招行经典白 *8848").
    public var nickname: String
    public var isActive: Bool
    /// Optional billing cycle day (1...31) for future statement-cycle campaigns.
    public var statementDay: Int?
    public var createdAt: Date
    public var updatedAt: Date
}
```

**Wallet UX & Zero-Friction Onboarding:**
- **Auto-Discovery Suggestions:** Whenever `TransactionEvent` parses a new `(issuerName, cardLast4)` pair not yet in `user_cards`, DealRadar surfaces a non-intrusive suggestion banner in Settings / Wallet (*"Detected CMB card \*8848 from SMS — Add to My Wallet?"*) pre-filled with `issuerName`, `cardLast4`, and inferred `cardKind`.
- **Network Fan-Out Eligibility:** Because `UserCard` records `network` (e.g. `.amex` or `.visa`), a transaction on CMB `*3391` (`network: .amex`) can automatically qualify for *both* a `"招商银行"` bank campaign and an `"美国运通"` card-network campaign—even when the bank SMS itself never mentions "American Express".
- **Debit vs. Credit Filtering:** If a campaign targets credit card spend (`"信用卡消费满..."`), transactions linked to a `.debit` `UserCard` are automatically filtered out.

---

## 4. Hybrid Deterministic + On-Device LLM Extraction

Bank transaction SMS formats in China are highly templated and repeat thousands of times with fixed phrasing. Using deterministic parsers first keeps 90%+ of extractions instant (<0.5 ms), zero-battery, and 100% reproducible, while an on-device `FoundationModels` fallback handles long-tail banks, regional credit unions, and format changes.

### 4.1 Fast Transaction Candidate Gate

Before invoking any parser, `TransactionCandidateGate` evaluates `IncomingMessage`:

1. **Reject hard noise immediately:**
   - Contains OTP/verification markers (`验证码`, `动态密码`, `校验码`, `动态码`, `切勿告知他人`) **without** settled-spend verbs.
   - Contains non-spend financial notices (`账单已出`, `最低还款`, `还款成功`, `自动还款`, `授信额度`, `调额`, `分期申请`, `快递`, `取件码`).
2. **Require issuer grounding:**
   - Either `IssuerRegistry.matchSenderShortcode(sender)` matches a `.bank` / `.payment` / `.cardNetwork` issuer, **or** `IssuerRegistry.extractGroundingHints(...)` yields a bracket signature (`【...】`) resolving to a known financial issuer.
3. **Require transaction signal:**
   - Matches at least one monetary pattern (`(?:人民币|RMB|CNY|USD|美元|港币|HKD|日元|JPY|欧元|EUR|¥|\$)\s*\d[\d,]*(?:\.\d{1,2})?` or `\d[\d,]*(?:\.\d{1,2})?\s*元`) **and** at least one movement verb (`消费`, `支出`, `扣款`, `付款`, `支付`, `刷卡`, `交易`, `入账`, `退款`, `退货`, `冲正`, `撤销`, `撤消`).

### 4.2 Stage 1: Deterministic Template Parser Suite

Parsers implement a uniform protocol ordered by specificity (issuer-specific templates first, then a generic structured fallback):

```swift
public protocol TransactionTemplateParser: Sendable {
    var parserID: String { get }
    /// Canonical issuers this parser handles (empty = generic multi-bank parser).
    var supportedIssuers: Set<String> { get }
    func parse(
        input: TransactionRawInput,
        hints: MessageGroundingHints
    ) -> ParsedTransactionDraft?
}
```

#### Concrete Template Patterns for Major Issuers

| Issuer (Shortcode) | Representative SMS Pattern | Key Capture Groups |
|---|---|---|
| **招商银行** (`95555`) | `您账户8848于04月12日14:23在支付宝-星巴克消费人民币42.50元...` / `您尾号8848的招行信用卡04月12日消费USD 19.99...` | `cardLast4`, `MM/dd HH:mm`, `merchant/channel`, `direction`, `currency`, `amount` |
| **中国工商银行** (`95588`) | `您尾号5678卡4月12日14:23工商银行支出(财付通-美团)128.00元，余额...` / `...快捷支付支出...` | `cardLast4`, `date`, `direction` (`支出`/`退货`), `channel` (`财付通`→`.wechatPay`, `支付宝`→`.alipay`), `merchant`, `amount` |
| **中国建设银行** (`95533`) | `您尾号1234的龙卡信用卡04月12日14时23分消费人民币356.00元，商户：京东商城...` | `cardLast4`, `isCreditCard=true`, `date`, `direction`, `currency`, `amount`, `merchant` |
| **中国农业银行** (`95599`) | `【中国农业银行】您尾号4321信用卡于04月12日14:23在微信支付消费人民币88.80元...` | `cardLast4`, `isCreditCard`, `channel`, `direction`, `currency`, `amount` |
| **中国银行** (`95566`) | `您的中行信用卡尾号6789于04月12日消费人民币200.00元（银联在线）...` | `cardLast4`, `isCreditCard`, `currency`, `amount`, `channel` |
| **兴业银行** (`95561`) | `您尾号2468信用卡04月12日14:23消费人民币199.00元，商户名称：盒马鲜生...` | `cardLast4`, `isCreditCard`, `currency`, `amount`, `merchant` |
| **中信银行** (`95558`) | `【中信银行】您尾号1357信用卡04月12日消费RMB 66.00元，商户：麦当劳...` | `cardLast4`, `isCreditCard`, `currency`, `amount`, `merchant` |
| **浦发银行** (`95528`) | `【浦发银行】您尾号9012信用卡于2026年04月12日14:23发生消费人民币520.00元（支付宝）...` | `cardLast4`, `isCreditCard`, `currency`, `amount`, `channel` |
| **支付宝 / 微信支付 / 云闪付** (`95188` / `95516`) | `【支付宝】您于04月12日向星巴克付款42.50元（招商银行信用卡8848）` | `channel`, `merchant`, `amount`, `underlyingIssuer`, `cardLast4` |

#### Deterministic Field Normalization Rules

- **Channel Inference:** Map gateway strings deterministically:
  - `财付通` / `微信` / `WeChat` / `Tenpay` → `.wechatPay`
  - `支付宝` / `Alipay` / `蚂蚁` → `.alipay`
  - `云闪付` / `银联` / `UnionPay` / `网联` → `.unionPay`
  - `Apple Pay` / `苹果支付` / `手机Pay` → `.applePay`
  - `京东支付` / `网银在线` → `.jdPay`
  - `美团` / `钱袋宝` → `.meituanPay`
  - `抖音` / `合众易宝` → `.douyinPay`
  - `POS` / `刷卡` / `实体商户` → `.pos`
- **Currency Normalization:** `人民币` / `RMB` / `¥` / `元` → `"CNY"`; `美元` / `USD` / `$` → `"USD"`; `港币` / `港元` / `HKD` → `"HKD"`; `日元` / `JPY` → `"JPY"`; `欧元` / `EUR` → `"EUR"`.
- **Direction Normalization:**
  - `退款` / `退货` / `退回` / `退单` → `.refund`
  - `冲正` / `撤销` / `撤消` / `取消交易` → `.reversal`
  - `消费` / `支出` / `扣款` / `付款` / `支付` / `刷卡` → `.debit`
- **Timestamp Year Resolution:** Bank SMS often omits the year (`04月12日14:23`). Resolve the year relative to `input.receivedAt` (handle Dec 31 / Jan 1 boundary by picking the year minimizing `|parsedDate - receivedAt|`).

### 4.3 Stage 2: On-Device `FoundationModels` Fallback

If no deterministic template produces a valid `(issuerName, amount, direction)` with `confidence >= 0.90`, and Apple on-device AI is available (`SystemLanguageModel.default.availability == .available`), invoke a strictly local `LanguageModelSession` using `@Generable`:

```swift
@Generable
private struct AFMTransactionExtraction {
    @Guide(description: "True only if this message reports a completed card/payment spend, refund, or reversal. False for OTPs, bills, repayments, ads, or balance transfers.")
    var isTransaction: Bool

    @Guide(description: "Canonical bank or payment platform name (e.g. 招商银行, 支付宝). Empty if not a transaction.")
    var issuerName: String

    @Guide(description: "Last 4 digits of card/account if present; empty string if absent.")
    var cardLast4: String

    @Guide(description: "Transaction amount as a positive number; -1 if missing.")
    var amount: Double

    @Guide(description: "ISO-4217 currency code: CNY, USD, HKD, JPY, EUR, etc.")
    var currency: String

    @Guide(description: "One of: debit, refund, reversal.")
    var direction: String

    @Guide(description: "One of: wechat_pay, alipay, union_pay, apple_pay, jd_pay, meituan_pay, douyin_pay, pos, online, unknown.")
    var channel: String

    @Guide(description: "Merchant or counterparty name if present; empty otherwise.")
    var merchantName: String
}
```

**Hard Fallback Guardrails:**
- **Never falls back to `cloudAPI` or `applePCC`:** Even if `AppSettings.aiEngineMode == .cloudAPI`, Stage 2 **only** runs on `SystemLanguageModel.default` (on-device). If on-device `FoundationModels` is unavailable, unrecognized formats are silently skipped (or queued for optional local-only template feedback) rather than sent to any remote API.
- **Post-extraction validation:** Verify that the extracted `amount` substring actually appears in `rawText` (formatted with or without commas) and `cardLast4` (if non-empty) is a 4-digit substring present in `rawText`. Any hallucinated number lowers confidence to `0.0` and rejects the extraction.
- **Confidence cap:** On-device LLM extractions are capped at `confidence <= 0.82` so they route to **Pending Confirm** by default when the user enables strict auto-apply thresholds.

---

## 5. Campaign Matching & Qualification Engine

### 5.1 Structured Campaign Qualification Rules (`CampaignAutoMatchRules`)

Add an optional `autoMatchRules: CampaignAutoMatchRules?` field to `CampaignDetails` (backward-compatible via `decodeIfPresent`). Rules are pre-populated conservatively during Offer extraction (or left nil) and can always be edited per campaign by the user.

```swift
public struct CampaignAutoMatchRules: Codable, Hashable, Sendable {
    /// Master switch for automatic transaction matching on this campaign.
    public var enabled: Bool = true
    /// Optional whitelist of `UserCard.id` or raw 4-digit suffixes (empty = any card of the issuer).
    public var allowedCardLast4: Set<String> = []
    /// Optional card kind filter (e.g. credit-only campaigns).
    public var requiredCardKind: CardKind? = nil
    /// Optional card network filter (e.g. Visa / Amex / UnionPay).
    public var requiredNetworks: Set<CardNetwork> = []
    /// Optional payment channel whitelist (empty = any channel).
    public var allowedChannels: Set<PaymentChannel> = []
    /// Optional currency whitelist (nil/empty = inferred from `progressUnit`: .cny -> ["CNY"], .usd -> ["USD"], .count -> any).
    public var allowedCurrencies: Set<String> = []
    /// Minimum single transaction amount (e.g. "单笔满50元计1笔" -> 50.0).
    public var minSingleTransactionAmount: Double? = nil
    /// Maximum qualifying amount per single transaction (optional cap).
    public var maxSingleTransactionAmount: Double? = nil
    /// Optional merchant include/exclude keyword filters.
    public var excludedMerchantKeywords: [String] = []
    /// Optional daily count cap (e.g. "每日限计1笔").
    public var maxQualifyingCountPerDay: Int? = nil
}
```

### 5.2 Qualification & Matching Pipeline

Given a persisted `TransactionEvent` (and its resolved `UserCard?`), `CampaignMatcher.evaluate(event:card:against:)` iterates over all active campaigns (`deal.isActiveCampaign && deal.campaign?.stage == .inProgress`):

1. **Issuer / Domain Alignment (enabling Multi-Campaign Fan-Out):**
   A transaction matches a campaign's issuer if **any** of the following holds:
   - **Bank Match:** `deal.domain == .bank` and `IssuerRegistry.canonicalName(for: deal.issuerName) == event.issuerName`.
   - **Payment Platform Match:** `deal.domain == .payment` and `event.channel` maps to `deal.issuerName` (e.g., `event.channel == .wechatPay` matches `"微信支付"`, `.alipay` matches `"支付宝"`, `.unionPay` matches `"云闪付"`, `.applePay` matches `"Apple Pay"`).
   - **Card Network Match:** `deal.domain == .cardNetwork` and `card?.network.rawValue == IssuerRegistry.canonicalName(for: deal.issuerName)` (e.g., a CMB Amex `*3391` spend matches an `"美国运通"` campaign).
2. **Active Period Window Check:**
   - Reject if `deal.startTime != nil && event.transactionTime < deal.startTime!`.
   - Reject if `deal.expireTime != nil && event.transactionTime > deal.expireTime!`.
   - Compute `eventPeriodKey = campaign.recurrence.currentPeriodKey(date: event.transactionTime)`.
   - Only apply to the campaign's current active cycle (`eventPeriodKey == campaign.periodKey`). Historical transactions from prior cycles are ignored (or recorded as `outOfPeriod` audit rows, never mutating the current cycle).
3. **Rule Predicate Evaluation:**
   - `rules.enabled == true` (skip if user disabled auto-matching for this campaign).
   - **Card filter:** If `!rules.allowedCardLast4.isEmpty`, require `event.cardLast4 != nil && rules.allowedCardLast4.contains(event.cardLast4!)`.
   - **Card kind filter:** If `let reqKind = rules.requiredCardKind`, reject if `card?.cardKind != nil && card!.cardKind != reqKind` (or if `event.isCreditCard == false && reqKind == .credit`).
   - **Channel filter:** If `!rules.allowedChannels.isEmpty`, require `rules.allowedChannels.contains(event.channel)`.
   - **Currency filter:**
     - If `campaign.progressUnit == .cny`, require `event.currency == "CNY"` (unless `rules.allowedCurrencies` explicitly overrides).
     - If `campaign.progressUnit == .usd`, require `event.currency == "USD"`.
     - If `campaign.progressUnit == .points` or `.checklist`, do **not** auto-apply numeric deltas by default (route to Pending Confirm or skip, because point earning ratios vary by MCC).
   - **Single-transaction threshold:** If `let minAmt = rules.minSingleTransactionAmount`, require `event.amount >= minAmt`.
   - **Daily cap:** If `let maxPerDay = rules.maxQualifyingCountPerDay`, count existing non-excluded `transaction_matches` for `(deal.id, sameCalendarDay)` and reject if `count >= maxPerDay`.
   - **Merchant exclusion:** Reject if `event.merchantName` contains any keyword in `rules.excludedMerchantKeywords`.

### 5.3 Multi-Campaign Fan-Out Example

A single SMS from `95555`:
> `您账户8848于04月12日14:23在微信支付-星巴克消费人民币68.00元`
> (Wallet resolves `*8848` → CMB Visa Signature, `cardKind: .credit`, `network: .visa`)

`CampaignMatcher` fans this single `TransactionEvent` out to **all** qualifying campaigns independently:
1. **招商银行 "4月消费满5000返50"** (`progressUnit: .cny`) → `+¥68.00`
2. **微信支付 "周周笔笔返：每周满5笔（单笔≥¥20）"** (`progressUnit: .count`, `allowedChannels: [.wechatPay]`, `minSingleTransactionAmount: 20`) → `+1 笔`
3. **Visa "境外/指定卡消费达标礼"** (`domain: .cardNetwork`, `allowedCurrencies: ["USD"]`) → **Rejected** (currency is `CNY`, not `USD`).

### 5.4 Delta Computation, Refunds/Reversals & Stage Transitions

For each matched campaign:

```swift
let rawMagnitude: Double = switch campaign.progressUnit {
case .cny, .usd:
    min(event.amount, rules.maxSingleTransactionAmount ?? event.amount)
case .count:
    1.0
case .points, .checklist:
    0.0 // Not auto-incremented numerically
}

let signedDelta: Double = switch event.direction {
case .debit:
    rawMagnitude
case .refund, .reversal:
    -rawMagnitude
}
```

**Refund & Reversal Semantics:**
- A `.refund` or `.reversal` produces a **negative delta** (`-amount` for `.cny`/`.usd`, `-1` for `.count`).
- **Floor at zero:** `newValue = max(0, currentValue + signedDelta)`.
- **Refund-without-prior-debit guard:** Before applying a refund/reversal to a campaign, check whether that campaign has at least one prior applied `.debit` match in the same `periodKey` (or `currentValue > 0`). If not, store the refund match as `pending` rather than silently decrementing unrelated progress.
- **Stage rollback protection:** If a campaign reached `.awaitingPayout` solely via auto-progress and a subsequent refund drops `currentValue < effectiveTarget`, transition `stage` back to `.inProgress` and record a `ProgressEntry` with `origin: .transactionReversal`. If `stage == .completed` (reward already claimed), do **not** roll back automatically—surface a Pending Confirm notice instead.
- **Auto-advance on target reached:** When `currentValue >= effectiveTarget` (and `effectiveTarget > 0`), advance `stage` from `.inProgress` to `.awaitingPayout` and optionally post a local notification (*"CMB April Spend Campaign reached ¥5,000 / ¥5,000!"*).

### 5.5 Idempotency & Cross-Source Deduplication

1. **Message-level idempotency:** `transaction_events.source_message_id` has a `UNIQUE` index. Re-reading the same `chat.db` row never creates a second `TransactionEvent`.
2. **Cross-alert deduplication (`dedupHash`):** When a user pays via Alipay linked to CMB `*8848`, *both* `95188` (Alipay) and `95555` (CMB) may send SMS alerts within 60 seconds.
   - `dedupHash = SHA256("\(canonicalBankIssuer)|\(cardLast4 ?? "")|\(minuteBucket)|\(Int(round(amount * 100)))|\(currency)|\(direction.rawValue)")`
   - If an incoming event shares `(cardLast4, amount, currency, direction)` with an existing event within `±120 seconds`, merge them into the existing `TransactionEvent` (enriching missing `channel` or `merchantName`) rather than creating a second event.
3. **Campaign-match idempotency:** `transaction_matches` enforces `UNIQUE(transaction_id, deal_id, period_key)`. A transaction can never be applied twice to the same campaign cycle, even across rescans, app restarts, or undo/redo toggles.

---

## 6. Storage & SQLite Schema (v6 Migration)

Additive migration in `DatabaseService.swift` (`currentSchemaVersion` 5 → 6), preserving all existing tables and data:

```sql
-- 1. Local My Wallet cards
CREATE TABLE IF NOT EXISTS user_cards (
    id TEXT PRIMARY KEY,
    issuer_name TEXT NOT NULL,
    card_last4 TEXT NOT NULL,
    card_kind TEXT NOT NULL,
    network TEXT NOT NULL,
    product_name TEXT NOT NULL DEFAULT '',
    nickname TEXT NOT NULL DEFAULT '',
    is_active INTEGER NOT NULL DEFAULT 1,
    statement_day INTEGER,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    UNIQUE(issuer_name, card_last4)
);

-- 2. Strictly local parsed transaction events (NEVER synced to CloudKit)
CREATE TABLE IF NOT EXISTS transaction_events (
    id TEXT PRIMARY KEY,
    issuer_name TEXT NOT NULL,
    issuer_domain TEXT NOT NULL,
    card_last4 TEXT,
    matched_card_id TEXT,
    transaction_time REAL NOT NULL,
    amount REAL NOT NULL,
    currency TEXT NOT NULL,
    direction TEXT NOT NULL,
    channel TEXT NOT NULL,
    merchant_name TEXT,
    is_credit_card INTEGER,
    source_kind TEXT NOT NULL,
    source_message_id TEXT NOT NULL UNIQUE,
    dedup_hash TEXT NOT NULL,
    extraction_method TEXT NOT NULL,
    confidence REAL NOT NULL,
    raw_snippet TEXT NOT NULL,
    created_at REAL NOT NULL,
    FOREIGN KEY (matched_card_id) REFERENCES user_cards(id) ON DELETE SET NULL
);
CREATE INDEX IF NOT EXISTS idx_txn_events_dedup ON transaction_events(dedup_hash);
CREATE INDEX IF NOT EXISTS idx_txn_events_issuer_time ON transaction_events(issuer_name, transaction_time DESC);

-- 3. Join & audit table between transactions and campaigns
CREATE TABLE IF NOT EXISTS transaction_matches (
    id TEXT PRIMARY KEY,
    transaction_id TEXT NOT NULL,
    deal_id TEXT NOT NULL,
    period_key TEXT NOT NULL,
    signed_delta REAL NOT NULL,
    state TEXT NOT NULL,          -- 'pending' | 'applied' | 'excluded'
    progress_entry_id TEXT,
    match_reason TEXT NOT NULL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    UNIQUE(transaction_id, deal_id, period_key),
    FOREIGN KEY (transaction_id) REFERENCES transaction_events(id) ON DELETE CASCADE,
    FOREIGN KEY (deal_id) REFERENCES deals(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_txn_matches_deal_state ON transaction_matches(deal_id, state);
```

---

## 7. UX & Trust Safeguards

Financial progress tracking fails if users distrust the numbers. The UX is designed around transparency, reversibility, and progressive automation:

### 7.1 Auto-Progress Modes (`AppSettings`)

Add two settings to `AppSettings`:

```swift
public enum TransactionAutoProgressMode: String, Codable, CaseIterable, Sendable {
    case off              // Transaction pipeline disabled
    case pendingConfirm   // Default: match transactions, queue for 1-click confirmation
    case autoApply        // Automatically apply high-confidence deterministic matches (>= 0.90)
}
```

- **Default = `.pendingConfirm`:** New users see matched transactions in a compact **"Pending Progress (N)"** pill on each Campaign card (and in the Active Campaigns header) with one-click **Confirm** / **Exclude** actions. Once they trust the accuracy, they can flip to `.autoApply`.
- **Confidence gating in `.autoApply`:** Even in `.autoApply` mode, any match with `event.confidence < 0.90` (including Stage 2 on-device LLM fallback extractions) or ambiguous card ownership (multiple cards under the same bank when `cardLast4 == nil`) automatically downgrades to `.pendingConfirm`.

### 7.2 One-Click Undo / Exclude on Any `ProgressEntry`

Every transaction-backed `ProgressEntry` in `CampaignDetails.progressHistory` displays:
- Source badge (`自动匹配 · 招行 *8848 · 微信支付`), merchant snippet, timestamp, and signed delta (`+¥68.00` or `-¥68.00`).
- **One-click "Exclude / Undo" button:** Marks `transaction_matches.state = 'excluded'`, sets `ProgressEntry.isExcluded = true`, and recalculates `CampaignDetails.currentValue` immediately.
- **Re-include option:** Excluded entries remain inspectable in the campaign's history drawer so users can undo an accidental exclusion.

### 7.3 Per-Campaign Rule Overrides

Inside the Campaign Detail sheet, an expandable **"Auto-Progress Rules"** section lets users override any qualification predicate in one tap:
- Toggle auto-matching on/off for this campaign.
- Pick specific cards from **My Wallet** (e.g., *"Only count CMB Classic Platinum \*8848"*).
- Set **Min single transaction** (e.g., *"Min ¥50 per txn"*), **Payment channels** (WeChat / Alipay / Apple Pay / UnionPay), and **Daily count cap**.
- **"Re-evaluate recent transactions" button:** After editing rules, re-runs `CampaignMatcher` against already-parsed local `transaction_events` in the current `periodKey` without re-reading `chat.db` or invoking any AI.

---

## 8. Privacy & Security Boundary

Transaction SMS messages are significantly more sensitive than promotional deal SMS (they contain spending habits, merchants, card last-4 digits, and account balances). This design enforces **four non-negotiable privacy invariants**:

1. **Zero Cloud AI egress by default:** `TransactionIngestionActor` is structurally isolated from `CloudAPIProvider`. Even when `AppSettings.aiEngineMode == .cloudAPI` (or `.applePCC`) for Deal extraction, transaction extraction uses **only** local regex templates + on-device `SystemLanguageModel.default`. No raw transaction SMS text is ever transmitted over the network.
2. **No CloudKit sync of raw transaction alerts:** When `AppSettings.cloudKitSyncEnabled == true`, only `DealItem` (including aggregated `CampaignDetails.currentValue` and sanitized `ProgressEntry` summaries like `"Auto-matched +¥68.00"` without full SMS text or account balance) syncs to iCloud. The `transaction_events` table and `raw_snippet` column are **strictly local-only** and excluded from `CloudKitSyncCoordinator`.
3. **Balance scrubbing at ingestion:** Before persisting `TransactionEvent.rawSnippet`, a deterministic scrubber strips trailing account balance clauses (`余额[\d,\.]+元`, `可用额度[\d,\.]+元`) so DealRadar never stores bank balances on disk.
4. **Local retention & instant purge:** Users can configure a local retention window for `transaction_events` (default: 90 days) and a one-click **"Clear Local Transaction History"** button in Settings that purges `transaction_events` without deleting confirmed `CampaignCycleRecord` earnings.

---

## 9. Phased Rollout Plan

1. **Phase 1 — Core Models, Schema v6 & Deterministic Parsers (`DealRadarCore`)**
   - Add `TransactionEvent`, `UserCard`, `CampaignAutoMatchRules`, `TransactionCampaignMatch`, and additive `ProgressEntry` fields.
   - Implement `TransactionCandidateGate` and deterministic template parsers for the top 8 Chinese banks (CMB, ICBC, CCB, ABC, BOC, CIB, CITIC, SPDB) + Alipay/WeChat/UnionPay, backed by a comprehensive unit test suite of real-world anonymized SMS fixtures.
2. **Phase 2 — Matching Engine, Idempotency & On-Device Fallback (`DealRadarCore`)**
   - Implement `CampaignMatcher` (multi-campaign fan-out, period windowing, refund/reversal negative deltas, daily caps, cross-alert `dedupHash`).
   - Add Stage 2 `AFMTransactionExtraction` using on-device `FoundationModels` with numeric grounding validation.
3. **Phase 3 — macOS Integration & Trust UI (`DealRadar`)**
   - Wire `MessageRouter` into `MessagesReaderService` live monitoring and add a bounded historical backfill (e.g., current month's transactions).
   - Ship **My Wallet** settings view, **Pending Progress** confirmation banner, one-click Undo/Exclude in `ProgressEntry` history, and per-campaign rule override editor.
4. **Phase 4 — Additional Local Sources (`DealRadarIOS` / macOS)**
   - Expose an App Intent / Apple Shortcuts action (`RecordTransactionIntent`) so iPhone Apple Pay tap automations can feed `TransactionRawInput(.shortcuts)` directly into the same matching engine.
