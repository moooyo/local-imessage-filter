# Record integrity and recovery

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Durable outcomes

An input being read, analyzed and committed are distinct steps. A successful model response is not a successful save. Commit related business effects together in one local SQLite transaction, and schedule notifications only after state is persisted.

Keep source delivery, evidence within the source, business objects and personal actions distinct: retrying a write must not grant a second award, and two distinct awards in one message must create two instances. Personal-project reliability relies on atomic local SQLite transactions (WAL), idempotent operation IDs, per-field edit locks, short-term Toast undo and 30-day trash—not a distributed sync protocol, universal event-replay log or built-in backup manager. *(On 2026-12-17, the iOS companion app and CloudKit sync were retired in favor of single-Mac local-only storage.)*

## Correction and review

**A5 and D1.** Permit direct field edits. Protect edited fields individually via explicit local edit locks (`offers.user_field_ts_json` for offer content fields, `participations.enrollment_locked`, and `entitlements.locked_fields_json` — not entire records) so later AI updates never overwrite user corrections, personal terms or `user_notes`, while non-conflicting fields and new entries still update cleanly. *(Natural-language text correction is deferred to v1.1.)*

**D2.** Preserve explicit user constraints—local field locks (`offers.user_field_ts_json`, `participations.enrollment_locked`, `entitlements.locked_fields_json`), confirmed splits (`split_from_ids_json`, `split_from_source_ids_json`), flat merges, permanent series-level ignores and optional `user_notes`—directly on the library records so they survive prompt or model changes. A separate multi-scope correction-memory subsystem is out of scope for the personal v1 build. Dismissing a single offer (`不感兴趣`) persists for that activity only, never generalizes to its issuer or category, and never trains recognition to treat it as noise; permanent series-level ignore is kept as a separate explicit action.

**D3.** Prompt updates apply to future analysis by default. Retain on-demand **single-item and date-range batch reanalysis** (including after model or rule changes): validate date-range bounds (`startDate <= endDate`, preserving form inputs on correction), rerun the pipeline while respecting local edit locks (`offers.user_field_ts_json`, `participations.enrollment_locked`, `entitlements.locked_fields_json`), user splits and deterministic `originKey` idempotency, preview differences, and ask confirmation before overwriting existing rules or deadlines. Do not flood notifications for old opportunities. A dedicated shadow sandbox comparison engine is not required.

**D4.** Apply **flat evidence absorption** on confirmed offer matches (absorbing source-tagged `evidence_json`, `entries_json` and `attachments_json` into the target offer, promoting richer non-user-locked fields while honoring official-evidence priority, and removing the duplicate rather than maintaining parent-pointer chains). Merging must preserve non-conflicting user decisions and fields from both records (favorites, per-offer dismissal, `user_notes` and `offers.user_field_ts_json`), surface conflicts explicitly rather than silently dropping a user choice, and ensure source replays never resurrect a dismissed or absorbed duplicate. User splits extract selected source evidence into a new offer and bind subsequent matching via `split_from_ids_json` and `split_from_source_ids_json`.

For each receipt action, keep a single current decision and its business references locally. Distinguish original evidence, inferred scope and explicit field choices. A weaker read cannot erase an established period or card, reverse dismissal, or reissue a corrected voucher. Two independently identified actions of equal value remain separate. A late card suffix can invalidate inferred enrollment, progress or an award link, but cannot erase other receipts, independent assets or explicit choices. Progress on the old card is not enrollment evidence. A split or merge must carry the affected facts exactly once or stop for review.

**D5.** Escalate uncertainty only when it affects an actionable right or imminent deadline (routing ambiguous multi-candidate explicit receipts into `receipt_facts` for one-tap confirmation in the pending-action summary). Keep harmless missing fields visible as unknown without turning them into pending chores.

**D6.** Support short-term in-memory Toast undo (5–10 s) for recent local delete/use/skip actions without a persistent `action_log` table. Scope undo strictly to the specific fields changed by that action—never rolling back unrelated records or settings. Undo is a local state correction, not an external bank action. A full multi-filter global audit explorer is out of scope.

## Retention and deletion

