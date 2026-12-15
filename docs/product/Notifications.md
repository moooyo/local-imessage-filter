# Notifications and pending actions

Part of the [Rewards Filter PRD](../PRD.md) · [Participation](Participation.md) · [Acceptance](Acceptance.md)

## What deserves attention

Separate the action a person can take, its reminder schedule, delivery attempts on each device, and the recorded outcome. A notification is not proof of action or even of delivery. The pending-action summary reads directly from underlying business records — never from the OS notification schedule — so muting an entitlement, disabling reminders, changing the primary reminder device, denying notification permission or hitting the iOS 60-request cap never hides a real pending action. A promotion can have several reminder times but only one outstanding action for the same occurrence and scope.

Before scheduling, verify that the opportunity is still valid and the action is outstanding. Apply personal overrides, quiet hours and deduplication before choosing a delivery device. Recheck validity when the app can act on a change.

**C1 and Q1.** Notifications are **scheduled-only** under the v1 model: the three normal scheduled triggers (automatic wallet expiry, opt-in tracked campaign signup/deadline, and opt-in timed drop) plus bounded overdue payout checks when an official latest deadline exists. Do **not** fire instant alerts for achievement, claim opening, payout arrival, reposts, routine progress, historical backfill, or unlinked/dismissed marketing. Merge normal and important reminder tiers: ordinary tracked activities offer only **Off / On** (default **Off** when added to Tracking; opting in later never alters enrollment status), and **only timed drops** add **Must-grab (`必抢`)**. Under **Q1**, a confirmed personal claim right or delivered expiring owned benefit is still recorded even for dismissed or ignored campaigns and receives its own automatic wallet expiry reminders unless independently muted, without resuming a stopped campaign.

**C2 *(Simplified for personal v1)*.** Offline pre-computed morning (08:00) and evening (21:00) digest notifications are omitted in v1; the pending-action summary serves as the live view whenever the user opens it.

## Enrollment and timed releases

**C3 (Opt in after tracking).** Adding a campaign to Tracking defaults to **reminders off**. Campaign signup and deadline reminders are scheduled **only after the user opts in** afterward, with editable times pre-filled from supported rules (`Extract(Planning)`). When an exact cutoff time is stated, default reminders schedule at **1 day and 1 hour before** (user-editable; past lead times skipped). For **date-only deadlines** without a stated cutoff hour, evaluate against the activity's local calendar date and schedule at a designated daytime reminder time — never fabricate a cutoff hour or a one-hour lead. When iPhone tracks an activity offline before a Mac schedule exists, save tracking immediately and allow an optional **personal reminder time** stored separately from official terms, deduplicating cleanly when the Mac plan arrives. No automatic enrollment notifications for untracked offers. Cancel remaining prompts after signup, completion or skip for that specific period and occurrence.

**C4 (Opt-in Timed Drops).** When timed-drop alerts are enabled on a tracked activity, schedule a focused alert **10 minutes before opening** (`DropSchedule` in its governing timezone). Do not emit duplicate alerts for the same occurrence, and skip consumed or cap-exhausted opportunities. **Only timed drops** offer `reminder_level == must_grab` (`必抢`), which enables redundant offline delivery on both Mac and iPhone (**Q2**).

## Expiry and awards

**C5 (Automatic Wallet Expiry).** Automatically schedule reminders at **7 days and 1 day before** for explicitly dated expiring owned benefits (`entitlements.expires_at`), explicitly dated `claim_unlocked` deadlines (independent of overdue payout checks), and airline API expiry batches (`buckets_json`), skipping leads already in the past and respecting independent mute (**Q1**). Apply the date-only daytime rule when only a calendar date is given without a cutoff hour. Ordinary counted-service pools use optional manual expiry without automatic annual reset or carryover math. Never send one alert per card for one shared pool. Suppress exhausted, redeemed or already-claimed items.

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
- **Must-grab (`必抢`)** timed-drop alerts may run on schedule during quiet hours (supporting per-occurrence exceptions), subject to OS authorization and Focus.

**C8 and Q2.** Mac creates rule-based plans; iPhone schedules received reminders — as well as any offline iPhone personal reminder times — locally without a live Mac. Because pure CloudKit Private DB has no real-time online heartbeat, routing uses a **static primary reminder device setting** (`auto` = iPhone when paired / Mac when sync is Off, or explicit `iPhone` / `Mac` / `Both`) for all ordinary enabled reminders (wallet expiry, tracked deadlines, ordinary timed drops and bounded overdue payout checks) to avoid duplicate pings. A synchronized completion cancels remaining applicable requests on both devices. **Only timed drops explicitly marked must-grab (`必抢`) default to redundant offline delivery on both devices (Q2).** Quiet hours rules above still apply. Two deliveries never imply two tasks or two uses.

Pending schedules must be reconciled at appropriate time boundaries, resume, synchronization, permission changes, and relevant edits or confirmations. Ensure no unbounded recurring delivery survives activity end. If OS capacity is constrained (including the iOS 60-request limit), prioritize upcoming actionable reminders, expose unplanned gaps and replenish on foreground reconciliation. Neither device guarantees immediate background delivery of an opportunity just discovered on a sleeping device. Do not promise exact delivery or cancellation across a disconnected pair.

## Interaction and pending items

**C9 *(Simplified for personal v1)*.** Tapping a notification opens the target record directly in the main app (navigating to the specific period or occurrence where applicable, with no lock-screen progress-entry forms or App Group dependencies). Dismissing a notification never marks an offer used, and navigation never proves external success.

**C10 *(Pending-action summary, no notification-history table)*.** Pending actions are surfaced via a temporary Mac popover (plus Mac menu bar companion) and an expandable iPhone bottom sheet — dismissing returns to the user's original position rather than replacing the primary spaces.
- **7-day window and badge count:** Include tracked enrollment deadlines and timed openings plus explicitly dated wallet expiries and claim deadlines within **7 days in advance**, together with unresolved receipt confirmations (`sources.pending_facts_json`) on **Mac only**. The entry badge counts **every distinct actionable item** in that set (not only today's or unread items).
- **Exclusions and deduplication:** Progress snapshots, ordinary waiting for payout, new offers and operational errors do **not** count as pending actions. Disabling a reminder or muting an entitlement does **not** remove the underlying item from the pending summary or its count. Deduplicate by action and occurrence across sections, shared cards, devices and reminder times. This 7-day display window does not change notification timing.
- Completing an item removes it locally immediately and across devices after sync; no separate persistent notification-history table is maintained in v1. Keep system diagnostics on Mac and expose only relevant freshness, sync status and actionable errors on iPhone.
