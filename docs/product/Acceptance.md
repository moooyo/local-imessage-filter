# Acceptance and capability validation

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md)

These are required outcomes, **not results of a test run**. Use isolated libraries, controllable clocks and synthetic sources by default. Exercise negative and interrupted paths as well as successful ones. A passing model response, mock transport or screenshot alone cannot establish a durable, cross-device outcome. Record unsupported cases as unverified or blocked, not passed.

## Release journey

Run the following as one continuous episode. Start with an initialized profile, a matching card and region, an interested user and an empty library. Reveal observations in order; later evidence must not be available in earlier steps. Inspect the library, visible tasks, evidence links and scheduled effects at each checkpoint.

| Step | Observation or action | Required result |
|---|---|---|
| 1 | A participant in a selected group describes a benefit. Someone else posts an unrelated message. The first sender posts a poster with two unexplained codes. | Keep the shares separate. No unsupported primary code, personal grant or invented deadline. |
| 2 | The original sender identifies the signup code within the same window. A forwarded official article later supplies monthly manual enrollment and a CNY 3,000 goal for June through December. | One activity, distinct community and official evidence, correct signup entry, seven possible periods, no tasks for closed windows. |
| 3 | Open the December entry on iPhone. Confirm enrollment offline, then receive an official personal receipt on Mac. | Navigation alone changes no status. The local action persists. On reconciliation there is one confirmed enrollment, no remaining December signup prompt and no inferred spend. |
| 4 | Record CNY 2,400 through December 14. Receive a total of CNY 1,800 through December 12, an ordinary payment, a refund and a separate achievement notice. | Keep CNY 2,400 as the latest known exact total. Record achievement without fabricating CNY 3,000. Preserve the older observation and distinguish the earning period from payout. |
| 5 | End December without payment confirmation. In January receive one notice explicitly granting two CNY 25 vouchers for December, with distinct codes. | No January renewal. December remains pending until the grant. Exactly two independently usable instances link to one issuance and the correct December tier. |
| 6 | Use one voucher on the offline phone. Receive official confirmation of that same use, replay the grant and restart both apps. | After sync, one is used and one usable, with exact codes and no duplicate debit, payout or expired reminder. |
| 7 | Back up, change transport, restore in isolation and reconcile. | Both devices converge on the same identities, evidence, balances, action history and remaining future reminders. No second live library receives writes. |

Repeat with the two enrollment confirmations reversed, duplicated source delivery, a failed write followed by retry, delayed attachments and an earlier recovery point. The same facts must give the same confirmed result. Also run a Mac-only variant with equivalent manual operations and sync off.

## Scenario catalog

The [register](Decisions.md) links each decision to its governing behavior and a scenario below. A scenario can test several decisions; its title is not the limit of its coverage.

### S01

**Start and resume.** Offer recovery before new setup. Test a recovered library and a new one separately. With no model, create a manual record. Enable Messages and select only one wx-db group and one subscription. Supply more than one page per source, including older, filtered and unknown-sender messages. Cancel one page midway, introduce a live item and restart. Live work takes priority; each permitted source reaches its available end without gaps, double effects or a fixed lookback. Revocation stops pending context retrieval. Denied and missing ranges are not counted as successes. Relaunch after completion without starting another full scan. With only the single selected local 4B model available (no larger fallback or runtime model switching), process a new offer from an unfamiliar issuer from an empty library. Old offers are searchable without a flood of old tasks; a live unclaimed right remains actionable.

### S02

**Determine fit after discovery.** Recognize a regional Bank A Visa offer and an unfamiliar retail offer before profile setup. Both remain searchable. Missing holdings initially mean unknown. Complete setup with Bank B Visa only: Bank A existing-card eligibility fails, but new-customer status is unproven. Add Bank A domestic network only: bank-wide condition passes, Bank A Visa remains unknown. Add the exact card: plan only once region, interest and other conditions hold. Vary invitation, additional-card exclusions and AND/OR branches. Changing interests recalculates attention without extracting again or erasing a personal receipt. A WeChat voucher payout alone imposes no payment-channel constraint.

