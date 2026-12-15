# Minimum structure for AI-managed records

**Design proposal · 2026-12-15** · [Architecture](../ARCHITECTURE.md) · [Business state](State.md) · [Mac processing](Processing.md)

## Decision rule

Structure the facts the app must act on without rereading prose. Keep the rest readable and searchable. The test is concrete: if the Mac model is unavailable tomorrow, what must the phone still be able to filter, remind about, display accurately, record or undo? A new bank's wording should not require a new parser, enum or storage column.

This is a **record contract**, not a model response, a new table per section or a decision to replace [V4](AIAnalysis.md) with [Action Proposal](ActionProposal.md). A record may have only a title, source-backed description and unresolved details at first. The model need not fill the entire contract. A grant need not have a campaign. Tracking may start from a receipt before public terms arrive.

- **Core:** a typed slot or relationship must exist for the feature. Only host identity and record kind are universal; missing business facts remain unknown. Never require the model to fabricate completeness.
- **When used:** promote a fact from text to a typed value only when it drives a specific decision. If not supported, keep the original clause and disable only the dependent automation.
- **Text:** preserve the original and allow AI to maintain readable summaries, instructions and explanations. Index text for search. Text is never a second source of numerical or personal state.
- **Derived:** recompute from the authoritative facts or cache with revisions. Do not ask the model to maintain it independently.

## Common identity and evidence

| Information | Decision | Why and owner |
|---|---|---|
| Stable record identity, kind and links between records | Core | The host assigns IDs. Issuer, subject and alias suggestions are not durable identity. One record may appear in several spaces. |
| Evidence owner, source class, original reference, time, revision and relevant passage or region | Core for imported facts | Host preserves who said what and when. User-entered facts carry their own origin. Distinguish official, community, user and inferred information. |
| Publication, first seen and material update times | Core when available | Chronological browsing and deduplication. A repost is not a new start date. |
| Display title, summary, detailed conditions, guide, exclusions and notes | Text | Allow incomplete descriptions. Separate AI prose, official evidence, attributed community reports and user notes. Keep a stable title slot for display and editing; it is not an identity key. |
| Missing, disputed or superseded evidence | Core where it affects an action | Omitted is not false, zero, unlimited, expired or cleared. Keep the reason only where it matters. |
| User corrections, protected values, explicit separation, stops, deletion state and history | Core | Host and business services own these. A new AI summary cannot reset them. |
| Processing attempts, versions, receipts, sync metadata and audit changes | Core, host only | Support retry, offline reconciliation and undo. Never model-generated fields. |

## Discovery and personal fit

| Information | Decision | Consumer or fallback |
|---|---|---|
| Institution, platform, merchant, category, activity type and region | Core filter facets when known | Feed, search, interest and institution views. Use extensible names or tags; allow unresolved mentions. A mention is not a payment requirement. |
| Holding references, institution, product, network, card type, tier, primary/additional status, membership and regional roles | Core profile facts when known | User or confirmed import supplies actual holdings. Distinguish payment channel from payout destination. Last digits or a promotion cannot prove ownership. |
| Profile initialization, interest settings, attention level, saved, favorite, ignored and stopped | Core, user owned | Different decisions. An ignored promotion must not erase an independently confirmed personal right. |
| Eligibility predicates, invitations, alternatives, exclusions and exceptions | When used for fit or planning | Keep the subject and AND/OR grouping. Evaluate requirements on the same eligible card. Preserve any unsupported prerequisite as unresolved, not satisfied. |
| Eligibility and attention result, matched card and explanation | Derived | Recompute when holdings, preferences or rules change. Preserve an explicit override separately. A model suggestion is not a confirmed holding. |
| Reward description, tier explanations, merchant lists, practical tips and FAQ | Text by default | Search and display without modeling every mechanic. Promote only the portions required to perform the operations below. |
| URLs, QR regions, app entries, passphrases and linked instructions | When offered as an action | Store original reference, owner, purpose and actual launch capability. Otherwise show evidence only. The host supplies literal payloads. |
| Community reports and corrections | Core attribution and time, text content | Link to the supported activity or keep unassigned. No personal account changes. |

## Tracking and reminders

