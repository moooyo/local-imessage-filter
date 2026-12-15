# Record integrity, synchronization and recovery

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Durable outcomes

An input being read, analyzed, committed and synchronized are distinct steps. A successful model response is not a successful save. Commit related business effects together in one SQLite transaction, and schedule notifications only after state is persisted.

Keep source delivery, evidence within the source, business objects and personal actions distinct: retrying a write must not grant a second award, and two distinct awards in one message must create two instances. Personal-project reliability relies on atomic local SQLite transactions, idempotent operation IDs and simple snapshot backups—not a distributed consensus engine or universal event-replay log.

## Correction and review

**A5 and D1.** Permit direct field edits on Mac and iPhone. Protect edited fields individually via per-field timestamps (`user_field_ts_json`, not entire records) so later AI updates never overwrite user corrections, personal terms or `user_notes`, while non-conflicting fields and new entries still update cleanly and concurrent cross-device edits to different fields never clobber one another. *(Natural-language text correction is deferred to v1.1.)*

**D2.** Preserve explicit user constraints—per-field timestamps (`user_field_ts_json`), confirmed splits (`split_from_ids_json`, `split_from_source_ids_json`), flat merges and optional `user_notes`—directly on the library records so they survive prompt or model changes. A separate multi-scope correction-memory subsystem is out of scope for the personal v1 build. Ignoring an offer never trains recognition to treat it as noise.

**D3.** Prompt updates apply to future analysis by default. When the user explicitly requests reanalysis of an offer or date range, rerun the pipeline while respecting `user_field_ts_json` and user splits, and ask confirmation before overwriting existing rules or deadlines. Do not flood notifications for old opportunities. A dedicated shadow sandbox comparison engine is not required.

**D4.** Apply **flat evidence absorption** on confirmed offer matches (absorbing source-tagged `evidence_json`, `entries_json` and `attachments_json` into the target offer, promoting richer non-user-locked fields, and removing the duplicate rather than maintaining parent-pointer chains). User splits extract selected source evidence into a new offer and bind subsequent matching via `split_from_ids_json` and `split_from_source_ids_json`.

**D5.** Escalate uncertainty only when it affects an actionable right or imminent deadline (routing ambiguous multi-candidate explicit receipts into `sources.pending_facts_json` for one-tap confirmation in Mac Today). Keep harmless missing fields visible as unknown without turning them into pending chores.

**D6.** Support short-term in-memory Toast undo (5–10 s) for recent local delete/use/skip actions without a persistent `action_log` table. Undo is a local state correction, not an external bank action. A full multi-filter global audit explorer is out of scope.

## Retention and deletion

| Material | Retention in the main library |
|---|---|
| All genuine structured offers, including expired, unfollowed and untracked offers | Long-term searchable archive. Past terms do not generate new periods. |
| Business-relevant Messages text | Keep the original text linked to its offers/personal evidence. |
| WeChat text | Keep stable references, necessary excerpts and structured results. wx-db owns the original archive. |
| Other public pages and manual submissions | Keep relevant retrieved passages or submitted text. |
| Business attachments on Mac | Retain original-quality copies in content-addressed storage indefinitely by default; share deduplicated copies across references without losing originals when one reference is removed. |
| Processing status & diagnostics (**B7**) | Keep source processing status (`discover_status` / `fact_status`) and failure reasons locally on Mac. Keep routine debug logs lightweight with an optional developer toggle; keep private evaluation fixtures separate from the live database. |

**B5.** Sync structured business records to iPhone. Prioritize downloading active vouchers, benefit credentials, current participation entries and favorited attachments; fetch historical or unfollowed posters on demand. Evicting a local phone cache never deletes the master copy on Mac or remote storage.

**B6 and Q3.** Expiry, archiving, stopping tracking and ignoring do not delete. Explicit deletion moves a record to 30-day trash with restore and manual early purge. Never cascade-delete independent owned grants or active entitlements when deleting a parent campaign.

Permanent purge hard-deletes expired trash records from SQLite and enqueues CloudKit `CKRecord` deletion (no permanent `purged_at` tombstones in personal v1). Live permanent deletion never rewrites older independent backups or the upstream wx-db archive.