### S03

**Resolve single-sender evidence.** In one selected group A names an issuer and later provides a threshold and reward. Interleave B's unrelated post. Discover A's offer once, including after a page break or restart. In a fresh run give the amount to B instead: no discovery, even if B quotes A. Repeat with the same sender in different groups. Do not infer an entry from B's unexplained code. A can share two offers; a bare code stays unassigned until A's material establishes both owner and purpose. Deliver a poster late for a known message after the window closes. Test duplicate forwards, an independently attributable correction from another participant and a forwarded official article. Count copies once; a participant's successful redemption is not the user's. Update the guide and FAQ without opening the unfollowed record or notifying about marketing. When wx-db lacks the article, show what is retained, then enrich the same activity on arrival. Test an ordinary public PDF, unchanged refetch, failed link, article redirect and action URL. Fetch only appropriate supporting content. Never execute an external action. An unlaunchable mini-program has a usable image or instructions, not a fabricated link.

### S04

**Resolve personal evidence and ignores.** Send a clear personal enrollment receipt before any description, repeat it, then add the rules. Expect one tracking record enriched in place. Repeat for unfollowed marketing, an explicitly stopped series and a permanent ignore. Start tracking for the previously unknown and unfollowed cases, but not for either explicit stop or permanent ignore. Send an invitation, a forwarded receipt and a receipt with two plausible targets; none confirms either target. A personal claim right from the ignored series still enters Benefits with reminders unless separately muted. Neither the grant nor muting it restarts marketing.

### S05

