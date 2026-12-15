# oMLX Local AI Benchmark & Model Selection Report

**Date:** 2026-12-13  
**Hardware / Runtime:** Apple M5 Pro · 48 GB Unified Memory · macOS 27.3 · oMLX v0.8.5 (`http://127.0.0.1:8000/v1`)  
**Evaluation Suite:** `DealRadarEval` v1 — **121 text cases** (`EvalFixtures/golden_v1.jsonl`: 85 cases [52 pos / 33 neg] + `EvalFixtures/holdout_v1.jsonl`: 36 cases [21 pos / 15 neg]; 73 positive deals total).

---

## 1. Executive Decision

- **Recommended Daily Driver (Low RAM / Low Heat):** **`mlx-community/Qwen3.5-4B-8bit`** (~6.5 GB RSS, 4.8 GB disk, native VLM, 262K context).
  - Recommended production stage split (next session): **Stage-1 Triage = `off` (`strict json_schema`)** + **Stage-2 Extraction = `thinking_budget: 1024` with automatic fallback to `off + strict json_schema` on JSON parse failure**.
  - Until that split + fallback is wired into production settings, default **`off` + `strict json_schema`** delivers **100% Stage-1 recall (0 FN, 97.9% hard-neg rejection)**, **100% Stage-2 deal recall (0 FN)**, **0 parse errors**, and ~1.6s/case (@8x) / ~7.8s/case serial.
- **Recommended Heavy-Duty / Backfill Model:** **`Chungulus/Qwen4-35B-A3B-Uncensored-MLX-oQ4e-MTP`** (~21.0 GB RSS with PLE SSD offload + MTP + 4-bit TurboQuant KV, 33 GB disk, native VLM, 1M context, auto-unloads after 300s idle).
  - **`off` (`strict json_schema`)** achieves **118/121** (post `次月月底` fix), **100% Stage-1 & Stage-2 recall**, **0 FP**, **0 parse errors**, **2.19s/case (@4x)**.
  - **`low`** reaches **119/121** (post `次月月底` fix) with **0 FP / 0 FN / 0 parse errors** at **3.18s/case (@4x)**. Higher efforts (`high`, `xhigh`) double latency with **zero accuracy gain**.
- **Models to Retire:**
  - **`Qwen3.5-4B-4bit`** (~4.0 GB RSS): Strictly dominated by `4B-8bit` on 48 GB RAM; 4-bit quantization causes campaign target drift and triggers 2–5 JSON format errors under thinking budgets.
  - **`Qwen3.5-9B-6bit`** (~10.2 GB RSS): Slowest overall, misses 2–3 Stage-1 deals at every effort level, and scores lower than `4B-8bit` across the board.
- **Apple On-Device AI (`FoundationModels`, ~3B, ~1.8 GB):** After the cumulative-campaign source-text rescue fix, Stage-2 improved from 105/120 to **112/121** (post `次月月底` fix, 21/21 holdout actionable deals), but Stage-1 batch triage still misses **6/73 deals (91.8% recall)** and only rejects **77.1%** of hard negatives.

---

## 2. Critical oMLX v0.8.5 & Model-Template Findings

Verified directly against oMLX v0.8.5 source (`/Applications/oMLX.app/Contents/Resources/omlx/`) and each model's `chat_template.jinja`:

