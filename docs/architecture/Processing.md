# Mac processing: from material to plans

[Architecture](../ARCHITECTURE.md) · [Discovery requirements](../product/Discovery.md) · [Business commands](State.md#command-contract)

## Acquisition contract

Each adapter exposes capabilities, a source-scoped historical page, an incremental page and optional lookup of a permitted reference or attachment. Cursor tokens are opaque to the scheduler. The normalized input describes the source namespace, stable upstream identity if available, revision, author and subject clues, original and observed times, quote links, parts, file availability and explicit gaps. This defines what the application needs, not a wire format imposed on wx-db.

| Adapter | Boundary |
|---|---|
| Messages | Paginate all available authorized incoming records, including filtered and unknown senders. Preserve stable identities across overlapping pages. Detect source replacement or invalid cursors and reconcile coverage instead of interpreting it as an empty new stream. |
| wx-db | Request only selected groups and subscriptions. Consume upstream articles, quoted references and late media. Where the interface cannot establish stable order, coverage or original quality, record that limitation. Do not open WeChat storage or independently follow article links. |
| Public documents | Retrieve relevant informational pages and rule PDFs only. Classify the destination before retrieval and at redirects. Do not visit an action or uncertain state-changing URL as a means of discovery. Use retrieval metadata and unchanged revisions to avoid needless processing. Card research requires an explicit product request. |
| Manual Mac import | Create a durable draft with parts, suggested groups, intent and target. User regrouping changes the draft revision. A stale response cannot overwrite a newer grouping. Preserve failed material until explicit disposition. |
| Phone material | Receive a manual business record and its assets through sync. Never promote the transfer to an analysis job. Only explicit, bounded text questions and correction requests reach the Mac analysis interface. |

Maintain a selection generation per source. Check it before acquiring any body, resolving a quoted reference, fetching a file, building context or starting replay. Cancel pending reads and invalidate their run IDs when selection changes. A result returning after revocation cannot introduce freshly retrieved source content. Previously retained business facts remain governed by retention and deletion rules. Never traverse a reference to an unselected conversation just because a permitted message points to it.

### Capture and work scheduling

1. At initial scan, establish the available high-water boundary where supported. Backfill to that boundary and poll for live changes independently. Where the adapter lacks snapshot semantics, overlap reads and reconcile stable identities. Maintain per-stream coverage, known holes and the last successful read. No arbitrary row or age cap.
2. Persist a page's captured components, available material or explicitly missing-part markers, pending work and safe continuation together. Never move a cursor beyond uncaptured input. A re-fetchable reference is sufficient only if its stability and retention are known; otherwise stage necessary material first or retain a visible gap. Interrupted pages may repeat.
3. Distinguish captured coverage from completed interpretation. An unavailable component can leave a partial result and a follow-up job. Record terminal dispositions per independent group: accepted, non-offer, unresolved evidence, awaiting review or explicitly abandoned. Provider errors, invalid output and write failures remain failures, never negative training samples.
4. One Mac actor owns the local queue. Persist work ID, target, input revision, run ID, priority, status, attempts and retry time for work that must survive restart. Requeue interrupted jobs on launch. A result from a cancelled run or superseded input cannot claim success. Use short database transactions, never hold a writer while waiting for I/O, and bound technical retries separately from semantic follow-ups.
5. Favor near-deadline work, live material and interactive requests. Bound concurrent inference and document processing, allow history to advance and pause experiments first under pressure. Coalesce pending work for the same sender window, never for the whole group. Measure queue age and throughput by class. Run both historical backfill and live work on the single resident local 4B model without runtime weight swapping: hard-reserve live concurrency slots for real-time WeChat and SMS, cap concurrent bounded-thinking SMS calls, batch queued backfill by capability to preserve KV prefix cache, and defer `Fit` and `Compose` for expired historical offers.

A missing upstream API is not an empty source. Implement contract fixtures first: changing pages, selected and revoked streams, late revisions, quotes into unauthorized scopes, missing files, reordered replies and provider downtime. A real adapter must pass the same suite and report the range it actually covers.

## Sender windows

Build a temporary window by source account, selected group ID and stable sender ID. Without trustworthy sender identity, process self-contained items separately; never join by display name. Order parts by source time and stable upstream order, not download time. Keep original message, revision, component and sender references. Distinguish authored text from other people's quotes; keep independently complete forwarded articles and posters as separate attributable documents. There is no permanent topic reconstruction.

- **Collect:** coalesce adjacent contributions by the same sender across unrelated chat. Bound idle gap, total span, part count and input size. Treat values as measured scheduling settings, not business identity. An urgent item bypasses the ordinary coalescing delay. A continuous stream cannot postpone first analysis indefinitely.
- **Analyze:** submit an immutable window revision, marking prior context versus new components. A negative or incomplete first result does not remove fragments from the open window. Several offers may share a window. Split oversized shares at document boundaries with limited overlap. A reused part is context, not a new event.
- **Advance:** record the exact covered component revisions. If new material arrives during analysis, retain the unprocessed parts and schedule the latest revision. If a stale result cannot commit, carry all still-unaccepted parts forward, including those displaced from the visible window. Restore pending work and the bounded context needed to complete it after restart.
- **Close:** discard expendable context under the [retention policy](../product/Records.md#retention-and-deletion). Keep original references and outstanding attachment work. A late file reopens only its source material and affected business decisions, even after the window expires. A later vague message is not a late attachment. Independently identifiable updates can find the activity through normal business lookup.

A names Bank X, B posts a value, and A later shares a poster. Before A's poster, B's value cannot complete A's offer. If A's poster independently supports the benefit, publish it once. Replaying with a different page size, startup boundary or overlap must not change ownership or duplicate issuance. Evaluate a group window as one isolated input; server-side concurrent requests must not share prompt context.

## Interpretation boundary

Use the [AI recognition pipeline](../AI_ARCHITECTURE.md) and [application handoff](../ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh). Publish discoveries independently of personal evidence work, optional linking and prose enrichment. Preserve the difference between a complete empty answer, a partial interpretation, a missing component and a failed call. The [business services](State.md#command-contract) own actual changes and durable receipts. Recompute affected activities and guides, not the entire archive. Eligibility and planning use committed facts, never a raw completion.

## Fit, calendars and invalidation

Compile supported conditions into typed predicates with explicit subject bindings, AND, OR, exclusions and three-valued results. Evaluate a compound card clause against each single eligible holding before combining alternatives. Apply the [bank absence rule](../product/Discovery.md#personal-profile-and-eligibility) only after profile initialization. Keep new-customer status, card tier, issuer relationship, region and invitation separate. Return result, supporting bindings, failed clauses and material unknowns. An unsupported condition remains visible and blocks only actions whose validity depends on it.

Separate eligibility from earning goals, and interest from both. Plan a followed eligible manual signup using its own window; automatic enrollment produces no manual prompt and no fabricated participation. A confirmed personal right enters the wallet independently of the promotional filter. Existing personal actions, including stops and skips, constrain planning.

Represent each calendar component as a scope, governing zone, effective interval, anchor, recurrence, exceptions, prerequisite references and limits. Preserve source inclusivity. Convert exact windows to half-open intervals internally; convert inclusive civil dates using calendar boundaries, not fixed 24-hour additions. Evaluate relative periods from the actual triggering event. Do not guess missing holiday rules, ambiguous local times or an unknown anniversary. A cyclic or unsupported prerequisite remains unresolved.

Expand a finite look-ahead including the longest applicable notification lead, plus a bounded replenishment margin. Include unsettled historical obligations separately. Compute only intersecting periods and evaluate simultaneous caps against confirmed outcomes. Persist the covered-through boundary for each plan. Use the [stable slot policy](State.md#stable-identity-under-change) to diff creates, changes, retirements and retained responses. Never create an unbounded weekly OS trigger.

| Change | Recompute | Preserve |
|---|---|---|
| New poster or correction | Affected evidence dependencies, claims and current guidance | Unrelated sources and confirmed personal actions |
| Interest or holding update | Matching fit, future eligible plans and visible feeds | Recognition results and already granted rights |
| Enrollment, skip or cap consumed | Applicable dependent slots, suppressions and deadlines | Other periods, unrelated tiers and older unsettled awards |
| Rule extension or changed date | Affected version interval and future schedule | Explicit past enrollment and earned-period allocation |
| Quiet hours, device availability or notification permissions | Delivery intentions and device requests | Business facts, ownership and the task itself |

Each invalidation increments the relevant dependency revision in the same transaction as its cause. Suppress known-invalid actions immediately. Compute expensive plans against a consistent snapshot, then compare revisions before publication. If stale, discard and requeue; do not briefly expose an obsolete reminder. Persist the revision and coverage boundary even when a valid result is empty. Distinguish empty from pending or failed. The phone may suppress fulfilled or expired slots and reschedule received intentions, not invent new future obligations.

### Worked plan: quarterly enrollment and monthly earning

Consider an offer valid June through December. Registration is once per customer per calendar quarter, progress is per eligible card per month, and no more than two awards may be earned per customer across the offer. Assume the terms explicitly make June eligible in the first partial quarter and define the registration windows. Intersect the validity with Q2, Q3 and Q4; do not create an April or May reminder. With two eligible cards there are up to three registration scopes and fourteen monthly card-goal scopes, not fourteen signup tasks. A single customer-wide award counter is referenced from all fourteen goals.

An August signup satisfies the remaining Q3 registration requirement only. Determine July credit from the actual retroactivity rule, never from the quarter boundaries alone. A September achievement awaiting adjudication is not automatically a consumed award slot. A late October notice confirming a September award updates that September allocation and the shared counter. If it confirms the second and final award, retire only opportunities that can no longer earn a reward. Preserve all unsettled claims, issued vouchers and the original registration evidence. If the rules cap claims rather than awards, debit the counter at the claim event instead.

## Review, questions and experiments

Text corrections produce a field diff with provenance, affected periods, dependent plans, proposed memory scope and expected revisions. Confirmation, not text submission, invokes the command handler. Search questions use existing records and evidence through a read-only interface with no mutation capability. Report scope and freshness. A question cannot become an import or an automatic purchase recommendation.

For reanalysis, record the scope, available source revisions, cutoff, missing evidence, provider configuration and production base revisions. Run in a separate library without live effects. Classify differences as supported additions, material changes, protected conflicts or regressions. Apply only eligible differences as new commands, not copied rows. Revalidate on application against current facts including synced phone changes. Offline changes arriving later still follow the conflict rules. See [evaluation and rollout](Delivery.md#evaluation-design).
