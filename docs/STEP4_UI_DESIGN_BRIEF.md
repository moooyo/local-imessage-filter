# Rewards Filter — Step 4 UI/UX Design Brief & Liquid Glass Specification

**v1 Designer Handoff · 2026-12-16** · [Architecture Spec](ARCHITECTURE.md) · [Product Requirements](PRD.md)

This brief defines every screen, layout hierarchy, component, interaction state, and visual rule required to design **Rewards Filter v1** for **macOS 26/27 (`DealRadar`)** and **iOS 26/27 (`DealRadarIOS`)**, strictly adhering to Apple's **WWDC25/26/27 Liquid Glass Human Interface Guidelines (HIG)**.

> **Scope discipline:** Rewards Filter is a personal single-user app (1 Mac + at most 1 paired iPhone) for offer discovery, campaign tracking, and benefits inventory—**never** payment optimization or general personal finance. This brief covers the **focused v1 UI** only; secondary permutations (compact/detailed list densities, custom sidebar pins, customizable Today modules, 3 extra wallet views, multi-window comparison, continuous single-key review) are intentionally deferred to v1.1.

---

## 1. WWDC 26/27 Liquid Glass Design Principles

Designs must embrace the modern Apple **Liquid Glass** visual language without sacrificing legibility on dense Chinese financial typography:

1. **Strict Layer Separation (Glass for Controls, Opaque for Content):**
   - **Floating Liquid Glass Layer:** Sidebars (`NavigationSplitView`), floating iOS tab bars (with scroll-edge minimization), toolbars, search pills, segmented controls, popovers, confirmation sheets, Toast undo capsules, and iOS floating detail action bars.
   - **Predominantly Opaque Content Layer:** List rows, detail surfaces, progress cards, voucher credential cards, and evidence timelines MUST sit on crisp, mostly opaque semantic system surfaces (`windowBackground` / `systemGroupedBackground` / elevated cards) so dense Chinese text, amounts (`¥2,400.00`, `3.5点`, `52,000里程`), and dates remain effortless to scan.
   - **Never stack Glass on Glass:** Avoid putting glass cards inside glass sheets or translucent text over busy posters.
2. **Concentric Geometry & Spatial Rhythm:**
   - Match nested corner radii concentrically (outer sheet/window radius → inner card radius → pill/button radius) following macOS 26/27 and iOS 26/27 container metrics.
   - Let content scroll cleanly underneath floating Liquid Glass toolbars and tab bars with soft scroll-edge fade/blur transitions rather than hard hairline dividers.
3. **No Decorative Immersive Hero Headers (Rule G1):**
   - Never place full-bleed decorative banners or stock photography at the top of offer or benefit detail screens.
   - Lead immediately with what matters: **Issuer Identity → Title & Primary Benefit → Eligibility (`适用`/`待定`/`不适用`) → Deadline → Primary Action**.
   - Show real visuals only where functional: verified `IssuerLogos`, user/official card art (clean typographic fallback if unavailable), original full-resolution posters, and scannable QR codes.
4. **Semantic Color, Tabular Numerals & Accessibility:**
   - Use vibrant accent tints sparingly inside Liquid Glass primary actions and active selections; keep neutral chrome quiet so urgency and eligibility badges pop immediately.
   - **Never encode status by color alone:** always pair color with an icon and explicit Chinese text label (`适用` / `待定` / `不适用`, `必抢`, `已静音`, `待续签`).
   - Use **monospaced/tabular numerals** (`fontVariant(.tabularNumbers)`) for every monetary amount, point balance (`3.5 点`), mileage count (`52,000`), and countdown date.
   - Deliver both **Light Mode** and **Dark Mode** tokens, and verify contrast under **Reduced Transparency**, **Increased Contrast**, and **Dynamic Type (Accessibility XL)**.

### Semantic Status & Badge System