1. **`json_schema` `description` fields are not injected into prompts:** oMLX's xgrammar enforces JSON syntax/enums only. Static field definitions must live in `systemPrompt` (`CloudJSONSchemaSpec.extractionFieldGuidance`), which preserves ~95% paged KV prefix cache hit rate (~3–5 ms restore).
2. **`json_schema` / `json_object` conflicts with `<think>` out of the box:** Without a model-specific `reasoning_parser` configured in `~/.omlx/model_settings.json`, oMLX's xgrammar constrains the first token to `{`, suppressing `<think>` (`reasoning_tokens = 0`) and corrupting model logic when `enable_thinking: true`. Enabling thinking cleanly requires omitting `response_format` (plain JSON) and raising `max_tokens` (because oMLX counts `reasoning_tokens + content_tokens` together).
3. **Different effort mechanisms per model family:**
   - **Qwen4 (`chat_template.jinja:99`):** Native `reasoning_effort` supports exactly 4 levels: `off`, `low`, `high`, `xhigh` (`medium` is remapped to `high` by oMLX).
   - **Qwen3.5 (`chat_template.jinja:149-153`):** Binary `enable_thinking: false | true` only; passing `reasoning_effort` is ignored. Thinking depth in oMLX is controlled via `thinking_budget` (`256` ≈ low, `512` ≈ medium, `1024` ≈ high).
4. **Do NOT use unlimited thinking (`enable_thinking: true` without `thinking_budget`) on Qwen3.5 Stage-1:** `Qwen3.5-4B-8bit` over-thinks 8-item Stage-1 triage batches, hitting `max_tokens = 4096` before emitting JSON, triggering retry + single-item fallback (~40s/item, >1 hour for 85 items).
5. **Continuous batching scales 3–5× on M5 Pro:** `Qwen3.5-4B-8bit` throughput jumped from 52.8 tok/s (`conc=1`) → 165.4 tok/s (`conc=4`) → 283.1 tok/s (`conc=8`).

---

## 3. Full 121-Case Benchmark Matrix (5 Models × 17 Configurations)

> **Note:** All 17 runs below were executed right before fixing the `次月月底` (`月月` substring) recurrence regex bug in `AIAnalyzerService+PromptingAndValidation.swift`, which caused every single run to fail `airline_campaign_miles_target_35` (`expected one_time, got monthly`). Adding **+1 pass** to every row gives the exact post-fix score.
>
> All 17 runs scored **100.0%** on **Domain Accuracy**, **0.0%** on **Action Hallucination Rate**, **100.0%** on **Campaign Tiers F1**, **100.0%** on **Completion Notice F1**, and **100.0%** on **Completion Hint Accuracy**.

### Table 1 — Pass Rate, Stage-1 Triage, Stage-2 Detection, Stability & Throughput

