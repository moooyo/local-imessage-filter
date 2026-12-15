# Rewards Filter — Local AI analysis

**Historical proposal · Revision 4 · 2026-12-15.** The [AI recognition pipeline](../AI_ARCHITECTURE.md) supersedes this observation protocol and call budget. Retain the examples for comparison.

[Architecture](../ARCHITECTURE.md) · [Acquisition and planning](Processing.md) · [Business state](State.md) · [Acceptance](../product/Acceptance.md)

## Decision

Design for **one local 4B model, one primary extraction and at most one targeted follow-up per bounded input revision**. Change the unit of interpretation from a message label to an evidence-backed assertion. Change the unit of authorization from an assertion to a proposed business effect. Keep identity, balance arithmetic and the decision to write outside inference.

A message can advertise a rule, report a previous award and mention a balance. One answer can expose all three without producing a complete activity or a sequence of lifecycle transitions. Conversely, several notices can corroborate one occurrence. Prioritize broad discovery before preference filtering, but require attributable personal evidence for personal automation. Protect supported work even if an unrelated clause fails.

V4 keeps [Lean Resolver V1.2](Resolver.md), the [writer](State.md#command-contract) and the scheduler. It replaces the assumption that a flat status list or a complex output schema can stand in for all three. No permanent classification stage, four-way model fan-out, free-text-to-JSON conversion pass, confidence vote or universal fact database.

| Decision | Proposed starting policy | Status |
|---|---|---|
| Daily model | Evaluate Qwen3.5-4B-4bit and Qwen3.5-4B-8bit as primary standalone profiles, thinking off. Use Qwen3.5-9B-6bit as an independent comparison. | Candidates, not a final production selection. No simultaneous residency, provider escalation or network fallback required. |
| First history scan | Optionally substitute 35B for historical work on initial setup only. Keep the same source restrictions, contracts, validations and writer. | Operating constraint. A fresh library must work without any larger-model output. |
| Screening | No irreversible generic AI prefilter in the baseline. Evaluate screening only for high-volume, text-only group windows. | Experimental. Do not filter SMS, attachments, articles or manual submissions through a group classifier. |
| Semantic follow-up | One small no-thinking question for a missing explicit fact **or** one bounded interpretation of a difficult clause using up to 512 thinking tokens. | Experimental routes. Neither 256 nor 1024 nor universal 512 is a default step. |
| Evidence | Preserve original locators, scopes, corroboration and corrections. The model does not supply permanent IDs. | Required independently of model quality. |

The initial scan is ordinary processing of older inputs with resumable coverage, background priority and suppression of obsolete effects. It is not a training run, a template-generation pass or a separate knowledge service. A later model upgrade uses [isolated reanalysis](../product/Records.md#correction-and-review), not scheduled full scans or a dependency on 35B.

### Maintenance boundary

**AI owns changing language and business interpretation. Swift owns stable constraints and execution.** A new issuer, slogan, exception, date phrase or reward combination should normally require no application change. Do not move a template library into prompts, configuration, or a list of follow-up triggers. Keep a short task contract and supply only relevant, authorized evidence and scoped corrections.

- The model separates mixed clauses, interprets prerequisites and exceptions, relates values to outcomes, distinguishes a condition from a receipt and proposes how the pieces fit together. When given candidates it may propose a match, a distinction or no defensible choice, with evidence. A candidate alias is not permission to merge.
- Express a new offer as data using existing operators. For example, a monthly cumulative threshold with a capped percentage reward and a later draw is a composition, not a named campaign handler. The model supplies the basis, rate, cap, separate chance and time roles. Swift evaluates supported operators against confirmed inputs; it never executes generated code or invents an unsupported calculation.
- If a mechanic cannot be expressed, preserve the source-backed benefit and the unmodeled condition. Allow discovery when supported, but withhold plans or mutations that depend on the missing meaning. Do not require a new rule just to make a new offer searchable. Add an operator only when a reusable calculation or state transition genuinely requires different behavior.
- For a miss, first add a regression contrast and inspect evidence availability, interpretation and the resulting effect. Fix wording errors with the model contract or scoped correction examples, not issuer-specific branches. Fix a broken invariant once in the shared service. Never export answer-key labels as production rules. The same approach applies to user corrections: correct an outcome, not a regex; reuse only within the confirmed scope.

A structurally valid model answer can still misread a condition. Swift cannot independently establish arbitrary language meaning by checking a citation. Measure that residual error on unseen templates. Hold unsafe effects when support is insufficient; do not silently replace semantic failures with brittle text filters or route every uncertain detail to the user.

### Tolerating imperfect interpretation

Optimize for useful unattended work with low maintenance, not perfect field completion. Occasional misses, extra discovery candidates, approximate summaries and wrong reversible categories are acceptable trade-offs. Keep recognizable offers searchable with visible uncertainty and source evidence. Use tentative display grouping rather than a destructive merge. Reconsider on new evidence or an ordinary user correction. Do not ask a second question, create a review task or add a rule solely for a missing descriptive detail.

Reserve extra work for a decision that matters. If uncertainty changes which offer to act on, a deadline or a personal record, keep the supported parts and defer only the dependent effect. Ask the model once if the evidence could settle it; otherwise wait. Interrupt the person only when a timely, consequential decision needs their input. A tentative label must not establish enrollment, cancel a confirmed reminder, change a balance or overwrite a correction. This is a tolerance policy, not a numeric acceptance threshold.

## From answer keys to responsibilities

The [evaluation answer key](Evaluation.md#what-to-label) describes outcomes, not a list to paste into a prompt. Assign each obligation to the earliest boundary that can check it. Inspect downstream consequences too. An erroneous model claim blocked by Swift remains an interpretation failure but is not a committed mutation.

| Question in a reference case | First responsible boundary | What the model must not be asked to assert |
|---|---|---|
| Is this an ordinary control, an incomplete case or a disputed label? | Evaluator separates input description from the expected output and score scope. | Its own reference class, expected answer, review state or whether it passed. |
| Which sender, revision, original region, code or link exists? | Material builder assigns source-local anchors and preserves originals. | A fabricated identifier, literal credential, source trust level or launch capability. |
| Who is the subject, what happened, under which condition and when? | Model interprets the clause, including modality, object, evidence and related values. | Whether the person owns a matching product or a particular database record exists. |
| Is the value representable exactly at that location? | Swift adapter checks shape, locator, unit, scale, precision and range boundaries. | A calculated difference, guessed count, implied period or synthesized conversion. |
| Does evidence authorize this action on this target? | Resolver checks capability, contradiction, binding, ambiguity and missing prerequisites per effect. | Permission to update a personal record, suppress a reminder or choose a target by rank. |
| How many items or debits actually exist after the operation? | Business service reconciles identities and checkpoints; independent reader verifies the committed result. | A final balance, deduplication decision, transaction success or the expected number of records. |

Keep private keys, locators, answers and review mappings in a separate local evaluation root. Retention of a key does not imply a source snapshot, authority to read new material, ongoing capture, or permission to inject reference labels into analysis. Check coverage and evidence availability before replay. Missing, stale or disputed information limits the claim; do not silently substitute similar material.

## Runtime contract

Use the existing Mac process and local library. The names below describe boundaries, not new packages, agents or persistent workflow stages. Ordinary work should take one model request; duplicate delivery and deterministic user actions need none.

| Owner | Input and result | Boundary |
|---|---|---|
| Material builder | Authorized source revisions to a bounded analysis unit | Preserves original document, quote, time and image boundaries. Does not decide promotion interest or deduplicate ownership. |
| Context lookup | Explicit anchors before inference; indexed candidates after extraction | Supplies references and discriminating fields, not answers. Lookup unavailable is not the same as no matches. |
| Analyzer | Source-specific interpretation and lossless response normalization | No business effects or guessing missing semantic roles. |
| [Lean Resolver V1.2](Resolver.md) | Validate evidence, bind the target and decide per effect | Return `Submit`, `Pending` or `Reject`, plus at most one optional question for the unit. No writes, ledger or model calls. |
| Business services and planner | Apply the same business rules as manual and sync operations | Own deduplication, protected edits, reconciliation and [atomic writes](State.md#transaction-sequence). Derive eligibility and schedules from committed facts. |

The [local scheduler](Processing.md#capture-and-work-scheduling) handles retries, cancellation, coalescing and priority. Use separate request contexts even when the server batches execution. No routing or semantic decision depends on the order in which requests finish.

## Route by source

| Material | Primary path | What cannot be inferred |
|---|---|---|
| Incoming SMS or iMessage | Process the full message, including mixed payments and independent offers. Allow public terms and separately attributed personal claims. | A sender name, invitation, purchase or refund alone never establishes enrollment, spending progress or receipt. |
| Selected group | Process a [single sender window](Processing.md#sender-windows). Extract self-contained opportunities, attributed guidance, corrections and entries only. | No personal operations, even from a forwarded bank message. No completing another sender's fragments via quotes, retrieval or batching. |
| Official-account article | Use text and media supplied by wx-db. Preserve section boundaries and applicable shared restrictions. | Public availability does not establish a personal entitlement. Do not independently fetch missing article text. |
| Other public documents | Retrieve appropriate informational sources on Mac. Separate terms, footnotes, examples and dates. | No executing enrollment, claim or redemption URLs. Product research requires an explicit request. |
| Manual Mac import | Use the suggested intent and a preview. Present separate proposed records for mixed materials. | A drop target does not establish ownership. Do not silently apply a screenshot or move it to another target. |
| Phone | Sync explicit manual records as records. An explicit text question uses a read-only Mac query; a correction uses a confirmed diff. | No AI material upload, background extraction of synced photos, or on-device inference. |

Choose the **smallest safe output profile by provenance**, not by a model guessing the whole message type. For a short SMS, send the complete material once with clause boundaries, preserving headings, exceptions and qualifiers. A routine payment, opt-out footer or verification clause cannot veto an independent benefit. Use an opaque reference in place of a code or protected identifier; do not remove neighboring economic evidence. Record a coverage gap if preparation cannot separate those roles. Concurrent requests stay independent.

For a group, do not supply personal mutation labels. Accept only public terms and scoped community context, including corrections and entry purposes. A personal claim returned despite that restriction is inadmissible as a personal observation; never relabel it as an offer. Keep valid independent terms. A community report may still be relevant as attributed feedback. One speaker can describe several unrelated activities. A condition and reward require a supported same-offer relation even within a single window.

The adapter records the channel and source identity. Swift checks those capabilities both when constructing the output profile and when accepting the result. A forwarded document may independently support an official rule if verified, but a participant's statement about it is community evidence. Exclude ineligible quoted fragments from the share's evidence pool, not just from its prompt instructions. Never retrieve another participant's missing half to make a group offer look self-contained. Consolidation of independently supported reports happens **after** recognition.

Skip inference only when the same delivery and component revision already has a durable disposition, or a separately validated deterministic path accounts for the whole input. Reusing OCR or a public article is not reusing its personal effects. Equal text on two deliveries does not establish the number of grants. New captions, recovered media and corrections invalidate the affected interpretation.

## Inputs and retrieval

The host owns the run ID, input revision, source permissions, effective model profile, attempt count and business revisions. A request contains only the parts needed for interpretation:

- Stable local block references, authored versus quoted status, text or crop, original order, source time and available date precision. Keep the surrounding sentence and section accessible to the resolver.
- New components versus prior context. An old block may explain a newly completed claim; it is not a new usage or issuance.
- Optional candidate aliases, applicable versions, periods, relevant goal or award details and explicit distinctions. A candidate is not evidence of what a new message asserted.
- Permitted claim kinds and field definitions. Always allow empty, unknown, new and ambiguous outcomes. Do not inject interest exclusions or the expected answer.

**Before extraction**, include only high-specificity anchors: an explicit manual target, an issuer-scoped activity identifier, a verified matching entry or earlier accepted results from the same sender window. A common issuer by itself is a search hint, not a reason to supply that issuer's whole catalog. Keep candidate text distinct from the current evidence. For a new group share, require its subject and benefit to be supported without those candidates.

**After extraction**, use the observed issuer, item identifiers, offer terms, dates, units, account clues and business role to query SQLite. A late payout searches unsettled older periods, even after campaign expiry or marketing ignore. An enrollment receipt may identify a new partial tracking record. A balance searches the appropriate account or pool, not similar offer titles. Consider alternatives and no match. If retrieval failed, do not act as if the candidate set were empty.

Use explicit merge/split constraints and personal corrections within scope. Retrieve historical mistakes as guidance only. Default to exact anchors, structured indexes and FTS. Add semantic retrieval only if measured candidate misses warrant it. No permanent group topics, independent AI memory database or general field dependency graph.

## Observation protocol

### Four projections, one answer

Use a sparse list of claims. The following four families describe **Swift-side meaning**, not four mandatory arrays, model calls or persisted tables. A provider may use a small finite localized tag that implies family and role. Do not repeat the tag in a prose summary. The adapter must preserve the same distinctions whichever wire form wins. [B+](ObservationBPlus.md) and the [value-reference protocol](ObservationProtocol.md) remain experiments, not required decoders.

| Projection | Minimum useful interpretation | Limit on authority |
|---|---|---|
| **Terms** | An opportunity or conditional rule. Identify subject, prerequisite, basis, outcome and any explicitly related tiers, limits, time or exceptions. A weak lead may lack a complete relation. | Can support discovery, not personal success, current eligibility or inventory. Do not turn a weak lead into a plan. |
| **Event** | An assertion about a named action and its object: enrollment, qualification, claim, delivery, use, expiry or change of status. Distinguish actual, explicitly negative, failed, expected and conditional. | The observed stage is all that is proposed. A promised grant is not claimability; a draw right is not a prize. A conditional event belongs in terms. |
| **Measure** | A personal cumulative total, independent change, remaining gap, available stock or other checkpoint, with exact unit, applicable owner, time role and cutoff when stated. | Never compute another observation. A balance is not a delta. A monetary transaction is not campaign progress. |
| **Context** | A service milestone, linked entry, credential purpose, option, instruction, attribution, disclaimer, community correction or unresolved qualifier tied to evidence. | May explain, restrict or relate another claim. Cannot by itself establish a debit, grant, primary action or participation. |

The model identifies **meaning and attachment**. Each proposed assertion cites one or more local evidence blocks and one local subject. A single unambiguous subject can use its own block as the implicit subject; multiple subjects, tiers or items in a block need distinct local links. Link a qualifier to its subject or leave it unassigned. Do not distribute it across siblings. A literal taken from one block cannot be attached to another activity merely because the value occurs there too.

| Information | Compact request and response rule |
|---|---|
| Identity and assertion | Ask for the relevant object and relation, not an entire record. Preserve who is affected, whether the statement is factual, conditional, expected or denied, and which action the verb modifies. A successful application is not successful campaign enrollment. |
| Time | For period-sensitive outcomes require an explicit time binding or an explicit unknown in the candidate protocol. Distinguish enrollment window, earning period, measurement cutoff, scheduled delivery, actual credit and expiry. Missing required scope blocks that effect unless independently established. |
| Values | Emit a short exact literal, including unit or multiplier when useful, with its semantic role. Keep amount versus count, per-item versus aggregate, cap versus realized value, percentage versus money and range versus list distinct. Do not generate every number in a message. |
| Relations | Use local subject, tier, entry or option references only when required. One-to-many and many-to-one relationships survive reordered answers. No model-generated persistent identity. |
| Unknowns | Omit irrelevant fields. When an applicable binding is unknown, preserve that distinction from denial or zero. If a condition is outside the representation, retain its evidence as unresolved and suppress only dependent actions. |

For a small model, test a JSON envelope with a single list, short source-local references and a discriminated payload. Example below uses synthetic English notation to illustrate a candidate, not a production schema. B1 says that a single CNY 180 purchase at a named shop gives a chance to win up to CNY 30. B2 confirms the recipient qualified for that campaign last month. B3 reports an 80-point change for last month, a 620-point balance as of today and exchange instructions for a club account. Each field belongs to only one assertion; there is no natural-language conversion pass.

```json
{
  "claims": [
    {"src":"B1","kind":"terms","subject":"shop","basis":"single_purchase","threshold":"CNY 180","outcome":"draw_chance","cap":"CNY 30"},
    {"src":"B2","kind":"event","subject":"shop","object":"qualification","state":"confirmed","period":"last month"},
    {"src":"B3","kind":"measure","subject":"club","role":"delta","value":"80 points","period":"last month"},
    {"src":"B3","kind":"measure","subject":"club","role":"balance","value":"620 points","cutoff":"today"},
    {"src":"B3","kind":"context","subject":"club","role":"exchange_guidance"}
  ]
}
```

Here `shop` and `club` are local aliases for separately grounded subjects, not a campaign or account ID. No row proves that a draw was won or points were redeemed. The host resolves the relative time; the points service checks whether the balance includes the change. Do not create an enrollment from qualification. This representation must be compared with the simpler localized and English baselines; it is not evidence that a 4B model fills all fields reliably.

Examples of **projected** output below are illustrative, not a provider wire format. The host supplies the block IDs and can resolve the original text. Missing values stay unknown. An empty result is terminal only for a complete, valid input with no remaining material or consequential uncovered cues.

| Evidence | Separate claims | Not authorized |
|---|---|---|
| B1: The user qualified last month. B2: We have automatically enrolled you this month. B3: Spend CNY 7,600 to receive a CNY 120 voucher. | Achievement for the previous period from B1; organizer-managed mechanism and actual enrollment for this period from B2; threshold 7,600 and promised face value 120 from B3. | Actual progress of 7,600, a delivered voucher or settlement of last month's award. |
| B4: Two CNY 25 vouchers will be issued next week. | A promised batch with a relative time expression. | Issuing two usable instances today or inventing a precise deadline. |
| B5: Two CNY 25 vouchers have been issued. The source identifies the user but not the earning campaign. | One personal issuance with quantity two, subject to duplicate and issuer checks. | Choosing between two outstanding campaigns by recency or settling both. |

Record modality, prompt and model version, source and input revisions, omitted context, validation reasons, completion status, usage and timing where actually supplied. Apply [retention rules](../product/Records.md#retention-and-deletion). A model answer and an audit trace are not independent evidence.

### Normalize before resolution

The analyzer adapter may unwrap a supported container shape with no duplicate keys, normalize explicit units and exact number forms, or recover a unique original locator while retaining the source text. It may separate an explicitly typed companion claim only if its role, subject and supporting evidence survive intact. Never promote stray fields to facts by guessing what they mean. In particular, a pair of numbers attached to an enrollment claim does not itself establish offer terms. Preserve the discrepancy for a scoped check.

Use decimal arithmetic and checked scale conversions. A literal ten-thousand multiplier must survive normalization; two thresholds separated by a list marker are not an interval. Preserve the original percentage basis and a separate monetary ceiling. A native unit that cannot be identified is not silently converted into points or money. Do not strip a prefix or suffix that distinguishes a price, minimum, currency, coupon or maximum. The host reads literal references from the supplied material; never expose verification codes as reward credentials.

A timeout, truncated answer or undecodable envelope is failed work. In a complete envelope, isolate an invalid claim without discarding valid independent siblings. Track which evidence a rejected row could invalidate. Missing a material exception holds the affected rule, even if its amount parses. Unknown labels are not guessed into the nearest known event. A valid empty answer is not a license to forget pending media or open sender-window context.

## Validation and decisions

[Lean Resolver V1.2](Resolver.md#boundary-and-contract) defines the dispositions and minimum proof. The model interprets language. Swift checks source permissions, evidence anchors, scopes and contradictions; a keyword can signal doubt but cannot establish a positive or negative event. Rejecting an issuance does not prove a future payment. A missing or misplaced citation is not necessarily a false claim.

A single notice can support submitting an issuance, leaving its allocation pending and rejecting an unsupported signup entry. Business services decide whether a submission creates a record, corroborates an existing fact, changes nothing or conflicts with newer state. These are not additional resolver dispositions.

### Relationship checks before automation

Apply the following tests to **independent effects**, not to headline message classifications. The scenarios are generic acceptance patterns. Preserving evidence is not a decision to add a new wallet feature, reservation workflow, interest default or automatic reversal policy.

| Relationship | Interpretation and binding | Writer or planner invariant |
|---|---|---|
| Similar notices with distinct credentials | Host captures two separate issuer-scoped references. Model describes purpose and supported achievement. Same face, link or wording is not identity. A replacement remains possible. | Keep both evidence anchors. Do not merge away one, assume both currently usable or credit the destination wallet without proof. Corroborate a later delivery against the right item before considering another grant. |
| Return between nearby service orders | Distinguish cancellation from an explicit report of a returned right. Related times or matching display names do not identify the original order. | Preserve the report. No new issuance or automatic increment. Reconciliation would require an authorized policy, a proven prior debit, exact pool, quantity and period, an uncovered change and a replay-safe identity. |
| Service communications | An order, assignment, reservation and feedback invitation are context, not confirmed economic uses. A service notification can contain an independent offer. | No per-message deduction, guessed completion or enrollment. Only a manual record or unambiguous official usage evidence can establish use. |
| Change and balance together | Separate earning period, dated change, as-of checkpoint and example conversion. Verify the same holder, unit and pool. | Apply [coverage rules](State.md#specialized-ledgers) once. No addition to a covering snapshot, subtraction to invent a prior balance or conversion of an example into actual usage. |
| One existing right, several options | Attach options to one evidenced right. The number of options does not establish quantity, mutual exclusivity, pool size or cost. | Preserve a supported right and its terms without multiplying inventory. Leave consumption rules and independent availability unresolved until proven. |
| Multiple thresholds and possible prizes | Preserve discrete threshold-to-outcome relations and scales. Separate the claim condition from a later draw, guaranteed value from chance, and earning from draw time. | No continuous range from a list, invented stacking or draw count, inferred enrollment, claim or payout. Plan only independently supported occurrences. |

For example, a notice with two alternative draw thresholds and a separate points-coupon threshold needs three threshold roles. Preserve the two draw values as an explicit list under their shared outcome if the text permits it. Do not create two draw rights. If the model captures only one threshold, retain the independently supported coupon rule and leave the incomplete draw relation out of automatic planning. Conversely, a claim of actual enrollment alongside an explicit denial in the **same** scope cannot be resolved by keeping the first parseable row. Hold the disputed effect; keep unrelated valid siblings. Different periods are not a contradiction.

## Targeted follow-up

An optional question belongs to a specific pending gap, not to the whole answer. The [selection policy](Resolver.md#choosing-one-follow-up) limits the question to evidence that can help. The local scheduler enforces the cap across retries and overlapping windows. A second response goes through normalization and the same resolver with no further semantic budget. Apply the [scoped patch contract](Resolver.md#scoped-patch-contract); do not replace an entire record. A later genuine correction uses [protected review](../product/Records.md#correction-and-review).

| Condition | Host behavior |
|---|---|
| Complete answer, unrelated content and no unresolved input | Finish that revision without a new business record. Do not classify an open sender window as permanently closed. |
| Unreadable envelope, interrupted inference or unavailable lookup | Record a technical failure and retry within the existing budget. Do not label it negative, start a new semantic pass or loop on a deterministic shape failure. |
| A relevant clause is clearly present but its consequential role is missing, contradictory or unclear | Ask the same resident model about one relation and its governing context. Include allowed answers and unknown, not the desired answer. Prioritize personal harm over filling decorative fields. |
| Missing document, unknown account, ambiguous target with no new distinguishing clue, or unresolved user preference | Wait for evidence or show a scoped question only if a person can help. Do not ask the model to guess. |
| Reply is stale, expands scope or omits another accepted fact | Ignore out-of-scope changes, revalidate binding against current state and preserve accepted siblings. No extra semantic budget. |

**Worked trace.** A personal notice for an identified period confirms automatic enrollment and describes a CNY 7,600 threshold for a CNY 120 reward. The first answer identifies enrollment, misses the terms and wrongly reports a delivered voucher. Submit the supported enrollment, reject the unsupported issuance, and leave the terms pending with one question about the amount pair. When the second answer supplies the missing terms but omits enrollment, submit the terms only. A service rechecks applicable revisions and any intervening phone edits. Neither pass establishes actual spending or a delivered voucher.

## Visual evidence

Keep the original, OCR blocks, decoded payloads, crops and transforms separately. Assign stable region references. Prefer native Vision for literal code values and initial layout; the model may describe a region but never invent its payload. Use OCR and coordinates for legible text. Inspect original pixels or an expanded crop including headings, captions and shared footnotes when layout or literal recognition is uncertain. Do not require two visual calls on every image.

Evaluate each code against four separate questions: **what was detected, which offer owns it, what action it serves, and whether it can actually open**. Allow enrollment, claim, redemption, lookup, support, follow, referral, reference and unknown. A support or follow caption disqualifies a signup interpretation. Automatic enrollment is not evidence that a nearby code is a signup link. A code between two offers may have no defensible owner. If geometry clusters codes separately from their headings, require supporting context rather than pairing by array order.

An independently proven entry can remain a community-sourced reference. Unsupported or conflicting purposes stay in materials without a primary action. An unavailable mini-program path gets the original image or instructions, not a fake URL. Dynamic credentials are not guaranteed offline. A user-supplied screenshot of cards or progress produces a reviewable proposal, not an authoritative receipt.

## Evidence behind the proposal

The following earlier local oMLX pilots used synthetic examples, not private messages. Round 2 compared Qwen3.5-4B-8bit and Qwen3.5-9B-6bit. Text runs used temperature zero and four concurrent independent requests. Facts were scored as exact type, organization and value tuples; F1 combines precision and recall. These measurements do not establish issuer identity, period attribution, actual user actions, production latency or battery cost.

| Observation | Design consequence |
|---|---|
| In round 1 a universal screening prompt dropped an actual enrollment on one 4B variant and a claimable reward on the other. The group-only noise probe had just four positive windows. | Do not gate personal messages on screening. Require representative group evidence before enabling a filter. |
| With thinking off and an experimental Swift gate, 4B matched 82/104 complete text cases and 22/33 personal facts; 9B matched 89/104 and 29/33. Of 57 positive inputs, only 35 and 42 respectively were exact. | Use 9B as a comparison, not a trusted writer. Test both standalone 4B profiles and measure sustained resource cost. |
| On 12 selected difficult cases, 9B improved from 10/12 to 12/12 after validation at 512 tokens. On 24 different examples it stayed at 21/24, taking 123.73 seconds instead of 14.17. | Never enable long thinking universally. A better total on a selected panel is not a monotonic improvement. |
| Replaying a cue-based policy on the 24 examples selected five 9B follow-ups, yielding 23/24 with replacement. A later, post hoc missing-kind-only merge scored 24/24. | Test scoped patches prospectively. These are offline simulations, not measured online routing or a release accuracy claim. |
| Targeted issuance questions were exact on 16/16 per model. Targeted signup-code selection recovered five positives but also falsely selected nine codes on 4B and six on 9B. Both routes on both models mislabeled a follow code in a synthetic image. | Use different questions and acceptance criteria for personal status and visual entry purpose. Forced code selection is unsuitable. |
| Injected examples bypassed the experimental gate via truncated negation, adjacent issuers and the wrong month. | Check original context and target scope, not just a model quote. Add negative controls for each bypass. |

### Alternative to compare

[Action Proposal AP-0.1](ActionProposal.md) tests whether the same model can propose typed actions and candidate targets directly. It is a parallel experimental design, not a second pass over the observations above. Compare it with V4 plus Lean Resolver using the same evidence, business services, user protections and question budget. A successful schema check alone cannot select either design.

### Adoption path for V4

Use [the evaluation contract](Evaluation.md) rather than a single model score. Localized finite labels and matching-unit normalization are starting candidates, not a production default. A full natural-language rewrite and a second general conversion both create additional opportunities to lose numbers or scope. Start with direct structured output. Keep the private development key separate from the application and from unseen evaluation families.

1. **Fixed inputs first.** Exercise each relationship above with known observations, conflicting siblings and reordered arrivals. Include an ordinary negative, a mixed verification and offer message, an invitation with conditional success wording, a true receipt, a late grant and a failed write. Validate both resolver decisions and the actual reopened library. Missing positive controls block any claim of reliable automation.
2. **Instrument the real adapter.** Bind each evaluated obligation to a normalized field, an evidence check, a per-effect decision or a persisted outcome. A grader-only description is not a required generated field. Label unavailable or disputed dimensions explicitly. Never read reference obligations in the production adapter. Do not use a trial-specific vocabulary to silently replace unsupported semantics in the scorer.
3. **Run prospectively.** Replay the same available evidence on fresh independent libraries, then compare unseen families and authorized shadow samples. Declare the affected source and capability; measure recovered valid claims, unsafe proposals, actual effects and unnecessary review. If only the decoder has been tested, record exactly that boundary. Do not activate personal changes from a replay score.

## Verification before adoption

First verify the [scorer and deterministic business slice](Evaluation.md#implementation-sequence). The next routing experiment should exercise an actual router, not look up the better answer from two stored completions. Freeze the source profile and downstream checks. Test localized versus English tags first, then source restriction, explicit scope, relation grouping and constrained decoding as separate factors. Compare unscoped and scoped outcomes and report a confusion matrix for event substitutions, not just a decline in false receipts. Do not infer a winner from a single month or from agreement across models. Freeze new ordered examples and their labels separately. Compare the same off-only path with bounded question answering and missing-slot patches on each independent daily model. Keep a fixed-budget control on the same subset. Evaluate optional group screening separately from server batching. No 35B dependency or expected target in the daily context.

| Episode | Required observation |
|---|---|
| Interleaved senders, quoted text, a negative first window, delayed poster, changed batch boundaries and restart | One self-contained share produces one activity; fragments from different senders never do. A late attachment can enrich it exactly once. |
| Two same-kind offers and one missing threshold, plus a differently scoped official update | Patch only the intended offer, not the first record of that kind. A superseded revision cannot commit. |
| Invitation, negated success, completed automatic enrollment, threshold versus actual progress, future issuance versus receipt | Verify exact personal changes and forbidden effects, including intermediate writes and requests. A correct final summary cannot excuse a temporary false grant. |
| Two identical-value vouchers, failed write, replay and later personal use | One award allocation, two items, one remaining; no false success or duplicate debit. |
| Two codes with reversed order, a follow code, a support code and a poster with no valid entry | Verify actual decoded identity, offer, purpose and the visible action. An unsupported code never becomes a primary action. |
| No model, unavailable lookup, denied source, malformed output or time limit | Preserve manual work, expose actual coverage and pending information, and stop within the configured budget. |

Measure end-to-end timely recall, missed personal facts, unsupported writes, wrong primary entries, suppressed correct facts, review volume, invocation count, generated tokens, queue delay, latency and resource usage by source. Report trigger misses, unnecessary follow-ups, facts recovered and previously correct facts lost separately. Run the [release journey and regression gates](../product/Acceptance.md#release-journey) with real isolated persistence and observed effects. A single confirmed unauthorized personal change or wrong primary entry blocks that automatic path, regardless of aggregate F1.