| State | Chinese Label | Visual Cue (Icon + Color Token) | Usage |
|---|---|---|---|
| Eligible | `适用` | Checkmark circle · System Green | `FitEvaluator` pass or user `fit_override = eligible` |
| Pending / Unknown | `待定` | Questionmark circle · System Amber/Orange | Uninitialized catalog, invited/new-customer, or unverified tier |
| Ineligible | `不适用` | Xmark circle · System Secondary Gray | Bank absent after init, debit/credit mismatch, or user override |
| Must-Grab | `必抢` | Flame / Bolt fill · System Red/Orange | Q2 dual-device redundant timed-drop reminder |
| Shared Pool | `N 张卡共享` | Link / Rectangle stack · System Indigo/Blue | Multi-card shared allowance pool (counted once) |
| Locked Field | `已锁定` | Lock fill · Subtle Secondary | Field present in `user_field_ts_json` (protected from AI) |
| Needs Reauth | `待续签` | Exclamation triangle · System Orange | Airline `metadata_json.sessionNeedsReauth == true` |
| Offline / Pending Sync | `待同步` | iCloud arrow up · Secondary Blue | Local edits or iPhone manual photos awaiting CloudKit ack |

---

## 2. Information Architecture & Platform Entry Points

| Platform | Default Entry | Primary Navigation | Device Role |
|---|---|---|---|
| **macOS 26/27 (`DealRadar`)** | Last workspace (or `Discovery` on first launch) | Fixed Liquid Glass Sidebar: **Today**, **Discovery**, **Tracking**, **Benefits**, **Holdings** + bottom status strip + `MenuBarExtra` + native `Settings` window (`⌘,`) | Full workstation: Messages acquisition, local `Qwen3.5-4B-8bit` (oMLX) + optional one-time fast API backfill, flat merge/split, Mac Import, Airline API refresh, 7-day local snapshots |
| **iOS 26/27 (`DealRadarIOS`)** | **Today** | Floating Liquid Glass 4-Tab Bar: **Today**, **Discovery**, **Tracking**, **Benefits** (+ top-bar Holdings/Settings & `+` Manual Create) | 100% offline-first companion: browse, offline search, confirm enrollment, log manual progress, redeem vouchers, manual record + photo creation (**A7**), local reminders |

> **Core mental model:** `Today` is a derived actionable view, never a fourth inventory. An offer can appear across Today, Discovery, and Tracking simultaneously without duplicating data.

---

## 3. macOS 26/27 Screen-by-Screen Specifications

### M1. Main Workspace Shell (`NavigationSplitView` — 3 Columns + Optional Inspector)
- **Column 1 (Fixed Sidebar, 210–240 pt, Liquid Glass):**
  - Top fixed items: `今日 (Today)` (shows numeric badge of distinct actionable items only), `发现 (Discovery)`, `跟踪 (Tracking)`, `卡包 (Benefits)`, `持卡 (Holdings)`.
  - Bottom fixed health footer (compact, non-technical):
    - Source & AI dot (`信息已连接 · 4B 就绪` / `oMLX 未运行` / `历史首扫中 42%`)
    - Sync status (`iCloud 已同步` / `同步已关闭` / `待同步 3 项`)
- **Column 2 (List Column, 320–400 pt):** Search/filter toolbar + scrollable content list.
- **Column 3 (Detail Column, flexible):** Progressive disclosure detail view.
- **Optional Trailing Evidence Inspector (300–340 pt, toggle `⌥⌘I`):** Opens when inspecting an offer field or evidence row; shows original source SMS text or full-resolution poster image with the exact `QR#` / evidence bounding box highlighted.

### M2. Today (Mac — Fixed 4-Section Priority Feed)
Empty sections hide automatically; duplicate tasks across sections collapse to the highest-priority section:
1. **待确认 (Needs Confirmation — Mac Only):** Surfaces `sources.pending_facts_json` (ambiguous personal official receipts matching ≥ 2 active offers). Card displays receipt summary, received date, and 2–3 candidate offer pills for 1-click **"绑定到此活动"** or **"忽略"**.
2. **即将到期权益 (Expiring Wallet Items):** Dated vouchers, claim deadlines, and airline `buckets_json` expiry batches within 14 days, with direct **"复制券码"** / **"标记已用"** buttons.
3. **已跟踪截止与抢购 (Tracked Deadlines & Drops):** Upcoming signup deadlines & timed drops (highlighting `必抢` badge) with **"打开入口"** (navigation only) and **"已报名"** (explicit confirmation).
4. **进行中达标任务 (Active Progress):** Enrolled campaigns displaying the latest honest `ProgressSnapshot` (e.g. `已消费 ¥2,400 · 截至 12-14` or `距达标还差 ¥600`) + inline **"记一笔进度"** button.
- **Empty State:** Calm, centered icon + *"今日暂无待办事项 — 去「发现」看看新优惠，或休息一下"* (never feels broken).

