# UI Design Specification (MVP v0.1)

This specification reflects the finalized, implemented native macOS SwiftUI interface built strictly with **standard Apple macOS 26/27 Liquid Glass controls**.

---

## 1. Product Overview & Design Principles

- **Form Factor**: Pure **macOS-only** desktop application (no mobile companion), consisting of a **Three-Column Main Window**, a **Menu Bar Extra (`window` popover)**, and a standard tabbed **Preferences (`Settings`)** window.
- **Scope**: Focused on promotions from **Banks & Card Networks** (including Amex/Visa/Mastercard/JCB), **Four Payment Platforms** (`微信支付`, `支付宝`, `抖音支付`, `云闪付`), and **Airlines**.
- **Core UX Principles**:
  1. **Calm First-Party Aesthetics**: Modeled strictly on Apple Mail, Notes, and Reminders on macOS 26/27 — zero custom shaders, zero neon glow, zero web-app card boxes, zero third-party brand logo clutter.
  2. **Dynamic Sidebar Discovery**: Institution tabs appear and disappear automatically under `银行`, `支付平台`, and `航司` as real deals are found or cleared.
  3. **Action-First Detail & Zero-Disturbance Completion**: Redemption entries (copyable code/passphrase, link, steps) take top visual priority, and one-click **Mark as Used (`标为已使用`)** removes used offers from active workflows and cancels reminders.
  4. **Transparent Permissions & Privacy**: Full Disk Access (FDA) status and the boundary between offline Apple AI vs. Cloud API data transmission remain unmistakable without modal deadlocks.

---

## 2. Visual Language & Standard Apple Liquid Glass Rules

- **Standard macOS Window & Toolbar**:
  - `.windowToolbarStyle(.unified)` + `.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)` over a balanced three-column `NavigationSplitView`.
  - Standard `.searchable(placement: .toolbar)` and `.toolbar` buttons let macOS render cohesive floating Liquid Glass pill groups automatically.
- **Two-Layer Material Discipline (No Glass-on-Glass)**:
  - Liquid Glass is reserved for system navigation/floating chrome: sidebar, floating toolbar items, `.buttonStyle(.glass)` / `.glassProminent` action buttons, the compact sidebar `ScanProgressCard`, the floating text-selection `Scan Selection` capsule, toast capsule, drop overlay, and Menu Bar popover.
  - List rows, detail reading canvases, grouped redemption panels, and Settings forms use calm, high-contrast native system surfaces in both **Light** and **Dark** modes.
- **Typography & Semantic Color**:
  - Standard **SF Pro / PingFang SC** styles, **Tabular Figures** (`.monospacedDigit()`) for counts, amounts, and countdowns, **Monospace** for coupon codes/passphrases, and monochrome **SF Symbols**.
  - Semantic accents stay restrained: **Red** (expiring today / error / Cloud API privacy risk), **Orange** (expiring within 72h / `待核对` / missing FDA), **Green** (marked `已使用` / `已复制` / Apple AI ready), **Neutral Gray** (`已过期` / `已忽略` / metadata).
- **Standard System Motion**: Uses native SwiftUI `.smooth` / `.snappy` springs and `.contentTransition(.symbolEffect(.replace))` (automatically honoring macOS `Reduce Motion`).

---

## 3. View Inventory (6 Core Views)

| # | View | Presentation | Primary Function |
|---|---|---|---|
| 1 | **Onboarding Wizard** | Compact 3-step Sheet (`640 × 470pt`) | Product intro, FDA 3-step setup (with skip option), AI engine confirmation |
| 2 | **Main Workspace** | Three-column `NavigationSplitView` (min `980 × 640pt`) | Dynamic institution sidebar, Mail-style deal list, redemption detail workspace |
| 3 | **Menu Bar Companion** | Status bar SF Symbol + `340pt` window popover | Monitoring switch, one-click clipboard paste scan, top 5 urgent deals with quick Mark Used |
| 4 | **Quick Import Sheet** | In-window Sheet (`540 × 470pt`) + full-window drop overlay | Paste/drop text & multiple images, inline progress, duplicate merge & non-deal recovery |
| 5 | **Manual Rescan Sheet** | Grouped Form Sheet (`520 × 490pt`) | `24h` / `7d` / `30d` / `90d` / `1 Year` / `Custom` range, mode selector, count & ETA estimate |
| 6 | **Scan Log & Preferences** | Scan Log inside Main Window; Settings in tabbed window (`620 × 480pt`) | Audit & recover ignored/failed messages; configure Messages, AI engine + Cloud privacy alert, domains & data |

---

