# UI Design Specification (MVP v0.1)

> **Superseded.** The [native experience requirements](product/Experience.md) in the [Rewards Filter PRD](PRD.md) replace this earlier interface specification.

This specification reflects the implemented native macOS SwiftUI interface built strictly with **standard Apple macOS 26/27 Liquid Glass controls** and the **Campaign (`活动`) vs. Reward (`奖励`)** dual-track workflow.

---

## 1. Product Overview & Design Principles

- **Form Factor**: Pure **macOS-only** desktop application (Three-Column Main Window, `MenuBarExtra(.window)` popover, and standard tabbed `Settings` window).
- **Focused Scope**: Promotions from **Banks**, **Card Networks** (Amex / Visa / Mastercard / JCB / UnionPay), **All Payment Platforms** (WeChat Pay, Alipay, UnionPay Cloud QuickPass, Douyin Pay, JD Pay, Meituan Pay, Apple Pay, etc.), and **Airlines**.
- **Core UX Principles**:
  1. **Calm First-Party macOS Aesthetics**: Modeled on Apple Mail, Notes, and Reminders (`.windowToolbarStyle(.unified)`, `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)`, native `.glass` / `.glassProminent` buttons) — zero custom shaders, zero neon glow, zero web-app card boxes.
  2. **Clear Split Between Campaigns & Rewards**: Instant-claim **Rewards** stay ultra-fast to copy/scan/mark used; multi-day or recurring **Campaigns** surface progress bars, tiers, screenshot progress parsing, and payout timing.
  3. **Dynamic Sidebar Grouping**: Institution tabs under `银行`, `卡组织`, `支付平台`, and `航司` appear and disappear automatically based on discovered items.
  4. **Safe, Smooth Daily Triage**: Automatic selection advance after marking used/completed/deleted, overflow menu protection + 5-second Undo toast on delete, and clean separation between blank `+` import and explicit `⌘⇧V` clipboard paste.

---

## 2. View Inventory (6 Core Views)

| # | View | Presentation | Primary Function |
|---|---|---|---|
| 1 | **Onboarding Wizard** | Compact 3-step Sheet (`640 × 470pt`) | Product intro, FDA 3-step guide (with skip), AI engine confirmation |
| 2 | **Main Workspace** | Three-column `NavigationSplitView` (min `980 × 640pt`) | Dual-track smart views + dynamic institution sidebar, Mail-style list, Campaign/Reward detail workspace |
| 3 | **Menu Bar Companion** | Status bar SF Symbol + `340pt` window popover | Monitoring toggle, `粘贴剪贴板并扫描 (⌘⇧V)`, top 5 active items with inline Mark Used / Complete |
| 4 | **Quick Import Sheet** | In-window Sheet (`540 × 470pt`) + full-window drop overlay | Blank canvas (`+`) or clipboard preload (`⌘⇧V`), multi-image + text drop, automatic multi-offer card splitting (`savedMultiple` summary), duplicate merge & non-deal recovery |
| 5 | **Manual Rescan Sheet** | Grouped Form Sheet (`520 × 490pt`) | `24h` / `7d` / `30d` / `90d` / `1 Year` / `All Time` / `Custom` range, scan mode, message count & ETA |
| 6 | **Scan Log & Preferences** | Scan Log inside Main Window; Settings in 4-tab window (`620 × 480pt`) | Audit/recover ignored or failed messages; configure Messages, real `SMAppService` Launch at Login, AI engine + Cloud privacy alert, domains & export/reset |

---

## 3. Detailed View Specifications

### Main Workspace — Left Column (Sidebar, `195–260pt`)

- **Isolated Outline List (`SidebarListView`)** (single-line `.lineLimit(1)` labels, decoupled from scan progress ticks):
  - **Smart Views (`智能视图`)**: `待领奖励` (active reward count badge), `进行中活动` (active campaign count badge), `即将过期` (48h badge), `已完成 / 已使用`, `全部优惠`.
  - **Dynamic Sections** *(shown only when non-empty)*: `银行`, `卡组织`, `支付平台`, `航司` — each institution row displays its active item count badge.
  - **Management (`管理`)**: `识别失败` *(appears dynamically with exact SQLite count badge whenever failed messages exist, providing one-click `全部重试`, per-item re-analysis, manual recovery, and `标为已核对`)*, `扫描记录`, `已过期`.
- **Isolated Footer (`SidebarFooterView`)** *(sits below `List` outside `NSOutlineView`)*:
  - Compact single-layer Liquid Glass `ScanProgressCard` (spinner + single-line `正在扫描` + borderless Pause/Cancel buttons, linear `ProgressView`, monospaced `completed / total` and `发现 X 条`).
  - Status dot + `监控中 · 本机 Apple AI` + `SettingsLink` gear icon.

### Main Workspace — Middle Column (Deal List, `300–430pt`)

