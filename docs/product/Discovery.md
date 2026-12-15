# Discovery, evidence and personal fit

Part of the [Rewards Filter PRD](../PRD.md) · [Decision register](Decisions.md) · [Acceptance](Acceptance.md)

## Source boundaries

The Mac owns acquisition and analysis. Apply source authorization before reading message bodies, retrieving surrounding context, looking up references, replaying history or assembling an evaluation input. Apply interest preferences **after** recognition. These are different controls.

| Input | Required behavior | Unavailable or incomplete input |
|---|---|---|
| Incoming SMS and iMessage | Once enabled, cover every available incoming message, including known and unknown senders and filtered folders. No sender allowlist. | Show the permission or availability problem and last successful coverage. Manual work remains usable. No claim to messages the Mac never received. |
| WeChat groups and official accounts | Pull through the future wx-db interface, only for explicitly selected groups and subscriptions. Initially select none. No automatic private-chat ingestion or enrollment of new sources. | Keep a visible gap or pending dependency. Never read WeChat directly. Disabling a source stops new reads, including queued context fetches. |
| Official-account articles, including forwarded links | wx-db owns full-text retrieval. Consume the supplied text, images, links and references without flattening all articles into one activity. | Retain useful excerpts and the reference. Show missing content; accept later enrichment without a second activity. No independent article fetching. |
| Other public pages and rule PDFs | On Mac, use message context to selectively retrieve relevant public terms, official offer pages and guides. Reuse unchanged materials. | Preserve inaccessible links. Never sign in or trigger enrollment, claiming, invitations or redemption by visiting an action target. A redirect into an official-account article respects the wx-db boundary. |
| User-submitted materials | Contextual Mac import accepts text, links, images, mixed selections and PDFs. The iPhone can attach material to manual records, not request AI extraction. | Preserve the draft after rejection or failure. Offer correction, reclassification, linking, manual creation, reference-only storage or explicit discard. |
| Card literature *(deferred to v1.1)* | Only on explicit per-product request in a future release, look up official pages, handbooks, policy changes and instructions. Present a dated comparison for confirmation. | Distinguish missing sources, different product versions and unresolved eligibility. No inferred personal quota or automatic replacement of a user's terms. |

The wx-db interface is not finalized. Required outcomes include stable references, sender and conversation distinction, original order, incremental recovery, supported history, quotes, attachment availability, late material and article context. Test capabilities separately; the PRD does not prescribe who hosts the selector, a transport, or the presence of every metadata field. A displayed excerpt must be attributable to available evidence, not reconstructed as a quote.

## Initial and ongoing acquisition

