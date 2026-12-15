# Observation protocol 0.1 — evidence references, not records

**Historical AI V3 candidate · 2026-12-15** · [Current analysis design](../AI_ARCHITECTURE.md) · [Lean Resolver V1.2](Resolver.md) · [Host schema](Observation.schema.json) · [Example vectors](Observation.examples.json)

> **Earlier candidate.** See [B+ 0.2](ObservationBPlus.md) for the block-and-literal alternative. The schema and examples below describe 0.1 only.

## Decision and limits

Ask the model to label **which evidence expresses which relation**. Do not ask it to recreate the source, allocate database IDs, decide what to write or emit a full business object. Use the same JSON envelope for a short message, one document section and a focused answer. Change the permitted kinds and scope of the request, not the meaning of a field.

This is a testable candidate, not a deployed wire format. Both local pilots predate this contract. They motivated separating amount roles, enrollment rules from personal outcomes, and entry purposes from ownership. They did **not** test whether a small model selects short references more reliably than it copies values. Compare the alternatives before adoption.

## One envelope

The entire model reply is one object with a `facts` array. A minimal personal enrollment observation is `{"facts":[{"kind":"enrolled","src":["B1"]}]}`. A complete unrelated unit can return `{"facts":[]}`. There is no separate offer/no-offer flag, confidence threshold, rationale, list of candidates, operation name or request for further inference.

One fact describes one assertion. Multiple assertions can cite a block. Related operands belong together: a threshold and its reward are one relation, not two unrelated numbers. An issuance of two vouchers is one observation with a count, not two copies of a message. Distinct outcomes, tiers, holders or periods need separate assertions. The array order has no business meaning and a repeated row does not establish a second occurrence.

| Field | Meaning | When to include |
|---|---|---|
| `kind` | Semantic role, including the outcome where applicable | Always. Use only the current profile's vocabulary. |
| `src` | Nonempty list of local evidence block IDs supporting the assertion | Always. Include all blocks needed for values, including split messages or a shared heading. |
| `about` | A supplied subject block, such as an offer heading, to which this clause explicitly applies | When ownership is supported across blocks. Not a fact index or a stored target ID. |
| `issuer`, `subject` | Source values naming the provider and the particular offer, product, holder or instrument | When needed to distinguish subjects, or when a name cannot be recovered from one unambiguous heading or verified source. Do not guess names from candidates. |
| `period` | The stated business period of this assertion | When expressed. Not the receipt time, cutoff or expiration. |
| `qualifier` | Blocks containing applicable exceptions, exclusions, conditions or shared footnotes | When they constrain this assertion. A model omission never cancels applicable host-provided context. |
| Role-specific fields | Only the arguments for the chosen kind | Never add generic slots for every other claim type. |

Omission means *not asserted*, not false, zero, cleared, automatic, unlimited or already fulfilled. No `null`, empty placeholder strings, sentinel amounts or default count of one. Explicit zero is a real value. An assertion that needs evidence not supplied is not a reason to fabricate an identifier.

## Evidence addressing

The host keeps source revision, authorization, channel, original order, source time and zone, stable source locators, candidate bindings and the request profile. Short aliases exist only inside one immutable request. Reused aliases on a subsequent request do not establish identity. Translate them back to the original source before passing observations to the resolver.

| Alias | Host preparation | What the model may do |
|---|---|---|
| `B1` | A bounded statement, heading, table row, caption or image region, with its enclosing text and provenance retained | Cite it. Do not quote just a positive substring inside a negative clause. |
| `V1` | An occurrence of an original expression, such as an amount with unit, date, card suffix, count or benefit phrase. The host records its block and original span. | Assign a role to this occurrence. It is not a normalized answer supplied by the scorer. |
| `E1` | A specific detected code, link or other entry and its original region or part | Identify its purpose and supported owner. Never regenerate the payload. |

Repeated identical text in the same unit receives distinct occurrence IDs where positions differ. Keep original units, signs, currency, leading zeroes, date precision and timezone evidence. No inference of a currency from a bank name. Do not combine separated digits or move operands across columns. Build aliases from observable material, never from gold labels. Keep other participants' quotes out of the [single-sender evidence pool](Processing.md#sender-windows). Candidate records and model summaries are not source blocks.

