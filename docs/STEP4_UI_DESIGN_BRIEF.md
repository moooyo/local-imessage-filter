# Rewards Filter — Step 4 design brief

**Personal v1 · 2026-12-16 · macOS and iOS 26/27**

[Interactive reference](design/index.html) · [Product requirements](PRD.md) · [Behavior specification](product/Experience.md) · [Acceptance](product/Acceptance.md) · [Architecture](ARCHITECTURE.md)

This is a handoff for native implementation, not a claim that the application has shipped. The approved navigation, state transitions and information priorities are requirements. The reference prototype illustrates one treatment; dimensions, spacing and motion should adapt to the native platform. The prototype contains synthetic Chinese UI data. It is not a credential store, live client or replacement for native accessibility and device tests.

## 1. Design premise

One person browses offers on both devices. A hundred messages about five activities should read as five opportunities, not a hundred unread tasks. Help the person judge one offer without digging through an entire chat, remember their participation across periods and trust the remaining quantity after switching devices.

- **Discovery** is the core. Show concrete value and what it depends on. Do not suggest a payment method or optimize spending.
- **Tracking** describes a person's decisions and progress. Opening a link is not proof of enrollment. Never enroll, claim or redeem for the person.
- **Wallet** unifies cards, accounts, memberships and rights. A card may have no benefits; a personal entitlement may have no card.
- **Pending actions** are a temporary projection, not another destination. An empty panel is healthy. The product should not demand daily maintenance.

## 2. Native visual language

Use Liquid Glass for navigation, toolbars, compact floating actions, popovers and short feedback. Use mostly opaque, quiet reading surfaces for Chinese text, quantities and source evidence. No decorative hero, fabricated bank card, invented issuer mark or stacked glass. The personal decision comes before the issuer's campaign slogan.

| Component | Required behavior |
|---|---|
| Type | Native text styles and Dynamic Type (adaptive or stacked rule labels without single-character breaks, scaling secondary tags and feedback); tabular numerals with adjacent units. Do not truncate a cap, an expiry unit, a pending reason or a material exclusion. |
| Color and state | System semantic surfaces, text and accent. Keep a legible light-styled close control on dark-mode white QR/credential scan sheets. Separate selection from success, warning and service health. Always pair color with words or accessible symbols. |
| Imagery | Approved institution logos, verified card art when available, issuer and product fallback otherwise. Original-quality posters, annotated regions and functional codes only. |
| Navigation | Stable selection, caller-accurate Back titles (without extra back levels for institution sub-tabs; Settings subpages separate Back from Close), modal/popover focus trapping and trigger restoration (`Esc` pops one level), logical keyboard order, VoiceOver, safe areas and at least 44 × 44 pt non-overlapping iPhone touch targets (including back, close, undo, dismiss, filter, profile and grabber). Keep a non-gesture alternative. |
| Motion and feedback | No scroll jump on arrival (ID-anchored scroll, per-device acknowledgement, non-occluding banner). Preserve open drafts per device and context across sheets, navigation and column collapse. Respect Reduce Motion, Reduce Transparency and Increase Contrast. Offer field-scoped transient undo for reversible local actions without altering peer navigation or unrelated settings. |

## 3. Device-specific shell

| | Mac | iPhone |
|---|---|---|
| Start | First use Discovery. Restore workspace, selection, scroll position and column widths on relaunch. | Cold start Discovery. Preserve the current page on background return. |
| Navigation | Adaptive sidebar, list and detail. Three primary spaces. Collapsible owned banks, supported payment platforms and tracked airlines. Health at the bottom. | Three tabs: Discovery, Tracking, Wallet. Push detail, retain list position, provide a personal/settings entry. |
| Pending | Toolbar popover plus menu bar access. Mac alone resolves ambiguous personal receipts. | Expandable bottom sheet. Dismiss to the same position. |
| Search | Same scoped field; Command-K opens Global directly. | Scoped field with explicit Global switch; keep the query. |
| Input | Separate Import and Add. Paste or drop only by explicit action. | Stable Add menu: offer, tracking, benefit, card, account/membership. Offline creation and photo attachment without triggering AI. |
| Operations | Native Settings, task controls, manual review, explicit summary and reanalysis, airline refresh and re-login. | Lightweight sync, cache, freshness and reminder controls. No independent inference or model settings. |

A direct notification or search result takes precedence over default launch behavior. Link to the specific occurrence, period or benefit, not a generic home page. Keep the Mac menu bar companion available after window close; distinguish closing from quitting.

## 4. Screen and state inventory

### Discovery

