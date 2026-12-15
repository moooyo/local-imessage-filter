# Notifications and pending actions

Part of the [Rewards Filter PRD](../PRD.md) · [Participation](Participation.md) · [Acceptance](Acceptance.md)

## What deserves attention

Separate the action a person can take, its reminder schedule, delivery attempts on each device, and the recorded outcome. A notification is not proof of action or even of delivery. Today and the pending-action center read the same underlying tasks. A promotion can have several reminders but only one outstanding task for the same occurrence and scope.

Before scheduling, verify that the opportunity is still valid and the action is outstanding. Apply personal overrides, quiet hours and grouping before choosing a delivery device. Recheck validity when the app can act on a change.

**C1 and Q1.** Important, time-sensitive actions merit immediate alerts under the **pragmatic 3-trigger v1 model** (wallet expiry, tracked campaign signup/deadline, timed drop). Repeated forwards, routine progress, historical backfill and unfollowed marketing do not produce interruptions. A confirmed personal award, right to claim or expiring owned benefit is still recorded and eligible for its own wallet expiry reminders unless independently muted. This does not resume a stopped campaign.

**C2 *(Simplified for personal v1)*.** Offline pre-computed morning (08:00) and evening (21:00) digest notifications are omitted in v1; Today serves as the live summary view whenever the user opens the app.

## Enrollment and timed releases

**C3 (Opt-in on Track).** Campaign signup and deadline reminders are scheduled **only after the user opts in** ("Track / Set Reminder" on an offer, with AI pre-filling suggested window times for confirmation). Once confirmed, default reminders schedule at **1 day and 1 hour before** (user-editable; past lead times skipped). No automatic enrollment notifications for untracked or merely followed offers. Cancel remaining prompts after signup, completion or skip.

**C4 (Opt-in Timed Drops).** When timed-drop alerts are enabled on Track, schedule a focused alert **10 minutes before opening** (`DropSchedule` in its governing timezone). Do not emit duplicate alerts for the same occurrence, and skip consumed or exhausted opportunities. Setting `reminder_level == must_grab` enables redundant offline delivery on both Mac and iPhone (**Q2**).

## Expiry and awards

**C5 (Automatic Wallet Expiry).** Automatically schedule reminders at **7 days and 1 day before** for explicitly dated expiring owned benefits (`entitlements.expires_at`), `claim_unlocked` deadlines, and airline API expiry batches (`buckets_json`), skipping leads already in the past and respecting independent mute (**Q1**). Ordinary counted-service pools use optional manual expiry without automatic annual reset or carryover math. Never send one alert per card for one shared pool. Suppress exhausted, redeemed or already-claimed items.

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

## Interaction and pending items

**C9 *(Simplified for personal v1)*.** Tapping a notification opens the target record directly in the main app (no lock-screen progress-entry forms or App Group dependencies). Dismissing a notification never marks an offer used, and navigation never proves external success.

**C10 *(Simplified for personal v1)*.** Today is the single view of active pending items (plus Mac Today's "Needs Confirmation" block for ambiguous receipts). Completing an item removes it across devices after sync; no separate persistent notification-history table is maintained in v1. Keep system diagnostics on Mac and expose only relevant freshness, sync and availability status on iPhone.
