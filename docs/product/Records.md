# Record integrity, synchronization and recovery

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Durable outcomes

An input being read, analyzed, deferred, committed and synchronized are different outcomes. A successful model response is not a successful save. No UI, notification, scan receipt or retry filter may claim a committed change that is absent after reopening the database. Commit related business effects together or leave a recoverable failure. Publish notifications only after the relevant state is durable. Distinguish an invalid response, missing attachment, task failure, uncertain attribution and a genuine non-offer.

Identify source delivery, evidence within the source, business object and occurrence of a personal action separately. A retry is not a new award; two distinct awards in one message are not duplicates. A parent with independently processed children must expose partial failure and permit targeted retry. The decision that selects the target must be honored at commit; a general-purpose save must not infer and modify another target. If a target changed after analysis, re-evaluate the affected decision or request confirmation before applying it.

Every visible state change must survive restart and synchronization. A rebuild, cache refresh or compacted snapshot must not undo a restore, revert a new period or silently omit a late event. These guarantees do not require replaying a universal event log. Current state, business history, synchronization and backup are different responsibilities.

## Correction and review

**A5 and D1.** Permit direct edits and explicit natural-language correction. Show before/after values, evidence and affected plans or linked rights before applying a proposed AI change. Infer edit intent where clear, otherwise protect the field. Protect individual fields, not entire records. A corrected date does not prevent adding a new entry.

| Edit | Later evidence |
|---|---|
| Recognition fix | Do not reintroduce a known error. A verified new rule can govern its effective future period without rewriting the old one. |
| Personal terms | A public update does not supersede a private invitation. Show material conflicts for confirmation. |
| Fixed personal preference | Only the person changes their chosen label, note or setting. |

**D2.** Support correction memory scoped to a record, series, selected source, institution, card product, general guidance or personal preference. A confirmed alias or explicit split applies only within its scope. Similar historical failures are guidance, not binding facts. Show provenance, scope, last use and validity; allow editing, disabling and deletion. Memory must survive provider changes. Ignoring an offer is not proof that recognition failed.

**D3.** Minor prompt edits affect future analysis by default. For material upgrades or explicit requests, reanalyze relevant records in isolation before changing production. Support an individual record, product, institution, date range, active items, missed items and full available history. Distinguish original evidence, partial material, structured records only and separately frozen evaluation cases. Name unavailable evidence and skipped inputs. A completed historical scan does not imply that every input can still be replayed. Comparisons must use the history available at the applicable time. No shadow run sends real reminders, writes the live library, joins live synchronization, or performs external actions.

| Change found in the isolated run | Application rule |
|---|---|
| Verified nonconflicting additions | May apply automatically after validation; date them to the source. |
| Changes to rules, targets, eligibility, periods, plans, merges or splits | Preview the evidence and impact; support selective or batch confirmation. |
| Confirmed personal actions or protected overrides | Never silently replace; flag consequential conflicts. |
| New output omits previous supported facts or is less reliable | Preserve the previous evidence and record the discrepancy for evaluation. |

Keep run version, scope, effective changes and exclusions. Recheck the current record before applying each change. A correction or redemption since the preview cannot disappear. Do not send a wave of old opportunities or regenerate expired tasks. Model topology and experiment tooling are not prescribed by this rule.