- Two peer scopes: **Discovery / Favorites**. Match the person's banks, cards, payment platforms and other relevant opportunities automatically. No manual interest rules. Ineligible offers require an explicit filter, pending ones explain missing facts, unrelated genuine offers remain discoverable via Global search as unassociated.
- Time first, institution grouping second. Remember the mode per device. Non-airline institution profiles start with offers and switch in place to Tracking or Cards & Benefits; **airline institutions** keep only **Offers** and **Tracking** in the switcher and place a **Member Account** entry beside the institution name (Mac popover anchored without arrow clipping or toolbar masking; iPhone bottom sheet updating filter content in place without re-animating; direct to account for a single account, switcher for multiple; restoring caller context on close). No pins. A joint promotion has one identity. Distinguish empty institutions (valid creation/import entries only) from filtered zero-match states (Clear Filters only when active).
- Aim for three lines: institution with discreet saved/tracked marks, concrete benefit including limits, then one critical condition or eligibility exception and any imminent action deadline. Let text wrap rather than clipping essential facts. Keep campaign name, category, publication time, cadence, full conditions and matching card name/count in detail; no payment recommendation. Keep updates at the original position and show the actual difference when known. A non-occluding tappable count surfaces genuinely new activities per device without moving the ID-anchored reading position.
- Save and Track are independent (unfavoriting inside Favorites removes only that row). On phone, swipe reveals Save/Track for at most one open row at a time (tapping an open row closes swipe before detail). Long press or More exposes Not Interested, with field-scoped undo and secondary recovery. Keep the hidden favorite relationship but suppress it from ordinary lists, counts and searches.
- Local search indexes current user-edited visible values and supports short terms, Pinyin, aliases, script variants, synonyms and temporary filters, strictly enforcing institution scope when inside an institution. Show the outside-scope match count in Favorites and expand to visible Discovery without dropping conditions. Explicit Global search spans spaces (empty Global never suggests switching to Global). Return restores scope, query, filters and scroll anchor. No named queries. Cross-space deep links to hidden/deleted targets show a contextual read-only view or unavailability notice instead of silently selecting row 1.

### Offer detail

