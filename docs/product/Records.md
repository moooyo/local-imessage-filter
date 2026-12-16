# Record integrity, synchronization and recovery

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Durable outcomes

An input being read, analyzed, committed and synchronized are distinct steps. A successful model response is not a successful save. Commit related business effects together in one SQLite transaction, and schedule notifications only after state is persisted.

Keep source delivery, evidence within the source, business objects and personal actions distinct: retrying a write must not grant a second award, and two distinct awards in one message must create two instances. Personal-project reliability relies on atomic local SQLite transactions, idempotent operation IDs, CloudKit private-database sync (when enabled) and 30-day trash—not a distributed consensus engine, universal event-replay log or built-in backup manager.

## Correction and review

**A5 and D1.** Permit direct field edits on Mac and iPhone. Protect edited fields individually via per-field timestamps (`user_field_ts_json`, not entire records) so later AI updates never overwrite user corrections, personal terms or `user_notes`, while non-conflicting fields and new entries still update cleanly and concurrent cross-device edits to different fields never clobber one another. *(Natural-language text correction is deferred to v1.1.)*

**D2.** Preserve explicit user constraints—per-field timestamps (`user_field_ts_json`), confirmed splits (`split_from_ids_json`, `split_from_source_ids_json`), flat merges and optional `user_notes`—directly on the library records so they survive prompt or model changes. A separate multi-scope correction-memory subsystem is out of scope for the personal v1 build. Dismissing an offer (`不感兴趣`) persists for that activity only, never generalizes to its issuer or category, and never trains recognition to treat it as noise.

**D3.** Prompt updates apply to future analysis by default. Retain on-demand **single-item and date-range batch reanalysis** (including after model or rule changes): validate date-range bounds (`startDate <= endDate`, preserving form inputs on correction), rerun the pipeline while respecting `user_field_ts_json`, user splits and deterministic `originKey` idempotency, preview differences, and ask confirmation before overwriting existing rules or deadlines. Do not flood notifications for old opportunities. A dedicated shadow sandbox comparison engine is not required.

**D4.** Apply **flat evidence absorption** on confirmed offer matches (absorbing source-tagged `evidence_json`, `entries_json` and `attachments_json` into the target offer, promoting richer non-user-locked fields while honoring official-evidence priority, and removing the duplicate rather than maintaining parent-pointer chains). Merging must preserve non-conflicting user decisions and fields from both records (favorites, per-offer dismissal, `user_notes` and `user_field_ts_json`), surface conflicts explicitly rather than silently dropping a user choice, and ensure replays or sync never resurrect a dismissed or absorbed duplicate. User splits extract selected source evidence into a new offer and bind subsequent matching via `split_from_ids_json` and `split_from_source_ids_json`.

For each receipt action, keep a single current decision and its business references locally on Mac. Distinguish original evidence, inferred scope and explicit field choices. A weaker read cannot erase an established period or card, reverse dismissal, or reissue a corrected voucher. Two independently identified actions of equal value remain separate. A late card suffix can invalidate inferred enrollment, progress or an award link, but cannot erase other receipts, independent assets or explicit choices. Progress on the old card is not enrollment evidence. A split or merge must carry the affected facts exactly once or stop for review.

