# Rewards Filter — Application architecture

**Target design 1.0 · 2026-12-15** · [AI recognition pipeline](AI_ARCHITECTURE.md) · [Product requirements](PRD.md)

This document owns application state, device responsibilities, acquisition, planning, user interaction, replication and recovery. Its companion owns inference. Read these two designs together; neither describes shipped behavior, authorizes data access or initiates a migration. The [decision register](product/Decisions.md) and [acceptance catalog](product/Acceptance.md) govern product behavior. Existing Swift targets still use the DealRadar name.

| Start here | Sections |
|---|---|
| Implement the first slice | [Runtime](#runtime-boundaries) · [Packages](#target-package-boundaries) · [Recognition handoff](#recognition-handoff) · [Acquisition](#acquisition-and-durable-work) |
| Keep the library consistent | [Identity and storage](#business-identity-and-storage) · [Writes](#write-and-recovery-contract) · [Corrections](#correction-and-review) |
| Build the user workflows | [Fit and planning](#profile-fit-and-planning) · [Progress and wallet](#progress-awards-and-benefits) · [Workspaces](#workspaces-and-interaction) · [Notifications](#notifications-and-pending-actions) |
| Operate and verify | [Replication](#replication-and-device-lifecycle) · [Recovery](#originals-retention-and-recovery) · [End-to-end check](#end-to-end-check) · [Delivery](#delivery-and-operating-checks) |

## System boundary

Use a **local-first modular application**. One Mac owns discovery, interpretation and planning. Each paired device has its own private SQLite library and can commit personal actions without a network round trip. They exchange business changes through one selected transport. They do not share a database file, a process, or a permanently available server.

The central constraint is ownership. A single message can grant two vouchers, two messages can confirm one use, and an old campaign can still owe an award. Neither a message, a model decision, a list row nor a sync packet is the unit of ownership. Give each fact a subject, a scope, an effective time and evidence. Apply it through one transactional command boundary per library.

```text
Mac: authorized adapters → durable capture → Mac workers → business commands
                                                           ↓
Mac workspace ↔ local queries and writer ↔ change log and transfer queue
                                                    ↕
                                  Off | CloudKit | WebDAV (choose one)
                                                    ↕
iPhone workspace ↔ local queries and writer ↔ change log and transfer queue
```

Both devices reconcile their own native reminders. Only the Mac creates future plans, maintains master business originals and manages backups. Sync is optional. Mac-only operation uses the same commands and local projections with no transport dependency.

## Architecture decisions

| ID | Proposed decision | Why and what it costs |
|---|---|---|
| AD01 | Keep native SwiftUI apps, Swift concurrency and the Swift package. Use a modular monolith on Mac, not a fleet of services. | Source access, model scheduling, planning and recovery share one operator and failure domain. Explicit quit and sleep create processing gaps, so catch-up is mandatory. |
| AD02 | Keep GRDB 7, SQLite WAL and FTS5. Use current relational records for lifecycle and ownership, specialized ledgers for numeric facts, and a separate audit trail. | Full event replay would require every correction, split, release and restore to be reproducible under old reducers. Instead maintain a small set of transactional invariants and independently rebuild only derived data. |
| AD03 | Submit typed business commands through one local writer. Separate analysis, authorization to change state, and delivery of effects. | More explicit contracts and retries, but a failed save cannot count as a successful scan. A slow model cannot hold a database transaction. |
| AD04 | Commit sourced discoveries before optional association or enrichment. Handle personal facts independently. | The [recognition contract](AI_ARCHITECTURE.md#four-capabilities-not-four-mandatory-calls) tolerates incomplete descriptions and temporary duplicates. Only the owning service can authorize a personal change. |
| AD05 | Model enrollment, earning, award, claim and use as independent calendars and scopes. Generate bounded action occurrences on Mac. | More relations than one lifecycle enum, but a December payout and a January task can coexist. The phone needs an explicit coverage horizon. |
| AD06 | Replicate semantic changes and confirmed reference data through one backend, not last-writer-wins object snapshots. | Requires stable operation IDs, reconciliation and migration barriers. Preserves offline work and avoids an always-on custom server. |
| AD07 | Keep immutable business originals outside SQLite, with relational references and independently verifiable recovery points. | Requires staging, retention roots and crash cleanup; copying a database alone is not a backup. |
| AD08 | Exercise one real command, storage and planning implementation in production, deterministic tests and isolated experiments. | The test composition must deny access to live effects. Better model scores alone cannot justify a release. |

## Runtime boundaries

| Component | Runs where | May do | Must not do |
|---|---|---|---|
| Personal workspace | Both | Observe local queries; issue explicit commands from views, keyboard, notifications and manual input | Patch saved objects, infer external success or bypass validation |
| Knowledge worker | Mac | Acquire authorized material, resolve evidence, generate proposals and request review | Edit personal state directly or wait for the phone to be online |
| Planner | Mac | Evaluate fit and compound periods, produce finite occurrences and reminder intentions | Treat a public rule as actual enrollment or use |
| Library kernel | Both | Validate and commit typed changes, reconcile facts, expose read models, invalidate affected projections | Make model, network, file transfer or notification calls in a transaction |
| Device workers | Both | Transfer allowed changes and assets, reconcile native reminder requests, surface availability | Interpret transport arrival order as business authority |
| Recovery manager | Mac | Pin originals, prepare recovery points, preview and apply validated restores | Treat a remote listing or export as a restorable library |
| Evaluation runtime | Isolated Mac process or test composition | Feed ordered evidence and actions into disposable real libraries; collect effects | Resolve production paths, credentials, scheduler or sync handles implicitly |

The Mac window, menu bar and optional background login share one runtime. Opening a second window adds subscriptions, not another scanner. Application startup opens the selected library, validates its generation and schema, recovers interrupted work, attaches observations and starts enabled workers. A missing or unrecognized library enters recovery, never an implicit empty reset. On wake, reconcile coverage, expiries, sync, notification requests and pending work. The phone opens its local view immediately, even if every external service is unavailable.

## Target package boundaries

Keep existing target names where practical. The following is a dependency budget, not a requirement to create a package per service. A proposed name is not evidence that a target exists today.

| Target or boundary | Dependencies and responsibility |
|---|---|
| `DealRadarDomain` | Foundation-only values, evidence references, typed IDs, commands, result types, pure rules and merge functions. Move shared domain primitives here or into a tiny UI-free dependency; do not import brand UI to express a business type. |
| `DealRadarCore` | Domain and GRDB. Library factory, transaction handlers, ledger calculations, queries, job persistence, attachment references and storage ports. Keep the pool private to storage. |
| `DealRadarExtensionKit` | Reuse lightweight presentation assets, issuer branding and code rendering. No extension, shared container or new App Group required. |
| `DealRadarSync` | Core's public change and asset ports, CloudKit and WebDAV adapters. No direct deal upsert, replay reducer or provider-specific business merge. |
| `DealRadarAppCore` | Shared workspace clients, command submission, route resolution, observation lifecycle, account display and notification actions. Accept narrow interfaces, not a required AI or ingestion service. |
| `DealRadarAI` | Model adapters, vision and task-specific codecs behind domain interfaces. No storage handle, business writer or production authority. |
| `DealRadarMacIngestion` and `DealRadarWebIngestion` | Source readers, future wx-db client, public documents and existing airline refresh adapters. Move live dependencies out of the shared service container. Keep mileage refresh distinct from campaign analysis. |
| Mac processing boundary | Compose Core, AI and source interfaces in a Mac-only library shared by the app and evaluation runner. Own job orchestration, retrieval, planning and Mac-only recovery. No views. |
| App targets | Compose services explicitly. The phone links shared workspace, local storage, sync and platform presentation only. No transitively reachable analysis engine, source monitor or AI material queue. |
| `DealRadarEval` and `DealRadarOps` | Build explicit test or administrative compositions. Diagnostics default to observation; any authorized business correction uses the same command boundary. |

Compile the phone graph independently. Do not satisfy the existing shared initializer by injecting a dummy model. Move AI-assisted mileage interpretation into the Mac composition and expose local mileage queries and manual facts to both apps. Check the dependency graph as well as runtime calls; a feature flag alone is not separation.

## Recognition handoff

The Mac gives the [AI pipeline](AI_ARCHITECTURE.md#material-preparation) an immutable revision of permitted material. The host retains the library, selection generation, component IDs, revision, task, run ID and requested scope. A result references that envelope; generated text is never the only locator. There is no global model-authored mutation protocol.

| Result | What the host commits | What must not follow implicitly |
|---|---|---|
| New opportunity | Stable `Offer` plus `OfferSource` linked to captured `Source` revisions; publish to All offers and search | A requirement to complete a Wiki, match an existing activity or prove eligibility first |
| No new offer | A completed discovery receipt for the covered material | Closing the fact task, deleting an earlier discovery or dropping pending attachments |
| Suggested association | Validated, reversible evidence or identity links, with the original references retained | Reassigning personal facts by similarity, recency or response order |
| Revised explanation | A dated Wiki revision with evidence and field protections | Changes to an allowance, calendar or confirmed participation |
| Proposed fact or typed feature result | Evidence and a scoped command if authority and dependencies are established; otherwise pending evidence | A grant from public terms, progress from a payment, or a write to an arbitrary candidate |
| Missing input, failed run or failed commit | Recorded gap or retryable work, independent of committed siblings | A negative business result or a successful completion receipt |

The contract is shared by live work, backfill, isolated evaluation and reviewed reanalysis. A manual import can require confirmation before publication; ordinary authorized discoveries do not become a confirmation queue.

## Acquisition and durable work

Each adapter reports supported history, incremental reads, stable identity and order, lookup, media quality, continuation and known gaps. Check permission before acquiring bodies, following references, assembling context or replaying. Changing selection invalidates queued reads and stale run IDs; a late result cannot reintroduce newly forbidden content. Apply [source-specific retention](product/Records.md#retention-and-deletion) to previously committed facts.

- **Messages:** cover the full authorized inbound stream, including filtered folders. Detect cursor invalidation or source replacement. Do not limit discovery to known senders or an arbitrary history window.
- **wx-db:** pull only explicitly selected groups and subscriptions, initially none. The upstream service owns WeChat extraction, the original archive and official-account retrieval. Preserve references, authors, quotes, order, revisions and late media. No direct WeChat database access. Missing API support is a visible dependency, not an empty source.
- **Other material:** selectively retrieve public informational pages and rule PDFs; recheck redirects and never execute an enrollment, invitation, claim or redemption URL. Product handbook research requires a product-specific request. Keep Mac import drafts, file groups and proposed targets editable and recoverable. A phone attachment is a manual record asset only.

On setup offer recovery first, then let manual use, profile entry, live capture and a one-time scan of all available authorized history proceed independently. Backfill toward a source boundary while processing live pages from a separate continuation. If the upstream cannot snapshot, overlap pages and reconcile stable IDs. Commit material or reliable references, missing-part markers, pending work and the safe cursor together. Never move past uncaptured input. Record captured and analyzed coverage separately. Resume interrupted pages on launch; do not schedule recurring full scans.

A Mac queue actor persists work ID, target, input revision, priority, attempt, next retry and run ID. Coalesce only compatible work, such as the same sender window. Preserve still-unaccepted parts and independent siblings. Bound concurrency, serve urgent live work before history, reserve progress for backfill and pause experiments first. A late attachment invalidates only affected work. A changed profile requires reassessment, not a new source scan.

## Business identity and storage

Use stable opaque IDs and foreign keys. A display label, message ID, timestamp, card suffix, model array position or current list order cannot stand for a business identity. The following are logical relationships, not a schema migration:

| Domain | Authority and relationships |
|---|---|
| Evidence | `Source` identifies upstream material or a submission, with ordered revisions and components. Evidence points to the supported passage, page, region or personal confirmation where available. Preserve speaker, authority and time. |
| Discovery | `Offer` is the manageable opportunity, called an activity in product rules. `OfferSource` preserves one sourced interpretation and its anchors. One article may yield many offers; many materials may describe one offer. A sender window can reference multiple source parts. The Wiki is optional, versioned prose on the offer. |
| Continuity | Independent identities, confirmed series, scoped terms and effective versions remain distinct. Keep canonical membership, prior IDs, explicit splits and negative links. Similarity can group rows visually without creating a Group entity or transferring ownership. |
| Personal context | Institution, customer relationship, product, actual card, payment account, membership, invitation and region are related but separate. The catalog represents actual holdings, not the whole market. |
| Participation | Link a tracking relationship to applicable enrollment windows, earning periods, goals, tiers and awards. One enrollment may cover many earning periods. An older award can remain unsettled alongside a new period. |
| Benefits | An award can lead to a claim right and several distinct grants. Instances, balances, standing privileges and shared pools can also exist without an offer. Access paths to a pool do not own copies of it. |
| Operations | Coverage, receipts, pending effects, transfer state, reviews and audit history support recovery. They are not independent authorities for balances, plan execution or ownership. |

Keep current relations and rule versions in SQLite, numeric observations and allocations in specialized ledgers, business originals outside SQLite, and before/after history separately. Rebuild FTS5 indexes, presentation summaries, fit, task projections and desired notification requests from accepted state. Do not rebuild ownership by replaying a potentially pruned audit trail.

Represent money, counts and points with exact scaled quantities and units. Keep zero, bounds, approximations and unknowns distinct. Do not total unlike currencies or programs. Store instants with governing zone and original precision, calendar dates as civil dates. Distinguish effective time, known-through cutoff, arrival and commit time.

## Write and recovery contract

Every local change, including a phone action, synced fact, correction, restore merge or model-assisted change, goes through a typed service operation. A command carries library and generation, operation ID, origin, target scope, relevant expected revisions and evidence. Keep the database pool private to the writer.

1. Read a consistent snapshot. Perform inference, lookup, file staging and other slow work outside the transaction. Freeze the accepted input and result identities for retries.
2. Under a serialized write, reject the wrong library or retired authority. Return the previous receipt for a duplicate operation. Detect incompatible reuse of an ID. Recheck dependencies, applicable period, ownership, user protections and evidence. Hold ambiguous effects without rejecting unrelated work.
3. Commit the affected records, ledger entries, provenance, audit, idempotency receipt, projection invalidations and required outbox work atomically. Acknowledge only after a durable commit. A failed save is not a completed scan.
4. Observe the commit locally. Workers deliver files, sync and notification changes afterward. On restart reconcile pending effects by stable identity, rather than blindly repeating an external action. Requeue stale calculations against a current snapshot; suppress invalidated plans before recomputing.

Operation identity prevents retry duplication. Separate business identity checks reconcile two independent reports of one real event. If the relationship is uncertain, preserve the reports without pretending they prove either one or two events. A split repartitions supported facts, never clones progress, usage or grants. Preserve an unresolved fact once for review.

## Profile, fit and planning

Keep recognition, attention, eligibility and actionability independent. Following is the default discovery feed; All offers and Not followed retain genuine discoveries. Ignoring marketing is not rejecting an owned benefit. Recompute affected fit and future plans on changes to interests, holdings, regions, invitations or terms. Do not withdraw earned assets or reset participation.

**Holdings.** Accept incomplete manual profiles and batch card screenshots on Mac. Preview matches, conflicts and updates; identical last digits are not proof. Before initial setup is complete, absence is unknown. After setup, no card at a required bank means no existing holding; a represented bank with a missing required product is unknown, not automatically ineligible. Absence is not evidence of new-customer status. Evaluate conjunctive requirements on the same card, preserve alternatives and exclusions, and distinguish residence, issuing branch, participation region and transaction location. Keep the reason and supporting holding for a decision.

**Plan generation.** Mac creates bounded future occurrences for followed, eligible actions. Manual signup uses its actual window. Organizer-managed and unnecessary signup generate no manual task and no fictitious confirmation. Unknown eligibility or unsupported timing blocks only the dependent action. Direct-use offers stay available without automatic tracking. Timed releases and claims may need plans even without signup. An unambiguous official personal receipt confirms the matching scope once, cancels its prompts and starts tracking, even if rules are incomplete, unless an explicit stop or permanent ignore forbids resumption.

**Time and scope.** Model overall validity, enrollment, earning, limits, award determination, claim, use and reset separately. Each names its owner, calendar, zone, effective interval, anchor, prerequisites, exceptions and applicable limits. Respect civil boundaries, rolling periods, consecutive periods and anniversaries. Do not guess a missing anchor. Intersect each calendar with its applicable terms; enforce simultaneous caps at their actual consumption event. Persist a finite coverage horizon beyond the longest reminder lead. Retain unsettled older obligations independently.

A slot is identified by activity, obligation, subject, cycle and distinct occurrence, not by its mutable notification time. A moved opening updates a confirmed slot; an extra opening adds one. Keep prior responses when retiring a slot. Diff plans against dependency revisions before publishing. The phone can suppress fulfilled slots and reschedule received intentions, not invent obligations beyond coverage.

**Example:** June through December, one signup per customer per quarter, monthly earning per card, two eligible cards and two awards total per customer. If partial June is included, there are at most three signup scopes and fourteen monthly card-goal scopes, all referencing one award limit. August signup alone proves neither July credit nor Q4 enrollment. A late payout belongs to its earned period. See [compound periods](product/Participation.md#planning-and-compound-periods).

## Progress, awards and benefits

- Progress is manual by default. A direct personal official notice may update only an unambiguous goal, subject, unit, period, meaning and cutoff. Preserve absolute totals, independent changes, corrections and achievement separately. A later-arriving older total cannot displace a newer confirmed one. Never infer progress from an ordinary spend or refund. A targeted screenshot update requires confirmation.
- Keep qualification, claimability, claimed, delivered and used distinct per tier. A cash credit records a settled outcome, not a voucher. A claim right and its delivered item can have different validity windows. Do not call a missing receipt a failure or close outstanding awards merely because earning ended.
- Track individual vouchers, codes, nights and passes by instance or known batch quantity. Preserve balance checkpoints, expiry buckets, mileage refresh, qualifying versus spendable units, membership terms, standing privileges and periodic claim rights. A public product promise is not an unused personal balance. No payment optimization, booking, cancellation or return workflow.
- A pool owns its period and credits. Cards and services are access paths. Debit confirmed use once, apply rollover and reset only to supported quantities and periods, and preserve independent grants. Three cards sharing six visits still expose six visits. If two offline reports compete for one remaining visit, preserve both, withhold a definite balance and resolve as corroboration, independent use or calibration. Do not promise availability or clamp to zero (Q4).

## Workspaces and interaction

Use SwiftUI and native Liquid Glass controls on macOS and iOS 26+, with standard adaptive navigation and no immersive header requirement. Views subscribe to paginated local queries with stable selection IDs. Commands originate from the same typed routes whether invoked by touch, keyboard, menu bar, search or notification. No new App Group is required.

| Surface | Read model and behavior |
|---|---|
| Discovery | One opportunity with sources. Switch chronology or institution grouping; remember browsing choice and compact, standard or detailed density by device and mode. Preserve selection and position. Show uncertain similarity inline. |
| Tracking | One campaign row with overlapping states and filters. Calendar and quick updates address the exact period, goal and tier. Keep previous unpaid outcomes visible. |
| Benefits | One inventory viewed by scenario, institution, card/account, type or expiry. Default to card/account on Mac and scenario on iPhone. Count pools once. Lead with usability, current amount, deadline and credential readiness. |
| Today | Derived from outstanding occurrences and personal tasks, not another inventory. Apply per-device module visibility and ordering before deduplication. Hiding a module never completes an action or disables reminders. |
| Detail and profiles | Progressive single-page detail, evidence inspector on Mac and focused presentation on phone. Link actual holdings, dedicated and shared rights. Offer compact or verified artwork views; avoid fabricated cards. |
| Search | Local FTS5, quick results, full filters and saved dynamic queries. Explicit Mac-powered questions return read-only sourced answers. Typing is not an inference trigger. |

Mac uses adaptive columns, customizable shortcuts, a persistent menu bar and independent workspace layout. Preview batch effects and support continuous keyboard review without capturing typing in editors. Import text, files, links and screenshots through one recoverable flow with editable grouping and target confirmation. Start iPhone on Today with Discovery, Tracking and Benefits as the other tabs. Allow contextual manual creation, confirmed enrollment, skips, progress, claims, use, notes and undo offline. Confirm target and quantity for ambiguous actions; opening an entry is never proof of success.

## Notifications and pending actions

The planner publishes action identity, period, entry, governing zone, validity, urgency and reminder offsets. Each device diffs its desired requests against native pending requests by action and offset. Reconcile after edits, time or permission changes, wake, sync and horizon replenishment. Recheck the actual target before executing a tap. A stale action cannot update another period. Snooze within validity; dismissing does not complete. Open a focused form when native input is insufficient.

Apply the [notification policy](product/Notifications.md) as data, not independent view logic. Important actions can interrupt; ordinary followed items enter optional 08:00 and 21:00 digests. Skip empty or obsolete deliveries. Count unresolved actions rather than individual alerts. Separate business notification history, delivery attempts and system messages. Personal claim, receipt and expiry alerts survive marketing ignores unless independently muted (Q1).

Base manual enrollment reminders on the signup window. Timed releases support off, ordinary, priority and must-grab. Group expiry by the quantity actually lapsing. Track achievement, claim, payout and bounded overdue checks separately. Honor quiet hours (default 23:00–08:00), OS permission and Focus. Prefer the likely active device with an agreed primary when uncertain. Only must-grab defaults to redundant offline scheduling (Q2). Neither delivery nor cancellation on an unreachable device is guaranteed.

## Correction and review

Protect the edited field and scope, not the entire object. Distinguish a recognition fix, private terms and a fixed preference. Show a before/after preview with evidence and affected plans for natural-language corrections. Remember confirmed distinctions separately from advisory examples at record, series, selected source, institution, product, general guidance and personal preference scope. Expose provenance, validity, last use, edit, disable and delete controls.

Use impact to prioritize review. Imminent loss or a meaningful ambiguous write can create one actionable question; harmless gaps remain visible without creating work. Offer deferral and close resolved questions automatically. Record object and global history. Undo issues a compensating command for the affected field, action or batch, preserving later independent changes and never reversing an external action.

Reanalysis uses an isolated library with frozen scope, evidence availability, cutoff and base revisions. No live effects. Compare outcomes, preview material changes and recheck protections, synced actions and revisions before applying eligible differences through normal commands. Never replace the library with shadow rows. Use a verified recovery point for large changes.

## Replication and device lifecycle

Each device commits locally and queues semantic changes in the same transaction. Maintain library ID, pairing generation, backend epoch, origin and per-origin sequence separately. Transfer immutable change batches, dependencies and asset references, not a live database file. Deduplicate incoming operations, track missing ranges and advance acknowledgment only through durable contiguous coverage. Retry out of order deliveries without treating arrival order as authority. Preserve tombstones or require a new verified baseline for a replica older than retained history.

Merge independent fields and increments. Use causal order and a stable tie-break only for concurrent low-impact preferences, never for balances or ownership. Honor user protections, business cutoffs and confirmed identity. Keep distinct items distinct. An old edit cannot resurrect a deleted record. Preserve genuinely new offline work for review or as an independent right. For one baseline and the same changes, duplicate and reordered delivery must converge on the same business state.

| Operation | Contract |
|---|---|
| Off or paired | One active Mac and at most one phone. Choose Off, private CloudKit or WebDAV. Confirm the intended library. CloudKit uses same-account discovery where supported; WebDAV uses a temporary one-use QR or manual pairing, never a durable password in the code. |
| Normal transfer | Trigger on changes, foreground and recovery, with periodic checks for gaps. Prioritize personal actions, imminent plans and credentials. Use CloudKit change signals or lightweight WebDAV checks. Preserve work on outage or account mismatch; an empty remote response is not deletion. |
| Pause or unpair | Pause preserves local changes and known reminders. Unpair warns about unsent work, retires authority, stops related reminders on reachable devices and offers read-only retention or explicit removal. Disclose inaccessible unsent changes. |
| Backend migration | Stage a resumable copy under a new epoch. Reconcile both devices, verify a recovery point, pause publication at agreed watermarks, transfer the final delta and verify records and originals. Keep the old authority until cutover. Only one epoch accepts production writes. Queue later actions, then re-pair; never delete the old library automatically. |
| Device replacement | Explicitly retire the prior pairing or Mac role. Restore or transfer a verified library, reconcile pending work, recheck permissions and source coverage. No implicit takeover or full reanalysis on pairing. |

## Originals, retention and recovery

Keep all genuine structured history, including unfollowed and expired offers. Retain original business Messages text and manual input, dated relevant web passages, and stable wx-db references with necessary excerpts rather than another chat archive. Keep source receipts, corrections and outcomes long term. Routine detailed diagnostics and uncollected SMS text expire after 30 days by default. Bound transient context, preserve unresolved work, and separate explicit developer capture and evaluation material from routine cleanup.

Stage files outside the writer, check completeness and publish immutable versions before committing ready references. Preserve original-quality business attachments indefinitely by default on Mac. Track Mac, remote and phone availability independently, including missing originals and preview-only material. Recover abandoned staging after crashes. Check all live references, drafts, transfer jobs, trash and backup pins before collection.

Sync structured business history. Prioritize active codes, tracked entries, essential terms and favorites on iPhone; fetch other originals on demand. Cache eviction does not delete masters. A phone-created original is not expendable until a durable copy is acknowledged. Mark offline readiness and dynamic credential freshness accurately.

Explicit deletion enters 30-day trash with restore and confirmed early purge. Expiry, ignore and stopping tracking are not deletion. Purge exclusive live payloads, search and recoverable history, retain minimal anti-resurrection markers and propagate removal. Do not erase independent grants, the upstream archive or historical backups (Q3).

**Backup.** Take a consistent SQLite snapshot with pinned original versions, not a file copy of an active WAL database. Store a verified manifest with generations, layer versions, coverage, counts and missing assets. Publish completion last. Automatic incremental rotation retains seven daily, four weekly and twelve monthly points; manual full copies persist until explicitly removed. Rotate only data unreachable from retained points. Maintain a local and an independent external destination with separate catalogs, retries and namespaces from sync.

**Restore.** Support personal business data, knowledge/configuration and evaluation as separately selectable layers with dependency checks. Exclude credentials, regenerable caches, the wx-db archive and obsolete device authority. Existing JSON and Markdown exports are not backups. Preview in isolation, default to selective merge, preserve later actions and skip known later purges unless explicitly restored. Disclose missing deletion history and partial originals. Full replacement requires explicit loss confirmation.

Before destructive migrations, large changes, resets or restore, reconcile pending phone work, pause competing writes, recheck the preview and require a verified recovery point. Validate a staged root and use a durable switch journal to recover the last verified root after interruption. Establish a fresh sync baseline and rebuild future plans without replaying historical alerts. Never assume an unreachable phone has no unsent changes.

## End-to-end check

1. A selected sender shares an offer and later a poster. A separate article clarifies the terms. Confirm one opportunity with several evidence links, not a second task for the repost. A profile change recomputes fit without rereading the source.
2. The person opens an entry on iPhone, then confirms signup. An official receipt contains no new offer. The fact path corroborates the same enrollment and cancels remaining scoped prompts. A manual 2,400 through December 14 survives an older official 1,800 through December 12.
3. In January a notice grants two identical vouchers for December. Settle the December award, create two independently usable instances, and do not enroll the person for January. Use one offline. Reorder deliveries, repeat the receipt and restart after each commit. One voucher remains usable; one is used.
4. Repeat after correction, selective undo and restore. Verify current ownership, issue count, source links, outstanding actions and absence of stale reminders. Run a disputed last shared credit as a separate variant. The outcome must remain unresolved until reconciled.

## Delivery and operating checks

Start with disposable storage, deterministic time, a fake source, a notification sink and no live credentials. Prove durable intake, immediate discovery, independent personal evidence work and retry first. Add identity, enrichment, fit and scoped business operations incrementally with the [AI delivery sequence](AI_ARCHITECTURE.md#verification-and-delivery). Exercise real command handlers on two local replicas before enabling provider effects. Test permission revocation, stale results, replay, storage failure, offline conflicts, missing assets, interrupted restore and backend cutover. Compare business outcomes rather than layout or cache state.

Show last successful capture, analysis, plan coverage and synchronization separately. Ordinary controls expose progress, gaps, pause, resume and retry. Optional Mac diagnostics expose actual run, context, version and outcome details where retained, never invented data. Phone status stays lightweight. Real provider access, notifications, visual entry ownership and upstream history require separate evidence.

## Non-goals and unresolved dependencies

Do not add a general event bus, distributed consensus, a vector database, a permanent second inference stack, a separate task database or a compatibility dual-write layer by default. Introduce a new component only against a measured failure of the simpler design. The proposed runtime uses no direct WeChat reader, automatic transaction matching, phone AI, or autonomous external signup.

The specific wx-db interface, quality of upstream originals, signed CloudKit access, supported WebDAV capabilities, native notification affordances and visual attribution precision remain [verification obligations](product/Acceptance.md#capability-checks). No choice here assumes they work. The engineering plan starts with two isolated local libraries and fake delivery, so these checks need not block the business kernel.
