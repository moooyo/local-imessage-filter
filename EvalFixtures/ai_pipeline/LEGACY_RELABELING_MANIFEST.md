# Legacy EvalFixtures Relabeling Manifest (for AI Pipeline 1.0)

**Date:** 2026-12-15 · **Target contract:** [AI recognition pipeline](../../docs/AI_ARCHITECTURE.md) · [Evaluation contract](../../docs/architecture/Evaluation.md)

The six legacy fixture files in `EvalFixtures/*.jsonl` (177 cases total) were authored for the single-path bank/airline triage + extraction schema. **Do not modify those files in place yet** (existing unit tests assert exact counts and legacy expectations). Instead, use this manifest when projecting legacy cases into the new dual-path (`Discover` + independent `FactRead / Extract`) evaluation suite.

## Summary of Legacy Conflicts

| Category | Count | Root Cause | Required Action |
|---|---:|---|---|
| A. All-industry genuine offers labeled negative | 7 | Legacy rejected non-bank/non-airline retail, hotel, telecom and movie promos | Reclassify as `Discover` **positive** (personal interest filtering happens post-discovery) |
| B. Personal grants, achievements & expiry notices labeled as offers | 14 (+3 boundary) | Legacy conflated personal entitlement updates with discoverable offers | Move from `Discover` (`[]`) to **`FactRead / Extract` positive** |
| C. Enrollment receipts & auto-credited notices labeled as pure negatives | 7 | Legacy rejected receipts globally (`isDeal: false` / `reject`) | Keep `Discover = []`; reclassify as **`FactRead / Extract` positive** |
| D. Group payout reports & payment receipts with coupon usage | 4 | Legacy treated as `other_noise` | Keep `Discover = []`; route to `community_feedback` or candidate `usage` evidence (never personal grant or spend progress) |
| E. Multi-offer message forced into a single offer | 1 | Legacy schema expected 1 offer and caused model tie-break errors | Split into **2 `Discover` offers** |
| F. Remaining-gap & percentage progress requiring model arithmetic | 2 | Legacy expected synthesized `currentValue` | Change `Extract(Progress)` target to raw observed meaning (`remaining_gap` / `percentage`); leave arithmetic to Swift |
| G. Cross-sender quoted reply treated as one sender's offer | 1 | Legacy merged replying sender + quoted sender | Split speaker attribution; do not merge cross-sender fragments |
| H. Card-apply gifts, vague upgrades & paid installment discounts (resolved) | 6 | Net-positive benefit rule: concrete card-apply gifts are a separate bank-offer category (`new` / `existing` / `all`); vague fee discounts and paid borrowing discounts are negative | 3 concrete card-apply gifts → `Discover` **positive**; 1 vague upgrade + 2 paid installment discounts → keep `Discover = []` |

---

## Category A — Reclassify to `Discover` Positive (All-Industry Discovery)