**Combine calendars and scopes.** Run every [required period example](Participation.md#required-examples). Also test June through December with quarterly enrollment, monthly goals, two award slots per customer, per-card progress and an excluded additional card. Exercise manual, automatic, conditional and unnecessary enrollment. While a past month awaits payment the current month can still progress. Crossing a quarter changes only affected dimensions. Once the shared cap is confirmed exhausted, suppress further qualifying opportunities, not existing claims. Check the last day, an explicit extension, a local date different from the business date and an unknown anniversary. No January continuation without supporting evidence.

### S06

**Account for progress, awards and balances.** Start with the [release journey](#release-journey) totals before the achievement notice. Deliver one independent CNY 100 adjustment after the cutoff twice with the same action identity: the result is CNY 2,500, not CNY 2,600. A new confirmed total covering that change replaces it rather than adding it again. Check incomparable cutoffs, a remaining-value notice, an unrelated payment containing a separate offer, multiple tiers and a delayed payout. Keep claims separate from receipt. A cash credit produces no coupon. A miles award already included in a refreshed balance does not count twice. Expiring batches and qualifying miles remain distinct. A change in status affects dependent privileges but does not destroy an independent voucher. A recurring claim reset preserves an issued item still within its use window.

### S07

**Reconcile usage.** Three cards share six points. Two one-point uses and a half-point service leave 3.5, not three independent balances. Confirm one use via an official notice: no second debit. Test an independent card allowance and four new visits plus one expiring rollover. With one visit left, log a use on each device offline. Retain both reports. Proven same use counts once, proven distinct uses both count, and ambiguity displays pending verification without promising availability or asserting zero. Allow additional actual-use recording and explicit reconciliation. Exercise all three resolution choices and undo after a reset. No misleading expiry quantity or duplicate notices per card.

### S08

**Preserve source material.** Attach a long, fine-print poster with two regions to two activities. Compare the retained original with the supplied image at original dimensions and inspect the correct region. Check business SMS text, manual text, wx-db references and excerpts, a dated web passage and a preview-only upstream file. Download active codes, tracked terms and favorites on iPhone. Open historical material on demand, then evict its cache. Remove one activity and restore to an empty Mac from backup. The surviving reference still opens the original; a thumbnail never passes as an original. Without remote availability the phone shows the gap and keeps structured records.

### S09

**Trash and restore.** Archive, expire, ignore and stop separate records; none enters trash. Delete two records, restore one and batch-restore others before day 30. Verify synced restoration and only applicable future reminders. Exercise early purge with confirmation and expiry at 30 days with sync off. Replay from an old device and an old backup. Known permanent deletions stay excluded by default, missing later deletion history triggers disclosure, and an explicit recovery is distinguishable from replay. Preserve independent grants, new offline actions and genuinely new periods. Prior independent backups remain unchanged.

### S10

**Explain operations and retention.** Close the Mac window during backfill, pause and resume from the menu bar, inject an unavailable upstream, a model error and a failed save, then sleep, wake, quit and reopen. Show separate read, analysis and transfer times, failed work, retry controls and catch-up. Verify optional background login. iPhone shows freshness and relevant issues only. Advance past 30 days: ordinary detailed traces and uncollected SMS bodies expire; scan reasons, unresolved work and evaluation cases remain. Developer mode alone does not extend retention. Explicit scoped recording retains only the intended traces and identifies missing provider metrics.

### S11

**Choose the right interruption.** Run morning and evening schedules at 08:00 and 21:00, disable and reschedule them independently, then replay old material. No empty digest, duplicate forward or unfollowed promotion. Important actions remain timely. For enrollment windows of 90 minutes, 2 hours, 24 hours, 7 days, 30 days and 31 days expect opening plus leads of 15 minutes, 1 hour, 6 hours, 6 hours, 24 hours and both 7 days and 24 hours respectively. Test a window shorter than the lead, late discovery, overlap, signup and period skip. Exercise all four [drop levels](Notifications.md#enrollment-and-timed-releases), a one-off override and an exhausted monthly limit.

### S12

**Expire only what lapses.** Check every [type default](Notifications.md#expiry-and-awards), custom and digest-only overrides, short validity, exhausted balances and partial carryover. Three remaining with one rolling over means two lapse. Send achievement, claim opening, claim confirmation, a community payout report and personal delivery separately. Only personal delivery settles the payout. For a promised date of July 10 with no confirmation, check July 11 and July 18 only. Resolve before the second check to cancel it. With no promised date offer an optional check-in, not an accusation of delay.

### S13

**Route without duplicating work.** Test before, during and at the end of 23:00–08:00 in a different zone from the campaign. Pre-warn useful overnight actions, defer ordinary news and never replay expired tasks. Change the active device, deny notification permission, enable Focus and disconnect mid-plan. Only must-grab defaults to redundant scheduling when delivery is uncertain. Test a known local phone reminder while Mac sleeps. From a notification, try opening, snoozing beyond close, dismissing, recording progress, correcting text, skipping offline and tapping twice. Use the focused fallback where necessary. A stale action cannot mutate a later period. After reconciliation and undo, verify distinct pending counts, searchable history and separate system messages.

### S14

**Correct without losing later actions.** Group similar offers, merge a confirmed subset, then split it manually. Each personal action has one owner or remains explicitly unresolved. Correct a deadline directly and preview a text correction with a different scope. Apply personal terms and a fixed note. Introduce new public terms for a future period. Exercise all seven memory scopes, change model, disable a memory and remove another. Only relevant constraints apply. Missing evidence or a model's suggested remerge cannot undo the split. Escalate an actionable ambiguity near its deadline; later reliable evidence resolves it without making every incomplete field a task.

### S15

**Shadow, apply and undo.** Run isolated reanalysis with a harmless addition, changed deadline, missing previous field and proposed merge. Verify zero production writes, sync effects and alerts during comparison. Redeem an item on iPhone after preview. Reconcile before applying affected changes; retain the use, earlier supported field and protected split. Inspect both histories by source, batch, time, object and device. Undo a field, one operation and a batch separately. Later independent changes survive and obsolete notices do not reappear.

### S16

**Pair and work offline.** Run Mac alone with sync off, then exercise each backend separately. Discover and confirm the intended CloudKit library. Test temporary WebDAV pairing, expiry and manual fallback. Refuse a second active phone without explicit replacement. On an offline phone, create each lightweight record type with a note, link or photo, update progress and reopen the app. Records are durable; no AI import is queued. Reconnect with a simultaneous Mac change. Verify semantic merge, urgent entry transfer ahead of bulk assets, periodic repair of a missed change and stable device-specific layout. Replay in the opposite order.

### S17

**Pause, move and replace.** Pause with outstanding phone work. Known local plans and edits remain available. Resume, begin migration and interrupt the new service. The old library remains authoritative until the recovery point, pending changes and complete target are verified. Resume transfer, cut over, reconnect and try a stale upload. Never write to both production backends or automatically erase the old one. Test an empty remote response, account change, unpair with unsent work, read-only retention, explicit cleanup, lost phone and replacement Mac. No remote outage causes local deletion, no assumed remote wipe and no automatic takeover.

### S18

**Restore a consistent library.** Rotate beyond seven daily, four weekly and twelve monthly backups. Restore retained points and a manual full copy with shared originals. Disconnect the external destination: local recovery continues and pending external work retries later. Inspect default exclusions and optional evaluation data. Restore each layer independently and together. Test a missing reference, a failed pre-change backup and a mid-restore interruption. Preview selective merge and full replacement with newer phone actions and permanent deletions. Do not resume sync until verified and reconciled. Confirm existing JSON and Markdown exports still work without using export as a backup.

### S19

**Navigate both devices.** On first use verify the Mac sidebar and iPhone default tab and order. Resize and reopen Mac workspaces, compare detail windows and use the inspector, Settings and calendar. Pin, reorder, hide, unpin and delete a target. Check all densities in both Discovery modes on each device. Inspect one field with and without upstream material. Test light, dark, reduced transparency, enlarged text, keyboard and assistive navigation. No decorative hero, inaccessible primary action or invented evidence. A saved search updates with new records. Typing a query makes no AI request; explicit questions cite available records or explain why Mac is unavailable.

### S20

**Operate the three spaces.** Make one task eligible for two Today modules. Hide one, change limits, reorder and restore defaults. It appears once where visible; its reminder is unchanged. Complete it and inspect the empty state. A multi-period campaign appears once in All and under several applicable filters. Check calendar-to-tier navigation on both devices. Switch all five wallet views and both profile views, using real and missing artwork. Check totals against [S07](#s07). On iPhone use direct, swipe, contextual, inline and credential actions. Repeated taps do not double-use; multiple uses require a quantity; permanent deletion needs confirmation.

### S21

**Import and review on Mac.** Drop mixed text, a rule PDF, overlapping bank screenshots and an unrelated progress image onto one goal. Regroup, change the target and reject the mismatch. Confirm only selected card proposals. Interrupt background analysis, reopen the draft, retry a failed part and save an unresolved item manually. Compare in independent windows and Quick Look. Preview and undo a batch. Check single-key actions in continuous review, during text entry and after leaving review. The optional global shortcut reads the clipboard only on explicit invocation.

## Regression gates

These failure-oriented checks apply regardless of implementation. Use isolated data, inject failures at the business boundary and inspect persisted results after reopening. Rebuild checks apply to any supported rematerialization or equivalent recovery path.

| Case | Stimulus | Required invariant |
|---|---|---|
| R1 | One parent message, two distinct vouchers with similar descriptions | Both independently usable instances persist. |
| R2 | Retry the same progress increment | The increment affects the total once. |
| R3 | Award matches two candidates but ownership is established for only one | Exactly the selected target changes. |
| R4 | Fail a write after analysis, then retry | No false success, notification or permanent skip; retry commits once. |
| R5 | Delete, restore, reopen and rebuild | The restored record stays restored. |
| R6 | Explicitly reset an isolated library and rebuild | Cleared records cannot reappear from retained replay material. |
| R7 | Deliver an earlier independent action after compaction | Both devices converge; the late fact survives. |
| R8 | Roll a period, update progress and receive a late confirmation | The active period and prior historical attribution both survive. |
| R9 | Mark achievement with CNY 2,400 last known against a CNY 3,000 goal | No invented CNY 600 increment. |
| R10 | End an activity while payout is outstanding | The pending award remains visible and is not an expiry cleanup candidate. |
| R11 | Compare monthly manual, automatic and unnecessary signup across rollover | Only required manual signup creates a new prompt; confirmation clears the right one. |
| R12 | Recognize a WeChat voucher as the payout | No unsupported restriction to WeChat Pay. |

## Capability checks

Validate these dependencies before claiming the corresponding complete experience. Record the tested environment, supported scope, observed limits and fallback. A fallback is not evidence that the primary capability works.

| Decision | Evidence needed | If unavailable |
|---|---|---|
| A9.1 | wx-db contract and observed history, cursor recovery, references, quotes, article body and late media | Show available evidence and missing ranges; no direct WeChat access. |
| B4 | Full-quality retrieval and recovery of each supported original type, including upstream media | Label the actual quality; retain the best available copy and expose missing originals. |
| C9 | Supported actions, text input, routing and confirmation on actual target OS versions without a new App Group | Open the relevant record and focused form. |
| E1 | Signed Mac and phone access to the same permitted CloudKit container and library | Explain unavailability; allow local use or explicit WebDAV selection. |
| E4 | Measured foreground, background, sleep and reconnect behavior for supported WebDAV services | Expose freshness and missed transfers; use known local plans and reconcile on resume. |
| E6 | Temporary QR pairing and expiry with supported WebDAV configurations | Provide manual configuration; never claim automatic setup without it working. |
| G5 | Passage and region attribution on actual originals, including multi-offer posters and externally supplied material | Display the retained source or excerpt and identify unavailable precision. |

## Release evidence

Report results by affected decision and scenario, build, OS, provider or model version, input set and device configuration. Separate observed passes, failures, blocked dependencies and cases not run. Provide reproducible before/after state and side-effect counts for failures. Do not mark a requirement delivered solely because a corresponding type, dependency or prior design exists.

| Level | What to verify |
|---|---|
| L0 — Business invariants | Exact identities, quantities, units, currencies, dates, windows, protected fields, retry behavior and durable outcomes. A known wrong personal mutation or lost right is a failure, not an acceptable average. |
| L1 — Interpretation | Measure recognition, extraction, evidence attribution, entry ownership and target selection separately. Include genuine visual inputs, hard negatives, ambiguous and absent targets, multiple offers and mixed messages. Decoded text alone cannot validate image handling. |
| L2 — Episodes | Run ordered streams through actual retrieval, planning, persistence, notifications and reconciliation. Check intermediate state, not just the final answer. Include the release journey and applicable regression gates. |
| L3 — Operations | Observe sustained live input alongside backfill, retries and experiments. Measure delay to actionable discovery, queue recovery, throughput, latency, review burden, resource use, provider failures and cost. Validate actual device constraints separately. |

For model comparisons, freeze equivalent inputs and available historical context. Do not inject expected targets, future evidence or answer labels. Keep reviewed regression cases separate from genuinely unseen evaluation data; an often-tuned set is not blind. Model disagreements can nominate cases for review but cannot label ground truth by themselves. Keep experiments isolated from personal changes and outbound effects.

Report timely recall over **all** known opportunities, including ones missed through processing failures. Also report valid-response quality, precision, missed and late opportunities, incorrect merges or splits, wrong entry ownership, unsupported personal updates, exact numeric accuracy and failures by stage. State denominators and unresolved labels. Missing baselines are not successful comparisons. No aggregate score overrides a failed personal-data invariant. Numerical performance targets require a separate decision based on representative measurements.
