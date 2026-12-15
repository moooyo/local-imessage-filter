# Business state and commands

> **Historical enterprise-scale study · 2026-12-15.** Superseded by the clean-slate 8-table personal architecture in [ARCHITECTURE.md](../ARCHITECTURE.md). Retain the ledger and conflict examples as reference invariants, not a required table or command-bus blueprint.

[Architecture](../ARCHITECTURE.md) · [Participation requirements](../product/Participation.md) · [Record integrity](../product/Records.md)

## One authority per fact

Use a private GRDB database pool per active library and device. Enable foreign keys, WAL and serialized writes. Use full synchronous commits for acknowledged personal facts and capture receipts; measure the cost with representative batches rather than weakening durability by default. No network or file operations in the write transaction. Keep original bytes in the [asset store](Replication.md#originals-and-availability).

| Authority | Examples | Recovery rule |
|---|---|---|
| Current relational records and explicitly versioned terms | Activity identity, card ownership, effective rules, enrollment confirmation, award allocation, protected fields, deletion state | Restore the consistent records and their references. Never replace them by reducing a partial audit trail. |
| Domain-specific facts and their corrections | Progress observations, usage, allowance credits, point batches and official balance checkpoints | Recompute the corresponding numeric result from accepted, scoped facts. A cached balance is never independently writable. |
| Derived data | Search index, list summaries, fit, occurrence projections, notification intentions and counts | Discard and rebuild from appropriate inputs. Preserve the personal actions, overrides and occurrence identities to which they refer. Only Mac generates new plans. |
| Operational records | Source coverage, command receipts, change streams, pending effects, retry state and acknowledgments | Recover or reconcile work. They are not an alternative authority for ownership. |
| Audit history | Before and after values, affected fields, reasons, origin, evidence and inverse references | Explain or propose a compensating action. Subject to permanent removal; never use as a second writer. |

## Relational model

These are logical table families, not a migration script. Use opaque stable identifiers for objects, unique natural keys where supported, explicit foreign keys and join tables for many-to-many relationships. IDs do not encode a mutable title, amount, latest issuer, current date or row position. An independently created record on either device gets a distinct ID. Preserve origin IDs through consolidation and sync.

| Family | Important relations and constraints |
|---|---|
| Library | Library ID, active data generation, schema version and local device identity. Pairing and transport epochs are separate from data generation. No cross-library references. |
| Capture | Source account and authorized stream, upstream item, revision, component, quoted item, original order and availability. Unique delivery within the source's identity namespace. Multiple revisions may describe the same item. |
| Evidence | A passage, document page, region or personal statement with provenance. Support many evidence links per field and many facts per region. Store authority, speaker, subject, effective interval, uncertainty and supersession. |
| Catalog | Institution, customer relationship, account, product version, actual card, membership, applicable region and invitation. Link each holding to its product and applicable accounts with validity intervals. Neither last four digits nor logo is a key. |
| Knowledge | Series, activity, scoped rule version, components, entry points, guide claims, question threads, exclusions and identity decisions. Rule versions may coexist for different audiences. Separate public, private and user-defined terms. |
| Relationship | Interest policy, follow and tracking state, explicit exclusions, pins, review items and field protections. A saved item need not be tracked. A manually created task has an owner and due scope; Today references it rather than copying it. |
| Participation | Enrollment window and subject, earning period and subject, goal definition and tier. Link one enrollment to many earning periods and one customer to multiple eligible cards. A confirmed enrollment is unique for its registration scope. |
| Progress | Observations reference exactly one goal, earning period and applicable subject. Include quantity, unit, observation kind, coverage, effective time, known-through time, origin and any superseded fact. |
| Awards | One award decision per qualifying scope, tier and award slot. An award may need a claim and may be settled by several grants. One issuance batch may satisfy several awards via explicit allocation links. A direct grant needs no campaign. |
| Inventory | Entitlement, voucher instance or counted batch, validity, service, account balance, membership or privilege. An issuance line has a unique instance ordinal within its batch. Issuer credential identifiers are scoped to the issuing system; retain distinct evidence even without a code. |
| Limits | Limit definition, owner, applicable access paths, validity period, credit buckets, units, consumption facts and allocations. Each use draws once from the applicable pool, not once per card that can see it. |
| Planning | Stable occurrence slots, personal responses, plan revisions, desired notifications and local delivery attempts. Notification history is distinct from the operation journal. |
| Control | Command receipts, source-child disposition, impact batch, audit entries, review resolutions, invalidations, pending work, change bundles, inbox, outbound sequences and peer watermarks. |

Store instants in UTC alongside original zone and precision. Store calendar-only values as local civil dates with their governing calendar, not synthetic midnight instants. Keep effective time, data cutoff, arrival and commit time distinct. Use exact scaled integers with explicit unit and scale for money, points and counts; validate range and checked arithmetic. Preserve exact values on the wire without binary floating-point conversion. An amount of zero, unknown amount, bound and approximation are distinct values. Never sum across unrelated currencies or programs.

### Stable identity under change

Each recurring slot has a durable ID keyed by its activity, obligation kind, applicable subject, calendar cycle and distinct slot within that cycle. Rules and times are versioned attributes, not the slot ID. Moving Friday's opening from 10:00 to 11:00 updates the same slot if continuity is established. Adding a second opening creates another slot. Removing an opening retires its pending action, not its recorded outcome. If the same slot cannot be established, leave the prior action attached to its historical slot and request a decision where it matters.

Model scope explicitly: `(scope kind, owner ID, rule component, interval ID)`. A customer-wide enrollment can cover per-card monthly goals subject to a customer-wide award limit. The goal never inherits an enrollment's scope by convenience. Award identity points back to the earned period, even if no longer active. An independently granted benefit can outlive all those records.

Represent consolidation as confirmed identity links with canonical membership, evidence and resolution revision. Uncertain similarity is a display group only. Keep explicit negative links. Merge verifies subject and period compatibility and the absence of contradictory separation decisions. A split repartitions facts using their original anchors; never clone an enrollment, progress amount or grant. If a personal fact cannot be assigned, preserve it once in review. Resolve a late reference through the identity history appropriate to its original scope, not an arbitrary current group member.

## Command contract

UI actions, AI proposals, notification actions, phone changes, restore merges and administrative edits use the same library-scoped business services. A command here means a typed operation on a service, not a separate command bus. Only AI proposals pass through [Lean Resolver V1.2](Resolver.md#boundary-and-contract). `Submit` is a request, not a receipt. The service owns semantic deduplication, corroboration, protected edits, ledger reconciliation and atomic grouping. Only the writer can confirm persistence. Source capture and worker bookkeeping use separate restricted transactions that cannot change user facts. No public repository method accepts an arbitrary hydrated object as a replacement.

| Input | Required meaning |
|---|---|
| Request identity | Stable operation ID allocated before submission and retained through retries. Bind it to library, origin and immutable intent. Reject reuse for different content. A newly intentional second use gets a different ID. |
| Target | Typed target IDs and scope. A redemption names the instance; a progress adjustment names goal, period, subject and unit. Unresolved evidence is not a command against a guessed target. |
| Preconditions | Base revisions for relevant fields, terms, ownership links and suppression state. Include source authorization generation for new source work. Do not invalidate an unrelated note edit because a badge changed. |
| Authority | Explicit user action, confirmed personal evidence, supported knowledge update or administrative decision. Transport is provenance, not authority. Carry original device, evidence, effective time, batch and any compensated operation. |
| Payload | Business intent such as confirm enrollment, record a delta, resolve a use, allocate a grant or retire a slot. A toggle is represented as a desired state, not an instruction to invert whatever is current. |

Return one of: **committed** with durable receipt and resulting revisions, **already applied** with the original receipt, **no change** with a reason, **needs review** with a saved question and evidence, **stale** requiring a fresh decision, **rejected** with a permanent reason, or **failed** with a retry classification. Saving a review item is not confirmation of its proposed fact. Never synthesize a successful result from an in-memory draft.

### Transaction sequence

1. Prepare expensive work and stage any required originals outside SQLite. Resolve a proposal once against a consistent read snapshot. Return explicit target IDs, supporting observations, dependency revisions and the intended effects. Ownership resolution is not repeated in a generic save helper.
2. In one writer transaction, check the active library generation, operation receipt and immutable intent. A previous success returns its receipt. Validate touched revisions, authorization, field protections, period identity, invariants and semantic duplication. A stale decision either rebases under a permitted field rule or exits without applying its obsolete changes.
3. Write the business records and evidence edges. Commit a coupled award, its issuance lines and associated settlement together. A notice issuing two vouchers cannot settle the award after inserting only one. Persist personal actions, affected numeric projections and suppression of completed tasks. Mark any expensive projections dirty with the required input revision.
4. Write the operation receipt, field history, source-child disposition where applicable, outbound change when locally authoritative, and durable work for replanning or delivery. A remote import records its inbox disposition in the same transaction and never echoes the same operation as new local work.
5. Commit before returning success. Observers expose the committed revision. Workers reconcile external effects separately. A failure before commit rolls back all coupled changes. A crash after commit but before returning is safe on retry. Failure to record the error itself leaves the previous pending job recoverable, never a success marker.

A source may contain independent groups. Persist the manifest of groups and stable observation identities before processing them. Retry a failed group without repeating committed siblings. A new analysis run can propose a different grouping; align it to existing facts and source anchors instead of creating a new effect under a new model version. A processing receipt deduplicates delivery; a separate business check handles a different message describing the same grant. Neither a text match nor a new source ID proves quantity.

### Example: one issuance and a later use

An official notice assigns issuer batch B to the December award W and names vouchers V1 and V2. One command records the batch, two issuance lines, two credentials, settlement of W and the evidence. A similar second campaign remains untouched. Replaying the input returns its receipt. A new official message for B adds corroboration, not new vouchers. If a second notice gives only the same face value, retain the unresolved observation without assuming a new issuance.

A phone action U records V1 used. An official usage report for the same V1 can corroborate U without a second debit. Undoing U removes only its personal assertion; if unambiguous independent evidence still establishes usage, the effective state remains used and the UI explains why. A confirmed two-item batch without codes gets two stable local slots; bind later credentials only when supported. For interchangeable slots, reconcile quantity before inferring which item an offline use represented.

## Specialized ledgers

**Progress.** Partition by subject, goal, period and unit. Record absolute observations, signed independent deltas, corrections and explicit achievement separately. Choose the latest applicable, non-superseded, sufficiently precise checkpoint by coverage. Respect protected personal terms. Add only accepted deltas demonstrably outside that checkpoint's coverage. If coverage overlaps ambiguously, retain the observations and present the last confirmed amount with an unresolved flag rather than a false total. No checkpoint does not imply zero unless a valid starting value is established. An achievement can coexist with an older known amount below the goal.

For example, CNY 2,400 through the 14th plus one CNY 100 adjustment on the 15th gives CNY 2,500. A CNY 1,800 total through the 12th does not replace it. A confirmed CNY 2,550 total including the adjustment supersedes the calculation, producing CNY 2,550, not CNY 2,650. An ordinary payment or refund creates no fact in this ledger.

**Allowances and balances.** Separate entitlement rules, credited buckets, actual use observations, economic uses, debit allocations and balance checkpoints. Map each corroborating observation to at most one use. Sum confirmed credit less distinct allocated debits per period and unit, respecting coverage as for progress. Model carryover as a linked transfer with separate expiry, never as a second copy of the original bucket. Allocate by explicit terms; unknown allocation can leave total use known and expiring quantity uncertain. A checkpoint and the grant it already covers are not additive.

When two devices each record the last shared visit, preserve both observations. If corroboration is established, one debit applies. If distinct, record both even where the result exceeds known credits; flag the discrepancy, never discard the real action or promise a negative entitlement. If undecidable, expose pending verification and suppress exact availability and lapse amounts. A user can link reports, separate them or supply a dated calibration. Apply corrections to the original pool period, then recalculate dependent rollovers.

## Read models and undo

Query lightweight pages through GRDB observations with stable order and ID tie-breakers. Index source namespace and revision, scoped identity anchors, period and goal, outstanding awards, holder-to-pool edges, next due actions, evidence references and pending work. Use FTS5 for retained text plus exact and prefix lookup for short identifiers, codes and short search terms. No full-library load per message, keystroke or sidebar count. Validate query plans and memory consumption against realistic archives.

Discovery reads canonical activities with scope and fit filters; Tracking groups by campaign with independent existence tests for each state; Benefits groups by entitlement or pool before applying display facets. Today, the menu bar, calendar and notification center project the same actionable IDs. Apply module visibility before deduplication. Every route carries object, period, tier or instance and observed revision. Re-resolve it before mutation. Local navigation, layout, scroll and filters never alter business identity.

### Workspace interfaces

Expose a small set of application interfaces backed by the same scoped library session. SwiftUI view models run on the main actor and hold navigation and transient selection only. Cross-actor results are immutable, sendable snapshots. Cancel superseded subscriptions on query or library change. Use a library generation and query revision to prevent late responses from repopulating a replaced workspace. Do not hold database readers open for the lifetime of a view.

| Interface | Contract |
|---|---|
| Workspace reader | Observe a paginated feed, campaign summary, calendar range, wallet group or pending action list. A snapshot identifies its revision, coverage and any degraded dependencies. Read detail and its evidence separately on demand. |
| Route resolver | Resolve stable object and action IDs from navigation, search, pins or notifications. Return the current target, an archived view, an explicit choice or an unavailable reason. It cannot redirect a write to a similar record. |
| Action client | Accept a typed intent with observed preconditions. Keep the same request identity across duplicate taps and retry. Show pending save separately from committed but not yet synced. A deliberate new repeated action requires a new intent. |
| Review client | Produce an impact preview over selected IDs and revisions. Apply only confirmed, still-valid groups. Return affected IDs, skipped conflicts and a batch identifier for history and undo. |
| Health reader | Expose last source capture, analysis, plan coverage, peer transfer and backup separately. Detail and diagnostics depend on device role; unavailable is not a zero backlog. |

### Selective compensation

Audit entries retain actor, reason, evidence, touched fields, prior values, written revisions and dependencies. To undo, compare the touched fields with what the original operation actually wrote. Apply a compensating command for unchanged fields, retain independent later facts, and preview dependent conflicts. Correct a delta by referring to its ID, not by assigning an older total. A batch groups independent receipts for preview, partial success and compensation. Purge removes recoverable private content for permanently deleted objects; the residual suppression record is not an undo log.
