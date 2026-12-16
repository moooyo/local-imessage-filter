# Notifications and pending actions

Part of the [Rewards Filter PRD](../PRD.md) · [Participation](Participation.md) · [Acceptance](Acceptance.md)

## What deserves attention

Separate the action a person can take, its reminder schedule, local delivery attempts on Mac, and the recorded outcome. A notification is not proof of action or even of delivery. The pending-action summary reads directly from underlying business records — never from the OS notification schedule — so muting an entitlement, disabling reminders or denying notification permission never hides a real pending action. A promotion can have several reminder times but only one outstanding action for the same occurrence and scope.

Before scheduling, verify that the opportunity is still valid and the action is outstanding. Apply personal overrides, quiet hours and deduplication before scheduling locally on Mac. Recheck validity when the app can act on a change.

**C1 and Q1.** Notifications are **scheduled-only** under the v1 model: the three normal scheduled triggers (automatic wallet expiry, opt-in tracked campaign signup/deadline, and opt-in timed drop) plus bounded overdue payout checks when an official latest deadline exists. Do **not** fire instant alerts for achievement, claim opening, payout arrival, reposts, routine progress, historical backfill, or unlinked/dismissed marketing. Merge normal and important reminder tiers: ordinary tracked activities offer only **Off / On** (default **Off** when added to Tracking; opting in later never alters enrollment status), and **only timed drops** add **Must-grab (`必抢`)**. Under **Q1**, a confirmed personal claim right or delivered expiring owned benefit is still recorded even for dismissed or ignored campaigns and receives its own automatic wallet expiry reminders unless independently muted, without resuming a stopped campaign.

**C2 *(Simplified for personal v1)*.** Offline pre-computed morning (08:00) and evening (21:00) digest notifications are omitted in v1; the pending-action summary serves as the live view whenever the user opens it.

## Enrollment and timed releases

**C3 (Opt in after tracking).** Adding a campaign to Tracking defaults to **reminders off**. Campaign signup and deadline reminders are scheduled **only after the user opts in** afterward, with editable times pre-filled from supported rules (`Extract(Planning)`). When an exact cutoff time is stated, default reminders schedule at **1 day and 1 hour before** (user-editable; past lead times skipped). For **date-only deadlines** without a stated cutoff hour, evaluate against the activity's local calendar date and schedule at a designated daytime reminder time — never fabricate a cutoff hour or a one-hour lead. When an activity has no rule-based schedule yet, tracking still saves immediately and allows an optional **personal reminder time** stored separately from official terms, validated as a future instant in the activity's governing time zone (keeping saved value and enabled state distinct, clearing unexecuted personal plans when tracking stops, and deduplicating cleanly if a rule-based schedule arrives later). Evaluate enrollment windows, timed-drop openings and notifiable instants independently so skipping a future drop never closes a still-open current enrollment window. No automatic enrollment notifications for untracked offers. Cancel remaining prompts after signup, completion or skip for that specific period and occurrence.

**C4 (Opt-in Timed Drops).** When timed-drop alerts are enabled on a tracked activity, schedule a focused alert **10 minutes before opening** (`DropSchedule` in its governing timezone). Do not emit duplicate alerts for the same occurrence, and skip consumed or cap-exhausted opportunities. **Only timed drops** offer `reminder_level == must_grab` (`必抢`), which uses time-sensitive delivery on Mac and may run on schedule during quiet hours (subject to macOS authorization and Focus).

## Expiry and awards

**C5 (Automatic Wallet Expiry).** Automatically schedule reminders at **7 days and 1 day before** for explicitly dated expiring owned benefits (`entitlements.expires_at`), explicitly dated `claim_unlocked` deadlines (independent of overdue payout checks), and verified airline validity events (redeemable mile expiry batches, reliable qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs when provided by official refresh data), skipping leads already in the past and respecting independent mute (**Q1**). Apply the date-only daytime rule when only a calendar date is given without a cutoff hour.
- **Airline qualifying vs. redeemable consolidation:** Keep redeemable miles, qualifying miles and qualifying segments independent. When reliable qualifying miles and qualifying segments for the **same airline account** fall on the **same local calendar date** (whether rolling roll-offs or a unified evaluation cutoff), merge them into **one** 7-day / 1-day reminder plan. Schedule **redeemable mile expiry separately**, even on the same date.
- **No guessing or false alarms:** Missing validity dates, stale snapshots from an expired airline login and manually calibrated balances must never invent expiry/cutoff dates or schedule reminders. Do not conflate a qualification evaluation cutoff with membership tier expiration or assume automatic zeroing.
- Ordinary counted-service pools use optional manual expiry without automatic annual reset or carryover math. Never send one alert per card for one shared pool. Suppress exhausted, redeemed or already-claimed items, and do not expose mute controls on benefits with no schedulable deadline.

**C6 (Scheduled-Only Awards and Bounded Overdue Checks).** Update underlying records without instant alerts, and distinguish the following stages:

| Evidence | Outcome |
|---|---|
| Official personal achievement | Update the participation record in place; **no instant alert**. Do not repeat or overwrite a manual confirmation of the same outcome. |
| Ordinary wait for adjudication or payout | Keep visible in Tracking without interruptions and without counting as a pending action. |
| Claim opens (`claim_unlocked`) | Update the claim right in place; **no instant alert**. When an explicit claim deadline exists, schedule independent automatic wallet expiry reminders (**C5**: 7 days and 1 day before). |
| Official receipt or direct cashback | Update records in place (aggregating the same issuance batch, linking delivered vouchers to close any fulfilled claim right, or recording a cash credit as a historical outcome); **no instant alert**. Delivered expiring vouchers inherit **C5** wallet expiry reminders. |
| Only community members report receipt | Append to community evidence as context only; never mark the user paid or overdue, and never notify. |
| Payout unconfirmed after an official latest deadline | Schedule **at most two bounded re-checks**: next day (**D+1**) and seven days after the first check (**D+8**). Cancel immediately upon confirmation, not-earned outcome or explicit closure. Keep pending without indefinite alerts. |
| No official latest deadline (or estimate only) | An estimate is **not** a deadline. Never schedule overdue payout checks and never describe the institution as late; leave manual review or closure to the user. |

Allow confirmation, rescheduling, a not-earned outcome and explicit closure. Recheck outstanding tiers independently. If a later record resolves the question before a scheduled D+1 or D+8 check fires, cancel the check immediately.

## Delivery and quiet hours

**C7.** Configurable quiet hours default to 23:00 through 08:00, ending at 08:00. Evaluate the action window in its governing zone and quiet hours in the person's reminder zone. Show the original zone where conversion could change a decision.

- Defer ordinary enrollment or deadline reminders during quiet hours until 08:00 **only if still actionable**; never send an expired action the next morning.
- For **ordinary enabled timed drops** falling during quiet hours that cannot be deferred in time, **notify once before quiet hours when known in advance**; **skip silently if that pre-quiet-hours moment has already passed**. An opportunity first discovered after quiet hours began cannot be pre-announced retroactively.
- **Must-grab (`必抢`)** timed-drop alerts may run on schedule during quiet hours (supporting per-occurrence exceptions), subject to macOS authorization and Focus.

**C8 and Q2 *(Retired — 2026-12-17)*.** With the iOS companion app and CloudKit sync removed, `primary_reminder_device` routing (**C8**) and dual-device `must_grab` redundancy (**Q2**) are retired. Mac schedules all enabled reminders directly via local `UNUserNotificationCenter`, and completing, skipping, muting or deleting an item reconciles and cancels remaining managed requests immediately from the local SQLite snapshot.

Pending schedules must be reconciled at appropriate time boundaries, app launch/wake, permission changes, and relevant edits or confirmations. Ensure no unbounded recurring delivery survives activity end. If OS capacity is ever constrained, prioritize upcoming actionable reminders and replenish on reconciliation. Mac cannot guarantee background delivery of an opportunity first discovered while sleeping.

## Interaction and pending items

**Unbound personal reminders (3A).** A reminder with no identified occurrence is a memo. It may be edited or disabled, but is not evidence of participation and cannot consume a quota or mark a business action complete. Confirm enrollment on an actual occurrence in the campaign. A reminder linked to a specific occurrence can still be acted on after its fire time until the real deadline.

**C9 *(Simplified for personal v1)*.** Tapping a notification opens the target record directly in the Mac app (navigating to the specific period or occurrence where applicable, with no lock-screen progress-entry forms or App Group dependencies). Dismissing a notification never marks an offer used, and navigation never proves external success.

**C10 *(Pending-action summary, no notification-history table)*.** Pending actions are surfaced via a temporary Mac popover (plus Mac menu bar companion) — dismissing returns to the user's original position rather than replacing the primary spaces.
- **7-day window and badge count:** Include tracked enrollment deadlines and timed openings plus explicitly dated wallet expiries, claim deadlines, reliable airline qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs within **7 days in advance**, together with unresolved receipt confirmations (`receipt_facts`). The entry badge counts **every distinct actionable item** in that set (not only today's or unread items).
- **Airline consolidation, exclusions and deduplication:** For the **same airline account** on the **same local calendar date**, merge qualifying miles and qualifying segments (rolling roll-offs or unified evaluation cutoff) into **one** pending item and **one** badge count, while counting redeemable mile expiry **separately**. Exclude missing airline validity data, expired-login stale snapshots and manually calibrated balances from guessing or creating false pending items; never generate new enrollment pending items for offers explicitly marked ineligible (`不适用`), and prompt verification for uncertain (`待定`) offers without altering owned entitlements. Progress snapshots, ordinary waiting for payout, new offers and operational errors do **not** count as pending actions. Disabling a reminder or muting an entitlement does **not** remove the underlying item from the pending summary or its count. Deduplicate by action and occurrence across sections, shared cards and reminder times. This 7-day display window does not change notification timing.
- Completing an item removes it immediately; no separate persistent notification-history table is maintained in v1. Keep operational diagnostics in Mac's operations center and show collapsible inline notices only where affected.