### M3. Discovery List & Progressive Offer Detail (Mac)
- **Toolbar (Liquid Glass):**
  - Scope segmented pill: `关注` (default) · `全部` · `未关注` · `收藏`
  - Grouping toggle: `按时间` · `按机构`
  - Native `.searchable(tokens:)` (`⌘K` focus) with filter token chips (`机构`, `分类`, `资格`, `仅收藏`) and saved dynamic filter dropdown.
- **List Row (Single Clean Standard Density — ~84 pt height):**
  - Left: 32×32 pt verified issuer logo (`IssuerLogos`) in concentric rounded square.
  - Row 1: Offer Title (bold, 1 line) + Fit Badge (`适用` / `待定` / `不适用`) + Star icon (if favorited).
  - Row 2: Primary Benefit Callout (accent/primary emphasis, tabular numerals, e.g. `每周五加油满200返20 · 共享60元上限`).
  - Row 3: Metadata chips (`task_campaign`/`timed_drop`/etc. · `新户`/`老户`/`受邀` · Cadence · Deadline badge `12-31 截止` · `已跟踪` dot).
- **Progressive Detail View (Zero Hero Banner):**
  1. **Header Block:** Issuer logo + canonical issuer name, Title, Benefit callout, Audience & Category tags, Deadline/Cadence, interactive **Fit Badge** (click opens popover showing exact `fit_json` card clauses matched/missing + 1-click **`fit_override`** switch: *自动判定 / 标记适用 / 标记不适用*).
  2. **Primary Action Strip:** **"跟踪 / 设提醒"** (opens editable `planning_json` confirmation sheet pre-filled by `Extract(Planning)`), **"AI 总结"** (Mac-only on-demand button generating read-only `ai_summary_markdown` card), Favorite, Follow Override (`关注` / `不关注` / `永久忽略`), Edit Fields, More (`合并至...` / `按来源拆分` / `移入回收站`).
  3. **Unified Entry Rows (`entries_json`):** Primary enrollment/claim actions first. URL rows display guarded OpenGraph preview (`previewTitle`, `previewDescription`, optional thumbnail `previewImageHash`), **"打开链接"**, and hover/click **QR Popover** (`QRCodeRenderer`). Passphrase rows display monospaced code + **"复制口令"**.
  4. **Synced Posters & Photos (`attachments_json`):** Horizontal thumbnail strip opening full-resolution zoomable poster sheet (never compressed thumbnails as final view).
  5. **User Notes (`user_notes`):** Distinct warm-tinted or subtle bordered editable text field labeled *"我的笔记（AI 永不覆盖）"*.
  6. **On-Demand AI Summary (`ai_summary_markdown`):** Shown only after user taps "AI 总结", clearly badged *"AI 只读整理 · 以原始证据为准"* with a Regenerate/Hide control.
  7. **Chronological Raw Evidence Timeline (`evidence_json`):** Clean vertical timeline strictly distinguishing **官方来源 (Official badge)** from **社区反馈 (Community badge + speaker + timestamp)**; clicking any item opens the Trailing Evidence Inspector.
- **Direct Field Edit Sheet:** Standard native form for Pass 1 fields; edited fields display a subtle lock badge (`user_field_ts_json`) with an **"解除锁定"** action so AI can update that field again if desired.
- **Flat Merge & Split Sheets:**
  - *Merge:* Pick target offer → preview absorbed evidence count & non-locked field promotions → Confirm.
  - *Split:* Checkboxes next to `sourceId` groups inside `evidence_json` → enter optional new title → split into independent offer with permanent non-remerge lock.

