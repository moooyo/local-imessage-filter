# Action Proposal AP-0.1

**Experimental design · 2026-12-15 · Not an enabled writer or a replacement decision**

[AI V4](AIAnalysis.md) · [Lean Resolver V1.2](Resolver.md) · [Business services](State.md#command-contract) · [Evaluation](Evaluation.md) · [Row schema](ActionProposal.schema.json) · [Synthetic cases](ActionProposal.examples.json)

## Decision to test

Can one local 4B model propose **what to record and where**, with less maintenance than a second layer of semantic decisions? Use one small list of typed proposals instead of a document classification followed by extraction. Each proposal carries its own evidence. The model can suggest a target, including an unknown one. It cannot execute a command, replace a record or declare a transaction successful.

The useful distinction from an observation is the requested effect. For example, an observation says that a points balance was quoted. A proposal asks to record an as-of checkpoint on account A2, while a separate proposal records a dated change on A2. Neither requests a new final balance. The ledger still owns coverage. If the target cannot be distinguished, keep the evidence unbound rather than manufacturing a command.

This is an alternative to the V4 observation path. Do not run both paths in series. Keep the current [adoption baseline](AIAnalysis.md#verification-before-adoption) until a paired experiment supports a decision. Do not reuse the legacy [five-way decision](../../Sources/DealRadarDomain/Models/OfferStateMachineModels.swift) as the decoder: no default creation for unknown actions, no destructive merge and no combined completion-and-reward action.

## One request, bounded authority

1. **Host prepares.** Supply an immutable source revision, permitted blocks and local entry references. Retain governing clauses, time, ownership, quoted boundaries, new versus previously seen evidence and omissions. Bind a source-specific menu before inference. Supply only high-specificity [candidate context](AIAnalysis.md#inputs-and-retrieval) and applicable user corrections. Do not leak labels, account secrets, raw verification codes, persistent database IDs or the expected target.
2. **AI proposes.** Return one JSON object containing `actions`. Emit zero or more independent rows, not a narrative or ordered script. A routine notice can return an empty array. One offer with many conditions remains one offer. A claim right, later delivery and personal use require separate evidence. Omit irrelevant detail; never fill optional fields to make a row look complete.
3. **Host decodes.** Check the envelope and each row separately, canonicalize allowed units and references, and check source capabilities. Group related effects before allowing any commit. Do not read the language again to decide whether an issuer means something different. Preserve unresolved clauses and standalone evidence. The model's menu is not the security boundary.
4. **Bind and apply.** Where needed, retrieve scoped candidates with the newly proposed subject and references. Use an exact compatible binding if independently established. Otherwise ask at most one useful follow-up or leave the relation open. Submit eligible proposals to existing typed business methods with host-owned identity and preconditions. Only committed receipts enable projections, reminders and sync.

Zero or one semantic follow-up applies to the entire bounded revision, **not** each proposal. Technical retries repeat the original intent with a bounded budget. A repeated malformed result is failed work, not an invitation to keep trying. Do not require a 9B escalation, a second model in memory or a special historical pipeline. The initial-only 35B option obeys the same contract.

## The action menu

Use stable business verbs, not one action per bank, promotion mechanic or interface button. New and existing subjects use the same verb. The payload is specific to the verb. These are six adapter cases, not six new services. The English values in the examples are canonical test notation; compare a fixed localized rendering separately. A provider sees only the menu allowed for this source.

| Operation | Requested effect | Important distinction |
|---|---|---|
| `offer` | Publish a supported opportunity or contribute versioned terms to an existing one. | Never change participation, infer personal eligibility, follow a campaign or erase omitted terms. A weak lead uses `attach`. |
| `participation` | Record a scoped personal enrollment or qualification outcome. | Only an actual assertion about the relevant action, not an invitation, a conditional or an unrelated application. No spend, grant or renewal implied. |
| `measure` | Record a personal total, change, gap or balance with its business basis. | No direct balance assignment or inferred arithmetic. Distinguish cutoff from earning period. Ordinary transactions and refunds do not generate progress. |
| `benefit` | Record a supported award or right at its observed stage and for its stated object. | A draw right is not a prize; a credential is not wallet delivery; an existing right is not new issuance. No inferred award allocation. |
| `use` | Report an actual personal consumption against a known item or pool, or hold it unbound. | This reports evidence, never initiates redemption. A service order, assignment, review invitation or cancellation is not a use. |
| `attach` | Associate source material, an entry, a community report, usage guidance or a proposed relationship with a subject. | Does not mutate personal facts, force a merge, designate a primary action, execute a URL, reverse a debit or close an outstanding task. |

There is no generic `update`, `delete`, `setBalance`, `merge`, `send`, `execute`, `ignoreForever` or `askUser`. A no-op is a complete empty list, not a permanent ignore. A relevant but incomplete item can carry a source-backed subject or lead. Do not store every routine notice as a lead. The user's own manual commands, stops, corrections, confirmations and undo stay outside this protocol.

### Source profiles

| Source | Offered operations | Effect boundary |
|---|---|---|
| SMS and iMessage | All six may be proposed for a mixed message. | A transport or sender name is not proof. Personal effects additionally require attributable official personal evidence within the relevant scope. |
| Selected single-sender group window | `offer`, `attach` | No personal changes, including forwarded receipts. Preserve community provenance. Exclude ineligible quotes before inference. |
| Official-account article or other public material | `offer`, `attach` | Public rules and supported entry purposes only; no personal confirmation even if a page uses second-person wording. |
| Explicit Mac import | Only operations relevant to the selected import intent, as preview. | No automatic commit from a screenshot. Complex imports such as card catalogs retain their dedicated preview contract. |
| Phone operations, manual records, sync or restore | None | Use ordinary business services, never convert an explicit action to an AI suggestion. |

## Wire contract

The [schema](ActionProposal.schema.json) defines the strict shape of a **complete good answer**. It is not a prompt to paste into a 4B request. Use the `action` definition per row for recovery. Schema validity is not evidence validity. All identifiers below are disposable aliases in one immutable request. No code or account identifier appears literally in a proposal.

- `op` selects the typed method. `src` lists local block or region IDs, with the primary anchor first. Keep qualifiers in scope. Optional `subject` names a source-local subject when several actions describe it. Two distinct subjects in one block require distinct aliases or the relation remains unresolved. Subject is not authority to create or join objects.
- `target` is a typed candidate alias, `new`, `?` or `direct`. Each verb names **one primary target**. Offer and participation target a campaign; measure targets a goal, pool or account; benefit targets an award or an independently identified right; use targets an item or pool. Attach targets the object it explains. A benefit target is not by itself proof that an award was settled.
- `new` is allowed for a distinct offer or a newly identified participation record, not for an unknown target or an unavailable lookup. It proposes a subject, not an unconditional insert. `direct` means a standalone benefit with no asserted campaign link. `?` means the evidence is meaningful but a target is not established. It never means “first candidate.” An unallocated grant can still establish an independently supported right.
- Time is role-specific: `period` for the outcome's business period, `cutoff` for measurement coverage, `when` for occurrence or scheduled delivery as determined by stage, `validity` for the use window. Preserve literal expressions. Use `?` where required but not established. A relative delay is not a deadline. The host supplies source time and evaluates known calendars. Missing scope blocks only dependent changes.
- Numeric roles take original unit-bearing strings. No computed amounts. An amount without a known role stays in evidence. Use distinct fields for thresholds, amounts, rates, ceilings, counts and face values. Keep multivalued thresholds as discrete values; no implicit interval, stacking or multiplication. A typed term is a proposed relationship, not executable code.

Alias prefixes are host-defined: C campaign, G progress goal, A account, P shared pool, W award, R individual right, B evidence block, E entry or credential, S source-local subject. The prefix narrows the role; membership in the actual request is mandatory. The model may introduce S labels only to group assertions supported by the same material. A `measure` total or gap refers to a goal; a balance refers to an account or pool. An unbound measurement needs its owner and asset resolved from available evidence before submission. Do not send an unresolved amount to a default account.

For `offer`, each term carries the blocks for one threshold-to-outcome relation. Its `thresholds` are discrete literals, never a range. `qualifiers` identify governing material; `unresolved` marks evidence the represented payload cannot faithfully encode. Every nested source must be included in the enclosing evidence. An unsupported formula may remain visible without authorizing computation. An `attach` detail is descriptive text only, never parsed back into an operation. Free asset names preserve novel rights, not automatic entitlement types. Unknown units or semantics cannot silently select a ledger.

A concise illustrative answer for a qualification notice and a promised voucher, with candidate aliases already provided:

```json
{"actions":[
  {"op":"participation","target":"C1","src":["B1"],"outcome":"qualified","period":"last month"},
  {"op":"benefit","target":"?","src":["B2"],"asset":"voucher","stage":"expected","period":"last month","when":"next week","count":"2","face":"CNY 15"}
]}
```

The first proposal may establish qualification if C1 and its period are proven. The second preserves a promise, not inventory. The host must not assume C1 pays the award merely because both appear in one response. No separate user question is required just to keep the expected reward unallocated.

### Targets and new material

Prefer an existing alias only when the material discriminates that subject. An alias must belong to the supplied request, type, library and scope. A candidate is not evidence of the event. The host uses the target snapshot captured for this request; it does not reinterpret a stale alias after reordering a list. If the input supplies an explicit distinguishing reference, the service can verify it directly. If the choice turns on language rather than exact identity, the **model** proposes the relation, not an issuer-specific Swift scoring formula.

| Situation | Behavior |
|---|---|
| No candidates were supplied on the first call | Use `?` for a possible update and `new` for a supported distinct subject. Look up the subject after extraction. Only `new` can request creation of a campaign after a complete search. No match for `?` preserves the lead without silently changing the verb or intent. |
| A clear official receipt predates discovery | A distinguishable new campaign and period may establish partial tracking. Respect an explicit stop or permanent ignore. Do not require a full marketing description. |
| Multiple plausible records, no distinguishing evidence | Keep the uncertainty. Do not silently choose by recency, create a competing item, merge records or ask the model to choose at random. |
| Changed terms, possible duplicate or correction | Contribute scoped evidence. Suggest reversible grouping for weak similarity. Never overwrite protected values, bypass a confirmed split or delete the older version. |
| Missing, wrong-type or stale alias | Reject an invented reference. Recheck stale state against current candidates without changing the submitted target at save time. A failed lookup remains retryable work. |

**Worked binding trace.** An incoming notice confirms June qualification but does not provide an ID. With no candidates in the initial context, propose `participation` with `target: ?`, `period: June`, the supported name if present and its source. The host finds two June activities. If a distinctive alias in the original can disambiguate them, the single follow-up may return the same proposal with `target: C2` or `?`; only the target change is accepted. The scoped request fixes all other fields and identifies the original row by a host handle outside the generated JSON. An answer adding a grant or rewriting June is not a patch. If both alternatives remain plausible, do not update either. Do not ask again after restart. An independent balance on another account can still commit.

Rows are not a program: an earlier row cannot create C1 for a later row. For a genuinely new subject shared by several rows, use the same local `subject` and compatible targets. Resolve that subject once in a staged business request. A dependent row waits if the subject fails. Independent proven evidence may still be recorded. No persistent identity is derived from row position.

## Execution without a second language engine

The alternative under test moves the **semantic** decision to AI, not the business constraints to the prompt. The host binds a limited set of adapters to typed methods. The [writer contract](State.md#transaction-sequence) remains the only route to a durable change. Use the [minimum proof requirements](Resolver.md#decide) as acceptance criteria, not as a new translation service.

| Current responsibility | AP experiment owner |
|---|---|
| Interpret the source, propose the action, object, stage, scope and candidate | Model. Use evidence or state unknown. No confidence-based override. |
| Decode values and references, enforce source permissions and the request envelope | Existing analyzer adapter. Do not add token-specific vetoes or infer missing stages from keywords. |
| Check target compatibility, ambiguity, versions, protected edits, actor authority and completeness of a coupled effect | Typed service preconditions, rechecked inside the transaction. Do not reimplement candidate ranking. |
| Choose whether to ask about one missing relation | Existing scheduler, using unresolved host references, contradictory same-scope proposals, a stated unanswered qualifier or missing data required by an otherwise grounded effect. |
| Calculate ledgers, idempotency, allocation and future plans | Shared business services and planner. No model arithmetic and no generic field patch interpreter. |

The candidate does not require an independent semantic Resolver on the happy path. Its work cannot simply disappear: the adapter and services must still return per-effect accepted, unresolved or refused outcomes for evaluation, even when no such labels are generated by the model. Do not write the same validation policy in two places.

- **Low impact:** keep supported findings searchable, allow approximate presentation and preserve uncertain associations as reversible suggestions. Do not require a second pass for wording, category or incomplete decoration.
- **Consequential:** require source authority, positive evidence of the exact action and object, admissible target and effect-specific scope. A compatible alias and a syntactically valid citation alone cannot prove meaning. If evidence is inadequate, retain the proposed fact separately from confirmed state. Only surface a question when it matters and the user could answer it.
- **Outside the contract:** destructive merges, manual overrides, payment, external enrollment or redemption, outbound actions and silent balance assignment have no model operation. Unknown mechanics can remain searchable terms with explicit limitations; they cannot enable unsupported calculations or plans.

A wrong-but-well-formed claim may survive these checks. Neither a schema nor a second answer proves semantic truth. If a capability fails its [adoption gates](Evaluation.md#decision-and-execution-plan), keep that operation evidence-only or review-only, not a growing exception list for the affected bank.

### Partial failure, retries and follow-up

Reject duplicate JSON keys before decoding. Syntax failure, truncation, an invalid envelope or a missing response are operational failures, never a negative example. For a complete envelope, validate rows independently and identify coupled groups **before writing**. A malformed row with unclear scope holds any effect it could invalidate. Keep valid independent siblings. Do not discard a valid campaign update because a separate unrelated item failed. Same-scope conflicts remain unresolved; distinct months or distinct subjects are not contradictions.

The host owns operation IDs, batch boundaries and revisions. Deduplicate delivery by source component and immutable intent, then economic effects by business identity. Reordered rows, new model versions and overlapping windows are not new issuances. If a known batch of two vouchers fails between inserts, roll back both and its settlement. After a lost acknowledgement, replay the committed receipt. A second message may corroborate a use rather than debit it twice. A changed user edit invalidates only affected preconditions. No reminders, success, transfer or ledger effects from a failed transaction.

Use the [scoped patch contract](Resolver.md#scoped-patch-contract) for the only optional second call. Supply one host-selected anchor, the permitted operation and relation, relevant evidence, compatible candidates and unknown. Accept only the missing relation for that anchored proposal; a different operation, scope expansion, changed source permission, new sibling or stale revision cannot hitchhike. Reuse accepted work. Never replace the entire list or ask for a fact absent from the evidence. Omitted rows do not retract prior work. The host records the budget before dispatch. New actual evidence, not retry or repagination, can open a new bounded revision.

## What the first slice can prove

The companion examples are synthetic, not copies of private messages. Their checks describe behaviors to verify separately from parsing. The first profile tests text evidence, action selection, local aliases and a narrow subset of terms. It does not establish comprehensive condition logic, complete visual understanding, correction policy, issuer trust, automated booking reversals or a general-purpose command language. Complex or unsupported clauses stay attached with `unresolved` and cannot silently authorize dependent effects. The [V4 relationship cases](AIAnalysis.md#relationship-checks-before-automation) remain required.

1. Prove shape and source/alias rejection with negative controls. Then exercise real Swift adapters and typed services against disposable records. Include missing response, a valid empty control, same-scope contradictions, binding versus credit, delayed evidence, replay and partial commit faults. Keep examples of explicitly successful personal operations as well as negatives.
2. Compare V4 observations plus Lean Resolver against AP plus typed preconditions. First fix the model, available context, candidate budget, evidence permissions, normalizer, writer and planner. Run 4B-4bit and 4B-8bit independently, then 9B as a reference. Give each path the same follow-up budget. Do not feed expected targets or scorer tags into a prompt.
3. Evaluate correct automatic outcomes, false personal effects, wrong merges, held good evidence, missing and unnecessary follow-ups, human questions and end-to-end cost. Count new issuer-specific branches, exceptions, prompt growth and duplicated validation. Include unseen issuer and wording variants. Reversible imperfections matter less than ongoing rule maintenance or incorrect irreversible effects.
4. Keep AP only if it reduces actual maintenance or review work without losing material coverage or violating a personal invariant. If the difference is just the name of a JSON field, keep V4 and do not add another abstraction.
