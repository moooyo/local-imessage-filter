# Product decision register

Part of the [Rewards Filter PRD](../PRD.md) · [Release journey](Acceptance.md#release-journey) · [Capability checks](Acceptance.md#capability-checks)

Baseline 1.0 contains **62 primary decisions and four binding conflict rulings**. A9.1 and A9.2 are separate decisions. The IDs identify approved product choices, not delivery milestones. The owning sections define the full behavior; the last column gives an observable check and links to its broader scenario. The [regression gates](Acceptance.md#regression-gates) also apply across decisions.

## A — Product behavior

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| A1 | Different device entry points | [Navigation](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Mac offers Today in the sidebar; iPhone starts on Today with four tabs. |
| A2 | Bank-level absence, product-level uncertainty | [Personal fit](Discovery.md#personal-profile-and-eligibility) | [S02](Acceptance.md#s02): Initialization changes the meaning of absence; two cards cannot jointly satisfy a single-card condition. |
| A3 | Track confirmed personal enrollment | [Enrollment](Participation.md#enrollment-and-personal-evidence) | [S04](Acceptance.md#s04): Start once from a clear receipt, not from an invitation or an ambiguous forward. Respect explicit stops. |
| A4 | Append attributable evidence chronologically; interpret group shares per sender | [Community intelligence](Discovery.md#conversations-and-community-intelligence) | [S03](Acceptance.md#s03): Combine one sender's parts, never different participants' fragments. Append attributable updates to raw evidence without background Wiki rewrites or promotional alerts (optional manual "AI Summarize" on Mac). |
| A5 | Direct form edits with per-field timestamps (NL correction deferred to v1.1) | [Corrections](Records.md#correction-and-review) | [S14](Acceptance.md#s14): Direct field edits record per-field `user_field_ts_json` locking edited fields against AI overwrite without clobbering other fields; NL text correction defers to v1.1. |
| A6 | Offline in-app LocalSearchEngine + token filters (CoreSpotlight & AI Q&A deferred to v1.1) | [Search](Experience.md#search-and-questions) | [S19](Acceptance.md#s19): Offline token/Pinyin/alias lookup works on both devices without AI; CoreSpotlight and AI Q&A defer to v1.1. |
| A7 | Lightweight iPhone creation with synced attachments | [Manual creation](Experience.md#import-and-manual-creation) | [S16](Acceptance.md#s16): A new record with a manual photo attachment (`attachments_json`) survives offline restart and syncs via CloudKit. |
| A8 | Mac-only AI material import | [Import](Experience.md#import-and-manual-creation) | [S16](Acceptance.md#s16): Phone attachments neither run inference nor enqueue extraction on Mac. |
| A9.1 | wx-db supplies official-account articles | [Sources](Discovery.md#source-boundaries) | [S03](Acceptance.md#s03): A forwarded article can be enriched later without a second activity or direct retrieval. |
| A9.2 | Guarded OpenGraph link-card metadata for external links | [Sources](Discovery.md#source-boundaries) | [S03](Acceptance.md#s03): Auto-fetch card-level preview metadata (`og:title`/`og:description`/`og:image`) at ingestion only after passing **both** deterministic personal-token URL detection and local AI one-time-link gating; never scrape full pages/PDFs in background or execute action links. |
| A10 | Ordinary operations and optional diagnostics | [Operations](Experience.md#background-operation-and-diagnostics) | [S10](Acceptance.md#s10): Separate source delay, analysis failure and write failure; expose available traces only in developer mode. |

## B — Acquisition and retention

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| B1 | Scan all available authorized history once at setup | [Acquisition](Discovery.md#initial-and-ongoing-acquisition) | [S01](Acceptance.md#s01): Resume through the last page, then process live input without recurring full scans or a larger fallback. |
| B2 | Keep structured history of all genuine offers | [Retention](Records.md#retention-and-deletion) | [S01](Acceptance.md#s01): Find expired and unfollowed offers without recreating obsolete tasks. |
| B3 | Retain text according to source | [Retention](Records.md#retention-and-deletion) | [S08](Acceptance.md#s08): Distinguish full text, retained excerpts, dated passages and unavailable originals. |
| B4 | Preserve business originals on Mac | [Retention](Records.md#retention-and-deletion) | [S08](Acceptance.md#s08): A shared poster survives deletion of one reference and restores at original quality. |
| B5 | Sync structured records and prioritize active assets on iPhone | [Retention](Records.md#retention-and-deletion) | [S08](Acceptance.md#s08): Active codes work offline where supported; cache eviction does not remove master copies. |
| B6 | Provide 30-day trash | [Deletion](Records.md#retention-and-deletion) | [S09](Acceptance.md#s09): Restore before purge, propagate deletion and restoration, and preserve independent rights. |
| B7 | Lightweight local diagnostics and separate eval fixtures | [Retention](Records.md#retention-and-deletion) | [S10](Acceptance.md#s10): Keep per-source status and optional debug toggle locally; keep evaluation fixtures outside the live DB. |

## C — Notifications

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| C1 | Important alerts without promotional noise | [Attention](Notifications.md#what-deserves-attention) | [S11](Acceptance.md#s11): Reposts and unfollowed marketing do not produce interruptions. |
| C2 | *(Simplified for personal v1 — Today replaces scheduled digests)* | [Attention](Notifications.md#what-deserves-attention) | [S11](Acceptance.md#s11): Offline pre-computed 08:00/21:00 digest notifications are omitted in v1; users review Today directly. |
| C3 | Opt-in tracked campaign signup / deadline reminders (1d + 1h) | [Enrollment](Notifications.md#enrollment-and-timed-releases) | [S11](Acceptance.md#s11): When the user taps Track / Set Reminder, pre-fill editable schedule (default 1d & 1h before) and cancel remaining prompts after signup or skip. |
| C4 | Opt-in timed-drop reminder (10m before, Q2 dual-device for must-grab) | [Drops](Notifications.md#enrollment-and-timed-releases) | [S11](Acceptance.md#s11): When enabled on Track, schedule 10m before opening without duplicate alerts; `must_grab` schedules on both devices. |
| C5 | Automatic wallet expiry reminders (7d + 1d) | [Expiry](Notifications.md#expiry-and-awards) | [S12](Acceptance.md#s12): Auto-remind (7d & 1d before) on dated vouchers, claim deadlines and airline API expiry batches; count shared pools once. |
| C6 | Notify through achievement, claim and payout | [Awards](Notifications.md#expiry-and-awards) | [S12](Acceptance.md#s12): No presumed delivery from group reports; dated claim openings trigger wallet expiry reminders. |
| C7 | Respect quiet hours and urgency | [Quiet hours](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Honor 23:00–08:00 quiet hours in the right zone and never wake the user with a stale deferred action. |
| C8 | Static primary reminder device + Q2 must-grab dual redundancy | [Delivery](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Route normal/priority alerts to the configured primary device (default iPhone when paired, Mac when sync is Off); only must-grab defaults to dual offline delivery. |
| C9 | Tap notification opens target record directly | [Interaction](Notifications.md#interaction-and-history) | [S13](Acceptance.md#s13): Tapping opens the target record directly without lock-screen progress-entry forms or App Group dependencies. |
| C10 | Pending tasks in Today (no separate notification-history table) | [History](Notifications.md#interaction-and-history) | [S13](Acceptance.md#s13): Pending actionable items live in Today; completion clears them across devices without a separate notification-history table. |

## D — Correction and control

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| D1 | Protect edited fields against AI overwrite | [Field authority](Records.md#correction-and-review) | [S14](Acceptance.md#s14): Later public terms do not overwrite user-edited fields or fixed notes. |
| D2 | Persist user constraints directly on records | [Memory](Records.md#correction-and-review) | [S14](Acceptance.md#s14): Protected fields and explicit splits survive prompt/model changes without a separate memory subsystem. |
| D3 | On-demand reanalysis honoring protections | [Reanalysis](Records.md#correction-and-review) | [S15](Acceptance.md#s15): Rerun selected records while preserving protected fields and confirming rule overwrites. |
| D4 | Merge confirmed matches, separate distinct records, group uncertainty | [Identity](Discovery.md#identity-and-consolidation) | [S14](Acceptance.md#s14): A user split survives reanalysis without duplicating progress or grants. |
| D5 | Prioritize review by real impact | [Review](Records.md#correction-and-review) | [S14](Acceptance.md#s14): Actionable ambiguity escalates; harmless gaps stay out of pending tasks. |
| D6 | Short-term in-memory Toast undo | [History](Records.md#correction-and-review) | [S15](Acceptance.md#s15): Reverse recent delete/use/skip actions via short-lived Toast undo without a persistent `action_log` table. |

## E — Device collaboration

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| E1 | Off or CloudKit Private DB (CloudKit-only) | [Transport](Records.md#sync-and-device-lifecycle) | [S16](Acceptance.md#s16): Run Mac-only with sync Off or sync via Apple CloudKit Private DB (`CKSyncEngine`); WebDAV is dropped. |
| E2 | Mac knowledge, shared personal actions, local presentation | [Authority](Records.md#device-authority-and-conflicts) | [S16](Acceptance.md#s16): Phone edits persist without Mac approval; workspace layout remains local. |
| E3 | Merge by business meaning | [Conflicts](Records.md#device-authority-and-conflicts) | [S06](Acceptance.md#s06): Repeated increments count once; a delayed older or undated total cannot displace a newer known-cutoff total. |
| E4 | Change-driven transfer plus CloudKit silent push & periodic reconciliation | [Transfer](Records.md#sync-and-device-lifecycle) | [S16](Acceptance.md#s16): Reconnect and recover missed work; urgent entries precede historical files. |
| E5 | One Mac and at most one paired iPhone | [Device roles](Records.md#sync-and-device-lifecycle) | [S16](Acceptance.md#s16): Mac alone remains usable; replacing a phone simply signs into the same iCloud private library. |
| E6 | Same-account CloudKit private library discovery | [Pairing](Records.md#sync-and-device-lifecycle) | [S16](Acceptance.md#s16): Discover and confirm the existing private CloudKit zone under the same Apple Account (no QR/WebDAV pairing). |
| E7 | *(Retired — CloudKit-only)* | [Sync lifecycle](Records.md#sync-and-device-lifecycle) | Retired when WebDAV was dropped; full-replace restore deletes and recreates the fixed `RewardsFilterZone` ([S17](Acceptance.md#s17)). |
| E8 | Safe pause, unpair and outage behavior | [Device lifecycle](Records.md#sync-and-device-lifecycle) | [S17](Acceptance.md#s17): Pausing retains writes; turning sync off stops phone sync reminders; outages never delete data. |

## F — Backup and restore

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| F1 | Rolling 7-day local snapshots, manual exports and pre-restore safety copy | [Backup](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Daily automatic `dbPool.backup(to:)` keeps the latest 7 local copies; full replace always takes a safety snapshot first. |
| F2 | Single-library SQLite snapshots | [Backup scope](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Consistent whole-library SQLite backup excluding runtime sync state and Keychain credentials. |
| F3 | Local snapshots (external archiving delegated to macOS Time Machine / manual export) | [Destinations](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Local snapshots always succeed without custom NAS attachment-mirror sync logic. |
| F4 | Full-replace restore with automatic safety copy | [Restore](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Select snapshot (filename, timestamp, size), take pre-restore safety copy, full-replace, relaunch and reset `RewardsFilterZone`. |
| F5 | No export expansion | [Export](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Existing JSON and Markdown remain separate from restorable backups. |

## G — Native experience

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| G1 | Native Liquid Glass controls, no immersive headers | [Presentation](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Key fields and actions remain legible and accessible across appearance settings. |
| G2 | Adaptive Mac 3-column workspace (comparison windows deferred to v1.1) | [Layout](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Resize and reopen standard 3-column Mac workspace without losing selection. |
| G3 | Fixed primary destinations in v1 (custom sidebar pins deferred to v1.1) | [Sidebar](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Fixed sidebar destinations with source health and sync status at the bottom. |
| G4 | Single clean standard density in v1 (extra densities deferred to v1.1) | [Discovery](Experience.md#discovery-and-detail) | [S19](Acceptance.md#s19): Switch chronological vs. institution browsing cleanly in standard density. |
| G5 | Progressive detail and source/poster inspection | [Detail](Experience.md#discovery-and-detail) | [S08](Acceptance.md#s08): Inspect synced poster originals and attributed evidence on both Mac and iPhone. |
| G6 | Fixed priority Today layout in v1 (module customization deferred to v1.1) | [Today](Experience.md#today) | [S20](Acceptance.md#s20): Fixed priority Today sections (Needs Confirmation on Mac → Expiring → Tracked Deadlines & Drops → Progress) deduplicate actions cleanly. |
| G7 | Campaign list, overlapping filters and calendar | [Tracking](Experience.md#tracking-and-calendar) | [S20](Acceptance.md#s20): One row can have multiple states; calendar opens the intended period. [S05](Acceptance.md#s05): Quarterly signup can coexist with monthly progress and an older unpaid award. |
| G8 | Two core Benefits wallet views in v1 (Expiry & Card/Account; extra views deferred to v1.1) | [Wallet](Experience.md#wallet-and-profiles) | [S20](Acceptance.md#s20): Both views count each shared pool once without multiplying balances. |
| G9 | Institution profiles (single default layout per device in v1) | [Profiles](Experience.md#wallet-and-profiles) | [S20](Acceptance.md#s20): Distinguish shared and dedicated rights without made-up artwork or required complete profiles. |
| G10 | In-app offline LocalSearchEngine + token filters (CoreSpotlight & AI Q&A deferred to v1.1) | [Search](Experience.md#search-and-questions) | [S19](Acceptance.md#s19): Saved results remain dynamic; typing alone never triggers AI. |
| G11 | Mac window and persistent menu bar | [Background operation](Experience.md#background-operation-and-diagnostics) | [S10](Acceptance.md#s10): Close continues processing, Quit stops it, relaunch reconciles gaps. |
| G12 | Progressive setup and parallel history (optional temporary fast API for one-time backfill) | [Onboarding](Experience.md#onboarding) | [S01](Acceptance.md#s01): Offer recovery first and allow setup and manual use alongside scanning. |
| G13 | Focused Mac import sheet in v1 (multi-batch regrouping & draft recovery deferred to v1.1) | [Import](Experience.md#import-and-manual-creation) | [S21](Acceptance.md#s21): Paste text, links, images or PDFs via Mac import sheet with preview confirmation before commit. |
| G14 | Context-specific iPhone interactions | [Phone actions](Experience.md#device-interactions) | [S20](Acceptance.md#s20): Direct use, explicit multi-use quantity and reversible gestures preserve identity. |
| G15 | Core Mac keyboard actions in v1 (continuous single-key review & global clipboard shortcut deferred to v1.1) | [Mac actions](Experience.md#device-interactions) | [S21](Acceptance.md#s21): Standard Mac navigation, review confirmation and Toast undo work cleanly without clipboard monitoring. |

## Q — Binding conflict rulings

These rules take precedence when the corresponding policies conflict. They do not relax source permissions, authorize an external action or turn unknown information into a confirmed fact.

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| Q1 | Personal rights survive marketing ignores | [Personal evidence](Participation.md#enrollment-and-personal-evidence) | [S04](Acceptance.md#s04): Notify for a personal right unless independently muted without resuming a stopped campaign. |
| Q2 | Default redundant offline delivery only for must-grab | [Routing](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Disconnect the pair; priority alone does not default to dual delivery. |
| Q3 | *(Simplified for personal v1)* Live permanent deletion does not rewrite independent backups | [Restore](Records.md#backup-and-restore) | [S09](Acceptance.md#s09): Expired 30-day trash hard-deletes from SQLite and CloudKit without permanent `purged_at` tombstones; independent backups are never rewritten. |
| Q4 | *(Simplified for personal v1)* Direct usage ledger with manual calibration | [Usage](Participation.md#allowances-and-usage) | [S07](Acceptance.md#s07): Apply explicit official usage/remaining-count SMS and manual taps directly; user calibrates or undoes manually if both overlap. |