## 4. Detailed View & Component Specifications

### View 1: Onboarding Wizard

- **Step 1 — Welcome**: App glyph, concise bank/payment/airline scope statement, 3 feature highlights (`自动监听 macOS「信息」`, `随时粘贴文字或海报截图`, `默认使用本机 Apple AI`).
- **Step 2 — Connect Messages (FDA)**: 3-step numbered guide for granting Full Disk Access, `打开系统设置` + `重新检测` + live status indicator, and secondary `暂不授权，先用粘贴录入` bypass.
- **Step 3 — Confirm AI Engine**: Segmented choice between **本机 Apple AI（免费 · 离线 · 推荐）** (with live model & vision availability readout) and **自定义云端 AI API** (with inline red privacy risk warning, provider/model/Keychain API key fields, and `测试连接`).

### View 2: Main Workspace (Three-Column `NavigationSplitView`)

**Left Column — Sidebar (`195–260pt`)**
- **Smart Views (`智能视图`)**: `待查看` (unread badge), `即将过期` (48h badge), `待使用` (unused badge), `已使用`, `全部优惠`.
- **Dynamic Institution Sections** *(each section appears only when non-empty and updates live)*:
  - `银行`: Dynamically populated per discovered bank / card network (e.g., `招商银行`, `中国银行`, `兴业银行`, `美国运通`) with active unused count badges.
  - `支付平台`: Dynamically populated among `微信支付`, `支付宝`, `抖音支付`, `云闪付`.
  - `航司`: Dynamically populated per discovered airline (e.g., `中国国航`, `南方航空`, `东方航空`).
- **Management (`管理`)**: `扫描记录`, `已过期`.
- **Bottom Safe-Area Inset**:
  - **Compact Liquid Glass `ScanProgressCard`** (shown only while scanning): Single-layer `RoundedRectangle(cornerRadius: 14)` `.glassEffect(.regular)` card containing Line 1 (spinner + single-line `正在扫描` + right-aligned borderless Pause/Cancel icons — zero button fusion), Line 2 (thin linear `ProgressView`), Line 3 (monospaced `completed / total` + `发现 X 条`).
  - Quiet bottom status line: colored status dot + `监控中 · 本机 Apple AI` (or `未授权信息权限`) + `SettingsLink` gear icon.

**Middle Column — Deal List (`300–430pt`)**
- **Top-Pinned Non-Blocking Banner Slot** (`.safeAreaInset(edge: .top)`): Hosts compact two-row `SystemStatusBanner` cards (Row 1: icon + full wrapped message with zero truncation; Row 2: right-aligned action buttons) for missing FDA, unavailable Apple AI, or runtime errors.
- **Unified Toolbar**: Native filter/sort `Menu`, `重扫` (`⌘R`), `粘贴录入` (`⌘⇧V`), and `.searchable` field.
- **Apple Mail–Style Native List Rows** (`.listStyle(.inset)`, no bordered card boxes):
  1. Unread dot (if unread & unused) + domain SF Symbol + `issuerName` + optional amber `待核对` capsule + right-aligned `ExpiryBadge` (or green `已使用` label, or hover quick actions `已使用` / `忽略`).
  2. Headline (up to 2 lines; subtle strikethrough & muted text when `已使用`).
  3. One-line `benefitSummary` or primary condition.
  4. Footer caption: domain · source kind · relative timestamp.
  5. Context menu: `标为已使用` / `恢复为待使用` / `忽略此优惠`.