1. Explain value, eligibility, matching or missing facts, conditions, period, restrictions, deadlines and the next honest action (updating primary actions as personal progress advances, e.g., "View Benefit" after delivery, while keeping deadlines as rules). Allow scoped eligibility override (leading with the user's conclusion and collapsing prior automatic reasoning) or return to automatic assessment without rewriting official terms.
2. Deduplicate actionable entries by purpose. Preserve original links, copyable codes and working QR images. Guard automatic public metadata with both checks; fall back to the original link. Distinguish referral, unsupported and unverified entries. Never auto-open an action target.
3. Collapse official wording initially. Selecting a field locates and highlights the supporting text or zoomable poster annotation **within detail**, or honestly labels missing direct evidence rather than pointing unrelated fields at a generic excerpt. Distinguish original, excerpt and offline/unavailable (reading offline labels and viewer actions from the same cache state). Separate official and community evidence, notes and secondary Mac-generated summaries. No separate inspector.
4. Enable direct field correction with edit locks. Mac additionally supports flat merge, splitting by selected sources and single-item or date-range reanalysis (validating `startDate <= endDate` inline) with a protected diff before commit. Destructive deletion, dismissal and stopping tracking are not aliases.

### Tracking

Tap Track once; save immediately, reminders off. Do not interpose a confirmation sheet. Include remaining supported occurrences of the current period, not future periods without evidence. Offer reminder setup and undo after the action. With no synced plan, permit a future personal time on iPhone (validated in the activity's governing zone, cleared on stop) without inventing official terms or later scheduling it twice.

- List one row per campaign, most recently added first (manual tracking uses the user title as primary headline). Use nonexclusive enrollment, in-progress, claim, delivery and history filters. Show older outstanding period, reward and state inline; stopping future tracking keeps unsettled prior periods and history actionable until settled. Never reorder on an update.
- Use full month plus selected event on Mac, compact month plus day agenda on iPhone, with previous/next month switching, Return to Today, date-named occurrence actions and consistent status-filter behavior. Separate expected dates from actionable windows. Resolve a calendar selection to the correct period, tier and occurrence.
- For an open, tracked manual window, allow recording enrollment in Discovery detail after verifying the target (re-validating state on confirmation dialogs so stale cross-device prompts cannot regress state). Binding a receipt to a stopped campaign records enrollment without silently re-tracking. Changes clear only matching reminders. Skip one occurrence without removing the next or closing a still-open current enrollment window when skipping a future drop. Progress edits show cutoff, unit, goal and period. Never turn a remaining gap, normal purchase or forecast into a confirmed total or award.

### Unified Wallet

Start by card/account (selecting the first visible item on first open without mid-list jump), then remember each device's last view. By Expiry shows actual deadlines (sharing the exact same verified batch source as the airline Member Account panel), not empty profiles. Card/account view lists empty cards in place (every profile button opens the real editable profile form) and groups unlinked entitlements under **Independent Benefits**. Use one Add entry (excluding internal source labels from the issuer picker), profile editing in context and preview affected dependencies on replacement, closure or consolidation. Maintain the explicit catalog-completion control and regions. No standalone directory or entitlement favorites.

| Family | Detail and primary interaction |
|---|---|
| Individual vouchers | Face value, usable date, expiry, credential and restrictions. Copy or enlarge the exact code (light-styled close button on dark-mode white scan surface). Use, mute and undo affect only that instance; remotely-used vouchers immediately hide live codes and display the used state. A dynamic external code is not guaranteed offline. |
| Shared pools | Repeat the same balance under every linked card, explicitly labeled with card count. Count and notify once. Show latest change; expand ledger on demand. Select an exact quantity, preview deduction, or calibrate the real balance using consistent two-decimal (`scale = 2`) precision. |
| Mileage and points | Keep **redeemable miles**, **qualifying miles** and **qualifying segments** independent (Account Overview + date-grouped Expiry Details with unit filter and same-date event-type separation so qualifying cutoffs never overwrite redeemable expiry). Show dated freshness timestamps (`today HH:mm` / explicit date / `last confirmed`). Distinguish evaluation cutoffs from membership tier expiry without auto-zeroing. Mark missing validity, expired login (stale snapshot) and manual calibration honestly without assuming unverified airline API fields or guessing dates. Phone calibration is not an official refresh. |
| Claim rights | A verified right (`待领取`, supporting claim recording, delivery confirmation or closure), awaiting delivery and an available voucher are different. Distinguish claim date from later use date; hide mute when undated. |
| Memberships | Activation, tier, valid term, account and linked rights. No paid subscription management. |
| Standing privileges | Conditions, proof and access method. Do not invent a count or expiry. |

### Pending panel and scheduled reminders

Use [the notification specification](product/Notifications.md). Omit empty sections, deduplicate across records and count distinct actionable items within seven days, even when muted. Include Mac receipt confirmations, verified airline redeemable expiry batches, reliable qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs—merging same-account same-local-date qualifying miles and segments into **1 item / 1 badge count** while keeping redeemable expiry **separate**, and excluding missing validity data, stale expired-login snapshots, manual calibrations and offers explicitly overridden to ineligible (`不适用`). Display progress snapshots as non-counted context. Normal waiting does not count. No message inbox or notification history.

- Wallet expiry, verified claim deadlines, airline redeemable expiry batches, reliable qualifying rolling roll-offs and explicit unified evaluation cutoffs: automatic seven-day and one-day leads (merging same-account same-local-date qualifying miles & segments into one 7d/1d plan; redeemable expiry separate; zero guessed reminders for missing/stale/calibrated accounts), individually mutable. Tracked deadlines: opt-in one-day and one-hour leads. Timed drops: opt-in ten minutes before. Date-only inputs use local calendar days and daytime leads, not a fabricated one-hour warning.
- Ordinary settings are Off / On. Only a timed drop adds Must Grab, defaulting to redundant local delivery on paired devices. Respect the configured primary device, system authorization, capacity and quiet hours. Warn before quiet hours for an otherwise missed ordinary overnight opening if known in time. Never deliver an expired action.
- No instant achievement, claim-opening or delivery alerts. Only a binding official latest payout deadline allows two limited checks, D+1 and seven days after the first check. Cancel upon resolution. Do not infer lateness from an estimate.

### Setup, operations and recovery from errors

- New library or existing CloudKit library, source-by-source permission, local model readiness, optional one-time remote acceleration with disclosure, resumable parallel backfill and progressive manual use. Do not block live capture on historical work or model availability. Distinguish unconfigured, not started, scanning and completed history-scan states (offering source setup and manual creation on an empty library).
- Mac import preview covers text, links, screenshots, posters and PDFs. Query the actual current library when matching (previewing new cards on an empty library and checking existence before opening any profile). Show proposed additions, matches, ambiguous targets and locked fields. Never write before confirmation. Separate current operational failures from business ambiguity.
- Include ordinary error localization, necessary logs, task status, pause, resume, cancellation and retry. Distinguish missing permission, model offline, CloudKit delay, failed attachment, missing originals and airline reauthentication. Explanations are collapsible at affected surfaces, never business badges.
- Exercise quiet empty content, no results under filters, no matching cards, lazy poster load, missing data, offline creation, pending sync, undo and 30-day trash. Protect unsent attachments on cache clear.

## 5. Delivery and exclusions

The [interactive Mac and iPhone design](design/index.html) and its [walkthrough](design/README.md) are review artifacts. The native handoff must also validate desktop and compact width, light and dark appearances, text scaling, keyboard and assistive navigation, and actual device interactions. Prototype switches and sample data are not product controls. Use [acceptance scenarios](product/Acceptance.md) to judge the native implementation, not prototype screenshots.

Do not design app-managed backup, full-library restore, custom interest rules, extra primary destinations, dedicated source inspector, institution pins, Wallet stars, saved query management, a separate Important reminder level or a production raw inference debugger. Do not add v1.1 features such as density choices, extra Wallet views, customizable pending sections, comparison windows, multi-batch import regrouping, continuous single-key review, global clipboard monitoring, system indexing or AI Q&A. Keep CloudKit, short undo, trash, offline data integrity and originals independent of removed backup features.