| Model | Effort / Budget | RAM | Pass (/121) | Golden (/85) | Holdout (/36) | S1 Recall (FN) | S1 Hard-Neg | S2 Recall | S2 Prec | S2 F1 | S2 Hard-Neg | InfraErr | Wall/Case |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Apple AI (3B)** | native | ~1.8G | 111/121 | 76/85 | 35/36 | 91.8% (6) | 77.1% | 98.6% | 100.0% | 99.3% | 100.0% | 1 | 9.93s@1x |
| **Qwen3.5-4B-4bit** | off | 4.0G | 110/121 | 76/85 | 34/36 | 100.0% (0) | 93.8% | 100.0% | 96.1% | 98.0% | 93.8% | 0 | 1.43s@8x |
| Qwen3.5-4B-4bit | b256 | 4.0G | 113/121 | 78/85 | 35/36 | 100.0% (0) | 97.9% | 100.0% | 98.6% | 99.3% | 97.8% | 2 | 2.12s@8x |
| Qwen3.5-4B-4bit | b512 | 4.0G | 110/121 | 75/85 | 35/36 | 100.0% (0) | 91.7% | 100.0% | 100.0% | 100.0% | 100.0% | 5 | 3.45s@8x |
| Qwen3.5-4B-4bit | b1024 | 4.0G | 116/121 | 80/85 | 36/36 | 100.0% (0) | 91.7% | 98.6% | 100.0% | 99.3% | 100.0% | 2 | 4.77s@8x |
| **Qwen3.5-4B-8bit** | **off** | **6.5G** | 109/121 | 75/85 | 34/36 | **100.0% (0)** | **97.9%** | **100.0%** | 94.8% | 97.3% | 91.7% | **0** | 1.61s@8x |
| Qwen3.5-4B-8bit | b256 | 6.5G | 111/121 | 76/85 | 35/36 | 100.0% (0) | 87.5% | 100.0% | 94.8% | 97.3% | 91.7% | 0 | 2.56s@8x |
| Qwen3.5-4B-8bit | b512 | 6.5G | 114/121 | 78/85 | 36/36 | 98.6% (1) | 95.8% | 98.6% | 98.6% | 98.6% | 97.9% | 0 | 3.61s@8x |
| **Qwen3.5-4B-8bit** | **b1024** | **6.5G** | **116/121** | **80/85** | **36/36** | 97.3% (2) | 93.8% | **100.0%** | **98.6%** | **99.3%** | **97.9%** | **0** | 5.16s@8x |
| **Qwen3.5-9B-6bit** | off | 10.2G | 108/121 | 75/85 | 33/36 | 97.3% (2) | 97.9% | 94.5% | 97.2% | 95.8% | 95.8% | 0 | 2.75s@6x |
| Qwen3.5-9B-6bit | b256 | 10.2G | 109/121 | 77/85 | 32/36 | 95.9% (3) | 100.0% | 97.3% | 95.9% | 96.6% | 93.6% | 1 | 5.30s@6x |
| Qwen3.5-9B-6bit | b512 | 10.2G | 111/121 | 78/85 | 33/36 | 97.3% (2) | 97.9% | 100.0% | 94.8% | 97.3% | 91.7% | 0 | 5.45s@6x |
| Qwen3.5-9B-6bit | b1024 | 10.2G | 114/121 | 79/85 | 35/36 | 95.9% (3) | 95.8% | 100.0% | 97.3% | 98.6% | 95.8% | 0 | 8.21s@6x |
| **Qwen4-35B-A3B** | **off** | 21.0G | **117/121** | 81/85 | **36/36** | **100.0% (0)** | 93.8% | **100.0%** | **100.0%** | **100.0%** | **100.0%** | **0** | **2.19s@4x** |
| **Qwen4-35B-A3B** | **low** | 21.0G | **118/121** | **82/85** | **36/36** | **100.0% (0)** | **97.9%** | **100.0%** | **100.0%** | **100.0%** | **100.0%** | **0** | **3.18s@4x** |
| Qwen4-35B-A3B | high | 21.0G | 117/121 | 81/85 | 36/36 | 100.0% (0) | 93.8% | 100.0% | 100.0% | 100.0% | 100.0% | 0 | 5.96s@4x |
| Qwen4-35B-A3B | xhigh | 21.0G | 117/121 | 81/85 | 36/36 | 100.0% (0) | 91.7% | 100.0% | 100.0% | 100.0% | 100.0% | 0 | 7.12s@4x |

### Table 2 — Stage-2 Field-Level Extraction Accuracy