### M4. Tracking Workspace & Calendar (Mac)
- **Top Control Bar:** View mode toggle (`活动列表` | `日历月视图`) + non-exclusive filter pills (`全部` / `待报名` / `进行中` / `待领奖` / `已结束`).
- **List Row (1 Row per Campaign):** Issuer logo, Campaign Title, Active Period badge (`2026-12`), Enrollment State pill (`未报名` / `已报名` / `已跳过` / `已停跟`), Reminder Level badge (`必抢` / `普通` / `关`), Headline `ProgressSnapshot` (explicitly displaying `已消费 ¥2,400` or `还差 ¥600` or `已达标` without fabricating totals), Period Quota counter (`已用 1/2 次` + `+1`), and Quick Actions.
- **Month Calendar View:** Full-width clean monthly grid showing actionable pills (Signup Deadlines, Timed Drops, Claim Deadlines) vs. muted informational dates; clicking an event opens that exact offer & period.
- **Track / Set Reminder Confirmation Sheet:** Editable `OfferPlanningRules` pre-filled by AI: Enrollment Mode, Enrollment Deadline, Drop Schedule (`cadence` / `hour:minute` / timezone), Reminder Level (`关` / `普通` / `重要` / `必抢 · 双端离线提醒`), showing exact preview of the 3-trigger schedule (`提前 1 天 + 1 小时` or `开抢前 10 分钟`).

### M5. Benefits Wallet (Mac — 2 Core Views)
- **Toolbar:** Segmented view switcher (**`按到期时间`** | **`按卡片/账户`**) + Status filter pills (`可用` / `待领取` / `预计发放` / `已使用` / `已过期`) + `+ 新增权益`.
- **Card / Row Anatomy by Family:**
  - **Voucher (`voucher_instance`):** Issuer logo, Title, Value (`¥25`, tabular bold), Expiry badge (`剩 5 天` in amber/red), Monospaced `credential_code` + Copy + QR button, Primary **"标记已用"** button (triggers 8 s Liquid Glass Toast Undo), Mute bell toggle (**Q1**).
  - **Shared Allowance Pool (`allowance_pool`):** Prominent **`3 张卡共享`** badge, large remaining balance (`3.5 点`, tabular), linked card chips, **`-1 / -0.5 使用`** stepper + **`校准余额`** button + expandable ledger (`logs_json` showing official SMS debits, checkpoints, and manual uses with soft-delete undo).
  - **Airline Mileage Account (`points_miles_account`):** Airline logo, Program Name (`明珠俱乐部`), Elite Tier pill (`明珠金卡`), Available Miles (`52,000 里程`), Qualifying progress (`41,200 定级里程 · 12.5 航段`), Expiry Batch list (`buckets_json`, e.g. `2027-03 到期 4,500 里程`), Last Refreshed timestamp, and Mac-only **"刷新航司余额"** button (switches to orange **"登录续签"** when `sessionNeedsReauth == true`).
  - **Claim Right / Membership / Privilege:** Clear visual badge distinguishing *"待领取资格（尚未发券）"* vs. *"已到手可用凭证"*.

### M6. Holdings Catalog (Mac)
- Clean grouped list by Institution (`canonical_institution`): Cards (`credit`/`debit`, `network`, `tier`, `last4`, `region`), Accounts, Memberships, Regions.
- Top banner when `catalog_initialized == false`: *"完成持卡录入后，系统可将未持卡银行自动标记为「不适用」"* + **"标记录入完成"** button.
- Clicking a holding shows linked dedicated & shared benefits (`linked_holding_ids_json`) and matching eligible offers.

### M7. Mac Companion Surfaces (Menu Bar, Import, Onboarding, Settings)
- **MenuBarExtra Popover (320 pt width, Liquid Glass):**
  - Header: Status pill (`信息监听中` · `oMLX 4B 就绪` · `iCloud 已同步`) + Pause/Resume icon button.
  - Up Next: Top 3 urgent Today items (clickable to open main window on that record).
  - Footer: **"快速导入 (⌘I)"** + **"打开主窗口"**.
- **Focused Mac Import Sheet (`⌘I`):**
  - Single unified drop zone / paste area accepting text, URL, poster image, or PDF.
  - Processing spinner → **Proposed Changes Preview** (shows extracted `DiscoverCard` / `FactRead` diff, highlighting any locked fields in `user_field_ts_json`) → **"确认入库"** / **"取消"**.
- **First-Launch Onboarding Sheet (3 Lightweight Steps):**
  1. **起步方式:** *"新建空白库"* vs. *"从本地快照恢复"* vs. *"接入已有 iCloud 同步库"*.
  2. **数据源与 AI 配置:** Messages Full Disk Access permission check + Local oMLX (`127.0.0.1:8000 · Qwen3.5-4B-8bit`) probe + collapsible **"一次性历史全量首扫加速（可选外部 OpenAI 兼容 API）"** form (Base URL, Model, API Key stored in Keychain, Concurrency slider `4–16`, auto-disabled after initial scan).
  3. **并行启用:** Immediately enters main workspace with a dismissible progress strip (`实时消息监听中` | `历史全量扫描 1,420 / 8,900` with Pause/Resume) and setup checklist (Holdings, Interests, Notifications, iPhone Pairing).
