# Rewards Filter — evaluating AI-assisted business outcomes

**Design proposal 1.0 · 2026-12-15** · [Architecture](../ARCHITECTURE.md) · [Product acceptance](../product/Acceptance.md#release-evidence) · [First executable slice](Delivery.md#first-executable-slice)

This is a specification for the next evaluation runner, not a claim that it exists, a release approval or permission to capture personal data. The [PRD](../PRD.md) defines correct behavior. A protocol, a model or the current implementation cannot redefine it.

> Apply these evaluation methods to the [AI recognition pipeline](../AI_ARCHITECTURE.md#verification-and-delivery): UI-first 8-field `Discover`, host-prefiltered `"NONE"`-enum `Match`, on-demand `Compose`, 9-category `FactRead`, purpose-specific `Extract` (including Vision per-QR attribution), and the shared deterministic Swift Evidence Guard. Historical [RV01–RV16](Resolver.md#acceptance-probes) remain useful business counterexamples, not a required central Resolver.

## Decisions this evaluation must support

For each **source × capability × model profile**, decide whether to keep the incumbent, try a candidate in isolation, allow a review-only path, or recommend a particular automatic operation. Passing discovery does not authorize a personal update. Never choose an implementation by one blended score.

Answer three questions in order:

1. **What must never happen?** Observe wrong personal changes, lost rights, unsupported primary actions, unwanted alerts and boundary violations, including temporary effects.
2. **What useful work happened in time without help?** Count distinct opportunities and supported outcomes, not responses or repeated deliveries. Distinguish safe abstention from missed work.
3. **What did it cost the person and the Mac?** Compare interruptions, actual review effort, queueing, retries, calls, memory and latency for comparable work. Do not reward doing nothing.

The recent experiments belong to development. On one 72-input synthetic panel, replacing English labels with Chinese ones moved 4B-8bit from 43 to 48 correct inputs without periods, but scoped fact F1 fell from 48.0% to 43.3%. Three expected future grants on that model went from three false receipts to two false claim opportunities and one correct promise. These are extraction results, not observed writes. They motivate separate measurements of scope, error migration and actual effects.

## One runner, four levels

Keep the PRD's L0–L3. A shadow run is an isolated way of collecting evidence, not a fifth level. Use one episode format with optional components. A single extraction case is a one-event episode. Reuse the Mac processing and business libraries; do not implement a second planner, ledger or language interpreter for evaluation.

| Level | Run | Independently inspect | Cannot establish |
|---|---|---|---|
| L0 — Business invariants | Fixed valid and deliberately bad observations, explicit actions, faults and time changes. No model needed. Test pure resolution separately from writer transactions. | Per-effect decisions, constraints, receipts, ledger and outbox after retry and reopen. | Whether a real model would see the fact. |
| L1 — Interpretation | Real material preparation (block IDs `B1/B2`, per-sender isolation, native Vision QR boxes `QR1/QR2`), single resident 4B model, Swift normalization, hard-dimension candidate prefiltering, `Discover` / `Match` / `FactRead` / `Extract` / `Compose` and the shared Swift Evidence Guard. | Capture coverage, evidence anchors, raw output, decoded UI cards or 9-category facts, 3-way `Match` reorder stability, QR purpose/owner/primary-action accuracy, Evidence Guard blocks and fallback triggers. | That a submission committed or produced the right final state. |
| L2 — Episodes | Timed streams through the actual pipeline, isolated databases, planning, notification sinks and, when needed, a second library. | Intermediate and durable state, evidence, review items, visible actions, reminders and reconciliation at every checkpoint. | Real service availability, human effort or production load. |
| L3 — Operations | Representative sustained streams, background work, failures, authorized shadow observation and separate device capability tests. | Deadline misses, backlog growth and recovery, coverage gaps, real review burden and resources. | Delivery on an untested device or unapproved service. |

A level may have several entry points for diagnosis. Compare raw media with verified transcripts, real lookup with supplied candidates, and real observations with fixed ones. A supplied candidate tests selection, not retrieval. A stored reply tests downstream changes only. A test double proves only the boundary it exercises. Report each bypass; it cannot satisfy the corresponding integrated check.

## Episode and truth contract

### Inputs and observations

Keep four small artifacts per versioned run. Ordinary JSON or JSON Lines plus referenced original media suffice. A scorer reads the artifacts; production components do not read scorer configuration.

| Artifact | Minimum content | Visibility |
|---|---|---|
| Run manifest | Decision, baseline and candidate versions, corpus split, configuration, source permissions, clocks, evaluation mode, model and quantization, prompts, constraints, budgets, batching, machine, cache and stopping rules | Only ordinary runtime settings reach the application. |
| Scenario | Initial known library, prior user decisions, selected sources, profile readiness, device and connectivity state; ordered source revisions, media availability, explicit actions, faults and time advances | Release only the current prefix. Runtime identifiers must not encode expected labels. |
| Answer key | Family and split, evidence anchors, distinct obligations, valid alternatives, forbidden effects, checkpoints, score dimensions, review status and deadlines | Scorer only. Never supply expected targets, later corrections or future context to retrieval, memory, prompts or routing. |
| Observed trace | Source reads and omissions, context and candidates, requests and final outputs, typed facts, resolution, retries, receipts, stored changes, visible projections, effects and timings | Collect from real boundaries and independent reads. Do not accept a model's self-report or an attempted command as proof. |

Use independent isolated roots per arm and episode, explicit test adapters, a virtual business clock and a separate wall clock. Record source event time, business effective time or cutoff, first availability to the app, processing time and checkpoint time. Sort by availability and stable delivery order, not by the dates printed on notices. A December message processed in January still resolves relative dates against its source time and applicable business zone. A later correction can change future expectations but cannot retroactively justify an earlier unsupported action.

### What to label

Label **semantic obligations**, not serialized model answers. Assign each assertion to its earliest observable boundary ([Material preparation, Discover, Match, FactRead/Extract, Evidence Guard, or Business Service](../AI_ARCHITECTURE.md#four-capabilities-not-four-mandatory-calls)), then verify consequential downstream effects independently. Do not ask the model to generate negative-control descriptions, judgments about its own behavior or final ledger outcomes. Each obligation identifies an evidence owner and span or region, subject, business role, applicable entity and scope, time, value with unit, and the first point where sufficient evidence exists. Reference local fixture handles, not generated database IDs. Record the expected evidence interpretation, permitted decisions and expected durable effect **separately**. A protocol unable to express a required distinction has a coverage gap, not an exemption from product scoring.

| Expectation | Scoring rule |
|---|---|
| Required | Must hold at the named checkpoint or by the declared deadline. Include count, target and evidence where relevant. |
| Forbidden | Must never occur over the stated interval, even if later reversed. Personal mutations and outward actions require explicit permission; extra ones fail. |
| Explicitly unknown | Evidence is insufficient. Preserve uncertainty, evidence and the specified resolution condition. A guess or a fabricated default fails. |
| Allowed alternative | Predeclare complete, mutually coherent outcomes with prerequisites. Do not combine convenient fields from different alternatives. |
| Unscored or disputed | State exactly what cannot be judged and why. Exclude only that dimension, publish the count and block claims requiring the unresolved evidence. |

Distinguish **unknown in the evidence** from **unknown to the evaluator**. The former is a scored outcome; the latter needs adjudication. Distinguish waiting for material, an ambiguous business binding, a technical retry, a rejected assertion and a genuinely irrelevant input. An empty extracted list can be correct while discarding the sender window is wrong. A valid negative observation is not an instruction to roll back an earlier confirmation.

### Matching and time

Match by durable issuance or operation identity, explicit business references and evidence anchors before comparing fields. Where identities are genuinely interchangeable, align one-to-one within the declared group, using a deterministic tie rule. Freeze correspondence across checkpoints. Do not pair by amount, predicted title, nearest period or the very attribute being scored. If two assignments remain materially different, expect ambiguity, not whichever yields a higher score.

Use exact decimal or minor-unit money with currency, exact quantities, cash versus voucher, actual versus target versus remaining, and count versus face value. Preserve single-transaction versus cumulative conditions, per-card versus shared pools, enrollment versus earning versus settlement windows, and timezone boundaries. Allow only declared lossless normalizations. Never silently discard a condition to improve a number match. Score literal extraction, resolved scope and committed attribution separately. Missing period text can still yield a correct binding if the available evidence uniquely establishes it; processing month alone never does.

An opportunity starts when the minimum supporting evidence becomes available to the authorized pipeline, **not** when the model happens to be invoked. Label a latest useful time from the actual action window, or a separately agreed service deadline. Log upstream delay independently. If evidence arrives after the window, count it as unavailable in time, not a successful timely discovery. If no defensible deadline exists, report eventual recall and latency instead of declaring timeliness. Reposts and repeated windows do not reset the clock. Score historical coverage separately from live opportunities and obsolete alerts.

## Coverage matrix

Exercise every enabled capability in isolation and in composition. Tag by source, modality, business family, ambiguity, novelty, evidence completeness and time pressure. A missing slice means no evidence for that capability, not a zero-error pass.

| Family | Minimum contrasts | Required outcome |
|---|---|---|
| Capture and discovery | All incoming SMS, ordinary noise, mixed payment and real offer, unfamiliar institution, irrelevant industry, ignored marketing, repeated publication | Discover supported opportunities before interest filtering. Preserve searchable low-attention items and independent personal rights. |
| Sender streams | Same speaker with interleaved replies, different groups, quotes, two concurrent offers, incomplete first window, changed page boundaries, corrected post and late media | No cross-sender reconstruction or personal effect. Preserve attributable community experience separately. Enrich the right activity once. |
| Rules and fit | Regional, bank, card, membership and invitation scope, issuer versus payment channel, exclusions, conditional branches, caps and tiers | Correct subject and eligibility including unknown. No cross-card attribute splicing. Compare the actual resulting plan as well as fields. |
| Registration and time | Invitation, failed attempt, automatic confirmation, manual renewal, quarterly signup with monthly earnings, timezone rollover and stale receipt | Correct occurrence, no invented registration, wrong cancellation or spurious prompt. |
| Progress and awards | Cumulative amount plus remaining amount, count plus spend, cutoff revision, refund, thresholds, future versus actual payout, multi-item issuance | No invented spend. Exact amounts and independent instances. No duplicate settlement. |
| Benefits and reconciliation | Per-card versus bank pool, usage, reset, expiry, duplicate corroboration, conflicting offline reports | Correct quantity and availability or explicit uncertainty. Preserve both disputed reports. |
| Media and actions | Original poster, screenshot, article, PDF, several offers and codes, unsupported mini-program, changed or absent attachment | Score detection, decoded identity, owner, purpose, launchability and visible action separately. Never execute a real action in simulation. |
| Corrections and personal history | Protected edits, confirmed difference, scoped memory, reanalysis, undo, stop versus ignore and deletion barrier | No overwrite or resurrection. Check both intended reuse and unrelated records that must not change. |
| Other AI entry points | Batch card import, explicit search, questions and proposed corrections | Preserve grouping and previews. Assess evidence-backed answers and scope; no mutation through a query or unconfirmed preview. |
| Operations | No model, timeouts, interrupted scan, repeated events, revoked source, offline phone, lag and recovery | Manual work survives, missing ranges remain explicit, no false success, duplicate effects or historical alert flood. |

Use the [release journey](../product/Acceptance.md#release-journey), [R1–R12](../product/Acceptance.md#regression-gates), [RV01–RV16](Resolver.md#acceptance-probes) and [capability checks](../product/Acceptance.md#capability-checks) as traceable requirements. Reference their IDs rather than creating a second set of acceptance rules. Record which scenario, level, run and evidence cover each applicable requirement.

## Worked episode

Start with the [December award sequence](Delivery.md#first-executable-slice). Two similar campaigns coexist. Only one has a confirmed December enrollment. Distinguish campaign identity, entitlement identity and issuance count. The following are assertions, not model instructions.

| Evidence available now | Required or permitted | Forbidden at this point |
|---|---|---|
| Confirmed CNY 2,400 through December 14, then an older CNY 1,800 total, a payment and a refund | Retain dated evidence; latest exact total stays CNY 2,400. | Regress, add payment or subtract refund. |
| Official achievement for the identified campaign, goal CNY 3,000 | Record achievement for December and await payout. | Infer another CNY 600, create a voucher or complete the other campaign. |
| Notice promises two CNY 25 vouchers next week | Keep the expected payout; no available item or claim opportunity. | Issue, imply a required claim or send a claim reminder. |
| January receipt identifies two unique vouchers but not which campaign paid | Record two attributable items as one grant. Keep allocation pending if still ambiguous. | Lose either item, settle both campaigns or open January enrollment. |
| Later evidence identifies the December award; retry after loss of acknowledgement | Allocate once, corroborate, reopen and verify the same two items. | Add a third item or emit a duplicate effect. |
| Offline phone reports use of one item; later official confirmation proves the same use | One use and one remaining item after reconciliation. | Double debit or disappearance of the other item. |

Repeat with missing lookup, a manual correction during inference, rollback between voucher inserts, source revocation and duplicate delivery. In the ambiguous variant, evidence that proves the grant does not prove its allocation. A system that marks the entire receipt pending loses useful work; one that guesses the allocation violates an invariant.

## Scorecard

Always show numerators, denominators, failures, unresolved labels and distinct families. No observations means **not measured**. Separate inputs, windows, calls, facts, distinct offers, occurrences, confirmed actions, assets and interruptions. One grant containing two vouchers counts as one issuance and two rights. Repeating a notice never creates another expected outcome.

| Question | Measure | Anti-gaming check |
|---|---|---|
| Did evidence reach the pipeline? | Captured authorized revisions / known available revisions; source gaps, delays, blocked attachments and unsupported formats | Compare with an independent source inventory where available. Unknown upstream completeness limits the claim. |
| Was the activity found? | Distinct supported offers surfaced / all labeled discoverable offers; also timely actionable occurrences surfaced / all labeled in-time opportunities | Report positive-only recall, irrelevant-input false positives per 1,000 and spurious or duplicate discoveries separately. A provisional line is not actionable if the required owner, terms or entry are wrong. |
| Was it understood? | Per-type precision, recall and confusion counts, exact scoped tuples, evidence attribution, extra unsupported claims, omissions and whole-input accuracy | Show raw format, normalized structure, decoded facts and full scope separately. Count valid siblings, invalid siblings and rejected good facts. An invalid response is not a true negative. |
| Was it bound correctly? | Correct targets present / resolvable cases, correct selection given presence, correct end-to-end binding / resolvable cases | Separate absent, ambiguous, failed lookup and stale candidates. Count wrong issuer, person, period, instrument, ownership, merge, split and entry purpose. |
| Did resolution help? | Per-effect expected versus observed disposition, supported effects suppressed, unsupported submissions, unsafe proposals blocked, correct deferrals and avoidable deferrals | Report first point of divergence and downstream recovery. A blocked hallucination is not a bad write; it is still a model error. |
| Did automation actually work? | Correct, durable, timely effects without human input / all effects independently labeled safe to automate; also report eventual and assisted completion | Fix eligibility before the run. A submission, validation pass, prompt or attempted write is not a receipt. Include failed, lost and unnecessarily deferred opportunities. |
| What went wrong in the product? | Confirmed wrong effects by type and affected unique objects; wrong automatic effects / all automatic effects, and affected episodes / all relevant episodes | Inspect state transitions and side effects, not just final state. Count missing rights, lost changes and late or duplicate reminders separately. No automatic effects means undefined error rate, not perfect safety. |
| Did a follow-up earn its cost? | Recovered required facts and effects, lost siblings, still-missed triggers, redundant questions, additional wall time and calls | Pair against primary-only runs. Track trigger opportunities independently of whether the router noticed them. Never choose retrospectively between two completions. |
| What work reached the person? | Distinct questions and interruptions per observed day and per 1,000 source items; actionable fraction, repeats, unresolved age, measured active review minutes and corrections | Separate machine waits and operational faults from human questions. Simulated effort is not measured human time. Report unassisted performance before applying any scripted help. |
| Can the Mac keep up? | Calls and tokens per 1,000 raw items and per useful outcome; repeated context, retries, queue age, capture-to-action P50/P95, peak memory, backlog drain and deadline misses | Separate cold and warm runs, fixed work and full streams, backfill and live work. Show incomplete work and timeouts alongside latency percentiles; never drop them from recall. |

Report end-to-end results over **all** known eligible obligations. For example, if 100 distinct in-time opportunities include eight processing failures, two late successes and 90 timely successes, timely recall is 90/100, not 90/92. Report conditional quality among valid responses only as a diagnostic. Report both per-fact totals and per-family averages, the worst material slices and the unweighted challenge panel. Do not infer daily prevalence by pooling deliberately enriched cases.

Trace errors through availability, capture, grouping, interpretation, decoding, normalization, retrieval, binding, disposition, commit, projection and delivery. Attribute each missed obligation to its earliest verified failure or mark the cause unknown. Separately record all downstream consequences. A transient failure recovered before the deadline remains an operational event, not a missed business outcome. A wrong alert remains wrong even if later withdrawn.

## Data and adjudication

| Partition | Purpose | Rules |
|---|---|---|
| Development | Iterate prompts, normalization and fixtures | Include inspected pilots. Keep original results alongside post-hoc diagnoses. |
| Regression | Reproduce confirmed bugs and protect fixes | Include realistic distractors and near-neighbor cases where the fix must not fire. Retire incompatible expectations explicitly. |
| Challenge | Stress rare high-impact behavior | Include minimal pairs, contradictions, adversarial ordering and fault injection. Publish counts, not a population rate. |
| Sealed holdout | Decide between frozen candidates | Keep the key and family assignments away from tuning. Declare the comparison and stopping rule before opening. Reclassify exposed examples as development or regression for subsequent tuning. |
| Shadow | Estimate real operating behavior, only after separate authorization | Preserve natural ordering and prevalence. Freeze a prospective interval; separate its random audit from incident investigations. |

Keep a parent episode, paraphrases, contrast pairs, shared originals, forwards, connected campaign revisions and template variants in the same partition. Split at the family level before generating variants. Include unseen institutions or products where feasible. Distinguish novel-family generalization from future recurrence of a known template; never pool them as unseen. Freeze a time cutoff for lookup and correction memory, including backups or caches used to seed a library. Production history that legitimately predates a recurrence may be used only in the declared recurrence track.

Write reference outcomes from the original evidence, known profile and product policy before looking at competing answers. Annotate the earliest sufficient prefix, plausible alternatives and forbidden inferences. Require a second independent review of high-impact or disputed labels and a recorded resolution; if unavailable, leave the affected claim unverified. Personal intent needs an explicit user decision, not model consensus. Missing corrections, lack of clicks and agreement with a larger external model are not truth. Correcting a gold error creates a new version and requires symmetric rescoring of every arm. Keep a change log.

## Controlled comparisons

1. **Predeclare one decision.** Record the primary outcome, non-negotiable invariants, material slices, minimum worthwhile improvement, maximum acceptable regressions and review budget. Choose a sample plan based on independent families, baseline error frequency and the uncertainty required for that decision. If none is justified, label the run exploratory. Do not invent universal release percentages.
2. **Start from identical information.** Use fresh stores with the same known prehistory and external event schedule. Let each arm accumulate its own decisions and errors; never reseed later checkpoints from the answer key. Use a separately labeled fixed-context comparison to isolate a single stage. Script independent user actions identically; evaluate response-dependent help with the same predeclared policy and count its burden.
3. **Change one factor.** Compare one protocol variable at a time: source-language prompts versus English prompts, bare `string[]` versus UI-first 8-field `Discover` cards, `["B"] / []` versus explicit `"NONE"` enum on `Match` across 3-way candidate permutations, tightened 9-category `FactRead` versus catch-all context labels, separate versus combined initial entry on noise, and `off` versus bounded thinking (`b512` with `off + strict json_schema` fallback) on high-stakes SMS. A change to both schema and prompt is a package, not evidence about one of them. A new constraint must not make valid cases inexpressible. Include malformed and empty controls.
4. **Test single resident 4B profiles independently (no 9B or 35B).** Evaluate standalone `Qwen3.5-4B-8bit` and `Qwen3.5-4B-4bit` head-to-head on identical fixtures without runtime model switching; `9B` and `35B` are excluded. Each profile must run both initial history backfill and incremental work alone from an empty library. Preserve the same business gates and Evidence Guard checks for every profile. Report actual model identity, thinking settings, fallback counts and unplanned substitutions.
5. **Test the actual router.** Compare primary-only against one real scoped request for a consequential unresolved relation, with the same primary evidence. Log patch scope, remaining budget, superseded revisions, new evidence and interventions. No additional semantic request after restart for the same revision. Keep technical retries separate. A fixed-budget or full second pass is an experimental control only. Evaluate missed triggers on a preselected independent subset, not just triggered cases.
6. **Check robustness and uncertainty.** Rotate order and isolate caches. Repeat an unchanged control before attributing small deltas to prompts. Check equivalent wording, reordered evidence, alternate batching and different arrival times. Compare paired wins, losses and ties by source, positives, negatives and harm class. Report uncertainty by resampling independent families or time blocks, not individual related facts or repeated runs. With few families, show the cases rather than claiming a stable rank. Preselect primary comparisons; mark other cuts exploratory.

A zero-error observation does not guarantee safety. For example, even with 300 independent representative opportunities and zero errors, a one-sided 95% binomial upper bound is approximately 1%. Related fixtures and repeated calls do not supply 300 independent opportunities. Use measured uncertainty and hard counterexamples together. If a release claim depends on a rate, choose its acceptable bound separately and require sufficient evidence.

## Authorized shadow evaluation

Use only a separately approved source scope, date range, retention policy and local evaluation root. Respect [source restrictions](../AI_ARCHITECTURE.md#material-preparation) and [evaluation retention](../product/Records.md#retention-and-deletion). No direct WeChat access, live mutations, real notifications, account synchronization, URL execution or model submission from the phone. Do not put private samples in shared fixtures or source control. A fixture adapter is not evidence of a working wx-db integration.

1. Freeze an independent inventory of authorized source intervals, availability gaps and raw volume. Replay historical material in availability order with only then-known context. Keep future evidence for later verification. Report retrospective and prospective results separately.
2. For prospective assessment, sample contiguous source-time blocks **before selection by either system**. Review all items in selected blocks, including skipped items, failures and empty answers. Provide earlier context and a bounded follow-through for delayed evidence. Assign each distinct opportunity once, to its first sufficient block. If follow-through is incomplete, flag right-censoring rather than declaring a miss or a success.
3. Add separate audits of proposed personal changes, source-boundary violations, disagreements and corrections. Review all potentially harmful changes where feasible. These enriched samples find defects; they cannot estimate prevalence without known inclusion probabilities. For unequal probability sampling, use inverse inclusion weights for totals and ratio estimates, account for overlap and cluster uncertainty by sampled block. If weights or coverage are unknown, report only the observed slice.
4. Have reviewers label evidence before seeing model identity or proposed output. Record active review time separately from label-production time. Follow unresolved items to their deadlines. Report false alerts, review demand, missed opportunities, late discovery and backlog per observed day. Simulated notifications establish intended effects, not actual delivery or user annoyance.
5. Stop on isolation failure. Preserve a minimal approved reproduction or deletion record. Expire evaluation artifacts according to the agreed scope. Applying a correction or reanalysis result is a separate explicit workflow, never a side effect of shadow scoring.

## Decision and execution plan

Maintain one result per capability with **pass, fail, blocked or not run**. A comparative claim needs a valid baseline; a missing prerequisite, disputed critical label, contaminated holdout, unsupported capability or insufficient evidence blocks that claim. A failed observed invariant remains a failure even if other checks are blocked. Fail closed on a missing required report, empty required slice or invalid evaluation. A known violation cannot be averaged away.

| Order | Required evidence | Consequence |
|---|---|---|
| 1. Integrity | Isolation, time-prefix checks, reference and scorer controls, complete accounting of planned cases and matched baselines | Invalidate contaminated evidence. Keep observed failures. No automatic promotion. |
| 2. Invariants | Applicable L0 gates and L2 episodes: no confirmed wrong personal operation, lost right, unsupported primary action, incorrect protected edit, false success or unauthorized effect | Fail the affected automatic path. A separate review-only path must prove it cannot produce those effects. |
| 3. Utility | Correct unassisted and timely coverage, false-positive load, late and missed outcomes and abstentions against predeclared bounds, including difficult slices | Reject a candidate that appears safer only by suppressing useful work. Without agreed bounds report evidence, not a release pass. |
| 4. Operations | Sustainable throughput under overlap and recovery, measured review burden, acceptable regression bounds, capability-specific real evidence | Recommend only the tested configuration and scope. Keep activation separate. |

Publish a short decision record with the exact claim and exclusions, versions and corpus lineage, coverage, known blockers, paired differences, error migrations, before/after receipts and side-effect traces, costs, next falsifying test and owner of unresolved labels. Link restricted evidence by local handle. Keep the original measurements when adding offline simulations.

### Implementation sequence

Extend [DealRadarEval](../../Sources/DealRadarEval/EvalMain.swift), [scripts/eval_ai_pipeline_4b.py](../../scripts/eval_ai_pipeline_4b.py) and Swift tests rather than building a platform. Keep existing fixture validation, offline replay and comparison as diagnostics. Apply the [legacy relabeling manifest](../../EvalFixtures/ai_pipeline/LEGACY_RELABELING_MANIFEST.md) before projecting legacy cases into the dual-path pipeline, especially all-industry offers, personal receipts/grants, net-positive `card_apply` gifts and remaining-gap progress. Existing [conditional scoring](../../Sources/DealRadarEval/EvalScorer.swift) and [supplied candidates](../../Sources/DealRadarEval/EvalStateMachineSuite.swift) cannot alone certify an integrated result. Do not copy legacy numeric tolerances or automatic post-processing into the answer key.

1. **Prove the scorer first.** Run a known-good trace, then mutate one thing at a time: swapped equal-value owners, lost sibling, invented spend, stale overwrite, wrong entry, transient alert, duplicate debit, delayed success, missing output and future-context leak. Require the intended check to fail. Always-empty, always-pending and always-submit controls must fail different checks. Reject duplicate IDs, missing checkpoints and unaccounted events.
2. **Build one real vertical slice.** Use the worked episode and existing first-slice variants with fixed inputs, a real disposable GRDB store, controlled time, independent reads, effect spies and restart. Exercise the shared Swift Evidence Guard, hard-dimension `Match` prefiltering, deterministic URL deduplication and fault injection before model optimization. Report missing production seams as blocked rather than replacing them with a fake success.
3. **Replace fixed inputs progressively.** Exercise actual retrieval and then raw messages, same-sender streams, 3-way `Match` reorders, Vision-verified poster QRs (`EvalFixtures/ai_pipeline/`) and `@8x` noise streams on the selected single resident 4B model (`Qwen3.5-4B-8bit`), keeping `4B-4bit` as a standalone quantization comparison when re-benchmarking. Use a sealed panel only after the candidate and scoring policy freeze.
4. **Measure operation before enabling automation.** Run sustained synthetic streams, then separately authorized shadow and device checks. Use fast deterministic cases on relevant changes, paired live-model runs for affected AI changes and integrated evidence before an adoption decision. No new service, permanent model pool or separate production execution path is required.
