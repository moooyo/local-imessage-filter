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
| A5 | Direct form edits (natural-language text correction deferred to v1.1) | [Corrections](Records.md#correction-and-review) | [S14](Acceptance.md#s14): Direct field edits lock protected fields against AI overwrite; NL text correction defers to v1.1. |
| A6 | Native local + CoreSpotlight search and filters (AI Q&A deferred to v1.1) | [Search](Experience.md#search-and-questions) | [S19](Acceptance.md#s19): Offline token/Pinyin/alias + CoreSpotlight lookup works on both devices; explicit AI Q&A defers to v1.1. |
| A7 | Lightweight iPhone creation | [Manual creation](Experience.md#import-and-manual-creation) | [S16](Acceptance.md#s16): A new record with an attachment survives offline restart. |
| A8 | Mac-only AI material import | [Import](Experience.md#import-and-manual-creation) | [S16](Acceptance.md#s16): Phone attachments neither run inference nor enqueue extraction on Mac. |
| A9.1 | wx-db supplies official-account articles | [Sources](Discovery.md#source-boundaries) | [S03](Acceptance.md#s03): A forwarded article can be enriched later without a second activity or direct retrieval. |
| A9.2 | Fetch OpenGraph link-card metadata for external links | [Sources](Discovery.md#source-boundaries) | [S03](Acceptance.md#s03): Fetch only card-level preview metadata (`og:title`/`og:description`/`og:image`) via `LPMetadataProvider` or read-only HTTPS blocking loopback; never scrape full pages in background or execute action links. |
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
| C1 | Important alerts and ordinary followed digests | [Attention](Notifications.md#what-deserves-attention) | [S11](Acceptance.md#s11): Reposts and unfollowed marketing do not produce interruptions. |
| C2 | Independently configurable morning and evening summaries | [Digests](Notifications.md#what-deserves-attention) | [S11](Acceptance.md#s11): Start at 08:00 and 21:00, skip empty content and honor separate switches. |
| C3 | Opt-in manual signup reminders based on the enrollment window | [Enrollment](Notifications.md#enrollment-and-timed-releases) | [S11](Acceptance.md#s11): When the user taps Track / Set Reminder, pre-fill and schedule exact threshold boundaries, and cancel remaining prompts after signup or skip. |
| C4 | Four opt-in timed-release levels | [Drops](Notifications.md#enrollment-and-timed-releases) | [S11](Acceptance.md#s11): When enabled on Track, a single opening can override a series without duplicate alerts. |
| C5 | Automatic expiry reminders for dated owned benefits | [Expiry](Notifications.md#expiry-and-awards) | [S12](Acceptance.md#s12): Auto-remind on dated vouchers, claim deadlines and airline API expiry batches; count shared pools once (no automatic annual reset/carryover math for counted services). |
| C6 | Notify through achievement, claim and payout | [Awards](Notifications.md#expiry-and-awards) | [S12](Acceptance.md#s12): No presumed delivery from group reports; stop after two unconfirmed-payment checks. |
| C7 | Respect quiet hours and urgency | [Quiet hours](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Use the correct zones and never wake the user with a stale deferred action. |
| C8 | Static primary reminder device + Q2 must-grab dual redundancy | [Delivery](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Route normal/priority alerts to the configured primary device (default iPhone when paired, Mac when sync is Off); only must-grab defaults to dual offline delivery. |
| C9 | Rich native actions with focused fallback | [Interaction](Notifications.md#interaction-and-history) | [S13](Acceptance.md#s13): A duplicate tap or stale period cannot cause a second or misdirected change. |
| C10 | Pending matters, notification history and system messages | [History](Notifications.md#interaction-and-history) | [S13](Acceptance.md#s13): Several alerts yield one pending count; completion clears it without erasing history. |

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
| F1 | 7 daily + 4 weekly snapshots, manual copies and pre-restore safety copy | [Backup](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Retained snapshots restore cleanly; full replace always takes a safety snapshot first. |
| F2 | Single-library SQLite snapshots + incremental attachment mirroring | [Backup scope](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Consistent whole-library backup excluding runtime credentials and regenerable caches. |
| F3 | Local snapshots with optional external mirror | [Destinations](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): External folder/NAS unavailability never blocks local backups. |
| F4 | Read-only preview and full-replace restore | [Restore](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Preview counts and full-replace safely (taking an automatic pre-restore safety snapshot first), then relaunch and reset the fixed CloudKit zone. |
| F5 | No export expansion | [Export](Records.md#backup-and-restore) | [S18](Acceptance.md#s18): Existing JSON and Markdown remain separate from restorable backups. |

## G — Native experience

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| G1 | Native Liquid Glass controls, no immersive headers | [Presentation](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Key fields and actions remain legible and accessible across appearance settings. |
| G2 | Adaptive Mac columns and windows | [Layout](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Resize and reopen workspaces without losing selection or comparison context. |
| G3 | Fixed destinations and customizable shortcuts | [Sidebar](Experience.md#navigation-and-presentation) | [S19](Acceptance.md#s19): Reorder references without copying data or leaving stale actions. |
| G4 | Three independent list densities | [Discovery](Experience.md#discovery-and-detail) | [S19](Acceptance.md#s19): Switch mode and density without losing the selected offer or position. |
| G5 | Progressive detail and source inspection | [Detail](Experience.md#discovery-and-detail) | [S08](Acceptance.md#s08): Inspect the correct region or a clearly labeled limited source. |
| G6 | Customizable Today modules | [Today](Experience.md#today) | [S20](Acceptance.md#s20): Hiding one module does not suppress an action in another or change reminders. |
| G7 | Campaign list, overlapping filters and calendar | [Tracking](Experience.md#tracking-and-calendar) | [S20](Acceptance.md#s20): One row can have multiple states; the calendar opens the intended period and tier. [S05](Acceptance.md#s05): A quarterly signup can coexist with monthly progress and an older unpaid award. |
| G8 | Five views of one benefits inventory | [Wallet](Experience.md#wallet-and-profiles) | [S20](Acceptance.md#s20): Different device defaults and scenario memberships never multiply a balance. |
| G9 | Institution profiles with two presentations | [Profiles](Experience.md#wallet-and-profiles) | [S20](Acceptance.md#s20): Distinguish shared and dedicated rights without made-up artwork or required complete profiles. |
| G10 | Quick search, full results and explicit AI action | [Search](Experience.md#search-and-questions) | [S19](Acceptance.md#s19): Saved results remain dynamic; typing alone never triggers AI. |
| G11 | Mac window and persistent menu bar | [Background operation](Experience.md#background-operation-and-diagnostics) | [S10](Acceptance.md#s10): Close continues processing, Quit stops it, relaunch reconciles gaps. |
| G12 | Progressive setup and parallel history | [Onboarding](Experience.md#onboarding) | [S01](Acceptance.md#s01): Offer recovery first and allow setup and manual use alongside scanning. |
| G13 | Context-aware unified Mac import | [Import](Experience.md#import-and-manual-creation) | [S21](Acceptance.md#s21): Regroup mixed materials, detect an incorrect target and recover unfinished work. |
| G14 | Context-specific iPhone interactions | [Phone actions](Experience.md#device-interactions) | [S20](Acceptance.md#s20): Direct use, explicit multi-use quantity and reversible gestures preserve identity. |
| G15 | Mac productivity and continuous review | [Mac actions](Experience.md#device-interactions) | [S21](Acceptance.md#s21): Preview batch effects; single-key decisions are inactive while typing. |

## Q — Binding conflict rulings

These rules take precedence when the corresponding policies conflict. They do not relax source permissions, authorize an external action or turn unknown information into a confirmed fact.

| ID | Decision | Governing section | Acceptance check |
|---|---|---|---|
| Q1 | Personal rights survive marketing ignores | [Personal evidence](Participation.md#enrollment-and-personal-evidence) | [S04](Acceptance.md#s04): Notify for a personal right unless independently muted without resuming a stopped campaign. |
| Q2 | Default redundant offline delivery only for must-grab | [Routing](Notifications.md#delivery-and-quiet-hours) | [S13](Acceptance.md#s13): Disconnect the pair; priority alone does not default to dual delivery. |
| Q3 | *(Simplified for personal v1)* Live permanent deletion does not rewrite independent backups | [Restore](Records.md#backup-and-restore) | [S09](Acceptance.md#s09): Expired 30-day trash hard-deletes from SQLite and CloudKit without permanent `purged_at` tombstones; independent backups are never rewritten. |
| Q4 | *(Simplified for personal v1)* Direct usage ledger with manual calibration | [Usage](Participation.md#allowances-and-usage) | [S07](Acceptance.md#s07): Apply explicit official usage/remaining-count SMS and manual taps directly; user calibrates or undoes manually if both overlap. |