On a new library, once AI and one authorized source are ready, begin the one-time initial history scan for that source. Resuming interrupted work is part of this scan. Do not schedule recurring full scans. Explicit reanalysis is a separate, isolated operation. Cover all available history for each selected source, without a fixed lookback or silent row cap. Process in resumable batches while accepting current input. A calendar-based rescan must not advance the live cursor past material that has not been durably captured. A retry must not reissue an award. Show unavailable ranges and failures separately from analyzed non-offers. See [onboarding](Experience.md#onboarding).

Historical discovery preserves the activity's real period, not the scan date. Do not flood notifications or generate missed enrollment tasks for closed windows. Restore still-relevant pending outcomes, unexpired assets and remaining opportunities. Suppress stale prompts, not current actionable facts. A model upgrade is not a new publication.

## Recognition and attention

Answer four questions independently: is there an opportunity or relevant fact, is it followed, can this person participate, and is there something to do now? Do not use an excluded keyword, unrecognized institution or missing card as a reason to erase a genuine opportunity.

- Cover all genuine **net-positive** benefits in scope of the selected sources, including unfamiliar sectors, small discounts, regional subsidies, travel, retail, membership, referrals, asset-based promotions, and concrete card-application gifts. List concrete card-application offers as a dedicated category under bank offers with explicit audience scope (**new customer**, **existing customer**, or **all**). Exclude routine chatter, advertising with no identifiable net-positive benefit, vague unquantified annual-fee upgrade discounts and paid borrowing/installment fee or rate discounts. No universal minimum monetary value.
- A pure payment, refund or balance alert cannot advance campaign progress. In a mixed message, preserve an independent offer or explicit personal campaign notice. An enrollment receipt is not a new promotion but can establish participation.
- **Following** is the default personal feed. **All offers** includes valid discoveries regardless of fit. **Not followed** retains recognized out-of-interest items for later search or manual use. Archived history is accessible on request, not mixed into active results. Favorites are a separate saved view, not proof of participation.
- Support interests by institution, card product, network, payment or retail platform, membership, category, activity type and region, with explicit inclusions and exclusions. A new card or preference recomputes fit against stored activity facts. A dismissed promotion does not train the system to reject it as noise.
- Preserve both chronological and institution browsing modes. Reposts do not change the effective publication time. Additive evidence can show a small update indicator. Material changes such as deadlines, thresholds, availability or eligibility may resurface with an explanation, not as duplicate activities.

| Interest and personal fit | Default display | Automatic action |
|---|---|---|
| Followed, eligible, manual enrollment required | Following and participation plan | Plan the correct enrollment window; clearly label manual action |
| Followed, eligible, no enrollment required | Available opportunities | No enrollment task. User chooses long-term tracking. A separate limited claim or timed drop can still need a plan. |
| Followed, eligible, organizer enrolls automatically | Show the rule and actual known participation separately | No manual enrollment reminder; the public rule alone does not confirm the person's registration |
| Followed, uncertain | Following, with the missing condition | No formal enrollment. Request verification only when consequential. |
| Followed, definitely ineligible | Retained in All offers as inapplicable | No plan |
| Not followed | Not followed and All offers | No promotional alerts, digest or plan; preserve [personal evidence exceptions](Participation.md#enrollment-and-personal-evidence) |

## Conversations and community intelligence

A group can contain several overlapping discussions. Preserve quoted speech separately from the reply, who made each claim, original time, which material was forwarded and which image belongs to which part of a message. A statement about another participant is not a statement about the user.

1. Group material in a rolling window for one sender in one selected group. Other senders neither interrupt nor complete that sender's share. One sender can share several separate activities. Do not reconstruct a discussion across participants, even if one quotes another.
2. A **community discovery** requires a recognizable subject and concrete benefit from that sender's own material or a self-contained forwarded document. Text, posters and codes can arrive separately. Mark the discovery unverified and leave missing terms unknown. Do not combine one person's issuer with another's amount, or use a known activity to turn a bare reply into evidence.
3. Keep incomplete same-sender material available within the window. An attachment delivered late for a known message remains linked to it even after the window closes. Outside the window, accept independently identifiable updates to known activities, not guesses about yesterday's conversation. A bare code, question or statement that a reward arrived establishes neither an offer nor personal receipt.
4. Update affected records, community feedback, guides, FAQ and entries as material arrives, including for unfollowed activities. Do not wait for an open detail view or daily batch. This is a processing requirement, not a real-time guarantee while the Mac or upstream is unavailable. Reuse unaffected analysis.
5. Group evidence across sources only after establishing its subject and rule version. Count independent firsthand reports, not copies. If independence is unclear, report the number of reports, not people. Mark older observations, conflicting evidence, scope and timing. Never count generated prose as corroboration.

Separate official terms, practical steps and community feedback. Show participation paths, qualifying or excluded uses, delays, stock, award timing and changes with evidence. If someone says a purchase did not count and later corrects the claim, the guide must reflect the correction without claiming universal eligibility. Time-sensitive reports must display their age and must not automatically carry into a new period. A community-only report may prompt review or a digest, never change personal progress, award, balance or official conditions.

## Entry points and visual evidence

Distinguish an image, a detected code, decoded content, activity ownership, action purpose and actual launch capability. Support standard links, QR images, mini-program codes and cards, app-specific entry links, passphrases, voucher codes and manual instructions. Preserve exact link parameters, case-sensitive codes and the distinction between official, referral and community entries. Never silently select a referrer, strip meaningful parameters or invent a link.

A poster can describe multiple offers or several tiers of one offer. Connect each region to its own captions and entries. Retain the original business image and a usable crop where available. A follow-up image, table, fine print, QR-only message or multi-page attachment can be evidence even when it does not independently describe an offer. Do not drop late attachments because the text was processed. Multiple overlapping screenshots do not create multiple benefits.

Only label an entry as enrollment, claim, redemption, follow, support or invitation when supported. A code for another activity must never be the primary action. A known community enrollment code remains community-sourced even if official terms later confirm the campaign. If unresolved, keep it in materials. If a mini-program path is not launchable, offer original image, copy/save, available instructions or a source reference. A saved dynamic code must not be represented as reliably usable offline.

## Identity and consolidation

Distinguish repeated delivery of one source, multiple descriptions of one activity, different rule versions or periods, and separately owned items. Compare official identifiers, links, institutions, product scope, region, applicable periods, goals, award rules and exclusions. Model confidence or a content fingerprint alone cannot establish identity.

| Finding | Behavior |
|---|---|
| Confirmed same | Combine field-level evidence non-destructively, retaining versions and provenance. Do not duplicate a task or move it to a new date on a repost. |
| Confirmed different | Keep independent identities and outcomes, even with identical issuers, titles or amounts. |
| Uncertain similarity | Keep independent records and optionally group them visually. Compare side by side, merge a subset, confirm separation or defer. Aggregate reminders only when each opportunity remains discoverable. |

A user split or explicit distinction must survive reanalysis. Reassign each personal fact once, never by duplicating it across children. Unresolved ownership stays visible as unresolved. Preserve original records when the split cannot yet be completed. See [review and undo](Records.md#correction-and-review).

## Personal profile and eligibility

Maintain a personal catalog, not a universal card database. Distinguish institution, customer relationship, card product, actual card, account and membership. Accept manual entries and bulk bank screenshots. Extract known issuer, card name/version, network, credit/debit, tier, primary/additional status, optional last four digits, issuing region, opening date, validity and partner program. Allow incomplete information. Conflicting or identical last digits alone must not force a merge. Show proposed additions, updates, duplicates and unresolved cards for confirmation.

Link accounts without copying balances. A co-branded card may point to a bank, network and airline membership. Keep public terms, personalized invitations and current ownership separate. Changes to holdings, membership, region, invitation or applicable terms trigger reassessment, not retroactive removal of earned assets. A replacement card need not recreate business history. Closing or downgrading a card must distinguish dependent services, surviving shared access, pending payouts and already issued vouchers before changing anything.

Apply the following tests to offers requiring an **existing** card:

1. If initial card setup was skipped or is still in progress, absence is unknown. Setup is complete when the person finishes the initial card entry or explicitly confirms an empty catalog. Do not require a per-bank completeness declaration. Once initialized, no recorded card at the bank means no existing holding for matching purposes. Missing history does not prove new-customer status.
2. Any recorded holding satisfies a bank-wide cardholder condition. If a specific type, tier, product or network is required and the bank is represented but no matching card is recorded, mark that condition unknown. A confirmed explicit exclusion can still disqualify the person.
3. Conjunctive card requirements must hold on the **same** card. A Bank A domestic-network card plus a Bank B Visa cannot prove ownership of Bank A Visa. Preserve alternative clauses, explicit exclusions, supplementary-card restrictions and shared customer-level conditions. For AND, any false fails, all true pass, otherwise unknown. For OR, any true passes, all false fail, otherwise unknown.
4. Let the person configure applicable regions and distinguish customer region, issuing branch, permitted participation region, transaction location and merchant location. Being interested in a city does not establish residence, location or issuing branch. Card tier is not bank customer tier. An invitation requirement needs personal evidence or confirmation.
5. Separate joining conditions from earning goals. A CNY 3,000 goal is not a prerequisite to signing up. A WeChat voucher as the reward does not constrain the payment method. Explain each material match, mismatch or unknown with the applicable evidence and card. A personal enrollment confirmation is stronger evidence for that participation than an incomplete profile, not a license to infer a new card.

When available rules cannot be fully evaluated, schedule only the explicitly supported actions. Preserve the rest as readable terms or manual checklist items. Do not force a machine-executable interpretation of ambiguous prose.
