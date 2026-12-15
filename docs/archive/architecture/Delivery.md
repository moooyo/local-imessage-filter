# Engineering plan and verification

[Architecture](../ARCHITECTURE.md) · [PRD decision register](../product/Decisions.md) · [Acceptance catalog](../product/Acceptance.md)

> **Earlier sequencing study.** Use the [build plan verification](../ARCHITECTURE.md#7-ui-binding--implementation-plan) and [AI verification baseline](../AI_ARCHITECTURE.md#8-verification--empirical-4b-baseline) for new work. References to V4 and Resolver below describe the previous proposal.

## Starting point

This assessment targets revision `4c1839b`. Reuse capabilities, not entire workflows. The links identify existing implementation seams; the proposed replacements below are not present merely because the source file exists. The design does not call for a long-lived compatibility layer, silent reset or dual writes to a personal library.

| Existing seam | Disposition and boundary |
|---|---|
| [Swift package](../../Package.swift), [iOS project](../../ios/project.yml), [shared service initializer](../../Sources/DealRadarAppCore/AppServices.swift) | Keep SwiftPM and native apps. Split shared workspace services from Mac processing. Remove the phone's inference dependency and the requirement to supply a pipeline to obtain local workspace services. |
| [Database container](../../Sources/DealRadarCore/Storage/DatabaseContainer.swift), [observations](../../Sources/DealRadarCore/Storage/DealRepository+Observations.swift) | Keep GRDB, native suspension handling, FTS and reactive queries. Replace implicit bootstrap for ambiguous existing data. Provide explicitly isolated roots. Model independent business objects, not one hydrated deal per result. |
| [Mutation coordinator](../../Sources/DealRadarCore/Application/DealMutationCoordinator.swift), [ingestion](../../Sources/DealRadarCore/Services/IngestionEngine.swift), [secondary matching](../../Sources/DealRadarCore/Services/DealIngestionPipeline.swift) | Replace optional writes and generic completion inference with typed commands and checked receipts. An ignored promotion is not negative recognition feedback. Make source disposition atomic with the accepted effect. |
| [Progress persistence](../../Sources/DealRadarCore/Storage/DealRepository+ProgressLedger.swift), [event replay](../../Sources/DealRadarCore/Storage/DealRepository+EventLog.swift) | Keep the idea of effective checkpoints plus uncovered deltas. Replace replay as a second authority. Old events may be inspected for reconciliation, not replayed onto new state. |
| [Message reader](../../Sources/DealRadarMacIngestion/MessagesReaderService.swift), [scan scheduling](../../Sources/DealRadar/Store/DealStore+Scanning.swift) | Reuse read-only paging. Replace history limits, cursor advancement and ordinary transaction matching with capture and independently resumable work. Remove direct WeChat acquisition from the target composition. Use a fixture-backed wx-db adapter until its contract exists. |
| [Document model](../../Sources/DealRadarDomain/Models/NormalizedMessageDocument.swift), [Vision analysis](../../Sources/DealRadarAI/PosterVisionAnalyzer.swift), [layout grouping](../../Sources/DealRadarAI/PosterLayoutClusterer.swift) | Keep extraction primitives. Add stable source revisions, quote links, transforms to originals, ambiguous ownership and late attachments. Validate on real image layouts, not only decoded text. |
| [Candidate retrieval](../../Sources/DealRadarCore/Services/ActiveDealContextRetriever.swift), [AI state machine](../../Sources/DealRadarAI/OfferStateMachine.swift) | Replace full-library candidate scans and exclusive actions with indexed retrieval, multi-claim proposals and deterministic validation. Reuse model transports and diagnose model quality separately. |
| [Condition compiler](../../Sources/DealRadarDomain/Services/OfferConditionCompiler.swift), [rule model](../../Sources/DealRadarDomain/Models/OfferRuleSpec.swift) | Reuse compositional predicates. Separate enrollment mechanism from cadence, subject binding from issuer matching and payout destination from required channel. Move personal cards out of the transaction workflow. |
| [Mileage operations](../../Sources/DealRadarCore/Application/MileageOperationsService.swift), [mileage records](../../Sources/DealRadarCore/Storage/DealRepository+Mileage.swift) | Keep account-specific balances, expiry batches and refresh capabilities. Separate Mac analysis dependencies from shared account views. Verify external availability separately. |
| [Original storage](../../Sources/DealRadarCore/Storage/AttachmentStore.swift) | Retain staging and deduplication techniques. Treat resized JPEGs as renditions. Replace incomplete reference cleanup with reachability across business, transfer and backup lifetimes. |
| [Sync coordination](../../Sources/DealRadarSync/UnifiedSyncCoordinator.swift), [CloudKit](../../Sources/DealRadarSync/CloudKitSyncCoordinator.swift), [WebDAV transport](../../Sources/DealRadarSync/WebDAVClient.swift) | Reuse client primitives behind a single active transport. Replace provider-specific deal reconstruction with the same inbox, command and reconciliation tests. Extend WebDAV capability handling before enabling publication. |
| [Reminder planning](../../Sources/DealRadarDomain/Services/OfferReminderPlanner.swift), [delivery](../../Sources/DealRadarCore/Services/NotificationService.swift), [phone routing](../../ios/DealRadarIOS/DealRadarIOSApp.swift) | Keep platform delivery adapters. Replace indefinite recurrence and coarse routing with finite scoped requests shared by both apps. |
| [Mac workspace](../../Sources/DealRadar/Views/MainWorkspaceView.swift), [import](../../Sources/DealRadar/Views/QuickImportSheet.swift), [phone navigation](../../ios/DealRadarIOS/ContentView.swift) | Reuse native components, not the old information architecture. Bind the same typed routes and commands to multiple windows, Today, calendar, wallet and notification actions. |
| [Evaluation CLI](../../Sources/DealRadarEval/EvalMain.swift), [state-machine scoring](../../Sources/DealRadarEval/EvalStateMachineSuite.swift) | Keep fixture validation and comparative tooling. Add ordered episodes, independent observation, exact numeric comparisons and a failing result for missing required baselines. Preselected candidates test selection only. |

## First executable slice

Build a disposable Mac library, a disposable phone library, a deterministic clock, in-memory transport, fake notification sink and isolated original store. Use fixed observations first. Do not start by redesigning every SwiftUI screen or replacing every schema table. The aim is to demonstrate a correct durable business outcome before tuning models.

| Checkpoint | Inputs | Inspect after commit and again after reopening |
|---|---|---|
| Capture | One activity with June–December monthly signup, two similar candidates and a qualifying holding | Seven possible periods, only relevant remaining actions, no guessed target on ambiguity |
| Enroll | Open entry, confirm on offline phone, accept official receipt on Mac | Navigation changes nothing. One confirmed December signup after sync. No residual prompt. |
| Earn | CNY 2,400 through the 14th, older CNY 1,800 through the 12th, ordinary spend and refund, then official achievement | CNY 2,400 remains the last exact value. Achievement and settlement remain distinct. |
| Close and grant | Advance to January, fail after inserting the first of two CNY 25 voucher lines, then retry and replay | No partial grant or false success. On retry exactly two instances, one settlement of the selected December award, no new January signup. |
| Use | Phone redeems one instance offline, Mac receives official corroboration, duplicate and reorder delivery | One actual use, one remaining instance, correct evidence and no extra debit. |
| Recover | Restart, rebuild derived data, restore into an empty root and reconcile a late operation | Same business identities, ownership, quantities, periods and actionable set; missing prerequisites remain visible. |

Run a second variant with an overlapping active January campaign at the same bank. Run a third with an ambiguous shared-pool use rather than an identified voucher. Verify that the system can decline an association without losing the evidence. The [full release journey](../product/Acceptance.md#release-journey) later replaces fixed observations with actual source processing and model results.

## Failure tests before integration

Use the [twelve regression gates](../product/Acceptance.md#regression-gates) and [Lean Resolver V1.2 probes](Resolver.md#acceptance-probes) as behavior requirements, not as claims that today's test suite covers them. For each applicable probe, first assert the proposed intents, pending and rejected effects, and optional question with fixed inputs. Exercise normalization, scheduling, service decisions and persistence at their own boundaries. In the integrated run assert persisted state and absence of unintended effects. Record prior failures through disposable fixtures without requiring a broken implementation to pass the target suite.

| Fault or variation | Required observation |
|---|---|
| Abort before transaction commit, after commit but before reply, or after reply but before transfer | Respectively no effect, same receipt on retry, or resumable outbox. Never report success on rollback. |
| Crash with staged bytes, ready bytes not yet referenced, or a missing original | Recover the reservation or reclaim only verified orphans. Missing originals remain visible. |
| Retry two children in reverse order or reanalyze with a changed grouping | Correct independent quantities and one settlement per confirmed scope. |
| Deliver a late action behind an acknowledged later action | Missing range remains open until reconciled, including after compaction. |
| Revoke a source during context lookup; cancel capture halfway through a page | No new unauthorized context or skipped unregistered source item. |
| Correct a field or use a voucher after a preview | A stale batch cannot overwrite the action; selective compensation preserves later facts. |
| Suspend the phone, lose an acknowledgement, deny system delivery or tap a stale request | Durable personal facts remain correct; no fabricated delivery or mutation of the next period. |
| Disconnect during migration or restore, then reconnect a retired device | At most one active authority. Resume from a verified checkpoint, preserve independent unsent work and prevent silent resurrection. |

## Evaluation design

Run the [four evaluation levels](../product/Acceptance.md#release-evidence) against the [business outcome evaluation contract](Evaluation.md). It defines episode keys, scoring denominators, controls, corpus separation, authorized shadow sampling and capability-specific decisions. Use a virtual clock for deterministic business episodes and real elapsed time for scheduling and sustained-load measurements. Each run creates new isolated storage roots. Supply test adapters explicitly; do not fall back to live source paths, production model settings, OS notifications or a user's sync account.

| Artifact | Visible to the system under test | Reserved for the runner or scorer |
|---|---|---|
| Episode configuration | Initial known records, time zone, selected sources and enabled capabilities | Case family, independent labels, scoring rules and permitted alternatives |
| Ordered stream | Only the prefix available at the current simulated time, including media, edits and device actions | Future facts, future availability and expected links |
| Operation trace | Ordinary input and command results | Independently observed source reads, retries, candidates, stored revisions, generated effects, transfer attempts, measured latency and failures |
| Expected checkpoints | None | Required, forbidden, explicitly unknown, unscored and alternative outcomes with applicable deadlines |
| Run manifest | Explicit runtime settings | Code and fixture versions, model and prompt versions, supported tools, concurrency, cache state, price basis and comparison baseline |

Align observed objects by stable source, issuance and evidence anchors, then one-to-one matching within explicitly interchangeable groups. Never use the amount being scored as the sole match key. Keep mappings stable across checkpoints so a mistaken swap cannot be hidden by rematching. Inspect transient errors as well as final state: a wrongly sent alert remains a failure even if later cancelled. An unknown is correct only where the evidence warrants it.

Compare local 4B and 9B configurations independently using the [AI experiment plan](AIAnalysis.md#verification-before-adoption). Run each against the same available evidence, business validator and isolated library. Compare actual retrieval with fixed candidates only as a diagnostic. Likewise compare raw images, verified text and fixed observations separately to isolate failures. Previous implementations and their retired expectations are historical controls. A 35B initial scan is not a reference answer or an incremental fallback.

Report timely end-to-end recall over all labeled opportunities, valid-response recall, precision, unsupported personal changes, wrong merges and entries, exact amount errors, review burden, retries, queue age, time to actionable display and cost. Count processing failures in the end-to-end denominator. Show results by source, modality, age, ambiguity and episode type. Missing prices mean unknown cost. Never trade a confirmed wrong personal update for a higher aggregate score. Require independent review of disputed labels and a genuinely unseen comparison set. Use authorized real recordings only in a separately approved evaluation; synthetic fixtures remain the development default.

## Implementation order

| Stage | Deliverable | Exit condition |
|---|---|---|
| 0 — Safe test environment | Isolated library roots, controllable clocks, effect spies, known failure reproductions and backup-to-empty-root smoke test | No test can open an implicit live store. State and effects can be compared after restart. |
| 1 — Business kernel | Typed identities, commands, ledgers, receipts, original staging, audit and durable pending work | The first executable slice passes locally, including rollback, retry, two vouchers, no fabricated progress and no cross-period overwrite. |
| 2 — Two replicas | In-memory transfer, hole tracking, semantic merge, trash, backup and restore journal | The two-library slice passes under reorder, disconnect, duplicate, late action and restore with fixed plans. R1–R10 have deterministic coverage. |
| 3 — Knowledge and planning | Authorized capture, fixture wx-db, visual evidence, indexed retrieval, validated observations, compound planning and notification intentions | Full ordered journey, R11–R12 and negative controls pass with known facts. Real model comparisons report capability separately. |
| 4 — Product surfaces | Shared read models, Mac and phone composition, contextual imports, local search, onboarding, review and native notifications | Device flows satisfy [the experience specification](../product/Experience.md) without phone analysis or a new App Group. Unsupported native actions have focused fallback. |
| 5 — External integration and recovery | Verified transports, originals, pairing, cutover and independent external recovery | Record evidence for each claimed capability. Unavailable integrations remain explicitly unavailable. Confirm restore with offline changes and a prior permanent deletion. |
| 6 — Release decision | Measured episode and load results, product coverage and a recovery rehearsal | No unresolved personal-data invariant failures, no implicit migration and no live activation without a separate decision. |

Parallelize work only across stable contracts. From stage 0, validate [external capabilities](../product/Acceptance.md#capability-checks) independently of the kernel. After command and query contracts stabilize, develop projections, adapter fixtures, evaluation and visual prototypes independently. After local convergence is proven, validate transport adapters separately against the same traces. Do not wait for wx-db to test enrollment mathematics, or for CloudKit signing to test offline conflicts.

## Traceability and rollout

| PRD scope | Engineering owner | Acceptance references |
|---|---|---|
| A1–A10 including A9.1 and A9.2; B1–B4 and B7 | Mac acquisition, interpretation, catalog and workspace boundaries | S01–S04, S08, S10, S14, S16, S19, S21 |
| Participation, benefits, Q1 and Q4 | Scoped business records and specialized ledgers | S04–S07, S12, S20, release journey |
| C1–C10 and Q2 | Planner, local notification reconciler and typed routes | S11–S13 |
| D1–D6 | Identity resolution, protected fields, isolated comparison and compensation | S14–S15 |
| B5–B6, E1–E8, F1–F5 and Q3 | Asset store, replication, retention and recovery | S07–S09, S16–S18 |
| G1–G15 | Workspace clients, Mac and phone compositions | S01, S08, S10, S19–S21 |

Keep the existing build and isolated candidate on distinct roots. No permanent dual-write compatibility path. Do not assume an existing personal library can be discarded or that the old event history is complete. If a one-time import is later requested, inventory visible records, independently owned items, unresolved awards, action history and original quality. Compare a read-only source copy against the candidate at business level. Flag absent originals and irreconcilable periods rather than inventing them. Require a verified recovery point and an explicit cutover decision. Stop if counts, ownership, protected facts, pending work or suppression history cannot be explained.

Before cutover, rollback means discarding an isolated candidate. After new personal writes, rollback requires preservation and reconciliation of those actions. Merely reopening an older database is not a safe rollback.