| Material | Retention in the main library |
|---|---|
| All genuine structured offers, including expired, unlinked, dismissed and untracked offers | Long-term archive. Past terms do not generate new periods. Expired and unlinked offers remain searchable (unlinked offers via global search labeled `尚未关联`); dismissed offers (`不感兴趣`) stay excluded from ordinary browsing, ordinary search and counts until restored via the secondary hidden-items entry, while independent personal participation facts remain searchable. |
| Business-relevant Messages text | Keep the original text linked to its offers/personal evidence. |
| WeChat text | Keep stable references, necessary excerpts and structured results. wx-db owns the original archive. |
| Other public pages and manual submissions | Keep relevant retrieved passages or submitted text. |
| Business attachments on Mac | Retain original-quality copies in content-addressed storage indefinitely by default; share deduplicated copies across references without losing originals when one reference is removed. |
| Consumed Message Log, processing status & operational logs (**B7**) | Keep source processing status (`discover_status` / `fact_status`), consumption verdicts (`offer_created`, `source_merged`, `receipt_linked`, `filtered_out`, `failed`), task controls, local error context, necessary operational logs, and local-only user error-case feedback on `sources` (`error_flag`, `error_category`: `false_negative | false_positive | extraction_error | merge_or_routing_error | receipt_or_progress_error | other`, `error_note`, `flagged_at`, never uploaded to any cloud) for the Operations Center **Consumed Message Log** (separate SMS and WeChat views) and local `.jsonl` export for offline prompt/pipeline tuning. Keep per-token/logit raw prompt/response debugging and private evaluation fixtures outside the production app UI and separate from the live database. |

**B5 *(Retired — 2026-12-17)*.** iPhone asset sync and cache prioritization were retired when the iOS companion app and CloudKit sync were removed. All structured records and content-addressed originals reside locally on Mac.

**B6 and Q3.** Expiry, archiving, stopping tracking, per-offer dismissal (`不感兴趣`) and permanent series-level ignore do not delete. Explicit deletion moves a record (both soft-deleted **Offers** and soft-deleted **Entitlements**) to full **30-day trash** with individual and batch multi-select restore, single early purge, and empty trash with confirmation. Never cascade-delete independent owned grants or active entitlements when deleting a parent campaign.

**Q3** governs permanent deletion only (in-app backup and restore are retired): permanent purge — whether triggered early with confirmation or automatically when 30-day trash expires — hard-deletes the record from local SQLite together with linked `participations` while preserving independent `entitlements` (no permanent `purged_at` tombstones in personal v1), without rewriting the upstream wx-db archive or external user-managed files outside the app. Keep minimal deletion guards where needed (such as retired discovery results for the lifetime of their source and retired voucher codes held by surviving voucher-group members until the last member is purged) so source replays do not resurrect explicitly deleted items, while Toast undo and 30-day trash recovery remain independent.

## Local authority and edit safety

Mac's private local SQLite database is the sole authoritative store (no App Group, no CloudKit container, and no remote replica). Personal actions are durable and visible immediately. Background ingestion and updates to other records must never reset an open draft form, its attachments or its cursor; open editors compare modified fields against their original base snapshot and flag competing local writes rather than silently overwriting newer values. Confirmation prompts re-validate the target record, period/occurrence and current state before committing, withdrawing stale prompts on conflict and hiding live credential codes immediately once a voucher is marked used.

The core local data-integrity invariants remain mandatory during offer consolidation, reanalysis and source replay:

- Protect user-edited fields individually via explicit local locks (`offers.user_field_ts_json`, `participations.enrollment_locked`, `entitlements.locked_fields_json`) so AI enrichment never overwrites explicit personal edits.
- Key `participations` by deterministic `(offer_id, period_key, subject_holding_id)` scope ID so manual tracking and official receipt ingestion converge on one row without unique-constraint failures.
- Keep card/account unlinks authoritative (`entitlements.unlinked_holding_ids_json` — never resurrecting an unlinked card onto a shared allowance via blind set union).
- Deduplicate embedded `attachments_json`, `evidence_json`, `logs_json` (preserving `deletedAt` tombstones) and `quota_use_ids_json` idempotently by unique ID/`sha256`, and compare progress totals by known `cutoffDate` rather than arrival order.
- Keep distinct voucher instances separate, enforce arithmetic sign deterministically by `category` in Swift, and apply explicit official usage/remaining-count SMS and manual calibrations directly to embedded `logs_json` (with same-source `balance_checkpoint` superseding `usage`; no **Q4** conflict state machine in personal v1).
- Restoring from trash clears `deleted_at = NULL` and reconciles applicable future plans and reminders.

## Retired sync and companion decisions

**E1–E8 *(Retired — 2026-12-17)*.** The iOS companion app, CloudKit Private DB (`CKSyncEngine`) sync, pairing, remote zone-loss recovery and dual-device conflict resolution (**E1**–**E8**, along with **A7** iPhone creation, **B5**, **C8** and **Q2**) were retired on 2026-12-17 in favor of single-Mac local-only storage. Rewards Filter has zero sync overhead, no CloudKit entitlements and no App Group dependency.

## Data export

**F1–F4 *(Retired)*.** Built-in scheduled snapshots, app-managed manual backups, backup onboarding/settings, pre-restore safety copies and full-library replacement are removed from product scope. External backups, if desired, are managed outside the application by the user. Original business attachments on Mac, short-term Toast undo and 30-day trash remain independent mechanisms and are not backups.

**F5.** Standalone non-backup data export (the existing JSON and Markdown export scope) remains independent and is not a restorable backup format; no new export formats are required.
