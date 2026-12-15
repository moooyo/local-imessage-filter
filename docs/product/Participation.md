# Participation, awards and the benefits wallet

Part of the [Rewards Filter PRD](../PRD.md) · [Personal fit](Discovery.md#personal-profile-and-eligibility) · [Acceptance](Acceptance.md)

## Enrollment and personal evidence

Planning is not participation. A person can favorite a discovery without tracking it, track it without enrolling, enroll without first discovering it, or receive an independent benefit without any campaign. Use the following rules in order:

1. Identify the speaker, personal subject, activity, account or card, **period, occurrence**, and tier where relevant. An official public article is not a personal notice. A forwarded message from a group member is not the user's receipt. Use explicit context rather than a brand name alone. Identifying a campaign uniquely does not establish its period, occurrence or card; when period or occurrence cannot be uniquely resolved (for example, a January notice about a December campaign without an explicit period), do not silently default it to the arrival month — retain the evidence for confirmation rather than mutating a candidate record.
2. An unambiguous personal official enrollment receipt must confirm the right enrollment for that specific period and occurrence and cancel only its remaining signup reminders. Start tracking automatically if not already tracked, even if the offer was unlinked or previously dismissed as Not Interested (`不感兴趣`) in Discovery — **single-offer dismissal hides promotional browsing only and never blocks real personal enrollment receipts, progress notices, claim rights or delivered awards**. If the activity is identifiable but no offer or rules exist yet, create one minimal tracking record and enrich it when official rules arrive later. Do not turn a receipt into a second offer, a spend amount or an award.
3. Keep **single-offer dismissal (`不感兴趣`)**, **stopping tracking**, and **permanently ignoring a series** distinct. If a person explicitly stopped tracking or permanently ignored the series, retain actual participation evidence without silently restarting plans. An invitation alone does not enroll. If several candidate targets, periods or cards remain plausible, keep the personal evidence without changing any candidate's status until resolved.
4. **Q1 — personal rights survive Discovery dismissal and series ignores.** Record confirmed personal claim rights and delivered assets even for unlinked, dismissed, stopped or ignored campaigns. Keep their automatic wallet expiry reminders enabled by default unless independently muted. Do not change profile assumptions, add a card, or infer next-period eligibility from that evidence.

## Independent state

A single label cannot describe participation. The interface can summarize the most urgent action, but must retain each underlying dimension independently and address enrollment and reminder state down to the specific period and occurrence (so multiple occurrences in the same month, such as 12/18 and 12/25, remain independently confirmable and skippable).

| Dimension | Required distinctions |
|---|---|
| Relationship | Discovered, favorited, tracked, paused, stopped, archived; per-offer dismissal (`不感兴趣`) and series-level ignore are scoped separately and never erase participation facts |
| Enrollment rule | Manual, automatic by organizer, not required, unknown; may depend on prior achievement |
| Personal enrollment | Not established, open for action, confirmed for a specific scope, period and occurrence, explicitly skipped, missed window |
| Work | Not started, active, partially achieved, achieved, ended without evidence of success, outcome unknown |
| Award per tier or period | Not yet earned, awaiting determination, eligible to claim, claimed and awaiting delivery, delivered, confirmed not earned, lapsed |
| Owned item | Not yet valid, available, used, expired, withdrawn, uncertain; never collapse these into the campaign stage |

These are business distinctions, not a prescribed list of stored enum values. A monthly challenge can simultaneously have a delivered first tier, a second tier awaiting claim, an open higher goal, and last month's payout still outstanding. Closing one must not close the others. Calendar expiry must never delete a record or settle an outstanding award.

## Planning and compound periods

Campaign tracking and reminders are **opt-in**: merely surfacing an eligible offer in Discovery never auto-schedules promotional reminders.
- **Instant tracking with reminders off:** On either device, tapping **Track (`加入跟踪`)** immediately adds the activity to Tracking with **no confirmation sheet** and **reminders off by default**. Re-tapping or updating tracking state must never silently turn reminders on or overwrite an existing reminder choice.
- **Default recurring scope:** For recurring activities, adding to Tracking defaults to **all remaining explicitly scheduled occurrences of the current period**, bounded by both the announced campaign validity and known caps — never extending beyond stated validity or automatically rolling into a new period. Afterward, the user may adjust the selected scope/occurrences and separately opt into reminders using pre-filled times from supported rules.
- **Offline iPhone tracking without a Mac plan:** When iPhone adds a tracked activity offline before Mac has produced a rule-based schedule, save tracking immediately and allow an optional **personal reminder time** stored separately from official terms; when Mac's schedule arrives later, deduplicate cleanly without creating duplicate alerts or overwriting official terms.
- **Tracking is not enrollment:** Clearly mark manual enrollment; do not create a manual signup task for organizer-managed or unnecessary enrollment. Unknown mechanisms remain unresolved. Confirming **"I enrolled" (`我已报名`)**, recording progress or confirming delivery applies only to the targeted period or occurrence. Skipping one occurrence leaves other selected occurrences intact.
- **Tracking list ordering and multi-period visibility:** On both devices, sort the Tracking list by **time added to Tracking, newest first** (based on the campaign's initial tracking timestamp — later progress updates, added receipts or cross-period awards must not re-sort or bump the row). Display **one row per campaign**, including any unsettled older period, its reward and its status inline alongside current progress. Multi-select status filters match any selected status and deduplicate by campaign.

Each applicable rule must answer **when**, **for whom**, **which action counts**, and **what resets**. Preserve original wording, governing version and effective interval.

| Axis | Examples and constraints |
|---|---|
| Overall validity | Start, end, inclusive dates, applicable geography and business time zone. Bound generated opportunities to the announced term. |
| Enrollment | Once, each month, each quarter, renewed automatically after qualifying, or not required. Store the actual window independently of progress. |
| Participation | Specific dates, weekdays, weekday ranges, nth weekday, opening time, recurring drops, exceptions, holidays or a relative duration after enrollment. |
| Progress | One-time, daily, weekly, monthly, quarterly, half-yearly, yearly, card or membership anniversary, fixed interval, rolling window, consecutive periods. |
| Limits | Per person, bank account, card product, card, payment account, membership, shared group or service pool. Combine simultaneous daily, weekly, period and lifetime caps. |
| Awards | Per-tier, cumulative, highest-only, exclusive choice, separate enrollment, quotas, additional streak award, amount cap and settlement lag. |
| Claim and use | Eligibility date, claim opening, last claim date, triggering event for validity, first/last use, reset and carryover. The last use date can be later than the campaign end. |

Use the rule's calendar and time zone for boundaries and preserve the source date precision. Show a converted local time when useful, not a different eligibility window. Distinguish calendar days from elapsed hours. Never invent a missing day of the month, missing weekday (an unspecified weekly rule must not expand into every day), banking holiday rule, time zone or precise cutoff hour when it affects eligibility. For date-only deadlines without a stated cutoff hour, evaluate against the activity's local calendar date and keep business validity separate from any designated daytime reminder time; never display a fabricated cutoff hour or generate a one-hour lead. Display unsupported constraints and identify what requires confirmation. Do not manufacture reminders from uncertain dates.

### Required examples

| Rule | Expected behavior |
|---|---|
| June through December, monthly manual signup | Seven possible signup periods. An August discovery plans only remaining valid opportunities. No January continuation without evidence. |
| Same dates, enroll once | One enrollment covers applicable months, up to seven progress periods. No presumption that earlier spending qualifies. |
| Automatic enrollment if last month qualified | Confirmed qualification suppresses manual enrollment when specified. Confirmed nonqualification plans it if otherwise eligible. Unknown prompts verification, not a false mandatory reminder. |
| Fridays at 10:00, once weekly, maximum four successful claims per month | A fifth Friday is suppressed only when that month's cap is known to be exhausted. A failed attempt does not spend a successful-claim allowance. |
| Days 1, 11 and 21, one monthly claim | Skip one occurrence without losing the next. A successful claim suppresses remaining opportunities for that limit's scope. |
| Quarterly signup, two qualifying months of three | One signup, independent monthly records, quarter-level count and award. An interruption affects a streak only if the rules require continuity. |
| Register once per customer, earn per card, win twice overall | Do not create per-card signup tasks. Keep progress separate, apply the shared award cap across eligible cards. |
| Annual fee task measured from card anniversary | Use the actual anniversary if known. Do not substitute January 1. |

An official extension updates future occurrences from its effective time. A similar promotion next month is not automatically a continuation. Late awards belong to the earned period when unambiguous, never silently defaulted to the arrival month, current period or most recent matching bank. Unsettled older periods stay visible inline alongside ongoing ones. Both stated campaign validity and confirmed cap exhaustion must bound generated occurrences; exhausting an overall award cap suppresses future qualifying plans without hiding unsettled claims.

**Actions have different scopes:** snoozing changes a reminder; skipping an occurrence preserves later attempts in the same period; skipping a period preserves later periods; stopping tracking ends future management without destroying history; single-offer dismissal (`不感兴趣`) hides promotional browsing only without blocking personal facts; permanently ignoring a series suppresses future promotional resurfacing for that series. An explicit resumption is distinct from an automated rediscovery. Enrollment confirmed on either device cancels only the remaining signup reminders for that targeted period and occurrence.

## Progress and payout

- **Strict auto-tracking boundary:** Only unambiguous personal official notices that **explicitly name a specific campaign** and state enrollment, progress/remaining gap, achievement, claim eligibility or award delivery update tracking automatically. Never infer progress from ordinary spend/refund alerts, generic spend nudges or vague messages without an identifiable campaign (silently skip them without creating pending chores).
- Intermediate spend progress is an optional manual memo (manual totals, increments, checklist items, edits or Mac screenshot import with confirmation) — pending actions never nag the user to fill in intermediate progress.
- Maintain a chronological timeline of progress snapshots. Keep incremental amounts, cumulative totals, remaining gaps and future expectations distinct: never record a projected or expected qualification as confirmed achievement, and never display an increment (e.g., "+500") as a cumulative total. An official snapshot with an older stated `cutoffDate` (e.g., through the 12th) or an undated official snapshot cannot silently displace a newer manually confirmed override (e.g., through the 14th). A remaining-gap notice displays directly without fabricating an attained total; achievement alone does not invent an exact final spend.
- Distinguish a claimable reward (`待领取`), a claimed reward awaiting delivery (`待发放`), and a delivered usable item (`可用`). When an official delivery notice fulfills an existing claim right for the same period and reward, link it to that originating period and reward and close the fulfilled claim action so both do not remain pending together. One award can generate several independently usable items. A confirmed cash credit or statement cashback is recorded as a historical outcome, never a fictitious voucher. Airline frequent-flyer mileage balances update exclusively through Mac official API refresh (no airline mileage SMS parsing), preventing double-counting. Keep airline session/login status separate from balance updates: an expired login or failed refresh updates only the refresh status and preserves the last successful timestamp, balance and expiry batches rather than writing a synthetic zero or stamping an old balance with a new official timestamp.
- Preserve actual results, including partial and nonmonetary awards. An activity may finish earning yet await adjudication or payout. Permit manual confirmation or closure. Do not prompt incremental spending.

## Benefits inventory

The unified Benefits wallet (`卡包`) merges card, account and membership profiles with owned benefits on both devices — there is no separate Holdings destination. On first use on either Mac or iPhone, open the wallet in **By Card / Account**, then remember the last selected view (**By Card / Account** or **By Expiry**) independently per device. In **By Card / Account**, cards without recorded benefits stay in their normal position as compact editable rows (neither hidden nor grouped at the end); **By Expiry** lists benefits only. Keep profile data and entitlements distinct: a card need not have benefits, and a benefit need not have a card. Wallet entitlement favorites/stars are omitted in v1 (Discovery retains Favorites).

The wallet remains useful without monitoring. Sources include direct grants, fulfilled campaigns, card or membership terms, user entry and imported materials. A public rule establishes a potential entitlement, not an actual unused balance. Show the applicable holder, usage conditions, entry, evidence and last confirmation. Keep claimable rights (`待领取`), pending delivery (`待发放`) and usable benefits (`可用`) distinct, and distinguish institution-confirmed, user-recorded, derived and unknown values.

| Family | Required operations and lifecycle |
|---|---|
| Vouchers, codes, nights and passes | Record a personal right, validity and redemption per instance. Group identical items for display without losing counts, codes, distinct expiries or independent undo. Undoing a single-voucher redemption must atomically restore its usable state, available count, applicable expiry reminder and sync state without affecting another voucher in the same batch. Show actual credentials before explanatory material when usable. |
| Service counts and allowances | Show entitlement, confirmed usage, remaining amount or unknown, and optional manual expiry. Record one or several uses, calibrate a total and undo. Do not implement automatic periodic reset/carryover calculation engines, bookings, reserved holds, cancellations or returns. |
| Points and miles | Distinguish spendable and qualifying units, balances, exact expiry batches (`buckets_json`) and last official update. Preserve Mac official API airline refresh (no mileage SMS parsing). Identify the amount and date of each expiring batch without implying the entire account balance expires on the earliest batch date. Support fixed-date, per-batch, activity-extended, status-dependent, nonexpiring and unknown validity. Do not add unrelated currencies or programs. |
| Membership and status | Show activation, current level, term, renewal, upgrade, downgrade or lapse. Link dependent services; qualification tasks live in Tracking. Recheck dependent rights on change without withdrawing already independent items. |
| Standing privileges | Show eligibility, exceptions, instructions, required materials and official terms. Do not require consumption events for ongoing rights. A separately capped service can draw from a pool. |
| Recurring claim rights | A period produces a claim opportunity if prerequisites are satisfied. Claiming can create a separate benefit with its own validity. A January reset must not expire a still-valid December voucher. |

For two notices of the same face value, neither equal text nor different message IDs establish the number issued. Use issuer issuance evidence or distinct credential identifiers where available. When explicitly issued as a quantity, preserve the known count even without individual codes. If evidence cannot distinguish a replay from a second grant, keep the uncertainty visible, neither collapse nor inflate. A later definitive instruction must reconcile the batch without losing prior redemptions.

## Allowances and usage

The **owner of a limit** is distinct from the **cards or services that can draw on it**. Support independent card entitlements, customer-wide bank allowances, shared subsets or product families, primary/additional cards, membership or payment accounts, and services with different consumption units. Aggregate only where stackability is known. Do not assume all cards at one institution share or independently multiply benefits.

Show the **same shared balance under every linked card**, explicitly labeled with the number of sharing cards, while **counting each pool once** in totals; all card entries reference the same balance and usage history. In shared allowance details, show only the **latest change by default**, with the **full ledger available on demand**. For example, three cards sharing six visits show six total, not eighteen. Two uses plus one half-point service leave 3.5 points in a six-point pool. Ordinary counted-service pools store the current remaining balance and an optional manual expiry date (no automatic annual reset or carryover math engine; airline multi-batch expiry comes directly from Mac official API refresh). Rejected or unverified usage must not silently consume allowance.

Clear personal official usage (`已核销 1 次`) and remaining-balance (`剩余 5 次`) notices apply directly to the entitlement ledger **only when the target allowance pool is uniquely identified** — never by picking an arbitrary pool when the same institution holds multiple distinct pools (such as airport lounge and airport transfer). When a notice could match multiple pools, retain the evidence without debiting any pool and surface it for confirmation where actionable. Automatic cross-matching between an official usage SMS and a prior manual tap — and the multi-device competing-use conflict state machine (**Q4**) — are omitted for personal v1 simplicity; if both a manual tap and an official SMS record the same visit, the user simply calibrates the balance or undoes the local tap.