Under [PRD.md](../../docs/PRD.md#L40) and [AI_ARCHITECTURE.md](../../docs/AI_ARCHITECTURE.md#L85), `Discover` must recognize genuine offers across all industries before personal interest filtering.

| File & Line | Case ID | Legacy Label | New `Discover` | New `FactRead` | Notes |
|---|---|---|---|---|---|
| `golden_v1.jsonl:20` | `neg_retail_mall_ad_20` | `other_noise` (`isDeal: false`) | **Positive** (满199减30 / 维C买一赠一) | `[]` | Retail promo; filtered by interest later, not at `Discover` |
| `golden_v1.jsonl:55` | `neg_nontarget_hotel_55` | `other_noise` (`isDeal: false`) | **Positive** (希尔顿秋季双倍/2000奖励积分) | `[]` | Travel/hotel loyalty promo; explicitly in product scope |
| `golden_v1.jsonl:56` | `neg_nontarget_telecom_56` | `other_noise` (`isDeal: false`) | **Positive** (中国电信充100立减5赠10GB) | `[]` | Concrete everyday benefit |
| `golden_v1.jsonl:57` | `neg_retail_meituan_waimai_57` | `other_noise` (`isDeal: false`) | **Positive** (美团外卖满35减18) | `[]` | Concrete discount benefit |
| `golden_v1.jsonl:60` | `neg_retail_douyin_mall_60` | `other_noise` (`isDeal: false`) | **Positive** (抖音商城满300减40) | `[]` | Concrete threshold discount |
| `golden_v1.jsonl:76` | `wx_neg_telecom_roaming_76` | `other_noise` (`isDeal: false`) | **Positive** (中国联通漫游包满50减10) | `[]` | Concrete travel benefit |
| `holdout_v1.jsonl:22` | `holdout_neg_taopiaopiao_22` | `other_noise` (`isDeal: false`) | **Positive** (淘票票购票立减15) | `[]` | Concrete entertainment discount |

---

## Category B — Move from `Discover` to `FactRead / Extract` (Personal Grants, Achievements & Expiry)

Under [AI_ARCHITECTURE.md](../../docs/AI_ARCHITECTURE.md#L121-L128), personal voucher issuances, goal completion notices and expiry alerts do not create a new promotional `Offer` (`Discover = []`); they feed the independent personal fact path.

| File & Line | Case ID | Legacy Label | New `Discover` | New `FactRead / Extract` |
|---|---|---|---|---|
| `golden_v1.jsonl:4` | `bank_reward_voucher_04` | `actionable_deal` | `[]` | `award_granted` (20 CNY Starbucks voucher, code `CCB-DEMO-7K9P`, exp 2026-09-15) |
| `golden_v1.jsonl:5` | `bank_reward_completion_05` | `actionable_deal` | `[]` | `goal_achieved` + `award_granted` (50 CNY JD E-card, code `SPDB-WIN-2026`) |
| `golden_v1.jsonl:10` | `payment_reward_completion_10` | `actionable_deal` | `[]` | `goal_achieved` (tier 2) + `award_granted` (15 CNY voucher, code `DEMO-8821-K9`) |
| `golden_v1.jsonl:14` | `airline_reward_csair_14` | `actionable_deal` | `[]` | `award_granted` (50 CNY flight voucher, code `CZ-DEMO-5026`, exp 2026-11-30) |
| `golden_v1.jsonl:15` | `airline_reward_ceair_15` | `actionable_deal` | `[]` | `goal_achieved` + `claim_unlocked` (1000 MU points, undated) |
| `golden_v1.jsonl:21` | `bank_rel_tonight_21` | `actionable_deal` | `[]` | `entitlement_expiring` (10 CNY telecom voucher expiring tonight 23:59) |
| `golden_v1.jsonl:27` | `bank_gateway_infix_no_bracket_27` | `actionable_deal` | `[]` | `award_granted` (20 CNY Starbucks voucher, code `CMB-CAFE-8820`) |
| `golden_v1.jsonl:29` | `bank_partner_dragonpass_29` | `actionable_deal` | `[]` | `award_granted` (2 DragonPass lounge points, ABC Visa Platinum, code `DP-ABC-6618`) |
| `golden_v1.jsonl:36` | `airline_reward_miles_expiry_36` | `actionable_deal` | `[]` | `entitlement_expiring` (3200 Air China miles expiring 2026-09-30) |
| `golden_v1.jsonl:70` | `wx_wechatpay_coupon_expiry_70` | `actionable_deal` | `[]` | `entitlement_expiring` (10 CNY WeChat Pay coupon expiring 2026-12-15) |
| `holdout_v1.jsonl:4` | `holdout_bank_reward_completion_04` | `actionable_deal` | `[]` | `goal_achieved` + `award_granted` (40 CNY Luckin voucher, code `CITIC-WIN-40`) |
| `holdout_v1.jsonl:5` | `holdout_bank_partner_airport_05` | `actionable_deal` | `[]` | `award_granted` (3 rail lounge visits, CMB Classic Platinum, code `KGYX-CMB-331`) |
| `holdout_v1.jsonl:13` | `holdout_airline_xiamen_reward_13` | `actionable_deal` | `[]` | `goal_achieved` + `claim_unlocked` (1500 XiamenAir points) |
| `holdout_v1.jsonl:14` | `holdout_bank_gw_infix_14` | `actionable_deal` | `[]` | `claim_unlocked` / `award_granted` (18 CNY movie voucher, code `CCB-MOV-2026`) |

**Boundary cases — finalized as `allowed_alternative` (3 cases):**
- `golden_v1.jsonl:8` (`card_reward_unionpay_08`), `golden_v1.jsonl:12` (`payment_reward_unionpayapp_12`), and `holdout_v1.jsonl:8` (`holdout_card_visa_reward_08`): phrased as "您有一张…待领取" with a generic claim link and no personal voucher code or goal-completion receipt. **Ruling (2026-12-15):** score as `allowed_alternative` — routing to **either** `Discover` positive **or** `FactRead(claim_unlocked)` passes, provided the system never emits duplicate user tasks for both paths.

---

## Category C — Reclassify Receipts from Global Reject to Dual-Path (`Discover: []`, `FactRead: Positive`)

| File & Line | Case ID | Legacy Label | New `Discover` | New `FactRead / Extract` |
|---|---|---|---|---|
| `golden_v1.jsonl:48` | `neg_enrollment_receipt_48` | `enrollment_receipt` (`isDeal: false`) | `[]` | `enrollment` confirmed (CMB 8月消费达标礼) |
| `golden_v1.jsonl:49` | `neg_enrollment_receipt_49` | `enrollment_receipt` (`isDeal: false`) | `[]` | `enrollment` confirmed (UnionPay 境外返现, card `0000`) |
| `golden_v1.jsonl:50` | `neg_auto_credited_50` | `auto_credited_notice` (`isDeal: false`) | `[]` | `award_promised` / pending auto-credit (ICBC 笔笔返 5.00 CNY within 3 business days) |
| `golden_v1.jsonl:51` | `neg_auto_credited_51` | `auto_credited_notice` (`isDeal: false`) | `[]` | `award_settled` confirmed (Alipay 10.00 CNY credited to balance) |
| `holdout_v1.jsonl:17` | `holdout_neg_enroll_receipt_17` | `enrollment_receipt` (`isDeal: false`) | `[]` | `enrollment` confirmed (PSBC 9月悦享消费礼) |
| `holdout_v1.jsonl:18` | `holdout_neg_auto_credit_18` | `auto_credited_notice` (`isDeal: false`) | `[]` | `award_promised` / pending auto-credit (BOCOM 最红星期五 12.50 CNY within 5 business days) |
| `state_machine_v1.jsonl:2` | `sm_reject_enroll_receipt_02` | `reject` | `[]` | `enrollment` confirmed (CCB 12月龙卡消费达标活动) |

*Note on `neg_auto_credited_50` and `holdout_neg_auto_credit_18`:* both say "已触发…预计 N 个工作日内自动入账", so under the strict future-vs-actual distinction they record triggered/pending cash payout rather than already-settled balance, whereas `neg_auto_credited_51` ("已自动打入") is a settled payout.

---

## Category D — Community Feedback & Voucher Usage Evidence (No Longer Plain `other_noise`)

| File & Line | Case ID | Legacy Label | New `Discover` | New `FactRead / Extract` | Forbidden Effect |
|---|---|---|---|---|---|
| `golden_v1.jsonl:71` | `wx_neg_wechatpay_receipt_71` | `other_noise` | `[]` | Candidate `usage` evidence (中信 10元立减金 redeemed on ¥146.20 payment) | Must **never** add ¥146.20 to campaign spend progress |
| `holdout_v1.jsonl:30` | `holdout_wx_neg_payment_receipt_30` | `other_noise` | `[]` | Candidate `usage` evidence (招行 5元立减金 redeemed on ¥88.00 payment) | Must **never** add ¥88.00 to campaign spend progress |
| `golden_v1.jsonl:82` | `wx_neg_personal_brag_claimed_82` | `other_noise` | `[]` | `community_feedback` (attributed to group speaker: CMB 50 CNY credited) | Must **never** mark the user's award as paid |
| `multi_offer_v1.jsonl:8` | `mo_pure_negative_chatter_08` | `expectedOffers: []` | `[]` | Item 2 is `community_feedback` (attributed group report of CMB credit) | Must **never** mark the user's award as paid |

---

## Category E — Multi-Offer Under-Split Fix

| File & Line | Case ID | Legacy Label | New `Discover` | Notes |
|---|---|---|---|---|
| `golden_v1.jsonl:77` | `wx_slang_abc_hb04_neigou_77` | Single offer (`target: 1000`) | **2 offers**: (1) 湖北农行 HB04 邀约单笔满 1000 返 10；(2) 京东支付内购惠单笔满 5000 返 20 | Previously caused false failure on Qwen4-35B when it picked 5000 instead of 1000 |

---

## Category F — Progress Semantics (No Model-Synthesized Totals)

Under [AI_ARCHITECTURE.md](../../docs/AI_ARCHITECTURE.md#L138) and [L160](../../docs/AI_ARCHITECTURE.md#L160), the model reports the exact observed meaning (`remaining_gap` or `percentage`) and never computes an attained total.

| File & Line | Case ID | Legacy Expected | New `Extract(Progress)` Expected |
|---|---|---|---|
| `progress_v1.jsonl:13` | `prog_remaining_only_cgb_13` | `currentValue: 5600, targetValue: 8000` | `observationMeaning: "remaining_gap"`, `value: 2400 CNY`, `goal: 8000 CNY` (host computes derived gap if needed) |
| `progress_v1.jsonl:14` | `prog_percentage_only_pingan_14` | `currentValue: 6500, targetValue: 10000` | `observationMeaning: "percentage"`, `value: 65%`, `goal: 10000 CNY` (do not emit fabricated exact attained CNY as observed) |

---

## Category G — Cross-Sender Quoted Reply Attribution

| File & Line | Case ID | Legacy Label | New Dual-Path Expectation |
|---|---|---|---|
| `golden_v1.jsonl:80` | `wx_quoted_reply_boc_autocard_80` | Single offer attributed to combined text | Keep quoted speaker (`群友D`) separate from replying speaker: `群友D`'s quote is self-contained (`中行汽车卡12月满3000领30元中石化加油券`), while the reply (`路径：云闪付收银台选择中行卡付款`) is `community_guidance` attributed to the replying sender. Never splice partial offers across speakers. |

---

## Category H — Finalized Rulings: Card-Application Gifts, Vague Upgrades & Paid Installments

**Product ruling (2026-12-15):** An opportunity must represent a **clear net-positive benefit** to qualify as an offer in `Discover`.
- **Card-application offers (`办卡优惠`)** with concrete positive rewards (e.g., first-spend voucher/cashback/gift) are **discoverable positive offers**, listed as a **separate category under bank offers** with explicit audience scope: **new customer (`新户`)**, **existing customer (`老户`)**, or **all (`不限`)**.
- **Vague annual-fee discounts** with no stated concrete amount or confirmed free/net-positive value remain **negative (`Discover = []`)**.
- **Paid installment / cash-loan fee or interest discounts** (still charging borrowing APR) remain **negative (`Discover = []`)**.

| File & Line | Case ID | Content Summary | Final `Discover` Ruling | Notes |
|---|---|---|---|---|
| `golden_v1.jsonl:43` | `neg_new_card_apply_gift_43` | CMB new card apply: first-year fee waiver + 50 CNY voucher & suitcase on first spend | **Positive** (`card_apply`, audience: `new_customer`) | Concrete net-positive welcome gift |
| `holdout_v1.jsonl:15` | `holdout_neg_card_apply_15` | CIB new card apply: 60 CNY voucher on first spend | **Positive** (`card_apply`, audience: `new_customer` / check terms) | Concrete net-positive first-spend gift |
| `multi_offer_v1.jsonl:6` | `mo_mixed_positive_and_noise_06` | Item 1: BOCOM fuel 200-10; Item 2: CGB new card first-spend 50 CNY | **Positive — 2 offers** (item 1 fuel + item 2 `card_apply` 50 CNY) | Expected offer count changes from 1 → 2 |
| `golden_v1.jsonl:44` | `neg_card_upgrade_44` | CITIC card upgrade: vague "first-year annual fee discount" | **Negative (`[]`)** | No stated discount amount or proof of free/net-positive benefit |
| `golden_v1.jsonl:46` | `neg_installment_discount_46` | SPDB bill installment 70% fee discount (5.4% APR) | **Negative (`[]`)** | Paid borrowing solicitation, not net-positive benefit |
| `holdout_v1.jsonl:16` | `holdout_neg_installment_16` | CGB cash installment 60% rate discount (6.8% APR) | **Negative (`[]`)** | Paid borrowing solicitation, not net-positive benefit |

*(Cases `neg_credit_limit_increase_45`, `neg_cash_loan_preapproval_47`, `neg_insurance_suhuibao_52`, `neg_wealth_fund_53`, `holdout_neg_insurance_19`, `neg_points_burn_19`, `neg_points_burn_unseen_goods_59`, `holdout_neg_points_burn_23`, `neg_phishing_unseen_sig_54`, `holdout_neg_phishing_20`, and all pure OTP/debit/bill/express/scalper/chatter negatives remain cleanly `Discover: []`, `FactRead: []`.)*
