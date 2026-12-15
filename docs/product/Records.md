# Record integrity, synchronization and recovery

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Durable outcomes

An input being read, analyzed, committed and synchronized are distinct steps. A successful model response is not a successful save. Commit related business effects together in one SQLite transaction, and schedule notifications only after state is persisted.

Keep source delivery, evidence within the source, business objects and personal actions distinct: retrying a write must not grant a second award, and two distinct awards in one message must create two instances. Personal-project reliability relies on atomic local SQLite transactions, idempotent operation IDs and simple snapshot backups—not a distributed consensus engine or universal event-replay log.

## Correction and review

**A5 and D1.** Permit direct field edits and explicit natural-language correction on Mac (previewing proposed changes before applying). Protect edited fields individually (not entire records) so later AI updates never overwrite user corrections, personal terms or fixed notes, while still allowing non-conflicting fields and new entries to update.

**D2.** Preserve explicit user constraints—protected fields, confirmed splits (`split_from_ids`), manual merges and optional notes—directly on the library records so they survive prompt or model changes. A separate multi-scope correction-memory subsystem is out of scope for the personal v1 build. Ignoring an offer never trains recognition to treat it as noise.

**D3.** Prompt updates apply to future analysis by default. When the user explicitly requests reanalysis of an offer or date range, rerun the pipeline while respecting `protected_fields` and user splits, and ask confirmation before overwriting existing rules or deadlines. Do not flood notifications for old opportunities. A dedicated shadow sandbox comparison engine is not required.

**D4.** Apply the [non-destructive consolidation contract](Discovery.md#identity-and-consolidation) to local analysis and incoming sync. User decisions to split two offers bind subsequent matching.

**D5.** Escalate uncertainty only when it affects an actionable right or imminent deadline (e.g. an ambiguous personal receipt matching two candidates). Keep harmless missing fields visible as unknown without turning them into pending chores.

**D6.** Support undo of recent local actions by compensating only fields whose current values still match what that operation wrote, preserving later independent edits. Undo is a local state correction, not an external bank action. A full multi-filter global audit explorer is out of scope.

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

Permanent purge clears recoverable content from the live library and keeps a minimal purged stub (`purged_at`) so stale sync replays or older backup merges do not silently resurrect the deleted record. Live permanent deletion never rewrites older independent backups or the upstream wx-db archive.

## Device authority and conflicts

| Owner | Scope |
|---|---|
| Mac | Source acquisition, AI recognition, personal fit, planning, original attachments and snapshot backups |
| Either device | Favorites, follow/ignore and tracking choices, confirmed enrollment, skips, manual progress, claims, receipt, usage, redemption, lightweight manual records, edits and recent undo |
| Device-local | Navigation, layout, local caches, OS notification requests and Mac AI/scan diagnostics |

A personal action is durable and visible immediately on the originating device, even offline. Display sync status without requiring Mac approval for phone actions.

**E3 and Q4.** Merge independent fields, respect protected user edits, union distinct quota/usage actions by unique operation ID, and compare progress totals by `cutoff_at` rather than network arrival time. Keep distinct voucher instances separate and link corroborating official usage receipts without double-debiting. When two offline devices both use the last remaining shared allowance credit, retain both records and flag the entitlement `disputed` (**Q4**) for user resolution rather than guessing zero. Deleted/purged stubs win over older edits unless explicitly restored.

## Sync and device lifecycle

- **E1:** Select Off, CloudKit or WebDAV. Only one backend is active at a time; Mac-only use with sync Off has zero sync overhead.
- **E4:** Push and pull incremental per-origin operation files on local changes, foregrounding and periodic timers. Prioritize active credentials and personal actions over bulk historical posters, and reconcile local notifications when remote updates arrive.
- **E5–E6:** One Mac and at most one paired iPhone. CloudKit uses the user's same-account private database; WebDAV uses direct server URL/credential configuration (with optional QR convenience; no expiring single-use pairing token protocol required). Replacing an iPhone simply assigns a fresh local device ID on the new install.
- **E7:** To switch sync backend, take a local Mac snapshot backup, change the transport setting, upload a fresh Mac baseline and re-pair the iPhone (replaying any unsent local ops). Do not write to two backends simultaneously or automatically delete the old remote data.
- **E8:** Pausing sync keeps local data, queued ops and existing local reminders working. Unpairing stops sync and clears sync-managed reminders on that phone without deleting Mac data. Remote outages or empty listings never trigger local deletion; surface the error and retry on recovery.

## Backup and restore

**F1–F3.** Mac manages simple, consistent SQLite snapshot backups (`dbPool.backup()` + hard-linked attachment pool) independent of sync and export:
- **Rotation (F1):** Keep 7 daily + 4 weekly automatic snapshots, plus unlimited manual snapshots. Always take an automatic pre-restore safety snapshot before a full replacement.
- **Scope (F2):** Back up the whole personal library as one consistent snapshot (records, rules, protected edits, trash/purged stubs and referenced attachments), excluding runtime sync credentials and regenerable caches. Separate 3-layer partial dependency restoration is not required.
- **Destinations (F3):** Always write local snapshots; optionally mirror snapshots to a chosen external folder, drive or NAS outside the sync directory on a best-effort basis (external unavailability never blocks local backups).

**F4 and Q3.** Before restoring, open the chosen snapshot read-only to preview record counts, then offer either **merge** (import missing/non-purged records while preserving newer local actions and known `purged_at` deletions) or **full replace** (after taking an automatic pre-restore safety snapshot, then relaunching and refreshing the sync baseline). Prior backups are never rewritten on live deletion.

**F5.** Keep existing JSON and Markdown export scope separate from restorable backups; no new export formats are required.