- **Native macOS Settings Window (`⌘,` — 6 Clean Tabs):**
  1. `数据源`: Messages FDA status & cursor progress; `wx-db` placeholder status ("尚未接入").
  2. `AI 引擎`: Local oMLX URL/model/health indicator + optional one-time initial backfill remote API override.
  3. `兴趣规则`: Include/Exclude rule builder (`issuer`, `category`, `network`, `region`, `keyword`) showing live preview of matched count.
  4. `提醒`: Primary reminder device (`自动` / `仅 iPhone` / `仅 Mac` / `双端`), Quiet hours (`23:00 – 08:00`), clear note explaining 3-trigger model & Q2 `必抢` dual-device redundancy.
  5. `同步与备份`: CloudKit toggle (`开启 iCloud 私有同步` / `关闭`), Sync Now + status; **7-Day Local Snapshots** list (filename, timestamp, file size) + **"立即备份"**, **"手动导出"**, **"全量恢复"** (with confirmation explaining automatic pre-restore safety copy & CloudKit zone reset).
  6. `回收站与诊断`: 30-day Trash list (Restore / Empty Trash) + off-by-default Developer Diagnostics toggle.

---

## 4. iOS 26/27 Screen-by-Screen Specifications (`DealRadarIOS`)

Design strictly for **one-handed iPhone ergonomics** (iPhone 17 Pro reference width `402 pt`, adaptive down to `375 pt`) using iOS 26/27's **Floating Liquid Glass Tab Bar**:

### I1. Navigation Chrome
- **Floating Liquid Glass 4-Tab Bar:** `今日 (Today)` · `发现 (Discovery)` · `跟踪 (Tracking)` · `卡包 (Benefits)` (minimizes smoothly on scroll).
- **Top Navigation Bar:**
  - Right actions: **`+` Manual Create** button (A7) + **Profile/Settings** button (opens Holdings & lightweight iPhone Settings sheet—no 5th tab).
  - Pull-down native `.searchable(tokens:)` on Discovery / Tracking / Benefits powered offline by `LocalSearchEngine`.
- **Floating Liquid Glass Toast Undo Capsule:** Appears above the tab bar for 6–8 seconds after Delete, Mark Used, or Skip with a high-contrast **"撤销"** button.

### I2. Today (iPhone — Default Launch Tab)
- Fixed 3 sections (omitting Mac-only `pending_facts`):
  1. **即将到期权益** (with 1-tap Copy Code / Mark Used)
  2. **已跟踪截止与抢购** (with 1-tap Open Entry / Confirm Enrolled; `必抢` visually accented)
  3. **进行中进度** (with inline quick progress sheet)
- Top subtle freshness chip when offline or syncing (`离线模式 · 仅本机数据` / `待同步 2 项`).

### I3. Discovery & Detail (iPhone)
- **List:** Same single clean Standard density card adapted for mobile; top horizontal pill bar for Scope (`关注` / `全部` / `未关注` / `收藏`) + `按时间/按机构` menu.
- **Contextual Gestures (Rule G14):**
  - Leading swipe: Favorite / Track.
  - Trailing swipe: Unfollow / Soft-Delete to Trash (**never** permanent delete on full swipe!).
  - Long-press context menu: Open Primary Entry, Track, Toggle Favorite, Copy Benefit, Move to Trash.
- **Detail Screen:**
  - Progressive scroll layout (zero decorative hero image): Issuer & Title → Benefit & Fit Badge (tap to set `fit_override`) → Unified Entries (tap URL opens Safari/App; tap QR shows full-screen brightness-boosted scannable QR sheet) → Synced Posters (tap opens pinch-to-zoom viewer with lazy `CKAsset` download spinner if not yet cached) → User Notes → Optional read-only AI Summary (if generated on Mac) → Chronological Evidence.
  - **Floating Liquid Glass Bottom Action Bar:** 1–2 state-specific primary buttons (e.g., **"打开报名入口"** + **"跟踪 / 设提醒"** or **"标记已报名"**) + secondary `…` menu.