**Escape hatch:** a role value may instead be `{"text":"one complimentary hotel night"}` when no reliable `V` exists. This is a short original span, not a paraphrase, computed value or second spelling of an existing ID. Require a unique match in `src` after reversible normalization. No match or multiple matches leaves the relation unresolved. A visually legible but unindexed value requires inspection of the original crop before use. The fallback is forbidden for `src`, `about` and `item`: a model must not invent a block or code. Retain unrecognized clauses as `term` or `unresolved` rather than losing the opportunity to a failed pre-parser.

## Narrow profiles

A profile is a host-selected subset of the same contract. The model sees only its small vocabulary, field roles, exclusions and permitted evidence. Never rely on descriptions embedded in a provider's schema alone. Use the host schema as a reference validator, **not** a requirement to send the full schema or assume every model server supports its keywords. Plain JSON and supported constrained decoding must be evaluated separately.

| Profile | Permitted scope |
|---|---|
| Message extraction | One isolated SMS or one sender window. Offer, terms, registration, windows, entries, reports and corrections. Only an attributable personal notice can also yield automatic personal candidates. Mixed notices can contain both. |
| Document extraction | A section, table or crop with its governing header and restrictions. Articles and public documents cannot assert personal outcomes. Manual Mac imports may propose card or personal fields for preview only. |
| Focused answer | One pending relation and its explicitly allowed companions. Reuse the same envelope. Return only the requested relation, an evidenced allowed negative alternative, or an unresolved result. No other facts are writable. |

A channel is not proof that a message addresses the user. Personal kinds assert the user's own outcome; another person's experience can be a `report`, never `issued` or `enrolled`. The host must independently verify authority and subject. A manual import cannot become a personal official notice by changing the model's output. The one-time 35B backfill and daily 4B or 9B path use the same protocol.

## Role vocabulary

| Kind | Payload and meaning |
|---|---|
| `offer` | `reward` required; `threshold` only when stated. A conditional promise is not proof of delivery. Repeat per tier. Retain unsupported relationships between tiers as terms. |
| `registration` | `method`: `manual`, `automatic` or `exempt`; optional `cadence`. A public automatic rule never implies actual personal success. A personal automatic success can support both the rule in scope and a separate `enrolled` fact. |
| `invited`, `enrolled`, `enrollment_failed`, `achieved`, `not_achieved`, `claimable`, `claimed` | Distinct personal assertions. A failed attempt is not permanent ineligibility. Merely lacking evidence of success is not evidence of failure. |
| `total`, `gap`, `delta`, `balance` | `amount` required; `cutoff` when stated. Select literal data coverage, not ingestion time. A gap can corroborate a total; it is not an increment. A single purchase or refund is never campaign progress. |
| `promised`, `issued`, `credited`, `used`, `expired`, `withdrawn` | `count` and `face` for item quantities and per-item value, or `amount` for an aggregate. Do not treat total value as unit face. Omitted quantity does not create one voucher. A future commitment is not an asset. |
| `window` | `role`: `registration`, `earning`, `drop`, `claim`, `delivery`, `use` or `reset`; at least one of `start` and `end`. Use the original expression, not a fabricated end-of-day timestamp. |
| `entry` | `item` and `purpose` required. Use `registration`, `claim`, `redeem`, `lookup`, `support`, `follow`, `referral`, `reference` or `unknown`. A purpose does not establish an owner. No owner means no promoted action. |
| `term`, `report`, `correction`, `unresolved` | Preserve a clause, attributable community observation, explicit revision or unresolved interpretation by reference. No personal write or inferred reversal. An unparsed material condition blocks dependent automation, not independent discovery. |
| `card` | In the manual card profile, `product`, optional `suffix` and `holder` (`primary` or `additional`). A proposal for review, not a newly confirmed holding. |

The vocabulary is a pilot slice, not a complete expression language. For example, “two of three months, unless the prior quarter qualified” may be retained exactly as a `term` with the applicable subject. Do not fabricate a schedule or generate a new syntax tree in the model output. Extend the typed relations only for a demonstrated missing business decision. Natural-language questions, generated guides and user-facing summaries are outside this extraction protocol.

## What validation can establish

