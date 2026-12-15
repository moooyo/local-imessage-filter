# Lean Resolver V1.2 — from observations to business intents

**Historical design · Lean Resolver V1.2 with AI V4 · 2026-12-15.** Use the [recognition handoff](../ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh) instead of a central resolver. The probes remain useful business examples. · [Analysis](AIAnalysis.md) · [Business writer](State.md#command-contract) · [Acceptance](../product/Acceptance.md)

The resolver answers **what can this observation support, and for which target?** It proposes an operation; it cannot declare a write successful. One message can justify several independent operations and leave other questions open.

For example, a personal notice identifies a new batch of two CNY 25 vouchers but not which of two December campaigns paid it. Submit the issuance and leave the allocation pending. The benefits service can record two usable items without settling either campaign. Later evidence can link the existing grant to an award without creating more vouchers.

## Boundary and contract

Use one deterministic Swift function on Mac and in isolated evaluation. **Validate, Bind and Decide are responsibilities, not three services.** The same permitted evidence, normalized observations, scoped candidates and evaluation time must produce equivalent results regardless of observation order. No database access, model calls, mutable clock, permanent ID generation or external effects inside the function.

| Owner | Responsibility |
|---|---|
| Material builder | Enforce [source and sender boundaries](Processing.md#sender-windows). Provide immutable blocks, surrounding context, original time, source role, quoted boundaries, media availability and revision. |
| Analyzer | Interpret language and layout. [Normalize the response](AIAnalysis.md#normalize-before-resolution) and resolve local references without inventing meaning. Report truncation or decoding failure separately from a valid empty result. |
| Context lookup | Return relevant candidate IDs, scopes, distinguishing anchors, applicable explicit identity decisions and lookup completeness. No whole-library snapshot. |
| Lean Resolver | Check evidence, propose a binding and return a disposition for each distinct effect. Optionally identify one answerable gap. |
| Scheduler | Own run identity, cancellation, technical retry and the one-question budget. A suggested question is not permission to run it again. |
| Shared business services and writer | Validate current state, deduplicate, corroborate, reconcile ledgers, enforce protected edits and deletion barriers, choose atomic writes and return durable receipts. Manual and sync operations go here directly. |

The input is a bounded unit of evidence, its normalized observations, the candidate context needed for those observations and any active follow-up scope. The output is **a collection of dispositions plus zero or one independent follow-up request**. An empty collection with no request is valid for a complete unrelated input. An unavailable required lookup, malformed response or failed save is operational work, never a negative classification.

| Disposition | Payload | Meaning |
|---|---|---|
| `Submit` | Typed business intent, proposed target or explicit new object, scope, evidence and relevant preconditions | Sufficient support to ask a service to act. Not a new record, final merge, notification or acknowledgement. |
| `Pending` | Unresolved effect, evidence, reason and what could resolve it | No disputed change. A focused check, missing attachment, later evidence or an explicit user decision may resolve it. |
| `Reject` | Specific interpretation and reason | A hard constraint rules out this interpretation. Do not discard the material, reject siblings or assert the opposite. |

There is no fourth `Refine` disposition. There is no general change-plan interpreter, universal fact table or parallel outcome log. One pending gap may own a question; the rest need not have one. The host may submit independent supported work immediately. If an unresolved qualifier can invalidate the very action under consideration, the action itself stays pending.

## Validate

AI proposes what a sentence asserts, who it concerns, whether it happened, what each value means and which exception applies. Swift enforces the following distinctions; it does not implement a second natural-language parser.

| Check | When it fails | Example |
|---|---|---|
| Hard constraint | Reject the forbidden interpretation. | A group member's receipt cannot create personal inventory. A promised delivery cannot be used as proof of issuance. A reference outside the permitted unit is inadmissible. |
| Evidence support | If support may exist but is incomplete or mislocated, hold the affected claim. If the original unambiguously contradicts it, reject that reading. | A quote points to the amount rather than the automatic-enrollment clause. Recover a unique anchor or request the missing relation. |
| Suspicion cue | Only investigate a consequential discrepancy. A cue alone proves neither a positive nor a negative. | A future time role paired with actual delivery, a remaining gap alongside achievement, competing issuers or multiple codes. |

Use the original clause and governing heading, not just a model's substring. Keep negation, attribution, units, table columns and material exceptions available. The substring “successfully enrolled” cannot establish success inside “not successfully enrolled.” When the meaning is unresolved, block the consequential action rather than infer failure. Rejecting “already issued” does not establish “will be issued.” The latter needs its own support.

The [four normalized projections](AIAnalysis.md#four-projections-one-answer) do not alter this contract. Terms may support discovery; personal events require proof of the asserted stage and object; measures require a value role and applicable scope; context alone cannot authorize a personal effect. If contradictory assertions address the same subject and scope, reject readings contradicted by the source and hold any unresolved effect. Do not pick a winner by row order. Different grades of certainty about a credential, its use and its award allocation are independent. See the [relationship checks](AIAnalysis.md#relationship-checks-before-automation).

Check the role against the evidence and the proposed action. The presence of a number elsewhere in the message is not support. A reward destination is not a payment restriction. The model's confidence, model size, or agreement between passes cannot override a missing subject or source permission. Use structural signals such as contradictory stages for the same subject, a missing scope, or an unresolved relation. Do not maintain issuer phrases, keyword exceptions or template-specific repair rules. A citation establishes location, not semantic truth; a plausible but wrong interpretation can escape structural checks. Follow the [maintenance boundary](AIAnalysis.md#maintenance-boundary).

## Bind

Bind only the dimensions required for the **specific effect**. Use the domain's native identities, such as activity plus enrollment window and holder, goal plus earning period and unit, or voucher instance plus usage occurrence. For a new subject use a source-local reference until the service establishes its identity. The original source anchor, business target and retry identity serve different purposes. A rolling window or output index is none of them.

1. Exclude incompatible issuer, holder, instrument, period, tier, unit and credential bindings. Honor explicit separation. If a strong identifier conflicts with a user distinction, leave the binding pending.
2. Prefer an issuer-scoped ID, confirmed mapping or specific credential. A campaign ID does not also identify its monthly period. Otherwise require a distinguishing combination of supported details. The sole candidate at a bank, equal amounts, nearby times or high retrieval rank are not proof.
3. Distinguish a complete scoped lookup from a failed or partial search. Do not create a duplicate merely because a query failed. An ambiguous assignment must not prevent an independently supported right. Never resolve an unknown subject by treating it as a wildcard.

Interpret “last month” relative to original source time and the applicable calendar, not the processing date. Distinguish earning period, actual delivery, use deadline and progress cutoff. If missing precision changes the binding, leave only that binding pending. The [ledger](State.md#specialized-ledgers) decides how a correctly bound older total affects the current balance.

## Decide

Apply the proof threshold to the proposed effect, not the message as a whole. Use existing business methods rather than emitting arbitrary field updates.

| Effect | Minimum evidence to submit | If incomplete |
|---|---|---|
| Discovery or update | Identifiable subject and concrete benefit in a permitted unit; attribution and scope for changed terms. | Preserve supported information as unverified where appropriate. Unknown restrictions cannot enable automated participation. |
| Enrollment | Clear personal success assertion from an attributable official source, with sufficient activity and registration scope. | An identifiable but incomplete activity can support partial tracking. Do not clear an uncertain period's prompt. A public auto-enrollment rule alone is not personal success. |
| Progress | Personal observation, correct goal and holder, unit, earning period, value role and applicable cutoff. | Keep the evidence. Never submit a goal, ordinary transaction, refund or achievement as a total. Submit a supported remaining gap as such, not an invented total. |
| Achievement or claim | Personal evidence of the specific outcome for the applicable period and tier. | Do not infer exact spend, completed claim or delivery. |
| Issuance versus award allocation | Actual personal delivery and supported quantity or item identity. Allocation additionally needs the earned award and tier. | Submit a supported issuance independently. If its newness is uncertain, the service must not inflate inventory. Keep ambiguous allocation pending. |
| Usage or balance | Attributable personal use or balance observation for the right instance or pool and period. | Preserve uncertain reports without promising an available balance. The service decides corroboration and debit. |
| Primary entry | Supported owner, applicable terms, purpose and region or original content. | Retain material without promoting a signup action. Launch capability is a separate platform check. |

### Choosing one follow-up

A question must refer to an answerable, consequential `Pending` item. Look for a small set of discrepancies: an unexplained personal completion, an unaccounted amount pair, a material exception or an entry with unused distinguishing evidence. Do not attempt to reconstruct every clause in Swift. Missing source content calls for retrieval, not another interpretation. A failed lookup calls for a retry. A bare code between two offers cannot justify forced selection.

Prefer a protectable personal outcome, then an actionable deadline, then a qualification or planning issue. Break ties by the earliest supported deadline and stable source order. If a more urgent issue lacks evidence, skip it when choosing the question. Do not create a separate queue for the remaining gaps.

| Evidence available | Optional request |
|---|---|
| Explicit action or amount relation | Ask one narrow question with thinking off. Allow unknown. |
| Interdependent calendars or exceptions | Test a bounded reasoning pass on that relation and its governing context. The [model policy](AIAnalysis.md#decision) owns the budget, not this contract. |
| Additional informative crop or caption | Ask for purpose and owner independently, including unknown. Never ask which code must be the signup code. |
| No distinguishing evidence | No inference. Wait or offer an actionable choice. |

### Scoped patch contract

The request identifies the original anchor and revision, the intended target or local subject, the applicable period or tier, the missing role and any inseparable companion values. This temporary address is the only use of a “fact slot”; reuse native business keys, not a generic persisted schema.

- The scheduler records the selected question with existing pending work before dispatch. One semantic follow-up per bounded revision, not per gap. Overlap, repagination or restart cannot reopen the same attempted gap. Technical retry repeats the same intent. Only relevant new evidence can reopen it automatically.
- The host discards a reply after revocation or source replacement. For changed business state, supply current candidates and preconditions. Run Validate, Bind and Decide again with no remaining semantic budget.
- Only the requested relation may be proposed. Omission does not erase a sibling. A threshold and its promised reward may belong together; a new grant cannot hitchhike on that request. A contradictory reading cannot overwrite an accepted fact. If evidence casts doubt on a prior fact, route it through [correction and review](../product/Records.md#correction-and-review).
- The business service checks that the target is still compatible and the requested field is still vacant. It decides whether an intervening edit means corroboration, no change, conflict or a stale request. Never replace an entire object with a second answer.

**Example:** A sender shares two offers. Bank A's pair is CNY 100/20; Bank B's is CNY 500/50. The primary answer omits B's pair. Request B's relation at B's evidence anchor. A reversed answer order cannot move the pair to A. A phone correction made during analysis cannot be replaced. The already supported offer for A does not wait.

## Commit and recovery

The host forwards submissions to the [shared business writer](State.md#transaction-sequence). A service may record a new fact, add evidence to an existing one, leave it unchanged, or stop on conflict. Only a committed receipt establishes success. Recheck scoped uniqueness, concurrent candidates and protected edits in the transaction; do not select a new target at save time. A changed binding returns for reconsideration without automatically invoking a model.

A two-item issuance and its proven settlement commit together or not at all. An unknown allocation is not a failed second insert: commit the complete independent grant and no settlement. Keep pending work, evidence and source-child dispositions recoverable with the transaction. No alert or sync effect for an uncommitted proposal. Manual actions, remote operations and ledger reconciliation never need to pass through the AI resolver.

`Pending` is not a task list. Expose a question only when a person can materially help. For example: “Two vouchers were recorded. Which December activity paid them?” Offer alternatives, neither and later. An unknown entry purpose can remain a material label. A provider timeout belongs in operations. Keep the effect, evidence, reason and resolution condition available under the [retention rules](../product/Records.md#retention-and-deletion).

## Acceptance probes

These are **proposed tests**, not results from the model pilots. Start with supplied observations and isolated real databases before adding inference. For each probe assert the reason, permitted and forbidden effects, follow-up count, review count, persisted state after restart and outgoing effects. Vary claim order, window boundaries, retries and late personal edits. Compare final bindings, not regenerated local identifiers.

| ID | Stimulus | Required result |
|---|---|---|
| RV01 | Model quotes “enrolled successfully” from “not enrolled successfully.” | Reject the positive assertion. No confirmation or reminder cancellation. No need to ask again about an explicit negation. |
| RV02 | Two issuers share a window; the proposed amount belongs to the adjacent issuer. | Refuse the cross-binding. Preserve the correctly supported offer. |
| RV03 | “Last month achieved; this month not achieved” arrives after another rollover. | Bind using original time. No achievement for the negative clause or the current processing month. |
| RV04 | A differently worded personal cumulative amount is unsupported by a narrow parser. | With known target and cutoff, permit a supported interpretation or targeted check; never treat a parsing miss as a zero. |
| RV05 | Sender A supplies the bank and B supplies the amount, including a quoted variant. | No new offer. A later self-contained poster from A may establish it once. |
| RV06 | Automatic enrollment is confirmed, the threshold is omitted, and the second response omits enrollment. | One terms request, preserve enrollment, no invented spend or grant. |
| RV07 | Two offers of the same kind, reversed reply order and a conflicting phone edit. | Patch only the reserved slot if vacant. Preserve the newer edit and other offer. |
| RV08 | “Two vouchers next week” followed by one actual two-item issuance, ambiguous award and later allocation. | No early vouchers. Two after issuance. Allocation never produces a third item or settles both candidates. |
| RV09 | Automatic enrollment poster, support code, follow code and competing headings. | Preserve materials. No unsupported primary entry or manual enrollment reminder. |
| RV10 | One unit with a missing personal status, missing offer terms and incomplete image. Retry after restart. | At most one semantic request for that revision. Preserve remaining gaps and attachment work. |
| RV11 | Protected earlier terms, new public version and old progress received after a newer total. | Keep the personal exception and latest applicable total. Recompute only applicable future periods. |
| RV12 | Candidate lookup fails, or a second plausible candidate appears before commit. | No guessed creation or settlement. Retry lookup or return stale for resolution. |
| RV13 | Crash between voucher inserts, then after commit before acknowledgement. | Roll back the first attempt. Retry yields two items and one settlement, with no duplicate external effect. |
| RV14 | A manual use is corroborated by an issuer notice; another device reports a possible second use of the last shared visit. | Count the corroboration once, preserve the disputed report and expose an uncertain balance. |
| RV15 | Previously ignored campaign produces an attributable personal right. | Record the right and its independent reminders unless muted; do not restart campaign tracking. |
| RV16 | An attachment arrives after its window closes, or after source revocation. | Revisit only authorized linked evidence. Revocation blocks new retrieval. No repeated personal effect. |

Then run the [prospective analysis comparison](AIAnalysis.md#verification-before-adoption). Measure incorrect automatic effects separately from valid withheld facts, technical failures and review burden. Report missed triggers and unnecessary follow-ups as well as gains. A wrong personal write or primary entry blocks that automatic path regardless of aggregate extraction F1.