**D4.** Apply the [non-destructive consolidation contract](Discovery.md#identity-and-consolidation) to local analysis, incoming sync and replay. User decisions to keep two offers distinct bind subsequent matching within scope.

**D5.** Escalate uncertainty by consequence, not by a raw confidence score. A decision needed to protect a real benefit or imminent opportunity belongs in pending actions and may warrant an alert. Lower-impact gaps get a review marker without a separate alert. Unresolved discussion fragments wait for evidence without becoming chores. Offer short choices, source access and an undecided option. Escalate near a deadline only if the person can help. Reliable new evidence closes resolved questions automatically.

**D6.** Provide per-object change history and a global operation log filterable by time, object, device, origin and batch. Show field differences, reason and available evidence. Support undo at field, operation and batch level. Preserve later independent actions; preview downstream conflicts and recompute affected future plans. Undo is a recorded correction, not a rollback of unrelated rows or an instruction to a bank. Respect permanent deletion boundaries.

## Retention and deletion

| Material | Retention in the main library |
|---|---|
| All genuine structured offers, including expired, unfollowed and untracked offers | Long-term searchable archive with relevant versions, references and outcomes. Past terms are not authority to generate a new period. |
| Business-relevant Messages text | Keep the original text. Official personal evidence remains linked to its occurrence. |
| WeChat text | Keep stable references, necessary excerpts and structured results. wx-db owns the original archive. Full lookup depends on its interface and the permitted source scope. |
| Other public pages and manual submissions | Keep relevant web passages with source and retrieval time; preserve submitted text in full. |
| Business attachments on Mac | Retain original-quality copies indefinitely by default, including past offers, evidence from wx-db, card and progress screenshots, manuals, codes and corrections. Preserve versions where terms changed. Unrelated media and temporary processing files are not business originals. |
| Scan index and feedback | Keep source identity, date, outcome, model and prompt versions, brief reason and corrections long term. A processed marker alone is not a business record. |
| Routine diagnostics | Retain detailed requests and responses and uncollected SMS bodies for 30 days by default. Keep uncollected WeChat references rather than a chat archive. Bound temporary context; retain necessary failed work until resolved or abandoned. |
| Developer and evaluation material | Explicit developer capture can retain full traces indefinitely, scoped by model, source and time. Evaluation inputs, outputs and reviewed cases have an independent lifecycle, outside routine log cleanup. Do not silently treat opening diagnostics as permission to record everything. |

Preserve the best available original separately from cropped or compressed previews. Record when only a preview or excerpt exists. Share storage without conflating source identities. An attachment may support multiple activities, an actionable entry, a personal grant and a recovery point. Cache cleanup must not destroy referenced originals or materials necessary for an unfinished write, recovery or transfer.

**B5.** Sync all structured business records to iPhone. Automatically download active vouchers, benefit credentials, current participation entries, important tracked terms and posters, and favorited attachments. Show ordinary discovery thumbnails first. Fetch historical or unfollowed material, large manuals and onboarding screenshots as needed unless required as an active credential. Report actual offline readiness. Evicting a phone cache is not deletion on Mac or in remote storage.

**B6 and Q3.** Expiry, archiving, stopping tracking and ignoring do not delete. Explicit deletion moves a record to 30-day trash. Support individual and batch restore, early permanent deletion with confirmation and automatic purge on expiry. Show impact on linked records; never remove independent grants or assets still in use. Restore the appropriate state and recompute only meaningful future reminders. Sync deletion and restoration, including after a device reconnects. Do not depend on sync being enabled for local expiry of trash.

Permanent removal applies to the live library and linked live replicas, not to the independent wx-db source archive or a rewrite of historical backups. Remove exclusively owned recoverable content from normal history and search, including attached copies that no remaining record needs. Keep minimal suppression information to prevent silent resurrection through replay or an old device. Distinct future periods remain eligible unless the series was explicitly ignored. State which independent copies are outside live deletion. Do not claim an offline device has already erased data. Use the [restore policy](#backup-and-restore) for older copies.

## Device authority and conflicts

| Owner | Scope |
|---|---|
| Mac | Information acquisition, inferred knowledge, complex rules, personal fit, planning, AI analysis and original business materials |
| Either device | Favorites, ignore and tracking choices, confirmed enrollment, skips, manual progress, claims, receipt, usage, redemption, lightweight new records, notes, corrections and undo within device capabilities |
| Device-local | Navigation, layout, local caches and OS delivery state. AI settings, scanning diagnostics and experimental stores stay on Mac. |

A personal action is durable and visible immediately on the originating device, even offline. Display sync status, not a fictitious need for Mac approval. The phone can use previously received future plans. It must not assume unreceived rule updates or independently rerun AI. Distinguish last source scan, last successful analysis and last synchronization.

**E3 and Q4.** Merge independent fields, honor explicit user corrections and use the latest clear choice for ordinary preferences. For numeric totals use the business cutoff and coverage, not network arrival. Combine independent increments, and recognize repeated confirmations of the same enrollment, reward or use without duplicate effect. Keep distinct voucher instances separate. If two observations cannot safely be distinguished, preserve them for [allowance reconciliation](Participation.md#allowances-and-usage). Delivery order, retries or compaction must not change the final confirmed outcome.

A stale device cannot resurrect a deleted record. If an offline action is genuinely new, retain the action and offer restoration, preserving an independent award without restoring the promotion, or review as appropriate. Do not lose it just because the parent was deleted. An explicit restore is not an old update. Record all material conflict resolutions.

## Sync and device lifecycle

- **E1:** Select Off, CloudKit or WebDAV. Keep the same business semantics with either transport. At most one library backend accepts production changes at any time. No parallel production mirror or separate application server requirement. Mac-only use remains supported.
- **E4:** Attempt incremental transfer on changes, foregrounding and network recovery. Use periodic reconciliation and retries for missed work. Prioritize time-critical plans, essential entry media and personal actions over bulk history and heavy attachments. Use CloudKit signals where available and lightweight WebDAV checks. Do not guarantee iOS background execution or delivery before an imminent deadline. Reconcile already scheduled local plans when new data arrives.
- **E5–E6:** One Mac and at most one paired iPhone. When available, discover a same-account CloudKit library and ask before joining it. For WebDAV use a temporary pairing QR in the main apps with manual configuration fallback. Do not embed long-lived passwords in the QR. Confirm replacement; do not infer ownership from a matching name. Pairing must not trigger a full message reanalysis.
- **E7:** The Mac migration assistant checks pending changes on both devices, creates a recovery point, stages a resumable copy, verifies business data and referenced assets, and coordinates cutover and phone reconnection. Detect changes since staging. If the phone cannot be checked, do not report no pending work. Preserve the old authority until a verified cutover; do not automatically delete the old library. Prevent stale uploads from a retired pairing or backend.
- **E8:** Pausing retains the local library, queues new actions and leaves known local reminders in place. Resume transfers later. Unpairing warns about unsent work, stops sync and related reminders, and offers a read-only local copy or explicit local removal. Replacing a lost phone revokes its ongoing sync role; disclose that unsent actions on an inaccessible device cannot be recovered remotely. A new Mac requires a complete restore or verified transfer, source and permission checks and reconciliation of scan positions before assuming sole responsibility. No automatic takeover.
- **Outages:** Never interpret unavailable or empty remote responses as deletion. Keep local work, surface sustained failures and retry on recovery. Closing a window is not a device reset. Changing accounts must not silently merge different libraries. If the identity changes, stop and ask which library to connect.

## Backup and restore

**F1–F3.** Mac-managed backups are independent of sync and export. Support automatic incremental backup and a manual full backup. Default rotation: seven daily, four weekly and twelve monthly points; manual points persist until explicit deletion. Reuse unchanged attachments, but each retained point must restore a complete consistent version even after older points rotate out. Create a verified pre-change recovery point before database upgrades, large production reanalysis changes, migrations, large merges or deletions and resets. Failure must not silently authorize the destructive step.

Maintain local recovery points and an independent external destination: a chosen folder, attached disk, mounted NAS or dedicated WebDAV location. Show which points are available at each destination and whether a manual copy or pre-change recovery point has finished. Separate sync and backup namespaces and retention, even on the same provider. Local backup continues during external outages, with visible backlog and retry. Two folders on one disk do not provide independent disaster protection.

| Layer | Default content |
|---|---|
| Personal business | Records, profiles, original business attachments, retained evidence, links, cycles, personal history, trash, suppression records and outstanding work |
| Knowledge and configuration | Correction memory, catalog, manual protections, preferences, reminder settings, model configuration and custom prompts, selected sources and reusable scan state |
| Evaluation | Reviewed labels and permanent regression fixtures. Historical reports and complete shadow experiments are optional. Raw AI debugging logs are optional for manual backup only. |

Exclude regenerable caches and the wx-db archive. Handle credentials separately from ordinary backup content. Allow recovery of one layer or all layers, with dependency and missing-reference checks. Never restore an obsolete pairing as current authority.

**F4 and Q3.** Offer selective merge by item, field, source or batch, layer restore and explicit full replacement. Preview the backup in isolation and show losses, conflicts and post-backup actions. Default merge preserves later personal updates, new grants and actual uses. Skip known subsequent permanent deletions unless explicitly chosen for recovery. If later deletion history is unavailable, disclose that before applying an older copy. Do not rewrite prior backups on live deletion.

Before application, account for pending phone actions, pause sync and competing writes, create a recovery point and recheck changes since preview. Restore records and originals consistently, verify business outcomes and references, establish a fresh sync baseline, then resume. Report missing required originals as a partial restore, even if the structured records load successfully. An interrupted restore must leave a usable prior state or a recoverable path. Explicit full replacement requires confirmation of exactly which later changes will be lost. Do not silently re-import stale cloud state or issue old notifications after recovery.

**F5.** Keep existing JSON and Markdown export scope. No new export formats, report packages or independent backup browser are required by this baseline. Export is not a substitute for a restorable library.
