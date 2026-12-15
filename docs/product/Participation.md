# Participation, awards and the benefits wallet

Part of the [Rewards Filter PRD](../PRD.md) · [Personal fit](Discovery.md#personal-profile-and-eligibility) · [Acceptance](Acceptance.md)

## Enrollment and personal evidence

Planning is not participation. A person can save a discovery without tracking it, track it without enrolling, enroll without first discovering it, or receive an independent benefit without any campaign. Use the following rules in order:

1. Identify the speaker, personal subject, activity, account or card, period, and tier where relevant. An official public article is not a personal notice. A forwarded message from a group member is not the user's receipt. Use explicit context rather than a brand name alone.
2. An unambiguous personal official enrollment receipt must confirm the right enrollment and cancel its remaining reminders. Start tracking automatically if not already tracked, even outside marketing preferences. If the activity is identifiable but its rules are incomplete, create one partial tracking record. A later official description enriches it. Do not turn a receipt into a second offer, a spend amount or an award.
3. If a person explicitly stopped tracking or permanently ignored the series, retain actual participation evidence without silently restarting plans. An invitation alone does not enroll. If several targets remain plausible, keep the personal evidence, but do not change any candidate's status until resolved.
4. **Q1 — personal rights survive marketing preferences.** Record confirmed personal claim rights and delivered assets even for ignored campaigns. Keep their claim, receipt and expiry notifications enabled by default unless separately muted. Do not change general interests, add a card, or infer next-period eligibility from that evidence.

## Independent state

A single label cannot describe participation. The interface can summarize the most urgent action, but must retain each underlying dimension independently.

| Dimension | Required distinctions |
|---|---|
| Relationship | Discovered, saved, planned, tracked, paused, stopped, archived; user exclusions are scoped separately |
| Enrollment rule | Manual, automatic by organizer, not required, unknown; may depend on prior achievement |
| Personal enrollment | Not established, open for action, confirmed for a specific scope and window, explicitly skipped, missed window |
| Work | Not started, active, partially achieved, achieved, ended without evidence of success, outcome unknown |
| Award per tier or period | Not yet earned, awaiting determination, eligible to claim, claimed and awaiting delivery, delivered, confirmed not earned, lapsed |
| Owned item | Not yet valid, available, used, expired, withdrawn, uncertain; never collapse these into the campaign stage |

These are business distinctions, not a prescribed list of stored enum values. A monthly challenge can simultaneously have a delivered first tier, a second tier awaiting claim, an open higher goal, and last month's payout still outstanding. Closing one must not close the others. Calendar expiry must never delete a record or settle an outstanding award.

## Planning and compound periods

For followed and eligible offers, generate action opportunities from supported rules. Clearly mark manual enrollment; do not create a manual signup task for organizer-managed or unnecessary enrollment. Unknown mechanisms remain unresolved. Direct-use offers go to Available; the person chooses whether to track them. Plan time-sensitive coupon drops and periodic claims when eligible, even without a separate signup. A plan is not an obligation to act.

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

Use the rule's calendar and time zone for boundaries and preserve the source date precision. Show a converted local time when useful, not a different eligibility window. Distinguish calendar days from elapsed hours. Never invent a missing day of the month, banking holiday rule, time zone or precise cutoff when it affects eligibility. Display unsupported constraints and identify what requires confirmation. Do not manufacture reminders from uncertain dates.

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

An official extension updates future occurrences from its effective time. A similar promotion next month is not automatically a continuation. Late awards belong to the earned period when unambiguous, never simply the current period or most recent matching bank. Unsettled older periods stay visible alongside ongoing ones. An overall award cap can suppress future plans without hiding unsettled claims.

**Actions have different scopes:** snoozing changes a reminder; skipping an occurrence preserves later attempts; skipping a period preserves later periods; stopping tracking ends future management without destroying history; permanently ignoring a series suppresses future promotional resurfacing. An explicit resumption is distinct from an automated rediscovery. Enrollment confirmed on either device cancels the correct remaining signup reminders only.

## Progress and payout

- Allow manual absolute values, signed increments or decrements, checklist items, tier updates, explicit achievement, edits and undo. A targeted Mac screenshot import proposes a value, unit, scope and cutoff; confirm before applying. A conflicting screenshot cannot silently move to another target.
- Never infer progress from ordinary spend or refund alerts. A direct personal official progress notice can update only when identity, period, target, units, meaning and applicable time are clear. A statement of remaining quantity can be converted only for an unambiguous known goal. Do not infer an exact final amount from achievement, a claim link or payout alone.
- Maintain a timeline with source, applicable time, recorded time, value, reason and supersession. Use the latest applicable confirmed total and only independent changes not already represented by it. An official total through the 12th cannot overwrite a manually confirmed total through the 14th. A newer official total may calibrate an older progress record if compatible with explicit personal corrections. Unknown cutoff or two incomparable totals require resolution, not addition or last-arrival wins.
- Distinguish a claimable reward from a claimed or delivered one. One award can generate several independently usable items. A confirmed cash credit is a historical outcome, not a fictitious voucher. A points award and a subsequent balance snapshot cannot increase the balance twice. A pending claim can appear in both Tracking and Benefits with one underlying right and one pending action.
- Preserve actual results, including partial and nonmonetary awards. An activity may finish earning yet await adjudication or payout. A missing delivery notice is not proof of nonpayment. Permit manual confirmation or closure, including a confirmed failure to qualify. Do not prompt incremental spending.

## Benefits inventory

The wallet remains useful without monitoring. Sources include direct grants, fulfilled campaigns, card or membership terms, user entry and imported materials. A public rule establishes a potential entitlement, not an actual unused balance. Show the applicable holder, usage conditions, entry, evidence and last confirmation. Distinguish institution-confirmed, user-recorded, derived and unknown values.

| Family | Required operations and lifecycle |
|---|---|
| Vouchers, codes, nights and passes | Record a personal right, validity and redemption per instance. Group identical items for display without losing counts, codes, distinct expiries or independent undo. Show actual credentials before explanatory material when usable. |
| Service counts and allowances | Show entitlement, confirmed usage, remaining amount or unknown, reset date and carryover. Record one or several uses, calibrate a total and undo. Do not implement bookings, reserved holds, cancellations or returns. |
| Points and miles | Distinguish spendable and qualifying units, balances, expiry batches and last official update. Preserve airline refresh. Support fixed-date, per-batch, activity-extended, status-dependent, nonexpiring and unknown validity. Do not add unrelated currencies or programs. |
| Membership and status | Show activation, current level, term, renewal, upgrade, downgrade or lapse. Link dependent services; qualification tasks live in Tracking. Recheck dependent rights on change without withdrawing already independent items. |
| Standing privileges | Show eligibility, exceptions, instructions, required materials and official terms. Do not require consumption events for ongoing rights. A separately capped service can draw from a pool. |
| Recurring claim rights | A period produces a claim opportunity if prerequisites are satisfied. Claiming can create a separate benefit with its own validity. A January reset must not expire a still-valid December voucher. |

For two notices of the same face value, neither equal text nor different message IDs establish the number issued. Use issuer issuance evidence or distinct credential identifiers where available. When explicitly issued as a quantity, preserve the known count even without individual codes. If evidence cannot distinguish a replay from a second grant, keep the uncertainty visible, neither collapse nor inflate. A later definitive instruction must reconcile the batch without losing prior redemptions.

## Allowances and usage

The **owner of a limit** is distinct from the **cards or services that can draw on it**. Support independent card entitlements, customer-wide bank allowances, shared subsets or product families, primary/additional cards, membership or payment accounts, and services with different consumption units. Aggregate only where stackability is known. Do not assume all cards at one institution share or independently multiply benefits.

For example, three cards sharing six visits show six total, not eighteen. Two uses plus one half-point service leave 3.5 points in a six-point pool. Four new annual uses plus a maximum carryover of one from two unused visits yield four regular and one separately expiring use. Honor reset, rollover and qualification rules; do not reset automatically when next-period eligibility is unknown. Rejected or unverified usage must not silently consume allowance.

A matching personal official usage notice can corroborate manual use, not debit it twice. Preserve independent uses. **Q4 — conflicting offline usage:** allow the user to record what happened even when availability is unknown. When one visit remained and two devices report a use, distinguish a proven duplicate from independent uses. If ambiguous, retain both records, label balance pending verification, and offer same use, distinct uses or balance correction. Do not clamp a disputed balance to a supposedly certain zero, claim availability, or discard the second action. Reconcile against the correct period even after reset.
