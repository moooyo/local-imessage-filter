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
| Type | Native text styles and Dynamic Type; tabular numerals with adjacent units. Do not truncate a cap, an expiry unit, a pending reason or a material exclusion. |
| Color and state | System semantic surfaces, text and accent. Separate selection from success, warning and service health. Always pair color with words or accessible symbols. |
| Imagery | Approved institution logos, verified card art when available, issuer and product fallback otherwise. Original-quality posters, annotated regions and functional codes only. |
| Navigation | Stable selection, visible focus, accessible control names, logical keyboard order, VoiceOver, safe areas and touch-sized targets. Keep a non-gesture alternative. |
| Motion and feedback | No scroll jump on arrival. Preserve context across sheets, navigation and column collapse. Respect Reduce Motion, Reduce Transparency and Increase Contrast. Offer transient undo for reversible local actions. |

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
- Time first, institution grouping second. Remember the mode per device. The institution profile starts with its offers and switches in place to its tracking or cards and benefits. No pins. A joint promotion has one identity.
- Aim for three lines: institution with discreet saved/tracked marks, concrete benefit including limits, then one critical condition or eligibility exception and any imminent action deadline. Let text wrap rather than clipping essential facts. Keep campaign name, category, publication time, cadence, full conditions and matching card name/count in detail; no payment recommendation. Keep updates at the original position and show the actual difference when known. A tappable count surfaces genuinely new activities without moving the reading position.
- Save and Track are independent. On phone, swipe reveals their buttons. Long press or More exposes Not Interested, with undo and secondary recovery. Keep the hidden favorite relationship but suppress it from ordinary lists, counts and searches.
- Local search supports short terms, Pinyin, aliases, script variants, synonyms and temporary filters. Show the outside-scope match count in Favorites and expand to visible Discovery without dropping conditions. Explicit Global search spans spaces. Return restores the local context. No named queries.

### Offer detail

1. Explain value, eligibility, matching or missing facts, conditions, period, restrictions, deadlines and the next honest action. Allow scoped eligibility override or return to automatic assessment without rewriting official terms.
2. Deduplicate actionable entries by purpose. Preserve original links, copyable codes and working QR images. Guard automatic public metadata with both checks; fall back to the original link. Distinguish referral, unsupported and unverified entries. Never auto-open an action target.
3. Collapse official wording initially. Selecting a field locates the supporting text or zoomable poster annotation **within detail**. Distinguish original, excerpt and offline/unavailable. Separate official and community evidence, notes and secondary Mac-generated summaries. No separate inspector.
4. Enable direct field correction with edit locks. Mac additionally supports flat merge, splitting by selected sources and single-item or date-range reanalysis with a protected diff before commit. Destructive deletion, dismissal and stopping tracking are not aliases.

### Tracking

Tap Track once; save immediately, reminders off. Do not interpose a confirmation sheet. Include remaining supported occurrences of the current period, not future periods without evidence. Offer reminder setup and undo after the action. With no synced plan, permit a personal time on iPhone without inventing official terms or later scheduling it twice.

- List one row per campaign, most recently added first. Use nonexclusive enrollment, in-progress, claim, delivery and history filters. Show older outstanding period, reward and state inline. Never reorder on an update.
- Use full month plus selected event on Mac, compact month plus day agenda on iPhone. Separate expected dates from actionable windows. Resolve a calendar selection to the correct period, tier and occurrence.
- For an open, tracked manual window, allow recording enrollment in Discovery detail after verifying the target. Changes clear only matching reminders. Skip one occurrence without removing the next. Progress edits show cutoff, unit, goal and period. Never turn a remaining gap, normal purchase or forecast into a confirmed total or award.

### Unified Wallet

Start by card/account, then remember each device's last view. By Expiry shows actual deadlines, not empty profiles. Card/account view lists empty cards in place. Use one Add entry, profile editing in context and preview affected dependencies on replacement, closure or consolidation. Maintain the explicit catalog-completion control and regions. No standalone directory or entitlement favorites.

| Family | Detail and primary interaction |
|---|---|
| Individual vouchers | Face value, usable date, expiry, credential and restrictions. Copy or enlarge the exact code. Use, mute and undo affect only that instance. A dynamic external code is not guaranteed offline. |
| Shared pools | Repeat the same balance under every linked card, explicitly labeled with card count. Count and notify once. Show latest change; expand ledger on demand. Select an exact quantity, preview deduction, or calibrate the real balance. |
| Mileage and points | Separate usable and qualifying units, status, segments, last successful refresh and dated batches. Mark stale or login required independently of balance. Phone calibration is not an official refresh. |
| Claim rights | A verified right, awaiting delivery and an available voucher are different. Distinguish claim date from later use date. |
| Memberships | Activation, tier, valid term, account and linked rights. No paid subscription management. |
| Standing privileges | Conditions, proof and access method. Do not invent a count or expiry. |

### Pending panel and scheduled reminders

Use [the notification specification](product/Notifications.md). Omit empty sections, deduplicate across records and count distinct actionable items within seven days, even when muted. Include Mac receipt confirmations. Display progress snapshots as non-counted context. Normal waiting does not count. No message inbox or notification history.

- Wallet expiry, verified claim deadlines and mileage batches: automatic seven-day and one-day leads, individually mutable. Tracked deadlines: opt-in one-day and one-hour leads. Timed drops: opt-in ten minutes before. Date-only inputs use local calendar days and daytime leads, not a fabricated one-hour warning.
- Ordinary settings are Off / On. Only a timed drop adds Must Grab, defaulting to redundant local delivery on paired devices. Respect the configured primary device, system authorization, capacity and quiet hours. Warn before quiet hours for an otherwise missed ordinary overnight opening if known in time. Never deliver an expired action.
- No instant achievement, claim-opening or delivery alerts. Only a binding official latest payout deadline allows two limited checks, D+1 and seven days after the first check. Cancel upon resolution. Do not infer lateness from an estimate.

### Setup, operations and recovery from errors

- New library or existing CloudKit library, source-by-source permission, local model readiness, optional one-time remote acceleration with disclosure, resumable parallel backfill and progressive manual use. Do not block live capture on historical work or model availability.
- Mac import preview covers text, links, screenshots, posters and PDFs. Show proposed additions, matches, ambiguous targets and locked fields. Never write before confirmation. Separate current operational failures from business ambiguity.
- Include ordinary error localization, necessary logs, task status, pause, resume, cancellation and retry. Distinguish missing permission, model offline, CloudKit delay, failed attachment, missing originals and airline reauthentication. Explanations are collapsible at affected surfaces, never business badges.
- Exercise quiet empty content, no results under filters, no matching cards, lazy poster load, missing data, offline creation, pending sync, undo and 30-day trash. Protect unsent attachments on cache clear.

## 5. Delivery and exclusions

The [interactive Mac and iPhone design](design/index.html) and its [walkthrough](design/README.md) are review artifacts. The native handoff must also validate desktop and compact width, light and dark appearances, text scaling, keyboard and assistive navigation, and actual device interactions. Prototype switches and sample data are not product controls. Use [acceptance scenarios](product/Acceptance.md) to judge the native implementation, not prototype screenshots.

Do not design app-managed backup, full-library restore, custom interest rules, extra primary destinations, dedicated source inspector, institution pins, Wallet stars, saved query management, a separate Important reminder level or a production raw inference debugger. Do not add v1.1 features such as density choices, extra Wallet views, customizable pending sections, comparison windows, multi-batch import regrouping, continuous single-key review, global clipboard monitoring, system indexing or AI Q&A. Keep CloudKit, short undo, trash, offline data integrity and originals independent of removed backup features.