| Information | Decision | Consumer or fallback |
|---|---|---|
| Relationship to activity and explicit personal decisions | Core | A plan, favorite, skip, pause and confirmed participation are not the same. |
| Registration mechanism and personal confirmation | Core, separate | Manual, organizer-managed, not required or unknown; personal facts scoped to holder and occurrence. A rule is not a receipt. |
| Campaign validity, enrollment, earning, timed releases, claims, delivery and expiry | When scheduled, sorted or filtered by date | Preserve the time role, precision, governing calendar, trigger and scope. A duration without an anchor is not a deadline. Never use one field for all dates. |
| Recurrence, exceptions and reset anchors | When generating repeated actions | Retain the supported repeat rule and its bounds. If only individual dates are known, record those occurrences without inventing recurrence. |
| Personal goal, tier, measure basis, target, actual value, gap, unit and cutoff | When numeric progress or an automatic condition is enabled | Distinguish totals, changes, remaining values and targets. A checklist or manual milestone needs no fabricated numeric target. |
| Actual achievement, claim eligibility, claimed, awaiting payout and settled | Core for each tracked obligation | Scope by period, holder and relevant tier. A prior unpaid period can coexist with a new one. Achievement does not imply exact spend. |
| Reward formula, percentages, floors, caps, eligibility thresholds, probability and stacking | Text until needed for calculation or suppression | Preserve only the supported relations for the selected function. An advertised maximum is not a face value. A chance never becomes a guaranteed payout. |
| Shared limits, successful actions, per-person versus per-card scope | When suppressing opportunities or enforcing a limit | Do not presume exhausted or unlimited when usage or scope is missing. |
| Reminder settings, snoozes, skips, action identity, time and delivery history | Core, host or user owned | Reconcile offline completion against the right occurrence; do not replay obsolete alerts. |
| Next action, countdown, progress percentage, calendar and Today | Derived | Planner and read models use the same facts. Sync the bounded plan needed offline, not a second independently editable task list. |

## Benefits

| Information | Decision | Consumer or fallback |
|---|---|---|
| Right type, holder, institution, account or card, use scenario, ownership status and evidence | Core when known | Wallet grouping and availability. Allow new display names without adding one enum per product. Separate potential rights from confirmed ones. |
| Grant, award allocation, instance or batch and credential references | Core for affected items | One grant may issue multiple items. Equal amounts and matching links do not establish duplication; distinct references do not prove simultaneous usability. |
| Amount, count, currency or native unit, value role, precision | When displayed as an exact fact or used in arithmetic | Keep currency, points, visits, items, probabilities and ceilings distinct. A descriptive benefit can exist without a number. |
| Validity, expiry batch, claim deadline, expected delivery and trigger | When known | Preserve separate time roles for reminders and sorting. Unknown expiry is not perpetual validity. |
| Pool owner, authorized access paths, unit, reset, carryover and allocation | When maintaining shared or resetting balances | Distinguish access through several cards from several independent allowances. |
| Changes, actual uses, balance snapshots, coverage, corroboration and corrections | Core for ledger-backed assets | The service applies each confirmed economic effect once. A balance already covering a credit is not additive. |
| Membership level, activation, term and dependent privileges | When managing status or dependent rights | A binding instruction is not proof of activation. Retain independent items after a membership change. |
| Redemption choices, instructions, service notices and usage restrictions | Text by default | Link an option, consumption cost or exclusivity only with evidence and a concrete use. No booking workflow. A cancellation notice alone does not change an allowance. |
| Remaining balance, days left, availability and expiring quantities | Derived | Show unknown or disputed when identity, coverage or expiry is unresolved. Do not fabricate zero. |

## What a small model should supply

[AI-managed records AMR-0.1](ManagedRecords.md) maps these decisions to two record kinds, scoped personal relationships and sparse contributions. Its [examples](ManagedRecords.examples.json) are test cases, not a production wire format.

Send only new evidence and necessary context. Ask for a useful title and explanation, the supported changes to the relevant facts above, and local evidence references. Source permissions determine the available capabilities. Do not ask for an exhaustive record, logs, IDs, a computed balance or an independently generated reminder list. Omission leaves an existing field untouched; a correction needs evidence and scope. Never infer a user preference from a model judgment.

**Example:** June through December, new manual signup monthly, spend tiers, a capped draw, and a merchant exclusion. With adequate eligibility evidence, the app can prepare the supported signup windows while leaving the draw formula in readable text. If the exclusion concerns enrollment eligibility itself, hold that plan; if it concerns only which spending qualifies, do not block an independently valid signup. A monthly progress bar later needs the specific goal, basis, unit and period. A confirmed draw opportunity needs its own claim window, not an assumed prize.

Before adding a field, name the consumer, the consequence of a wrong value and the behavior when it is absent. If the only consumer is the reader, start with text. If the user wants an exact filter, an offline action, a timed reminder or a reconciled quantity, promote just the required facts. Keep the [participation examples](../product/Participation.md#required-examples), [source boundaries](../product/Discovery.md#recognition-and-attention) and [notification policy](../product/Notifications.md) as acceptance checks. This reduces required model output, not product scope.
