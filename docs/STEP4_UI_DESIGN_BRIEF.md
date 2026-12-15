# Rewards Filter — Step 4 Product & UI Design Requirements Brief

**v1 Designer Handoff · 2026-12-16** · [Architecture Spec](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This document defines the **product requirements, information architecture, functional capabilities, and WWDC 26/27 Liquid Glass design guardrails** for **Rewards Filter v1** on **macOS 26/27** and **iOS 26/27**.

> **Note to the Designer:** This brief intentionally describes **what the user needs to see and do**—not how to lay out screens. Exact spatial structure, visual hierarchy, component geometry, and interaction choreography are yours to explore and craft.

---

## 1. Product Overview & Mental Model

### What Rewards Filter Is
**Rewards Filter** is a **local-first personal app** (one Mac + at most one paired iPhone) that helps one user discover genuine offers, evaluate card eligibility, track campaign progress and deadlines, and keep an accurate inventory of owned benefits.

Users receive hundreds of bank SMS messages, airline notices, promotional posters, and external links. Information is fragmented, payouts arrive weeks later across month boundaries, and multiple cards often share one lounge/service allowance pool. Rewards Filter turns that noise into calm clarity: **know what needs attention today, whether your cards qualify, and exactly how many vouchers, points, or miles remain**.

### Hard Product Boundaries (What It Is NOT)
- **Not a budgeting or spending app:** Never recommend which card to swipe, never estimate spend from ordinary transaction SMS, and never act as a personal finance tracker.
- **Never acts externally on the user's behalf:** Opening a link is strictly navigation; confirming enrollment, claim, or redemption is an explicit user action recording a fact.
- **Calm and honest:** Do not turn every discovered promo or missing detail into a chore. An **empty Today** is healthy and desirable. Uncertain eligibility must be surfaced honestly as **待定 (Pending)** rather than guessed.

### Device Roles
- **macOS (`DealRadar` — Full Workstation):** Owns inbound Messages acquisition, local AI recognition (`Qwen3.5-4B-8bit` via oMLX, plus an optional temporary fast remote OpenAI-compatible API override for the one-time initial full history scan), airline official API balance refresh, offer merging/splitting, material import, and rolling 7-day local SQLite snapshot backups.
- **iOS (`DealRadarIOS` — Offline-First Companion):** Zero AI runtime or AI configuration. Works completely offline without Mac awake for browsing, instant offline search, opening entries, confirming enrollment, logging progress, presenting voucher codes/QR for redemption, lightweight manual creation with photo attachments, and local reminders.

### Core Mental Model (4 Spaces + Personal Holdings)
1. **Today (`今日`):** A derived view of actionable items needing attention now or soon—never a fourth separate inventory.
2. **Discovery (`发现`):** Structured archive of genuine net-positive offers answering *"What is available, and do my cards qualify?"*
3. **Tracking (`跟踪`):** Period-scoped campaign participation answering *"What did I join, what remains, and when are my deadlines or drops?"*
4. **Benefits (`卡包`):** Personal inventory of owned entitlements across 6 families answering *"What do I own, how do I use it, and when does it lapse?"*
5. **Holdings (`持卡`):** Personal catalog of cards, accounts, memberships, and regions providing eligibility context and shared-pool ownership.

---

## 2. Visual Direction & WWDC 26/27 Liquid Glass Guardrails

Designs should feel unmistakably native to **macOS 26/27** and **iOS 26/27**, adhering to Apple's **WWDC 26/27 Liquid Glass Human Interface Guidelines**:

- **Liquid Glass Discipline:** Reserve Liquid Glass for floating navigation, controls, overlays, and transient feedback. Keep primary content surfaces crisp and highly legible so dense Chinese terms, monetary amounts (`¥2,400`), fractional pool balances (`3.5 点`), and mileage counts (`52,000 里程`) remain effortless to scan. Avoid stacking translucent glass layers on top of other glass layers.
- **No Decorative Immersive Hero Banners (G1):** Do not place decorative header photography or generic brand art above offer or benefit details. Lead with actionable facts.
- **Authentic Functional Visuals Only:** Use verified issuer logos (`IssuerLogos`), real user/official card art (with a clean non-fabricated fallback when absent), full-resolution original posters, and scannable QR codes.
- **Typography & Numbers:** Use tabular/monospaced numerals for all monetary amounts, point balances, mileage counts, and dates.
- **Semantic Clarity & Accessibility:** Never rely on color alone to convey status—always pair with clear icons and Chinese labels. Support **Light Mode**, **Dark Mode**, **Reduced Transparency**, **Increased Contrast**, **Dynamic Type**, keyboard navigation (Mac), and VoiceOver.

### Required Semantic States
- Eligibility: **`适用` (Eligible)** · **`待定` (Pending/Unknown)** · **`不适用` (Ineligible)**
- Urgency: **`必抢` (Must-Grab — dual-device offline alert)**
- Sharing: **`N 张卡共享` (Shared allowance pool — counted once)**
- Field protection: **`已锁定` (User-edited field protected from AI overwrite)**
- Account health: **`待续签` (Airline API session expired — visually distinct from `0` balance)**
- Sync state: **`离线` / `待同步` (Local changes or iPhone photos awaiting iCloud)**

---

## 3. Navigation & Entry Requirements

### macOS
- Access to the core spaces (**Today**, **Discovery**, **Tracking**, **Benefits**, **Holdings**) plus Settings.
- **Direct Institution Quick-Jump:** Users must be able to jump directly from primary navigation to:
  1. **Banks where the user holds cards/accounts** (dynamically derived from `holdings`).
  2. **All payment platforms** (e.g., WeChat Pay, Alipay, Cloud QuickPass, AlipayHK, Apple Pay, JD Pay, e-CNY).
  3. **The user's tracked airlines** (e.g., Air China, China Eastern, China Southern, Juneyao, etc.).
  - Selecting any institution opens a focused view of that institution's offers, tracking tasks, cards/accounts, and benefits/mileage balances together.
- At-a-glance, non-technical indicators of source/AI readiness and iCloud sync health.
- **Menu Bar Companion (`MenuBarExtra`):** Closing the main window leaves background acquisition running; the menu bar exposes system health, Pause/Resume, upcoming urgent actions, Quick Import, and reopening the main window.

### iOS
- **Today** is the default launch destination, alongside **Discovery**, **Tracking**, and **Benefits** as primary destinations.
- **Holdings** and lightweight **iPhone Settings** must be cleanly reachable without crowding primary navigation.
- Fast access to **lightweight manual creation** (with optional photo attachment).

---

## 4. Functional & Information Requirements by Capability

### 4.1 Today (`今日`)
- Prioritize urgent, actionable items and hide empty categories automatically; deduplicate items so one task never appears twice.
- **Required item types:**
  1. **Needs Confirmation *(Mac only)*:** Ambiguous personal official receipts matching ≥ 2 active offers (`pending_facts_json`)—display receipt summary and candidate offers so the user can bind to one offer or dismiss.
  2. **Expiring Wallet Items:** Dated vouchers, claim deadlines, and airline expiry batches nearing expiration, with quick copy/redeem actions.
  3. **Tracked Deadlines & Timed Drops:** Opt-in tracked signup deadlines and upcoming drops (highlighting `必抢`), clearly distinguishing *opening an entry link* from *confirming enrollment*.
  4. **Active Progress:** Enrolled campaigns displaying the latest honest progress snapshot (`已消费 ¥2,400`, `还差 ¥600`, or `已达标`) with quick manual progress entry.
- Calm, reassuring empty state when nothing requires action.

### 4.2 Discovery & Offer Detail (`发现`)
- **Browsing & Filtering:**
  - Feed scopes: **Following** (default), **All Offers**, **Not Followed**, **Favorites**.
  - Browsing modes: **Chronological** vs. **By Institution**.
  - Single clean standard information density (v1).
  - Offline instant search (`.searchable(tokens:)`) supporting short Chinese terms, Pinyin, Traditional/Simplified, issuer aliases (`招行`/`cmb`), domain synonyms (`贵宾厅`/`龙腾`), combinable filter tokens (institution, category, eligibility, favorites), and dynamic saved queries—typing never triggers AI.
- **Offer Summary Information:** Verified issuer logo & name, concise title, primary net-positive benefit & qualifiers (e.g., `最高`/`共享上限`), eligibility badge, category (`达标挑战`/`定时抢购`/`直接满减`/`办卡礼`/`积分里程`), audience (`新户`/`老户`/`受邀`/`不限`), cadence, deadline, and tracked/favorite indicators.
- **Offer Detail Information & Capabilities:**
  - **Eligibility explanation & manual override:** Show why the offer is `适用`/`待定`/`不适用` against user's cards, and allow manual override (`fit_override`: Auto / Eligible / Ineligible) without altering AI-extracted terms.
  - **Opt-in Track / Set Reminder:** Trigger AI-prefilled editable schedule confirmation (`planning_json`).
  - **On-Demand AI Summary *(Mac only)*:** Explicit user action generating a read-only Markdown summary clearly labeled as secondary to raw evidence.
  - **Unified Entries:** Deduplicated URLs (with guarded OpenGraph title/description/image preview and scannable QR presentation) and passphrases (1-tap copy), prioritizing enrollment/claim/redemption links first.
  - **Full-Resolution Original Posters & Synced Photos:** Viewable at original quality on both Mac and iPhone (indicating lazy download/offline cache state on iPhone).
  - **Personal Notes (`user_notes`):** Clearly distinguished personal freeform notes never modified by AI.
  - **Chronological Raw Evidence & Source Inspection:** Visually separate **Official Terms** from **Community Reports** (preserving speaker and time). On Mac, allow inspecting the underlying original SMS passage or full-resolution poster with the detected `QR#` region highlighted.
  - **Correction & Consolidation:** Direct editing of offer fields (indicating user-locked fields protected from AI overwrite, with ability to unlock), Mac-only flat merge into another offer, splitting selected sources into a new independent offer, and moving to 30-day Trash with short-lived Undo.

### 4.3 Tracking & Calendar (`跟踪`)
- One entry per campaign with non-exclusive filters (`待报名`, `进行中`, `待领奖`, `历史`) plus an alternate **Calendar** view showing signup windows, timed drops, and claim deadlines.
- Per-period actions: Confirm Enrollment, Skip/Stop Period, Record Period Quota Use (`+1`), Add/Edit Manual Progress Snapshot (explicit amount, unit, cutoff date—never fabricating attained totals from gaps or achievements), and adjust **3-Trigger Reminders** (`关`/`普通`/`重要`/`必抢`, previewing: 1d + 1h for deadlines; 10m before timed drops; dual-device offline redundancy for `必抢`).

### 4.4 Benefits Wallet (`卡包`)
- Two core v1 views: **By Expiry (`按到期`)** and **By Card / Account (`按卡片/账户`)**, combinable with status filters (`可用`/`待领取`/`预计发放`/`已使用`/`已过期`) and manual benefit creation.
- **Tailored capabilities across the 6 wallet families:**
  - **Vouchers (`voucher_instance`):** Value, expiry countdown, exact credential code (1-tap copy & bright scannable QR), direct "Mark Used" (deduplicating accidental double-taps, with Toast Undo), and independent alert mute (**Q1**).
  - **Shared Allowance Pools (`allowance_pool`):** Explicit multi-card sharing indicator (never double-counted in totals), exact fractional remaining balance (`3.5 点`), explicit quantity selection for usage (`0.5`/`1`/custom), manual balance calibration, and inspectable usage ledger with undo.
  - **Airline Mileage Accounts (`points_miles_account`):** Balance, program name, elite tier, qualifying miles & segments (`12.5 航段`), official expiring batches (`buckets_json`), last refresh timestamp. Mac provides official API refresh and re-login trigger when `sessionNeedsReauth` is true; iPhone displays synced data and supports offline manual calibration.
  - **Claim Rights / Memberships / Privileges:** Clearly distinguish an unissued periodic claim right from a usable voucher.

### 4.5 Holdings (`持卡目录`)
- Manage personal cards (institution, name, credit/debit, network, tier, optional last 4 digits, region), accounts, memberships, and regions.
- Explicit **`catalog_initialized`** confirmation control so the user can indicate initial card setup is complete (shifting missing banks from `待定` to `不适用`).
- Inspect dedicated & shared benefits and matching offers linked to each card/institution.

### 4.6 Mac Import, Onboarding & Settings
- **Focused Mac Import:** Single entry to paste or drop text, links, poster images, or PDFs, showing a preview of proposed additions/updates (respecting user-locked fields) before confirming.
- **Onboarding (Mac):** Offer *New Library* vs. *Restore from Local Snapshot* vs. *Connect Existing iCloud Library* first; configure Messages Full Disk Access, local oMLX (`Qwen3.5-4B-8bit`), and an optional **one-time temporary fast remote OpenAI-compatible API** for initial full history backfill; let the user start using the app while live monitoring and historical backfill run in parallel.
- **Mac Settings:** Sources (Messages + future `wx-db` status), AI Engine (local oMLX health + optional one-time backfill API), Interest Rules (include/exclude by issuer/category/network/region/keyword), Notifications (static primary reminder device `auto`/`iPhone`/`Mac`/`Both` + quiet hours + 3-trigger overview), Sync & Backup (CloudKit On/Off + rolling 7-day local SQLite snapshots showing filename/timestamp/size + Backup Now / Export / Full-Replace Restore with automatic safety copy warning), 30-Day Trash (Restore / Empty), and off-by-default Developer Diagnostics.

### 4.7 iPhone Offline Creation, Actions & Lightweight Settings
- **Manual Creation (A7/A8):** Create an Offer, Tracking Task, or Benefit offline with optional link, voucher code, note, and **Camera/Photo attachment** (clearly stating photos sync as personal records and never trigger Mac AI analysis).
- **Safe Mobile Interactions (G14):** Reversible gestures (never permanent deletion on full swipe), explicit quantity picker for multi-use benefits, double-tap protection, and a transient **Undo** notification after Delete, Mark Used, or Skip.
- **Lightweight iPhone Settings:** CloudKit On/Off & freshness/pending upload count, reminder device & quiet hours, and local attachment cache size + Clear Cache (clarifying master originals remain safe on Mac/iCloud).

---

## 5. Required Edge States & v1 Scope Boundaries

### Edge States to Design
- **Empty states:** Valid empty Today; empty Discovery before first scan; zero search results with filter reset; uninitialized Holdings reminder.
- **In-progress states:** Non-blocking Mac live + historical backfill progress; iPhone lazy remote poster loading.
- **Offline & degraded states:** Offline iPhone indicator (all local actions remain available); Mac oMLX offline notice (SMS capture still running); Airline `待续签` state clearly distinct from `0` balance.
- **Error separation:** Distinct messaging for missing Full Disk Access, AI server offline, and CloudKit outage.

### Explicitly Out of Scope for v1 (Deferred to v1.1 — Do Not Design Now)
- Multiple Discovery list densities (compact/detailed)
- Arbitrary custom sidebar drag-reorder pins
- Customizable Today module reordering or per-module limits
- 3 additional Benefits wallet views beyond By Expiry and By Card
- Mac independent multi-window comparison, multi-batch import draft regrouping, continuous single-key review mode, and global clipboard shortcuts
- Scheduled morning/evening (08:00/21:00) digest notifications, separate notification history view, system CoreSpotlight search, and natural-language AI Q&A

---

## 6. Expected Designer Deliverables

1. **Design Tokens & Component Library (Figma / Sketch):** Light & Dark Liquid Glass material & semantic color tokens, typography scale (including tabular numerals), and reusable domain components.
2. **macOS Key Screens (Desktop & Narrow Window):** Today (with Mac Needs Confirmation), Discovery + Offer Detail + Source Inspection, Institution Quick-Jump view, Tracking (List + Calendar + Track Confirmation), Benefits (By Expiry + By Card, covering Vouchers / Shared Pools / Airlines), Holdings, Menu Bar Companion, Mac Import, Onboarding, and Settings (especially Sync & 7-Day Snapshots).
3. **iOS Key Screens (Light & Dark):** Today, Discovery (with token search), Offer Detail + Poster/QR Presentation, Tracking, Benefits (By Expiry + By Card + Shared Pool Quantity Picker), Manual Creation (with Photo Attachment), Holdings/Settings, and Undo feedback.
4. **Interaction & Motion Notes:** Liquid Glass transitions, iOS navigation scroll behavior, safe swipe thresholds, and Undo timing.
