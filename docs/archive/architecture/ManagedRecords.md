# AI-managed records — AMR-0.1

**Design candidate, not a migration or an enabled writer.** [Field rationale](RecordStructure.md) · [State and commands](State.md) · [V4](AIAnalysis.md) · [AP-0.1](ActionProposal.md) · [Synthetic examples](ManagedRecords.examples.json)

## Smallest useful model

Give the model two kinds of durable subject to describe: **activity** and **benefit**. Tracking is the personal side of an activity, not another copy of its terms. A direct benefit needs no campaign. A receipt can establish a partial activity before an offer is discovered. The three spaces are views, not tables to synchronize independently.

AI maintains the readable content and proposes only the typed changes needed by a consumer. The host owns identities, evidence, version history, user decisions and arithmetic. Never reparse a summary to reconstruct a deadline or balance. No universal record blob, second ledger or new command bus.

## Durable shape

These are logical projections onto the [existing proposed table families](State.md#relational-model), not an instruction to create one table per row. `?` means optional. `[]` denotes a collection, not an in-place array replacement.

| Shape | Minimum stored information | When needed |
|---|---|---|
| Record | `id, kind, title, revision` | Host creates a stable ID. A provisional title may come from a supported subject. An opaque fragment without a subject stays in materials. |
| Description | `record, body, sourceRefs[], version` | One short searchable explanation per supported version. Keep attributed reports, official terms and manual notes distinct. No separate summary required. |
| Facets | `record, facets[], holderRefs[], entryRefs[]` | Only known filter or navigation keys. Reuse catalog IDs and entry objects; a mentioned institution is not proof of a holding. |
| Activity | `record, signupMode?, windows[], goals[]` | Discovery starts with no schedule or goal. Each goal has a scope, measure basis, unit and supported target or checklist. |
| Tracking | `activity, holder, enrollmentSlots[], earningSlots[], awardSlots[]` | Instantiate only affected scopes. Record actual confirmations and outcomes against the right slot. No global activity status. |
| Benefit | `record, assetType, holder?, entitlementRefs[], validity?, poolRef?` | A right or program can be recorded independently of an award. Keep an uncertain owner unbound, not an available personal balance. |
| Window | `role, scope, start?, end?, trigger?, duration?, repeat?, zone?, precision` | Register, earn, claim, expected delivery, use and reset are distinct. Store a date or relative duration without inventing the missing boundary. |
| Evidence | `sourceRevision, anchor, authority, observedAt, effectiveTime?, supportedFieldOrRelation` | Supplied by host for each sourced change. One source may support several changes. One fact can have multiple sources. |

A slot is a reference to a [stable business occurrence](State.md#stable-identity-under-change), not a second identity system. One enrollment may cover multiple earning periods and holders. Each award references the earned period and tier, not the delivery month. User tracking preferences, corrections, reminder overrides and skips have independent ownership. They are not model fields.

Only instantiate numeric observations, issuance lines, usages or allocations when supported. Reuse the [specialized ledgers](State.md#specialized-ledgers). A numeric observation needs `subject, role, exact value, unit, applicable period, cutoff or event time, evidence`. An issuance needs an owner and item identity or a confirmed quantity. Multiple credentials can belong to a single grant; an award allocation is a separate relationship. A counted pool, a non-consumable privilege and a voucher are not all counters.

**Not independently writable:** current balance, progress percentage, remaining count, eligibility result, next action, reminder queue, Today, inferred campaign completion and generated database keys. Derive or materialize them with their dependencies. Store the bounded plan needed for offline phone actions. Do not require a model to render or operate the phone.

## Small-model patch

The candidate wire format is a single `records` list. It describes a sparse contribution to a named record, not an operation script. No separate create/update classification: the host resolves the target. `{"records":[]}` is valid for a complete unrelated input; an invalid envelope or an unfinished attachment is not a negative decision.

| Field | Rule |
|---|---|
| `to` | Required. Host-provided alias for an existing activity (`A1`) or benefit (`B1`), a local proposed subject (`+1`), or `?` for unresolved ownership. Never a database ID. |
| `src` | Required, nonempty local source references (`E1`, `E2`). Include governing conditions. Keep a different evidence set in a separate row, even for the same target. |
| `kind`, `title` | Required on a proposed subject. Existing records inherit kind; `?` needs kind and an identifying description or evidence-bearing fact. A title is not a match key. |
| `body` | Optional grounded text: what is offered, how to participate, restrictions and open questions. A new discovery needs a concrete benefit here or in the typed facts. A personal receipt does not need invented public terms. |
| `tags` | Optional suggested search facets. Additive, never user favorites, ignores or holding claims. Keep unknown names as text. |
| `signup`, `windows` | Optional supported mechanism and role-specific time facts. `signup` is manual, automatic, not required or unknown, **not** a personal registration. A window is a role and literal time expression; include recurrence only when stated. |
| `facts` | Optional personal evidence, not a final state assignment. Use the small shapes below. Only include what the source profile permits. |

At least one meaningful contribution besides addressing is required. One row for `+1` introduces one local subject with its kind and title; a second row for the same proposed subject may repeat that address with consistent identity. Never resolve by list order. Different subjects get different aliases. An existing record may receive just a new description or one supported fact. Unknown operations, keys, references or types never default to creation.

### Personal facts

A fact is either an **event** or a **measurement**. Each inherits the enclosing target and evidence. Split rows if their anchors differ. This keeps structural differences that affect a side effect; it does not require an enum for every bank, asset or promotion.

- Event: `event, scope?, item?, count?, face?, refs?`. Examples: registered, qualified, expected, claimable, credential received, delivered, used. `item` identifies what reached that stage. A draw right is not the promised prize. `refs` are host aliases, not copied codes. Use a scoped slot alias or original period expression for `scope`. Missing the applicable period, owner or item identity holds the dependent effect unless independently established.
- Measurement: `measure, value, scope?, asOf?`. The role is total, gap, change or balance. A literal carries its original unit and multiplier. Absolute totals and balances require a proven cutoff before replacing a checkpoint; a change needs an effective time and replay identity. Omitted counts are not one. A gap is not an increment.

An activity receives registration, qualification, goal progress and expected award evidence. An actual holding, a delivered item, its use and an account balance belong to a benefit. Link proven allocations separately through the host; a campaign reference alone cannot establish inventory. A credential binds through a supplied `K` reference. Only a known target may supply an implicit holder, goal or tier, and only when the binding is unique. Multiple plausible goals require distinct aliases or an unresolved scope, not arbitrary assignment.

A window is `role, time, boundary?, repeat?`. Use `boundary` for a single opening or closing change; without it the expression describes the whole window or a named occurrence. Preserve the original expression alongside any supported calendar calculation. Do not force a recurrence parser to handle general prose. For an unconfirmed prerequisite, expose the information without scheduling the dependent action. A known holder or eligibility decision comes from the scoped catalog and evidence, not from tags. This pilot does not publish fit predicates or executable goals from free text. It can use independently known ones; otherwise those capabilities remain unverified.

The pilot examples cover a subset only. Keep detailed tiers, fit conditions and unsupported formulas in text until a specific calculation, filter, or plan needs them. When the pilot cannot express a required distinction, report a coverage gap, retain the evidence and withhold dependent automation. Do not ask the phone to infer the missing condition. No automatic service refund, unsupported entry promotion or new booking workflow follows from this design.

## Applying a contribution

1. **Read once.** The host provides allowed sources, aliases and a revision snapshot. AI reads mixed clauses, maintains prose, suggests identity and extracts only facts needed for an actual change. No model writes during inference. Use one local 4B profile, at most one consequential follow-up per bounded revision. No routine second pass to translate prose.
2. **Bind without guessing.** `+1` is a proposed subject, not an unconditional insert. Search before creation; an exact existing identity can receive corroboration. Ambiguity stays unbound or provisionally grouped. `?` cannot create or update an arbitrary record. A failed lookup is operational work. A public or community source can contribute discovery material, never personal facts. Even SMS requires attributable official evidence for personal updates.
3. **Apply only the supported difference.** Omission means no change. Empty arrays do not erase prior rows. Null, blank text or an unknown value cannot clear a known field. `body` adds a sourced version, never replaces personal notes or evidence. Windows are matched by role, scope and supported continuity; a new closing date cannot silently change another period. Contradictory updates hold the affected scope. Preserve independent valid siblings, but never split a coupled grant or lose a governing qualification.
4. **Commit through the same business methods.** Recheck target, source authorization, relevant revisions, identity and user protection in the transaction. Retry using the host's stable operation receipt. A failed write cannot send a reminder. A manual confirmation must survive a stale AI patch. Do not create a new action for the same evidence on replay.
5. **Display and correct.** Render authoritative status, dates and amounts separately from prose. Mark stale generated descriptions for revision or hide disputed passages when their dependencies change. Make minor category errors reversible without interrupting the user. Ask only if a person can resolve a consequential question in time.

## What makes this smaller

A novel merchant rule normally changes only title, text and tags. A supported signup deadline adds a window. A later receipt adds only a scoped fact. An unsupported spending exception can block automated qualification without hiding the opportunity or invalidating a separately supported signup. An unsupported **eligibility** exception can block that signup. Never infer that an unmodeled restriction is satisfied.

Compared with [AP-0.1](ActionProposal.md), the model does not select service verbs, emit all structured terms, or create auxiliary records just to hold instructions. Compared with [V4](AIAnalysis.md), semantic meaning is still needed, but prose is a first-class result and only consequential changes require typed payloads. The trade-off is narrower automation, not a claim that changing a field name improves accuracy.

Test with the [evaluation contract](Evaluation.md). Compare the same evidence, retrieval, writer and question budget across both 4B quantizations and the 9B reference. Check completeness of consequential fields, unsupported writes, stale prose, missed reminders, review effort, output tokens and issuer-specific exceptions. Fail an always-empty or always-prose baseline on known actionable outcomes. Do not promote this candidate on structural checks alone.
