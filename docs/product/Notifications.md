# Notifications and pending actions

Part of the [Rewards Filter PRD](../PRD.md) · [Participation](Participation.md) · [Acceptance](Acceptance.md)

## What deserves attention

Separate the action a person can take, its reminder schedule, delivery attempts on each device, and the recorded outcome. A notification is not proof of action or even of delivery. Today and the pending-action center read the same underlying tasks. A promotion can have several reminders but only one outstanding task for the same occurrence and scope.

Before scheduling, verify that the opportunity is still valid and the action is outstanding. Apply personal overrides, quiet hours and grouping before choosing a delivery device. Recheck validity when the app can act on a change.

**C1 and Q1.** Important, time-sensitive actions merit immediate alerts. Ordinary discoveries within the person's interests belong in a digest. Repeated forwards, routine progress and background analysis do not each produce a notification. Suppress promotional notices and digests for unfollowed or ignored marketing. A confirmed personal award, right to claim or expiring owned benefit is still recorded and eligible for its own reminders unless independently muted. This does not resume a stopped campaign.

**C2.** Allow independent switches and delivery times for both summaries. Do not send an empty digest. Opening a digest leads to the relevant view of Today. Backfill is not new publication. A missed schedule must not cause a backlog of obsolete digests.

| Digest | Default local time | Content |
|---|---|---|
| Morning | 08:00 | Today's required actions, openings, timed drops, deadlines and expiring items |
| Evening | 21:00 | New followed discoveries, material changes, useful community updates, still-actionable items and tomorrow's schedule |

## Enrollment and timed releases

**C3 (Opt-in on Track).** Campaign enrollment reminders are scheduled **only after the user opts in** ("Track / Set Reminder" on an offer, with AI pre-filling suggested window times for confirmation). Once confirmed, schedule an opening reminder and the following close-relative reminders using the enrollment window, not the earning period. Express the requirement to enroll manually and whether accrual begins only afterward. No automatic enrollment notifications for untracked or merely followed offers.

| Window length | Lead time before close |
|---|---|
| Under 2 hours | 15 minutes |
| 2 hours to under 24 hours | 1 hour |
| 1 through 7 days | 6 hours |
| Over 7 through 30 days | 24 hours |
| Over 30 days | 7 days and 24 hours |

Do not place closing reminders before opening. Coalesce overlapping or near-identical alerts for one opportunity. If discovered late, surface any remaining action promptly rather than replaying missed reminders. Cancel remaining reminders for that scope after success or a skip. Recalculate after changed eligibility, rules or cancellation. Digest appearances are separate.

**C4.** For limited releases, time the alert relative to opening. A single occurrence can override the recurring preference. Do not send both a generic opening alert and a timed-release alert for the same action at the same instant. If enrollment and a drop are separate actions they can each have a plan.

| Level | Standalone alert times |
|---|---|
| Off | Keep visible in the plan without an independent alert |
| Ordinary (default) | 5 minutes before |
| Priority | 10 minutes and 1 minute before |
| Must-grab | 10 minutes before, 1 minute before and at opening |

Offer the relevant entry or instructions rather than executing anything. Multiple simultaneous openings may share an alert if every action remains reachable. Skip consumed or exhausted opportunities. An uncertain shared limit must not appear as assured availability.

## Expiry and awards

**C5.** Use type defaults with per-item overrides, including digest-only. Group ordinary reminders and allow important benefits to alert independently. Short validity can reduce the schedule; do not send a reminder for a time before the benefit exists. Calculate by the appropriate deadline, not by the parent campaign's expiry.

| Benefit or event | Default lead times in days |
|---|---|
| Ordinary voucher, code or periodic claim | 3, 1 |
| Hotel night | 60, 30, 7 |
| Airline miles, airline or hotel status | 90, 30, 7 |
| Bank points, counted services, annual allowance reset | 30, 7 |
| Video or lifestyle membership | 7, 1 |