### I4. Tracking & Benefits (iPhone)
- **Tracking:** Campaign cards + toggleable compact month calendar with day agenda below; 1-tap inline progress update sheet (amount, unit, cutoff date) & quota `+1`.
- **Benefits (2 Core Views):** Segmented Liquid Glass pill (**`按到期`** | **`按卡片`**).
  - Vouchers: Large tap-to-copy credential code + full-screen QR code presentation + **"标记已用"** (deduplicates accidental double-taps).
  - Shared Pools: Explicit **`N 张卡共享`** badge + exact `3.5 点` balance + explicit quantity picker (`0.5` / `1` / custom) for multi-use deductions + offline balance calibration.
  - Airline Miles: Read-only synced API balance, expiry batches, and qualifying stats + **"手动校准"** (no WebView login on iPhone).

### I5. Lightweight Manual Creation Sheet (`+` Button — A7/A8)
- Segmented type picker: `优惠` | `跟踪任务` | `卡包权益`.
- Minimal fast-entry fields: Institution (autocomplete from `IssuerRegistry`), Title, Value/Benefit, optional Expiry/Deadline, optional Link/Voucher Code, optional Note, and **Add Photo** (Camera / Photo Library → stores in `AttachmentStore` & `attachments_json`, pinned in `pending_asset_uploads` until CloudKit ack; subtle caption *"仅作为本机与同步凭证，不触发 AI 分析"*).

### I6. iPhone Holdings & Lightweight Settings Sheet
- Quick access to Holdings catalog (view/add/edit cards & `catalog_initialized`), CloudKit Sync status & On/Off toggle (with clear warning that disabling sync clears iPhone reminders without deleting Mac data), Notification preferences (Primary device & Quiet hours), and Offline Attachment Cache size + Evict Cache button (never deletes Mac/iCloud master originals).

---

## 5. Required Edge-Case & State Designs

Please include visual states for every primary screen:
- **Empty States:** Valid empty Today; empty Discovery before first scan; empty search results with clear-filter action; uninitialized Holdings nudge.
- **Loading & Progressive Backfill:** Non-blocking live + backfill progress strip on Mac; lazy `CKAsset` poster download placeholder on iPhone.
- **Offline & Degraded States:** Offline iPhone banner (all local browse/search/manual actions remain enabled); Mac `oMLX` offline notice (SMS capture continues cleanly); Airline `sessionNeedsReauth` warning (distinct from zero balance!).
- **Error States:** Clear separation between *missing permission (FDA)*, *AI unavailable*, and *CloudKit outage*—never display a failed fetch as `0` balance.

---

## 6. Expected Designer Deliverables

1. **Design Tokens & Component Kit (Figma / Sketch):**
   - Light & Dark Liquid Glass material specs, semantic color tokens, SF Pro / PingFang SC typography scale (with tabular numeral styles), concentric radius scale, and reusable components (Offer Card, Fit Badge, Shared Pool Card, Voucher Credential Sheet, Evidence Timeline Row, Floating Action Bar, Toast Undo Capsule).
2. **macOS Key Artboards (1440×900 & 1100×760 narrow adaptive):**
   - Today (with `Needs Confirmation` card), Discovery + Offer Detail + Trailing Evidence Inspector, Tracking (List + Month Calendar), Benefits (By Expiry + By Card with Shared Pool & Airline card), Holdings, MenuBarExtra Popover, Focused Mac Import Sheet, Onboarding, and Settings (Sync & 7-Day Backup tab).
3. **iOS Key Artboards (iPhone 17 Pro 402×874, Light + Dark):**
   - Today, Discovery (with `.searchable(tokens:)` active), Offer Detail (with Floating Liquid Glass Action Bar & Poster Viewer), Tracking (List + Compact Calendar), Benefits (By Expiry + Voucher Credential/QR Sheet + Shared Pool Usage Sheet), Manual Create Sheet (with Photo Attachment), and Toast Undo overlay.
4. **Interactive Prototype / Motion Notes:**
   - iOS Floating Tab Bar scroll minimization, Liquid Glass sheet/popover morphing, swipe-action thresholds (no destructive full swipe), and Toast Undo entrance/exit timing.