**Right Column — Detail & Redemption Workspace**
- **Quiet Empty Placeholder**: When nothing is selected, displays only a subtle tag SF Symbol + quiet caption `选择左侧优惠查看详情` (never duplicates the middle column's primary CTA button).
- **Detail Toolbar**: Centered native segmented `Picker` (`待使用` / `已使用` / `已忽略`) + right-side quick **`标为已使用` / `已使用`** toggle button (green when used), `编辑`, `重新分析` (popover with temporary engine override & custom hint), and `删除`.
- **Content Hierarchy**:
  1. Optional `已更新识别结果 · 撤销` info banner after single-item re-analysis.
  2. **Header**: `issuerName` · `domain`, status/review capsules, bold title, accented benefit summary block, start/expiry timestamps & countdown (`未注明截止时间` when absent), collapsible `AI 判断理由 · 置信度`.
  3. **Redemption Entries (`参与入口` — highest visual weight)**: Clean grouped list with hairline dividers — monospace coupon codes/passphrases + `.glassProminent` `复制` → green `已复制 ✓`; links displaying full hostname + path + orange `短链接 · 打开前请核对` caution + native `qrcode` popover button + copy & `打开链接`; embedded QR codes or poster/instruction images rendered directly with a scannable thumbnail + `放大扫码` (plus decoded link actions when a QR payload is detected); and a single concise `参与方式` note row (no artificial numbered step breakdown).
  4. **Terms & Conditions (`使用条件与限制`)**: Clean bulleted list.
  5. **Original Source & Traceability (`原始信息与溯源`)**: Image thumbnail strip (click opens `ImageLightboxSheet`) + optional OCR toggle; native selectable `NSTextView` (`SelectableTextView`) revealing a floating Liquid Glass `仅扫描选中文本` capsule whenever text is highlighted; collapsible `关联的重复推送 (N)`.

### View 3: Menu Bar Companion (`MenuBarExtra(.window)`, `340pt`)

- Header: Monitoring status dot/title + native switch `Toggle` + `打开主窗口` icon button.
- Actions: Prominent `.glassProminent` `粘贴剪贴板并扫描 (⌘V)` + `.glass` `拖入文本或海报录入`.
- Quick List: Up to 5 unread/expiring unused deals, each with an inline one-click `标为已使用` checkmark button.
- Footer: `立即扫描` button + active AI engine label.

### View 4: Quick Import Sheet (`540 × 470pt`) & Global Drop Overlay

- Dropping image/text files anywhere over the main window displays a centered translucent Liquid Glass prompt (`松开以扫描优惠`).
- Sheet supports multi-image horizontal removable thumbnail strip + multi-line text editor + `读取剪贴板` / `选择图片` buttons + optional `来源备注` + engine privacy caption + `开始识别` (`⌘↩`).
- Transitions in-place to loading state, auto-dismiss on new save, side-by-side duplicate merge comparison (`合并到已有活动` / `作为独立条目保存`), non-deal reasoning with `仍强制收录`, or retryable error view.

### View 5: Manual Rescan Sheet (`520 × 490pt`)

- Grouped native Form: Messages FDA status; segmented time range (`24 小时` / `7 天` / `30 天` / `90 天` / `1 年` / `自定义` with date pickers); radio scan mode (`含此前判定非优惠项` default, `仅未扫描与失败项`, `全量重新分析`); dynamic message count + estimated on-device duration (and Cloud API cost/privacy warning when applicable).

### View 6: Scan Log & Preferences

- **Scan Log**: In-window list with segmented outcome filter (`全部` / `已收录` / `判定非优惠` / `识别失败`) + detail inspector with engine/hint `重新分析` and one-click `捞回为优惠`.
- **Preferences (`620 × 480pt`, 4 Tabs)**:
  - `信息来源`: Auto-monitoring toggle, FDA status + `打开系统设置` + `重新检测`, Launch at Login, full-scan explanation.
  - `AI 引擎`: Radio selector (`本机 Apple AI` default offline / `Apple 私有云计算` / `用户自配云端 AI API`), live availability status, mandatory **Red Privacy Risk Callout** + first-time confirmation alert for Cloud API, provider presets (`OpenAI 兼容接口` / `Anthropic` / `Google Gemini`), Keychain-backed `SecureField`, and `测试连接`.
  - `关注偏好`: Toggles for the 3 domains (`银行`, `支付平台`, `航司`) + natural-language preference editor + excluded keywords field.
  - `通知与数据`: New-deal notifications toggle, expiry reminder lead time (`提前 24 小时` / `提前 3 小时` / `关闭`), SQLite size display, `导出 JSON`, `导出 Markdown`, `清空已过期`, and confirmed `重置全部数据`.

---

## 5. Full State Coverage

- **Loading**: Local toolbar spinner during single-item/snippet re-analysis (existing content stays visible); centered inline spinner in Quick Import; compact sidebar `ScanProgressCard` for batch rescans.
- **Empty**: Standard `ContentUnavailableView` for first-launch empty list, search mismatch, empty `已使用`, empty `即将过期`, and empty `扫描记录`; quiet minimal placeholder for unselected detail pane.
- **Missing / Revoked FDA**: Top-pinned two-row amber `SystemStatusBanner` (`打开系统设置` + `重新检测`); paste/drop import remains fully usable.
- **Errors**: Dismissible top red error banner for global engine/read failures; individual message errors (including on-device guardrail refusals) never halt batch scans and are logged under `扫描记录 → 识别失败`.
- **Recognition Edge Cases**: Low confidence or unverified code/link displays amber `待核对`; shortened URLs show orange `短链接 · 打开前请核对`; used items display green `已使用` and strikethrough in archive views.