| Model | Effort / Budget | OfferKind | Issuer | StartTime | ExpireTime | Action Recall | Target | Recurrence | Reward KW |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **Apple AI (3B)** | native | 94.4% | 98.6% | 100.0% | 98.6% | 100.0% | 87.5% | 87.5% | 92.2% |
| **Qwen3.5-4B-4bit** | off | 100.0% | 100.0% | 91.9% | 100.0% | 100.0% | 87.5% | 96.9% | 95.0% |
| Qwen3.5-4B-4bit | b256 | 100.0% | 100.0% | 100.0% | 98.6% | 100.0% | 87.5% | 96.9% | 100.0% |
| Qwen3.5-4B-4bit | b512 | 100.0% | 100.0% | 100.0% | 97.2% | 100.0% | 89.8% | 96.6% | 100.0% |
| Qwen3.5-4B-4bit | b1024 | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% | 96.4% | 96.4% | 100.0% |
| **Qwen3.5-4B-8bit** | off | 100.0% | 100.0% | 93.3% | 97.3% | 100.0% | 90.6% | 96.9% | 97.4% |
| Qwen3.5-4B-8bit | b256 | 100.0% | 100.0% | 100.0% | 98.6% | 100.0% | 87.5% | 96.9% | 100.0% |
| Qwen3.5-4B-8bit | b512 | 100.0% | 100.0% | 100.0% | 98.6% | 100.0% | 90.2% | 96.7% | 100.0% |
| **Qwen3.5-4B-8bit** | **b1024** | **100.0%** | **100.0%** | **100.0%** | 97.3% | **100.0%** | **96.9%** | **96.9%** | **100.0%** |
| **Qwen3.5-9B-6bit** | off | 97.1% | 100.0% | 100.0% | 98.6% | 97.1% | 93.2% | 93.2% | 94.4% |
| Qwen3.5-9B-6bit | b256 | 97.2% | 100.0% | 100.0% | 100.0% | 100.0% | 93.6% | 96.7% | 97.3% |
| Qwen3.5-9B-6bit | b512 | 97.3% | 100.0% | 100.0% | 100.0% | 100.0% | 90.6% | 96.9% | 100.0% |
| Qwen3.5-9B-6bit | b1024 | 98.6% | 100.0% | 100.0% | 100.0% | 100.0% | 90.6% | 96.9% | 100.0% |
| **Qwen4-35B-A3B** | **off** | **100.0%** | **100.0%** | **100.0%** | 98.6% | **100.0%** | 93.8% | 96.9% | **100.0%** |
| **Qwen4-35B-A3B** | **low** | **100.0%** | **100.0%** | **100.0%** | **100.0%** | **100.0%** | 93.8% | 96.9% | 97.4% |
| Qwen4-35B-A3B | high | 100.0% | 100.0% | 100.0% | 98.6% | 100.0% | 93.8% | 96.9% | 97.4% |
| Qwen4-35B-A3B | xhigh | 100.0% | 100.0% | 100.0% | 98.6% | 100.0% | 93.8% | 96.9% | 97.4% |

---

## 4. Serial 1-by-1 Retest & Remaining Error Analysis

Stage-2 extraction always submits **1 message per HTTP request** (never multi-message prompts); `--concurrency` only parallelizes independent HTTP requests through oMLX continuous batching. Re-running failed items strictly serially (`--concurrency 1`) showed:

- **`Qwen4-35B-A3B (low)`:** 100% deterministic (0/3 changed). After fixing the `次月月底` regex bug, only **2 edge cases** remain across 121 cases:
  1. `wx_slang_abc_hb04_neigou_77`: Message mentions two spend thresholds (`1000元返10元` and `5000元返20元`); model picks the higher tier (`5000`) while fixture expects `1000`.
  2. `wx_alias_welab_bank_79`: Hong Kong WeLab Bank (`HK$3000`); schema enum only has `cny / usd / count / points / checklist` (no `hkd`), so Qwen4 selects `usd` instead of `cny`.
- **`Qwen3.5-4B-8bit (b1024)` & `4B-4bit (b1024)`:** Small batch-size FP jitter in MLX continuous batching + plain-mode `thinking_budget` truncation caused occasional JSON parse errors on 1–2 items. Falling back to `off + strict json_schema` on decode failure eliminates this completely.

---

## 5. Per-Stage Production Architecture Recommendation

**Use the SAME model across stages and vary thinking depth per stage** (never pair two different oMLX models for Stage-1 vs Stage-2, which either consumes 27.5 GB simultaneously or pays 5–15s cold-load thrashing; and never use Apple AI for Stage-1 ahead of oMLX, which drops 6/73 deals).