1. **Transport:** require a complete response and exactly one JSON object. Reject duplicate keys before dictionary decoding. An explicitly supported code fence may be unwrapped once. Never balance braces, concatenate partial answers or turn invalid output into an empty result. Provider failure has a bounded technical retry, not a semantic follow-up.
2. **Shape:** [the schema](Observation.schema.json) is JSON Schema 2020-12. It defines the union of structurally valid answers. In a complete decodable envelope validate rows individually as well as reporting whole-response conformance. An extra `threshold` on `registration`, a `code` on `offer` or a missing `reward` cannot silently change kind. Isolate invalid claims and any dependent effects; independent valid siblings may progress. Never silently drop an unsupported condition and then treat the surviving rule as unconditional.
3. **References and capability:** verify membership, original input revision, source profile, claim-local values, authorized qualifiers and subject references. Every `V` and `E` must belong to a cited block. A known code is not necessarily the correct one. A `B` about-link is a proposed relationship, not permission to borrow the neighboring issuer. Ambiguous location means no automatic effect. A local shape check cannot prove any of this.
4. **Resolution:** lift roles and original values to domain observations using exact data types and stable evidence anchors. Bind relative periods against the original business time. If two plausible subjects share a block, require a distinguishing scope or keep the assignment pending. Apply [Validate, Bind and Decide](Resolver.md#boundary-and-contract). Never trust a model-provided receipt, final balance calculation or instruction to submit.
5. **Commit:** business services still own protection, duplicate interpretation, independent instances, ledgers and transaction receipts. `facts: []` cannot close an open window, a known missing attachment or an actionable uncovered clause. A repeated observation is not a second economic event.

### Focused answer and correction

The scheduler binds the question to a host-side request ID, evidence revision, requested kind, target scope, allowed role fields and prior business revision. It is not a model-generated patch language. One verified relation can include inseparable operands such as threshold and reward. A response with another subject, a forbidden sibling or changed scope cannot update that field. Reject out-of-scope proposals and revalidate the requested one; hold it if the unsupported material could invalidate it. Never clear a first-pass assertion because it was not repeated.

A focused answer of `{"facts":[]}` means no supported answer, not a negative decision. Explicit negatives require affirmative evidence of the negative and permission for that alternative. Preserve ambiguity when “not yet,” “failed” and “revoked” cannot be distinguished. No recursive follow-up. A genuine later correction is versioned evidence, not a privilege to overwrite a user change.

## Worked example and test vectors

In [P01](Observation.examples.json), `B1` confirms automatic enrollment this month and `B2` states the spending condition. `V1` is the month expression, `V2` the CNY 7,600 threshold and `V3` the CNY 120 voucher. The model need not regenerate any digits:

```json
{"facts":[
  {"kind":"registration","src":["B1"],"method":"automatic"},
  {"kind":"enrolled","src":["B1"],"period":"V1"},
  {"kind":"offer","src":["B2"],"about":"B1","threshold":"V2","reward":"V3"}
]}
```

If the primary result lacks the offer, P09 demonstrates its focused answer. The service must not add a voucher, set progress to the threshold or erase enrollment. P02–P04 distinguish periods, amounts and timing. P05–P07 cover competing owners, multiple codes and a missing sender-local issuer. P08 tests a noncash benefit without a prepared value. P10–P12 cover card identity, failed registration and different deadlines.

The vectors are English contract examples, not measured Chinese inference. `answer`, `expect`, `case` and case IDs belong to the tester, never the inference prompt. Only the `answer` object is a model response. Each host-side value is `[block ID, zero-based UTF-8 byte offset, byte length, original text]` within the immutable block. Never ask a model to count bytes. Reject spans that split a character or numeric token. P06 distinguishes CNY 20 from the prefix of CNY 200; P13 uses two identical amounts at different offsets. Never resolve a literal fallback by arbitrary first or last substring match. The focused vector omits host execution metadata that is not needed for structural tests.

## Experiment before freezing the protocol

Compare this proposal with the prior typed literal-plus-quote protocol and a block-only variant with literal operands. Use the same unseen Chinese inputs, source restrictions, small local model, thinking policy, routing, host checks and scoring. Do not supply pre-labeled roles, perfect OCR or expected IDs. Compare normal automatic value detection with a diagnostic oracle only in separately labeled runs. Count total input plus output cost, not just output size: aliases can increase the prompt and can be confused.

Score raw shape, unsupported kinds, cross-block references, correct field roles, missed facts, time and holder binding, wrong primary codes and actual durable effects separately. Include identical values in competing offers, reversed fact order, multi-tier terms, a missing value alias, a stale focused reply and an off-by-one region. Re-run [RV01–RV16](Resolver.md#acceptance-probes). Prefer the simpler variant if references do not improve reliable business outcomes at acceptable cost. No round-2 score is a score for protocol 0.1.