Only alert on explicitly dated expiring items and airline API expiry batches (ordinary counted-service pools use optional manual expiry without automatic annual reset or carryover math). Never send one alert per card for one shared pool. Suppress exhausted, redeemed, or already claimed opportunities. A newly issued voucher may still have a separate use deadline. Invite verification of an unknown balance without stating a loss amount.

**C6.** Distinguish the following stages:

| Evidence | Outcome |
|---|---|
| Official personal achievement | Notify once. Do not repeat a manual confirmation of the same outcome. |
| Ordinary wait for adjudication or payout | Keep visible without recurring interruptions. |
| Claim opens | Notify promptly. Schedule meaningful deadline reminders against the claim window, adapting to short windows. |
| Official receipt or direct cashback | Notify once, aggregate the same issuance batch, link delivered benefits or record the credit. |
| Only community members report receipt | Digest as context, never mark this person paid or overdue solely from the report. |
| Receipt unconfirmed after an official deadline | Check the next day and once more seven days after that first check. Keep pending without indefinite alerts. |
| No definite deadline | Offer a configurable check-in. Never describe the institution as late without a deadline. |

Allow confirmation, rescheduling, a not-earned outcome and explicit closure. Recheck outstanding tiers independently. If a later record resolves the question before an alert, cancel it.

## Delivery and quiet hours

**C7.** Configurable quiet hours default to 23:00 through 08:00, ending at 08:00. Evaluate the action window in its governing zone and quiet hours in the person's reminder zone. Show the original zone where conversion could change a decision.

- Defer ordinary news and payouts to a digest; defer ordinary enrollment until morning only if still actionable. For known overnight deadlines and ordinary drops, warn before quiet hours when useful.
- Priority activities follow user preferences. Must-grab alerts may run on schedule; support per-occurrence exceptions. Respect OS authorization and Focus. An opportunity first seen after quiet hours began cannot be pre-announced retroactively. Never send an expired action the next morning.

**C8 and Q2.** Mac creates plans; iPhone schedules received reminders locally without a live Mac. Because pure CloudKit Private DB has no real-time online heartbeat, routing uses a **static primary reminder device setting** (`auto` = iPhone when paired / Mac when sync is Off, or explicit `iPhone` / `Mac` / `Both`) for normal and priority reminders to avoid duplicate pings. A synchronized completion cancels remaining applicable requests on both devices. **Only explicitly marked must-grab items default to redundant offline delivery on both devices (Q2).** Quiet hours still apply. Two deliveries never imply two tasks or two uses.

Pending schedules must be reconciled at appropriate time boundaries, resume, synchronization, permission changes, and relevant edits or confirmations. Ensure no unbounded recurring delivery survives activity end. If OS capacity is constrained, prioritize upcoming actionable reminders, expose unplanned gaps and replenish as permitted. Neither backend guarantees immediate background delivery of an opportunity just discovered on a sleeping device. Do not promise exact delivery or cancellation across a disconnected pair.

## Interaction and history

**C9.** Offer the richest supported native actions: open entry, confirmed signup, skip occurrence or period, claim, receipt, redemption, snooze and dismiss. Where supported, accept progress, remaining quantity, received amount, notes or a natural-language correction request. For ambiguous, destructive or unsupported input, open a focused confirmation page for that exact object. AI corrections require Mac analysis and user review. No new App Group is assumed.

Snooze options must remain inside the action window. Validate the intended identity, period, allowance and current state again on execution. A stale notification may show its historical context but cannot apply to a new period. Deduplicate repeated actions, support undo, and synchronize the resulting personal action. Dismissing a notification does not mark an offer used. Navigation never proves external success.

**C10.** A secondary notification center provides pending actions, searchable business notification history and separate system messages. The badge counts distinct unresolved actions, not unread promotions. The same task must disappear from pending views when completed in Today or on another device after sync. Preserve notification history separately from business change history and actual delivery evidence. Keep system diagnostics on Mac and expose only relevant freshness, sync and availability issues on iPhone.
