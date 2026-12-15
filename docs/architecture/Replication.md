# Replication, notification delivery and recovery

> **Historical enterprise-scale study · 2026-12-15.** Superseded by the clean-slate per-origin log sync and GRDB snapshot design in [ARCHITECTURE.md](../ARCHITECTURE.md#6-lightweight-mac--iphone-sync--snapshots). Retain the conflict rules as reference invariants, not a required multi-epoch cutover protocol.

[Architecture](../ARCHITECTURE.md) · [Record policy](../product/Records.md) · [Notification policy](../product/Notifications.md)

## Replica authority

One active Mac and zero or one paired iPhone share a library identity. Each device owns a private database and a durable local writer. CloudKit and WebDAV are transports for the same protocol. Off means no active transport, not loss of local functionality. A passive migration copy and independent backups are not additional live replicas.

Separate three generations: **library generation** changes after an explicit replacement or reset; **transport epoch** changes at backend cutover; **pairing generation** changes when a device is replaced. A restored database does not restore the right to publish under an old identity. Validate all three before applying inbound work. Preserve an incompatible but genuinely unsent personal change for explicit reconciliation; never blindly replay it into a different library.

| Stream | Origin | Receiver behavior |
|---|---|---|
| Knowledge and plans | Mac | Apply scoped, versioned facts and finite plans. A newer plan supersedes only the scope it explicitly covers. Suppress slots already resolved by local actions. |
| Personal operations | Either device | Accept explicit creations, choices, observations, corrections and compensations through the shared command handler. The Mac is not an approval server for phone actions. |
| Reconciliation decisions | Mac after deterministic comparison or explicit user resolution on either device | Reference the observations being reconciled. Never overwrite an unseen independent observation. Concurrent incompatible resolutions require review. |
| Business materials | Either device for owned manual attachments; Mac for acquired originals | Transfer metadata and immutable assets independently, with availability and receipt tracking. Phone attachments are not AI jobs. |
| Explicit text requests | Phone to Mac, reply to originating phone | Correlate request ID, intent, target revision, expiry and answer. Questions are read-only. A correction proposal still needs confirmation. No arbitrary attachment payload, background import queue or inferred authority. |
| Operational state | Device-local unless required by this protocol | Do not replicate raw scan queues, model settings, developer traces, credentials, UI layout, OS notification requests or cache eviction decisions. |

## Transfer protocol

Use **at-least-once transport with idempotent application**. Do not promise exactly-once delivery. An immutable change bundle identifies the library, generations, origin device and incarnation, per-origin sequence, bundle ID, schema version, operation IDs, typed intent or Mac-owned reference changes, dependency revisions, affected scopes and asset references. Include business times and explicitly referenced predecessors. Transport timestamps and logical clock order alone do not determine truth.

1. **Produce.** Allocate a contiguous per-origin sequence in the same transaction as the local business commit and outbox insert. Persist the immutable payload required for retry. Do not reconstruct a historical operation from a newer mutable row. Only changes allowed on that device enter the stream. While paused retain work. For a previously local-only library provision a verified initial snapshot before starting incremental exchange.
2. **Publish.** Transfer independent immutable bundles and stage large assets separately. A multi-part logical change has a manifest; never expose half a coupled award. Upload acceptance is not peer application. Prioritize urgent changes and credentials without claiming missing predecessors were applied.
3. **Receive.** Record fetched bundles and the transport cursor together in a local inbox. Validate namespace, origin role, generation and supported schema. Detect sequence gaps and missing dependencies. A change notification or remote listing is a hint, not evidence of completeness. Unknown versions stop the affected stream visibly. Re-fetch missing ranges; a missing object is not a business deletion.
4. **Apply.** Resolve dependencies and check prior operation receipts. Apply independent ready operations even if unrelated earlier work is missing. Defer dependent changes. Commit the merged business effects, inbox disposition and audit together. A business conflict can be durably accepted into review with all evidence retained. A transfer or persistence failure cannot. Do not re-emit imported changes as fresh local actions.
5. **Acknowledge.** Track each origin's highest contiguous accepted sequence plus sparse later receipts. Never advance the contiguous watermark over a hole. Persist a separate acknowledgement for required asset availability. Retry a lost acknowledgement without repeating the action. Retain unsent material and the ability to recover until the peer has accepted the change or a verified replacement baseline covers it.
6. **Reconcile.** On foreground, wake, reconnect, changes and periodic opportunities, compare known ranges, pending work, acknowledged baselines and missing assets. Preserve durable facts, deletion barriers and correction history independently of transport compaction. A new snapshot names the exact included ranges; an older unobserved operation remains admissible. Never filter solely by a maximum timestamp.

Example: sequences 41 and 43 arrive first. Apply 43 only if independent. Advertise 41 as contiguous and 43 as separately accepted. A crash and redelivery cannot repeat 43. When 42 arrives, apply it and advance to 43. If 43 consumes an item introduced by 42, it must wait. A snapshot containing 43 cannot make 42 disappear.

### Baselines and removal

For a new replica, take a consistent snapshot of permitted structured records, identity links, personal facts, suppressions and plan revisions with the exact covered sequence ranges. Pin referenced assets and retain changes after that boundary. Install the snapshot in an isolated root, validate it, catch up from the uncovered ranges and acknowledge the baseline. Asset readiness is reported separately. A reconnecting replica with unsent changes first preserves those operations outside the replaceable snapshot and reconciles them by original identity. Never blindly replace the phone database with a Mac copy.

Permanent purge takes precedence over preserving a replayable transport payload. Put the deletion barrier in the current baseline and publish a removal instruction identifying retired anchors, not deleted content. Stop serving retired payloads, redact live pending copies and retire stale remote bundles under the backend's deletion policy. If a mixed bundle or missing range can no longer be safely replayed, require a refreshed baseline covering the surviving changes. A missing sequence alone never authorizes skipping work. On reconnect, apply current suppression information before exposing historical content or scheduling effects. Report pending cleanup until the replica acknowledges it. Historical backups follow separate rules.

### Backend adapters

**CloudKit.** Verify signed access on both devices to the intended same-account private container. Use a library-scoped zone, stable record IDs for immutable bundles, asset references and per-device checkpoints. Treat system change tokens as fetch positions, not application acknowledgments. Token invalidation triggers a scoped comparison against known identities and ranges, never a local wipe. Use existing CloudKit scheduling and retry primitives where practical. No assumption of timely background execution.

**WebDAV.** Use a separate library and epoch namespace with per-origin immutable sequence objects, manifests, assets and per-peer acknowledgments. Each origin owns its own publication index. Upload data before announcing the range. Retrying a known object must verify the same identity and contents; a collision stops publication. Probe conditional creation, version preconditions, read-after-write behavior and maximum supported transfers. Do not assume a directory listing is current or a rename is atomic. Test dropped responses, stale heads and interrupted writes. If the server cannot support the required publication guarantees, report the profile unsupported rather than permit unsafe overwrites. The existing basic HTTP transport needs additional capability and conflict handling.

**Pairing.** Discover the intended CloudKit library and confirm it. For WebDAV, propose a short-lived single-use pairing invitation identifying the intended library and pending device join. Never put a durable server password into the code. Require independent server access configuration when the provider cannot delegate it. Confirm the device and epoch on Mac before activation. Manual configuration is the fallback. Pairing must not require a new App Group, a dedicated application server or a persistent LAN connection.

## Conflict rules

Merge from the set of applicable facts, not the order in which callbacks finish. Record expected field revisions and causal predecessors. Each handler must produce the same business result under redelivery and valid reorderings. Preserve contradictions that require a human decision.

| Concurrent inputs | Result |
|---|---|
| Different fields or distinct increments | Preserve both. Duplicate operation IDs affect the result once. |
| Conflicting ordinary preference choices | Prefer the causally later choice. For truly concurrent low-impact choices use a stable logical revision and device-ID tie-break, retaining history. Never apply this tie-break to personal outcomes. |
| User-protected field and public update | Preserve the override in scope. A new public version can govern a different period. |
| Two confirmations of the same enrollment | Keep both sources, one enrollment. A skip suppresses future prompting, not proof that enrollment never occurred. An explicit stop still stops future management. |
| Manual total and official total | Compare scope and data coverage. Use the [ledger rules](State.md#specialized-ledgers), not receipt time. |
| Personal grant, phone use and official use | Match issuance and instance before settlement. Link corroborations, count independent events and retain uncertain ownership for review. |
| Two offline uses against a single remaining shared credit | Retain both. Withhold a definitive balance until same use, different uses or calibration is established. Continue accepting real-use reports. |
| Old edit after deletion | Do not resurrect. Keep distinct later personal work for review or as an independent right. Restore requires an explicit operation referring to that deletion. |
| Reanalysis or undo against a changed object | Recheck affected fields and dependencies. Never restore the entire older object over a later action. |

**Convergence test.** For the same initial state and changes, permute arrival, duplicate bundles and restart after each commit boundary. Compare canonical ownership, effective periods, totals, unresolved observations, suppression and outstanding action IDs. Device-specific layout, cache presence and actual delivery attempts may differ.

## Notifications as reconciled effects

A business action has a stable identity distinct from its reminder offsets, delivery requests and confirmations. Mac generates plans with slot, scope, rule revision, time zone, quiet-hour policy, priority, valid-until time and intended entry. Send known upcoming plans and essential assets ahead of time. The phone can schedule received plans, record actions offline, snooze within the validity window and cancel obsolete local requests. It cannot extrapolate beyond the planning horizon.

Each device derives its desired local request set from current active plans, user overrides, actual completion, expiry, permissions, device preference and delivery capacity. Diff it against pending native requests using stable request IDs per action and reminder offset. Replace changed times; cancel retired requests. Reconcile after edits, sync, app resume, clock and permission changes, and upcoming horizon boundaries. If a crash occurs after scheduling but before recording success, query the system before resubmitting. A local request or an active-device hint is not a delivery receipt.

Prefer the likely active device and retain a last agreed primary for ordinary or priority items through uncertainty. Only must-grab defaults to redundant scheduling while disconnected. Respect Focus and quiet hours. No protocol can guarantee cancellation on an unreachable device. Route every interaction through the current library, matching occurrence, period and entitlement. Recheck actionability even if the system still displays an old request. Unsupported native inputs open a focused form. Never mark a task complete from navigation or dismissal.

## Originals and availability

Keep immutable original versions, renditions and locally cached copies distinct. Give each business attachment a stable asset identity, media type, quality, byte length, source version and many-to-many references. Reuse proven identical bytes, not equal filenames or similar pixels. Credentials can share an image without sharing ownership. Never make a lossy rendition the sole retained copy of a supplied original.

1. Register a staging reservation. Stream to a temporary file on the destination volume, validate completeness, flush and publish to an immutable location before committing a ready reference. A failed publish cannot become a ready asset. Keep missing upstream originals explicitly marked and retryable.
2. Commit asset references with the business change. A crash between publication and commit may leave unreferenced bytes, not a committed claim that a missing file is available. On startup reconcile staging reservations, expired workers and files. If required bytes are missing later, mark degraded and attempt authorized recovery.
3. Track Mac, remote and phone availability separately. Prioritize active credentials, tracked entries and favorites. A phone-created original cannot be evicted as a cache until another durable copy is acknowledged. A downloaded historical copy may be evicted locally without deleting its owner. Dynamic codes require a freshness indication.
4. Collect unreferenced bytes only after checking live records, trash, evidence, drafts, failed operations, outbound work, in-flight transfers, recovery pins and the relevant retention policy. Recheck reachability before removal. Remove backup objects under their own independent rotation rules.

## Backup and restore

**Point creation.** Create a short write barrier to capture a coherent revision across the business library, retained knowledge and selected evaluation layers. Pin all referenced immutable originals until the point is complete. Use a consistent SQLite snapshot or backup facility, not a raw copy of a live WAL database. Resume writes once the snapshot and pins are secured. Construct an isolated restore image with only permitted data; exclude runtime credentials, obsolete authority, regenerable caches and default-excluded traces. Preserve outstanding personal intents as facts to reconcile, not ready-to-run old transport envelopes.

**Storage.** A point manifest identifies schema, layer versions, source library and covered revisions, business counts, referenced original versions, unavailable material and completion status. Reuse unchanged objects and changed data partitions across automatic points. A manual complete backup must be independently restorable with its included contents. Publish the completion marker last, after verifying the referenced content. A partial point does not satisfy a destructive-operation prerequisite. Rotate only completed points, retaining all objects reachable from retained manifests. Maintain separate local and external catalogs, retry backlog and retention. A sync directory is never a backup destination namespace.

**Trash and permanent deletion.** Keep recoverable content for 30 days unless explicitly purged earlier. A purge removes exclusively owned material and searchable or reversible payloads from the live library and schedules replica cleanup. Keep minimal retired IDs, scoped source anchors and deletion generation sufficient to reject old replay. Do not equate annual recurrence with a previously deleted slot. If a forward cannot be distinguished from retired content, resolve ambiguity rather than silently restoring it. Never rewrite independent historical recovery points.

**Restore.** Open a point under a separate root with no live workers. Verify schema, selected layer dependencies, referenced originals, counts and business invariants. Compare against current records, protected fields, newer phone actions and the most recent available deletion history. Default to selective merge through the command handlers. A known subsequent purge is excluded unless explicitly recovered; disclose missing later deletion history. A full replacement requires an explicit loss preview. Never treat an unavailable phone as an empty outbox.

**Application.** Quiesce writes and transfers, drain or explicitly account for pending operations, revalidate the preview and take a verified pre-change point. Build a candidate root and validate again. Record a durable recovery journal outside both roots with prepared, selected and verified stages. Close old database handles before switching the active root with a same-volume atomic pointer replacement. On restart use the journal to select the last verified root or finish validation; do not run two sets of workers. If later writes have already been accepted, reconcile them rather than reverting a pointer blindly. Establish a new replication baseline before resuming delivery. Recompute future plans without historical alert replay.

## Device and backend transitions

| Transition | Barrier and recovery |
|---|---|
| Pause and resume | Keep local changes and reminders. Stop transfer, then reconcile pending ranges on resume. |
| Unpair or replace phone | Warn about unsent actions. Retire the pairing generation, stop related reminders on the reachable phone and offer read-only retention or explicit cleanup. A lost offline phone is not remotely erased. |
| Change backend | Verify both devices and pending changes, create a recovery point, stage a resumable copy under a new epoch and verify records and assets. Keep the old backend authoritative until final handoff. |
| Replace Mac | Restore or transfer the verified library, reconcile phone work, retire previous authority and recheck source permissions and coverage before acquisition. No automatic takeover. |
| Service or account mismatch | Hold transfers and preserve local state. Require confirmation of the intended library; never infer mass deletion. |

For migration, record an explicit cutover checkpoint on Mac. Pause old-epoch publication on both devices, drain through agreed per-origin watermarks, copy the final delta and recheck the new baseline. Queue subsequent local actions separately until cutover completes. If the phone cannot acknowledge the barrier, pause the normal cutover; loss or replacement needs its own explicit resolution. Before activation a failed transfer can resume on the old authority. After activation, resume only the new epoch and re-pair the phone. Returning to the old backend is a new verified migration, not toggling a preference. Do not automatically delete the old library.