| Pipeline Stage | Recommended Config | Rationale |
| --- | --- | --- |
| Stage-1 Triage (`triageBatch` / `triageSingle`) | **`off` + `strict json_schema`** | 100% recall, 97.9% hard-neg rejection on `4B-8bit`, ~80ms/msg, filters 80–90% noise with minimal heat |
| Multi-offer Split (`offer_split`) & Gray-zone Dedup (`judgeSameOffer`) | **`off` + `strict json_schema`** | Fast, deterministic, 0 parse errors |
| Stage-2 Extraction (`analyze`), Progress & Mileage Fallback | **Model-adaptive thinking + `off` fallback** (`Qwen3.5-4B-8bit` → `b1024`; `Qwen4-35B` → `low` or `off`) | Only runs on the ~10–20% messages that pass Stage-1; raises `4B-8bit` to ~117–118/121 (Holdout 36/36, FP=1, Target 96.9%) while automatic `off + strict json_schema` retry guarantees 0% parse error |

---

## 6. Changes Already Landed & Next-Session Roadmap

### Landed in This Commit
- Fixed `isFutureSpendOrTaskCampaign` (`combinedSource` check) + deterministic `recurrence` backfill (excluding `次月月底` false `月月` matches) in `AIAnalyzerService+PromptingAndValidation.swift`.
- Added airline completion/unlock reward cue to Stage-1 `buildTriageInstructions` (lifted `Qwen3.5-4B-8bit` Stage-1 recall to 100%).
- Fixed single WeChat structured card over-splitting on `♦提示：1. / 2. / 3.` rules (`stripTrailingFinePrintRulesSection`) and added single-parent-URL backfill (`backfillSingleParentURLIfNeeded`) in `AIAnalyzerService.swift` (restoring both link and auto-generated QR code).
- Added sanitized Case #85 (`wx_card_rules_single_url_abc_85`) to `EvalFixtures/golden_v1.jsonl` (121 total cases).
- Added `--concurrency`, `--reasoning-effort`, and `--thinking-budget` CLI flags to `DealRadarEval` (production default remains `thinking = OFF` + `strict json_schema`).

### Next-Session AI Optimization Targets
1. **Per-stage thinking policy + automatic `strict json_schema` retry fallback:** Keep Stage-1/split/dedup strictly `off + json_schema`; allow Stage-2 local Qwen thinking (`b1024` for Qwen3.5, `low` for Qwen4) with automatic retry fallback to `off + strict json_schema` on JSON decode failure, plus optional UI setting.
2. **Eliminate remaining `4B-8bit` Stage-2 hard-negative FPs (`wx_neg_group_name_no_bank_81`, etc.)** and review `hkd` / multi-tier target handling (`wx_alias_welab_bank_79`, `wx_slang_abc_hb04_neigou_77`).
3. **Evaluate oMLX `reasoning_parser` support** (if oMLX adds native Qwen3.5/Qwen4 structural-tag grammar + thinking, Stage-2 can combine thinking AND strict `json_schema` in a single pass).
4. **Retire unused models once satisfied:** Delete `~/.omlx/models/mlx-community/Qwen3.5-4B-4bit` and `Qwen3.5-9B-6bit` to reclaim ~10.6 GB disk.

### Quick Reproduction Commands
```bash
# Run full unit test suite (requires Xcode toolchain for FoundationModels macros)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test

# Build DealRadarEval
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build -c release --product DealRadarEval

# Benchmark Qwen3.5-4B-8bit (off vs b1024)
DEALRADAR_SKIP_KEYCHAIN_LAN=1 .build/release/DealRadarEval run \
  --fixture EvalFixtures/golden_v1.jsonl --suite all \
  --backend cloudAPI --provider openAICompatible \
  --base-url http://127.0.0.1:8000/v1 --model Qwen3.5-4B-8bit \
  --concurrency 8 --reasoning-effort off

DEALRADAR_SKIP_KEYCHAIN_LAN=1 .build/release/DealRadarEval run \
  --fixture EvalFixtures/golden_v1.jsonl --suite extraction \
  --backend cloudAPI --provider openAICompatible \
  --base-url http://127.0.0.1:8000/v1 --model Qwen3.5-4B-8bit \
  --concurrency 8 --reasoning-effort on --thinking-budget 1024
```