**D5.** Escalate uncertainty only when it affects an actionable right or imminent deadline (routing ambiguous multi-candidate explicit receipts into `receipt_facts` for one-tap confirmation in Mac's pending-action summary). Keep harmless missing fields visible as unknown without turning them into pending chores.

**D6.** Support short-term in-memory Toast undo (5–10 s) for recent local delete/use/skip actions without a persistent `action_log` table. Scope undo strictly to the specific fields changed by that action—never rolling back unrelated records or settings and never altering navigation on the paired device. Undo is a local state correction, not an external bank action. A full multi-filter global audit explorer is out of scope.

## Retention and deletion

| Material | Retention in the main library |
|---|---|
| All genuine structured offers, including expired, unlinked, dismissed and untracked offers | Long-term archive. Past terms do not generate new periods. Expired and unlinked offers remain searchable (unlinked offers via global search labeled `尚未关联`); dismissed offers (`不感兴趣`) stay excluded from ordinary browsing, ordinary search and counts until restored via the secondary hidden-items entry, while independent personal participation facts remain searchable. |
| Business-relevant Messages text | Keep the original text linked to its offers/personal evidence. |
| WeChat text | Keep stable references, necessary excerpts and structured results. wx-db owns the original archive. |
| Other public pages and manual submissions | Keep relevant retrieved passages or submitted text. |
| Business attachments on Mac | Retain original-quality copies in content-addressed storage indefinitely by default; share deduplicated copies across references without losing originals when one reference is removed. |
| Processing status & operational logs (**B7**) | Keep source processing status (`discover_status` / `fact_status`), task controls, local error context and necessary operational logs on Mac. Keep per-inference raw prompt/response inspection and private evaluation fixtures outside the production app UI and separate from the live database. iPhone surfaces only freshness, sync status and relevant errors. |

**B5.** Sync structured business records to iPhone. Prioritize downloading active vouchers, benefit credentials, current participation entries and favorited attachments; fetch historical, unlinked or dismissed posters on demand. Evicting a local phone cache never deletes the master copy on Mac or remote storage.

**B6 and Q3.** Expiry, archiving, stopping tracking and per-offer dismissal (`不感兴趣`) do not delete. Explicit deletion moves a record to 30-day trash with individual/batch restore and manual early purge. Never cascade-delete independent owned grants or active entitlements when deleting a parent campaign.

**Q3** governs permanent deletion only (in-app backup and restore are retired): permanent purge — whether triggered early with confirmation or automatically when 30-day trash expires — hard-deletes the record from local SQLite and enqueues CloudKit `CKRecord` deletion when sync is enabled (no permanent `purged_at` tombstones in personal v1), without rewriting the upstream wx-db archive or external user-managed files outside the app. Keep minimal deletion guards where needed so source replays do not resurrect explicitly deleted items, while offline pending-write protection, CloudKit sync protection, Toast undo and 30-day trash recovery remain independent.

## Device authority and conflicts

| Owner | Scope |
|---|---|
| Mac | Source acquisition, AI recognition, personal fit, planning, original attachments and local operational diagnostics |
| Either device | Favorites, per-offer dismissal (`不感兴趣`), tracking choices, personal reminder settings (including offline iPhone personal reminder times), confirmed enrollment, skips, manual progress, claims, receipt, usage, redemption, card/account profile edits, lightweight manual records, edits and recent undo |
| Device-local | Navigation, layout, local caches, OS notification requests and Mac operational diagnostics |

A personal action is durable and visible immediately on the originating device, even offline. Display sync status without requiring Mac approval for phone actions. Incoming updates from the paired device mutate only affected records without resetting an open draft form, its attachments or cursor on the active device; confirmation prompts re-validate the target record, period/occurrence and current state before committing (withdrawing stale prompts on conflict and hiding live credential codes immediately once a voucher is marked used on the peer).

**E3.** Merge independent user-editable fields individually via per-field timestamps (`user_field_ts_json`) and AI/system fields via `ai_updated_at` / `system_updated_at` so Mac AI enrichment never overwrites offline iPhone actions and concurrent cross-device edits to different fields (e.g. `user_notes` + `deadline` vs. `is_favorite` + `title`, or concurrent edits to different card/account profile fields) all survive without clobbering. Key `participations` by deterministic scope ID so simultaneous Mac/iPhone enrollments converge on one `CKRecord`, and guard `sync_dirty` acknowledgments with `local_revision` so in-flight sync never drops concurrent local edits. Card/account link removals (such as unlinking a card from a shared allowance or replacing a card) must converge via per-field timestamps or explicit unlink state rather than blind set union so an unlinked card is never resurrected across devices. Union `attachments_json`, `evidence_json`, embedded progress/entitlement logs (`logs_json`, preserving `deletedAt` tombstones) and `quota_use_ids_json` by unique ID/`sha256`, and compare progress totals by known `cutoffDate` rather than network arrival time. Keep distinct voucher instances separate, enforce arithmetic sign deterministically by `category` in Swift, and apply explicit official usage/remaining-count SMS and manual calibrations directly to embedded `logs_json` (with same-source `balance_checkpoint` superseding `usage`; no Q4 conflict state machine in personal v1). Restoring from trash advances `user_field_ts_json["deleted_at"]`.

## Sync and device lifecycle

- **E1:** Select **Off** or **CloudKit** (user's private Apple CloudKit database via native `CKSyncEngine`). WebDAV and multi-backend transport switching are dropped; Mac-only use with sync Off has zero sync overhead.
- **E4:** Push and pull incremental `CKRecord` changes on local commits, foregrounding, periodic timers and CloudKit silent push notifications. Prioritize active credentials (`CKAsset`) and personal actions over bulk historical posters, and reconcile local notifications when remote updates arrive.
- **E5–E6:** One Mac and at most one paired iPhone under the same Apple Account private CloudKit zone. Replacing an iPhone simply enables CloudKit on the new phone and pulls the existing private zone.
- **E7 *(Retired)*:** Multi-backend migration and restore-specific zone-reset workflows are retired under CloudKit-only sync and the removal of in-app backup/restore. Normal CloudKit error handling remains required: if CloudKit reports a missing/deleted zone or expired change token from an external account or container event, surface the error clearly and recover safely without treating ordinary network outages as a zone reset and without silently discarding unsynced local writes.
- **E8:** Pausing sync keeps local data, pending offline writes and existing local reminders working. Disabling sync on iPhone stops sync and clears sync-managed reminders on that phone without deleting Mac data. CloudKit outages, network interruptions and transient server errors never trigger local deletion; surface the localized error inline where affected and retry cleanly on recovery.

## Data export

**F1–F4 *(Retired)*.** Built-in scheduled snapshots, app-managed manual backups, backup onboarding/settings, pre-restore safety copies, full-library replacement and restore-specific CloudKit zone-reset workflows are removed from product scope. External backups, if desired, are managed outside the application by the user. CloudKit sync, offline pending-write protection, original business attachments on Mac, short-term Toast undo and 30-day trash remain independent mechanisms and are not backups.

**F5.** Standalone non-backup data export (the existing JSON and Markdown export scope) remains independent and is not a restorable backup format; no new export formats are required.