## Device authority and conflicts

| Owner | Scope |
|---|---|
| Mac | Source acquisition, AI recognition, personal fit, planning, original attachments and snapshot backups |
| Either device | Favorites, follow/ignore and tracking choices, confirmed enrollment, skips, manual progress, claims, receipt, usage, redemption, lightweight manual records, edits and recent undo |
| Device-local | Navigation, layout, local caches, OS notification requests and Mac AI/scan diagnostics |

A personal action is durable and visible immediately on the originating device, even offline. Display sync status without requiring Mac approval for phone actions.

**E3.** Merge independent user-editable fields individually via per-field timestamps (`user_field_ts_json`) and AI/system fields via `ai_updated_at` / `system_updated_at` so Mac AI enrichment never overwrites offline iPhone actions and concurrent cross-device edits to different fields (e.g. `user_notes` + `deadline` vs. `is_favorite` + `title`) all survive without clobbering. Key `participations` by deterministic scope ID so simultaneous Mac/iPhone enrollments converge on one `CKRecord`. Union `attachments_json`, `evidence_json`, embedded progress/entitlement logs (`logs_json`, preserving `deletedAt` tombstones) and `quota_use_ids_json` by unique ID/`sha256`, and compare progress totals by known `cutoffDate` rather than network arrival time. Keep distinct voucher instances separate, enforce arithmetic sign deterministically by `category` in Swift, and apply explicit official usage/remaining-count SMS and manual calibrations directly to embedded `logs_json` (with same-source `balance_checkpoint` superseding `usage`; no Q4 conflict state machine in personal v1). Restoring from trash advances `user_field_ts_json["deleted_at"]`.

## Sync and device lifecycle

- **E1:** Select **Off** or **CloudKit** (user's private Apple CloudKit database via native `CKSyncEngine`). WebDAV and multi-backend transport switching are dropped; Mac-only use with sync Off has zero sync overhead.
- **E4:** Push and pull incremental `CKRecord` changes on local commits, foregrounding, periodic timers and CloudKit silent push notifications. Prioritize active credentials (`CKAsset`) and personal actions over bulk historical posters, and reconcile local notifications when remote updates arrive.
- **E5–E6:** One Mac and at most one paired iPhone under the same Apple Account private CloudKit zone. Replacing an iPhone simply enables CloudKit on the new phone and pulls the existing private zone.
- **E7 *(Retired)*:** Multi-backend migration is retired under CloudKit-only sync. After a full-replace snapshot restore or library reset, Mac deletes and recreates the fixed `RewardsFilterZone` and pushes the restored library cleanly; iPhone receives CloudKit's native `zoneDeleted` / `zoneNotFound` signal and re-pulls from scratch.
- **E8:** Pausing sync keeps local data, pending changes and existing local reminders working. Disabling sync on iPhone stops sync and clears sync-managed reminders on that phone without deleting Mac data. CloudKit outages never trigger local deletion; surface the error and retry on recovery.

## Backup and restore

**F1–F3.** Mac manages simple, consistent local SQLite snapshot backups (`dbPool.backup(to:)`) independent of sync and export:
- **Rotation (F1):** Keep the latest **7 rolling daily automatic local snapshots**, plus unlimited manual backup exports. Always take an automatic pre-restore safety snapshot before a full replacement.
- **Scope (F2):** Back up the whole personal SQLite library as one consistent snapshot excluding runtime sync state and Keychain credentials.
- **Destinations (F3):** Write snapshots locally under app support; external archival or NAS mirroring is left to macOS Time Machine or manual folder copies rather than a custom incremental attachment-mirror engine in v1.

**F4 and Q3.** Select a backup snapshot (displaying filename, timestamp and file size) and perform **full replace** (taking an automatic pre-restore safety snapshot first, replacing the live DB, relaunching, and deleting/recreating the fixed `RewardsFilterZone`). Dedicated read-only preview screens and offline dual-DB merge restore are omitted for personal v1 simplicity. Prior backups are never rewritten on live deletion.

**F5.** Keep existing JSON and Markdown export scope separate from restorable backups; no new export formats are required.