- **Inline Top Banner Slot** (`WorkspaceBannerStack` inside the column `VStack`, avoiding dynamic `.safeAreaInset` mutation on `NavigationSplitView`): Compact two-row `SystemStatusBanner` (full wrapped copy + right-aligned action buttons, zero truncation) for missing FDA, Apple AI issues, or sustained network errors (`≥ 5` consecutive failures).
- **Inline Type Segmented Bar**: Shown inside `全部优惠`, `即将过期`, `已完成 / 已使用`, `已过期`, and individual institution tabs (`全部` / `活动` / `奖励`).
- **Unified Toolbar**: Filter/Sort `Menu` (includes `隐藏已完成 / 已使用` toggle on overview & institution tabs), `重扫` (`⌘R`), blank `+` (`新建录入`), and `.searchable` field.
- **Native Mail-Style Rows** (`.listStyle(.inset)`, fixed `18pt` header height and `72pt` minimum row height to prevent row collapse during high-speed insertions):
  - *Reward Row*: `gift` icon + `issuerName` + `ExpiryBadge` (or green `已使用` / hover `已使用` & `忽略`), 1–2 line title, benefit summary, source & relative time.
  - *Campaign Row*: `flag.2.crossed` accent icon + `issuerName` + recurrence/stage capsule (e.g., `每月 · 进行中` / `待发奖`), title, **inline thin `ProgressView` bar** (`¥12,450 / ¥20,000`), and hover quick `完成` action.
- **Selection Continuity**: Switching tabs auto-selects the first matching row; marking an item used/completed or deleting smoothly advances selection to the next remaining row.

### Main Workspace — Right Column (Detail Workspace)

- **Quiet Empty Placeholder**: Subtle SF Symbol + `选择左侧优惠查看详情` (no duplicate CTA button competing with the list pane).
- **Uncluttered Top Toolbar**: Only 4 clean actions — primary `标为已使用 / 标为完成` toggle (green checkmark when done), `编辑`, `重新分析` popover (optional engine override + hint), and `更多` (`ellipsis.circle`) overflow menu (`忽略` / `删除`).
- **Header**: Clickable `活动 ⇄ 奖励` pill menu for instant type correction, `issuerName · domain`, status/review capsules, bold title, accented benefit summary, recurrence/period info, start/expiry countdown, and collapsible `AI 判断理由 · 置信度`.
- **Campaign-Only Section 1 — Activity Progress (`活动进度`)**:
  - Contextual 4-stage segmented `Picker` (`待报名` / `进行中` / `待发奖` / `已完成`) inside the card top.
  - Prominent progress readout (`¥12,450 / ¥20,000` + percentage) + linear progress bar + `开启下一期` button for recurring campaigns.
  - Clickable multi-tier milestone chips (`¥5,000 · 多倍积分券`, `¥20,000 · 30元刷卡金`).
  - Action strip: **`直接改 / 记一笔`** popover (set exact value or `+` delta), **`粘贴截图 / 文本更新进度`** sheet (`ProgressImportSheet` — preloads clipboard only if an image is present, runs AI Vision+OCR progress extraction), and **`一键达标`**.
  - Collapsible `进度更新记录` showing manual, screenshot-parsed, and auto-completed entries with per-entry delete.
- **Campaign-Only Section 2 — Reward & Payout (`奖励与发放`)**:
  - Displays `达标奖励`, `发放时间 / 领取说明`, clickable `关联已收到的奖励` jump cards, and a prominent green **`已到账 · 完成活动`** button when in `待发奖`.
- **Redemption Entries (`领取与使用入口` / `报名与参与入口`)**:
  - Monospace coupon codes/passphrases with `.glassProminent` `复制` → green `已复制 ✓`.
  - Links displaying hostname + path + orange `短链接 · 打开前请核对` notice + copy & `打开链接`. On **single-link** items without a poster image, an inline **`88 × 88pt` scannable QR card** (`手机扫码`, click to enlarge) is rendered directly on the right side of the Redemption card for zero-click phone scanning; multi-link items provide a per-row native `qrcode` popover button (`CIQRCodeGenerator`).
  - Embedded QR codes and poster/instruction images rendered directly as scannable thumbnails + `放大扫码` (`ImageLightboxSheet`) + decoded link actions.
  - Single concise `参与方式` note row (no artificial numbered step lists).
- **Conditions & Original Source**: Bulleted terms list; image thumbnails + OCR toggle; `SelectableTextView` with floating Liquid Glass `仅扫描选中文本` capsule; collapsible `关联的重复推送 (N)`.
- **Undoable Delete Toast**: Deleting any item presents a bottom Liquid Glass capsule (`已删除「…」 [撤销]`) for 5 seconds.

### Preferences (`SettingsView`, 4 Tabs)

- `信息来源`: Messages monitoring toggle, live FDA status + `打开系统设置` + `重新检测`, real `SMAppService.mainApp` `开机自动启动` toggle.
- `AI 引擎`: On-device Apple AI (default offline), Apple PCC (macOS 27+), and Cloud/LAN AI API with automatic local/LAN network indicator (green badge, optional API key) vs. mandatory **Red Privacy Risk Callout** + first-time confirmation alert for public Cloud APIs, Keychain-backed `SecureField`, configurable **批量扫描并发数 (`1–32 路`)** and **快筛每批条数 (`1–24 条/批`)** steppers, and `测试连接`.
- `关注偏好`: 4 domain toggles (`银行`, `卡组织`, `支付平台`, `航司`), natural-language preference editor, excluded keywords.
- `通知与数据`: New-deal & expiry lead-time notifications, SQLite file size, `导出 JSON` / `导出 Markdown`, `清空已过期`, and confirmed `重置全部数据`.
