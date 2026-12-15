# B+ 0.2 — state and value without implied actions

**Proposed extraction contract · 2026-12-15 · Not a measured model configuration**

[Current AI design](../AI_ARCHITECTURE.md) · [Lean Resolver V1.2](Resolver.md) · [Host schema](ObservationBPlus.schema.json) · [18 example vectors](ObservationBPlus.examples.json) · [Prior reference-based candidate](ObservationProtocol.md)

> **Earlier design candidate.** This document and its companion schema illustrate one wire representation. They do not define the [V4 semantic contract](AIAnalysis.md#observation-protocol).

## Decision

Keep B's local block (`B`) and entry (`E`) references. Return **short literal values with their supporting units**, not `V` aliases, offsets, calculated values or copies of whole sentences. Give each independently asserted personal outcome a family and a state. Allow every benefit state to carry the same optional economic attributes. Never select an outcome merely to make space for a number.

The goal is to make the faithful answer easy to express. For “You may claim 2 dining vouchers, each worth CNY 15,” the entire answer is:

```json
{"facts":[{"kind":"benefit","src":["B1"],"state":"claimable","count":"2 dining vouchers","face":"CNY 15"}]}
```

This is one right to claim two items, **not** two owned vouchers. “You may claim CNY 60 vouchers. See the app for quantity” omits `count`. “You qualify to claim a reward” omits both numeric fields. The state survives a missing attribute. No placeholder, fabricated one or invented second fact is necessary.

## What the pilot did and did not establish

In a 40-notice synthetic 9B follow-up, the earlier B profile allowed quantities on issuance and use but not on claim rights. Allowing `count` and `face` on claim rights, then aligning the instructions, reduced extra issuance or use assertions from five to one to zero. The final variant recovered both values on eight explicit pairs but failed the complete attribute test on each of three notices without a stated quantity. It also added achievement and a claim to an enrollment receipt, and misread an explicitly negative month.

These are observations from **B0/B1/B2**, not results for B+. Those tests used a different representation. They motivate testing shared attributes, omission and separately scoped outcomes. They do not establish that introducing a `state` field improves inference or that false personal writes are impossible. The original 0.1 reference design remains an experiment control, not a second production decoder.

## Wire contract

The host selects protocol version, source capabilities and task. Supply them outside the answer. Require one complete object containing only `facts`, an array of observations. Always show a complete outer example in the model prompt. Do not ask for chain-of-thought, confidence, workflow instructions, stable IDs or mutation results. Array position carries no identity. Empty means **no supported assertion returned**, not an explicit negative, successful extraction of every component or permission to erase data.

| Field | Rule |
|---|---|
| `kind`, `src` | Required. The kind identifies the relation or personal family. `src` is a nonempty list of distinct permitted block IDs. Include the evidence for all supplied values and governing text where needed. |
| `state` | Required only for `enrollment`, `achievement` and `benefit`. Use a family-specific value. Do not attach state to an offer, number, rule, entry or report. |
| `about` | Optional local subject block for a caption, continuation or clause. Not a pointer to an answer row, a database record or another sender. It cannot supply a missing assertion. |
| `issuer`, `subject` | Optional literal names or identifying phrases when needed to distinguish offers, holders, instruments or tiers. Do not invent canonical names. |
| `period` | Original expression for the affected participation or earning period, such as “last month.” Require it when the source distinguishes competing periods. It is not a delivery date or observation cutoff. |
| `qualifier` | Optional block references for governing exceptions or conditions. The host retains all applicable headings and footnotes even when the model omits them. |
| Other fields | Only those listed for the relation. Use strings for literal operands so decimal precision, leading zeroes, units and original number forms survive. Omit unspecified values. |

`src` identifies support for a statement, not proof of all possible readings of a block. Several fields may share a block. Values referring to different clauses, tiers, holders, periods or issuance lines must not be combined. If one block contains two indistinguishable value occurrences, preserve their positions privately and narrow the evidence before committing a consequential action. Do not select the first number by default.

## Small vocabulary by task

The [schema](ObservationBPlus.schema.json) is the **host-side union**. Do not send the whole union to a small model. Generate or select only the branches required by the current profile; keep independent input contexts under concurrent serving. The application must enforce source permissions even if the provider accepts a wider schema.

| Profile | Permitted proposals |
|---|---|
| Selected group, article or public document | `offer`, `registration`, `window`, `entry`, `term`, `report`, `correction`, `unresolved`. No personal outcome, balance or card creation. Preserve community versus official provenance. Never use another participant's quoted fragment to complete a share. |
| Attributable personal notice | Public terms plus personal outcomes and applicable numeric observations. A message may contain several independent clauses. A sender label alone cannot establish personal authority. |
| Manual Mac import | Only requested document relations, personal proposals or `card` fields in a preview. No silent personal changes. Phone attachments never trigger extraction. |
| Focused answer | Intersection of the original profile and the pending question. Return only the requested relation with its permitted companions. No expansion of authority or retry budget. |

**Personal assertions.** One state per row, not one state per object. There is no automatic progression between rows. A later state does not retrospectively prove earlier events, and an earlier state is not evidence of a later event.

| Family | States and interpretation |
|---|---|
| `enrollment` | `invited` is an invitation, `enrolled` is confirmed success, `not_enrolled` is explicit absence as of the notice, `attempt_failed` is one unsuccessful attempt. Only `enrolled` may carry an explicitly stated `method` of `manual` or `automatic` for that occurrence. |
| `achievement` | `achieved` is confirmed success; `not_yet` is a current shortfall, not a final result; `not_earned` requires an explicit final nonqualification for that scope. A calendar boundary alone does not prove failure. |
| `benefit` | `claimable` is a right to claim, `claimed` is a completed claim, `promised` a personal delivery commitment, `not_issued` an explicit statement of non-issuance as of that notice, `issued` actual distribution, `credited` an account credit, `used` actual consumption, `expired` lapse and `withdrawn` an explicit revocation. All permit the optional values below. |

An unexpressed outcome is omitted, not converted to a generic `false`. Lack of delivery confirmation is not `not_issued`. “Not yet” is not “never.” “Sign up to qualify” is a rule, not `enrolled` or `not_enrolled`. “You have been automatically enrolled” describes this registration; do not extrapolate its mechanism to future periods. If a separate general rule exists, express it independently as `registration` with its own scope.

**Benefit operands.** A quantity may be known while a denomination is not, and vice versa. Distinguish a unit value from an explicitly stated total.

| Field | Valid evidence | Do not infer |
|---|---|---|
| `count` | An explicit quantity phrase such as “2 vouchers” or “three visits,” including its counting unit. | A default one, a currency figure reused as a count, the number of mentions, or a count derived by division. |
| `face` | Explicit per-item value, including a named voucher denomination. | A total balance or a per-item value derived by dividing an aggregate. |
| `amount` | Explicit aggregate value or amount credited, including the unit. | A number calculated from count and face, or a second interpretation of the same denomination. |

Do not emit both `face` and `amount` for one observation. If both are stated, prefer the explicit per-item value and keep the aggregate in the source for host cross-checking. Do not turn that aggregate into a second issuance. If arithmetic cannot be reconciled, hold the affected quantity or allocation. Keep “up to two,” a recurring maximum and a remaining balance out of actual issuance count. A count of discrete vouchers must be a supported positive integer to mint instances. A reported zero balance remains a valid `balance`.

**Other relations.** Keep flat kinds where an extra state would add no meaning:

| Kinds | Payload and boundaries |
|---|---|
| `offer`, `registration` | `reward` with optional `threshold` for the conditional opportunity; `method` of `manual`, `automatic` or `exempt` with optional `cadence` for the rule. Repeat per tier. A future offer to anyone meeting a condition is not a personal delivery promise. |
| `total`, `gap`, `delta`, `balance` | `amount` and optional stated `cutoff`. A reported total and remaining gap may coexist. A goal is not a total. A payment or refund is not a campaign delta. Never emit a computed gap. |
| `window` | `role` of `registration`, `earning`, `drop`, `claim`, `delivery`, `use` or `reset` plus at least one literal `start` or `end`. Preserve “next week” as evidence rather than inventing a deadline. |
| `entry` | Supplied `item` alias and `purpose`: `registration`, `claim`, `redeem`, `lookup`, `support`, `follow`, `referral`, `reference` or `unknown`. `unknown` records an observed entry without a known purpose, not an assumed owner. Never regenerate its payload. |
| `term`, `report`, `correction`, `unresolved` | Preserve material limitations, community observations, explicit changes or unresolved evidence by reference. No live side effects just from these labels. Unsupported conditions remain visible and block only dependent automation. |
| `card` | Literal `product`, optional `suffix` and `holder` (`primary` or `additional`). Equal suffixes do not identify one card. Review required. |

## Scope first, then state

Ask the model for the subject and period of **each assertion**, not the furthest stage a campaign might have reached. The host keeps the original source time, governing zone, block boundaries and applicable context. Bind relative expressions to that time, never the date of a replay. If available evidence does not distinguish a target, submit only independent supported effects.

- “Last month you qualified; this month you have not yet qualified” yields two achievement observations with distinct periods and evidence. A negative reading for one month must not cancel success in another.
- “You claimed the award. It has not yet been issued” can support two states for the same reward. Do not impose a single-state lifecycle or create a voucher. A later issuance may supersede the earlier as-of non-issuance without rewriting history.
- If “issued” and “not issued” assert incompatible outcomes for the same item and time, preserve both pieces of evidence and hold the disputed effect. First check for different months, items, tiers, a subsequently issued correction or a quotation. Do not select by output order.
- Do not generate `achieved` or `claimable` from signup alone. Require distinct support for each state, not necessarily distinct block IDs. One clause can explicitly state both achievement and delivery. A missed fact cannot be detected by inventing the next stage.

## Host acceptance and recovery

1. **Envelope:** require a complete JSON object, reject duplicate keys before dictionary decoding and treat truncation or an invalid envelope as technical failure. No concatenating bare objects. Report strict schema conformance separately from any isolated sibling recovery.
2. **Shape:** check the host schema and the narrower source profile. A schema-valid statement may still be false. A complete reply with an invalid row may retain independent valid rows. Never silently remove an unknown qualifier and make an offer unconditional.
3. **Evidence:** resolve aliases on the original revision. Locate short literals with reversible formatting normalization. Preserve unit, sign and role. An amount within a longer number is not a match. `60` supported only by “CNY 60” cannot be a voucher count. An unsupported quantity must not be replaced with one. Do not rely on keyword presence to validate actions.
4. **Independent recovery:** if the state and target have independent support, keep that proposal while withholding an unverified optional value. For a claim right this may allow a reminder with no promised quantity. For an issuance, do not mint an unknown number of items: require a supported count or individually identified items and a newness check. An unsafe state cannot be repaired merely by retaining its amounts. A repeated row is not another grant.
5. **Resolver:** use [Submit, Pending or Reject](Resolver.md#boundary-and-contract) per proposed effect. One high-impact pending relation may get a [scoped follow-up](Resolver.md#scoped-patch-contract). The repeated state in a focused reply selects the target, not a fresh event. No new state, other subject, inferred count or sibling replacement. Recheck the current revision and any protected edit in the business service. Only a durable receipt establishes a write.

The analyzer may normalize literal units and attach reliable locators. It must not turn a bare `claimable` into delivery, turn a rejected grant into a promise, or infer a negative from an empty result. A missing optional operand is not by itself a reason to run a second model call. An independent input can proceed while a missing quantity waits.

## Examples and experiment

The [example vectors](ObservationBPlus.examples.json) include host material, a proposed answer and an expected business boundary. Only the `answer` object is model output. BP01–BP03 distinguish counts, denominations and absence. BP04–BP07 cover negation, registration rules and actual participation. BP08–BP13 cover delivery, use, totals, gaps and mixed notices. BP14–BP15 cover sender-local entries and reports. BP16–BP18 cover scoped follow-up, silence and equal-value rewards from different periods. The examples are English documentation, not a Chinese inference benchmark.

Before adoption, freeze **new** Chinese minimal pairs. Keep source segmentation, input order, local model, thinking policy, complete outer example, decoding and business checks constant. Change one variable per comparison:

1. Start with the B2 control: direct literals, block references and claim operands allowed. Compare bare numbers with unit-bearing spans on missing counts, denominations, caps, totals and non-cash benefits.
2. With equal state vocabulary, compare flat event kinds to family plus state. Then add explicit negative alternatives in a separate comparison. Include failure versus no enrollment, not yet versus final failure, and last month versus this month.
3. Compare explicit original period expressions with reliance on block position. Include reordered clauses, repeated amounts, two issuers and two periods in the same block. Test the primary path before any follow-up. Only then try a targeted question on actual detected gaps.

Report semantic accuracy, exact payload and binding separately. For each arm count phantom personal actions, false issuance/use, invented counts, lost correct states, unsupported period changes, valid abstentions, unnecessary follow-ups, format errors, elapsed time and tokens. Include hard cases where the right response is to leave an amount unknown. Compare the same assertions across encodings; success at shape validation is not a release result. If the nested distinction adds cost without reliable semantic gains, keep the flatter representation. Any observed unsupported personal write or wrongly promoted primary entry blocks that automatic route.
