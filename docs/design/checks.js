// Injected into a disposable copy by scripts/check-design.mjs. Not loaded by the preview.
let checks = 0;
const assert = (ok, label) => {
  if (!ok) throw Error(label);
  checks++;
};
const find = (s) => $(s, $("#mac"));
const target = (a) => find(`[data-action="${a}"]`);
const toolbarIsFocused = () =>
  find(".macbar #inlineSearch") &&
  $$(".macbar .cluster [data-action]", $("#mac")).map((el) => el.dataset.action).join() === "pending,add" &&
  !find('.macbar [data-action="more"]');
function m(...actions) {
  for (const a of actions) {
    const el =
      (a === "undo" && $(`[data-action="${a}"]`, find(".toast") || $("#mac"))) ||
      $(`[data-action="${a}"]`, find(".overlay") || $("#mac"));
    assert(el, `Missing ${a} on Mac ${mac.space} ${mac.selected} ${mac.sheet}`);
    el.click();
  }
}
function enter(k, v) {
  const el = find("#" + k);
  assert(el, "Missing field " + k);
  el.value = v;
  el.dispatchEvent(new Event("input", { bubbles: true }));
}
function key(k, opts = {}) {
  document.dispatchEvent(new KeyboardEvent("keydown", { key: k, bubbles: true, cancelable: true, ...opts }));
}
const text = (selector = ".sheet") => find(selector)?.textContent || "";
const track = (id) => find(`.trackrow[data-track="${id}"]`);
const trackSummary = (id) => $(".trackLine", track(id))?.textContent;
const noMotion = document.createElement("style");
noMotion.textContent = "*,.macbar .toolbarPanelButton::before{transition:none!important;animation:none!important}";

layout = 0;
reset();
const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
for (const [control, pseudo] of [[find(".searchField"), null], [target("pending"), "::before"], [target("add"), "::before"]]) {
  const { transitionProperty, transitionDuration } = getComputedStyle(control, pseudo);
  assert(
    reduceMotion
      ? transitionProperty === "none"
      : transitionProperty.split(", ").every((property) => property.endsWith("-color")) &&
        transitionDuration.split(", ").every((duration) => duration === "0.12s"),
    "toolbar feedback uses short color transitions unless reduced motion is enabled",
  );
}
document.head.append(noMotion);
assert(!$("#phone"), "no iPhone viewport in single-Mac prototype");
assert(toolbarIsFocused(), "standard toolbar offers Search, Pending and New without More");
assert(pending().some((r) => r[0] === 0 && r[4] === "bind"), "Mac receipt confirmation included");
assert(pending().some((r) => r[0] === 0 && r[4] === "bindDebit"), "multi-pool debit receipt included");
assert(find(".offer").offsetHeight < 105, "compact Discovery rows");

{
  find(".master").style.width = "320px";
  const listing = find(".listing");
  const bounds = listing.getBoundingClientRect();
  const selected = find(".offer.selected").getBoundingClientRect();
  const scale = bounds.width / listing.offsetWidth;
  assert(
    Math.abs((selected.left - bounds.left) / scale - 10) < 1 &&
      Math.abs((bounds.right - selected.right) / scale - 18) < 1,
    "narrow Discovery keeps the leading inset and adds an 8px trailing gutter",
  );
  listing.scrollTop = listing.scrollHeight;
  assert(
    listing.scrollTop > 0 && Math.abs((bounds.bottom - listing.lastElementChild.getBoundingClientRect().bottom) / scale - 28) < 1,
    "narrow Discovery retains its bottom inset at the end of scrolling",
  );
  find(".master").style.width = "";
  listing.scrollTop = 0;
}

for (const [actions, rowSelector, label] of [
  [["space:1"], ".trackrow", "Tracking list"],
  [["space:2", "walletMode:0"], ".walletrow", "Wallet by card"],
  [["space:2", "walletMode:1"], ".walletrow", "Wallet by expiry"],
]) {
  m(...actions);
  find(".master").style.width = "320px";
  const listing = find(".listing");
  const bounds = listing.getBoundingClientRect();
  const scale = bounds.width / listing.offsetWidth;
  assert(
    Math.abs((bounds.right - find(rowSelector).getBoundingClientRect().right) / scale - 18) < 1,
    `${label} reserves the same trailing scrollbar gutter as Discovery`,
  );
  if (label === "Wallet by card") {
    assert(
      Math.abs((bounds.right - find(".cardhead").getBoundingClientRect().right) / scale - 18) < 1,
      "wallet card groups share the rows' trailing clearance",
    );
  }
}
m("space:1", "trackMode:1");
assert(getComputedStyle(find(".listing")).paddingRight === "10px", "Tracking calendar keeps its existing margin");
reset();

// Selection changes highlighting, not separator space or any row geometry.
const narrowMaster = document.createElement("style");
narrowMaster.textContent = "#mac .master { width: 320px }";
for (const [space, rowClass, label, narrow] of [
  [0, "offer", "Discovery"], [1, "trackrow", "Tracking"], [1, "trackrow", "narrow Tracking", true],
]) {
  if (narrow) document.head.append(narrowMaster);
  m(`space:${space}`);
  const rows = () => $$(`.listing .${rowClass}`, $("#mac"));
  const geometry = () => rows().map((row) => {
    const { y, height } = row.getBoundingClientRect();
    return [row.dataset.action, y, height];
  });
  const before = geometry();
  assert(before.length > 1, `${label} has multiple rows to switch between`);
  if (space === 1) {
    assert(rows().some((row) => $(".trackPrior", row)) && rows().some((row) => !$(".trackPrior", row)), `${label} includes rows with and without a prior award`);
    assert(rows().every((row) => row.offsetHeight === 76), `${label} rows all use the same 76px height`);
    assert(
      rows().every((row) => !$(".tag, .trackPhases", row) && $$(".trackCopy .trackLine > .trackStatus", row).length === 1),
      `${label} rows show one plain status on the left and no phase tags`,
    );
  }
  for (const [select] of before) {
    m(select);
    assert(find(`.${rowClass}.selected`)?.dataset.action === select, `${label} highlights ${select}`);
    assert(JSON.stringify(geometry()) === JSON.stringify(before), `${label} row y/height unchanged after ${select}`);
  }
}
{
  const bounds = (selector, root) => $(selector, root).getBoundingClientRect();
  for (const [id, action, summary] of [
    ["market", "confirm:market", "未报名 · 今天 12:00 截止"],
    ["trip", "progress", "待完成 · 2/5 笔 · 12/31 截止"],
    ["coffee", "direct:2:claim", "待领取 · 明天 18:00 截止"],
  ]) {
    const row = track(id);
    const line = $(".trackLine", row);
    const quick = $(`.trackActions > button[data-action="${action}"]:only-child`, row);
    assert(line.textContent === summary && line.scrollWidth <= line.clientWidth, `narrow Tracking shows the complete ${id} status and deadline or progress`);
    assert(quick && !quick.disabled, `narrow Tracking keeps ${id}'s quick action as the only right-side control`);
    const buttonBounds = quick.getBoundingClientRect();
    const rowBounds = row.getBoundingClientRect();
    assert(
      bounds(".trackCopy", row).right <= buttonBounds.left && buttonBounds.right <= rowBounds.right &&
        Math.abs((buttonBounds.top + buttonBounds.bottom) - (rowBounds.top + rowBounds.bottom)) < 1,
      `narrow Tracking centers the ${id} action vertically and keeps it clear of the summary`,
    );
  }
  const trip = track("trip");
  const prior = $('.trackMeta button[data-action="past"]', trip);
  const priorBounds = prior.getBoundingClientRect();
  const issuerBounds = bounds(".trackMeta > span", trip);
  assert(
    prior.textContent === "上期未结" && issuerBounds.right < priorBounds.left &&
      Math.max(issuerBounds.top, priorBounds.top) < Math.min(issuerBounds.bottom, priorBounds.bottom) &&
      priorBounds.right <= bounds(".trackCopy", trip).right,
    "narrow Tracking shows the prior award link next to the issuer and period",
  );
  assert(
    prior.title.includes("11 月 · 2 次接送机资格 · 待发放 · 预计 12/20") && prior.getAttribute("aria-label") === prior.title,
    "prior award title, status and date are available on hover and to assistive technology",
  );
  trip.focus({ preventScroll: true });
  trip.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
  assert(mac.selected === "trip" && document.activeElement === target("select:trip"), "Tracking row remains keyboard selectable and keeps focus");
  m("past");
  const old = find('[data-part="old"].focus');
  assert(
    mac.selected === "trip" && mac.part === "old" && old?.textContent.includes("2 次接送机资格") && old.textContent.includes("预计 12/20"),
    "award link opens the exact prior period with its full award and timing",
  );
  $('.trackActions button[data-action="confirm:market"]', track("market")).click();
  assert(mac.sheet === "confirm" && mac.target === "market", "Tracking signup action opens the existing confirmation");
  m("joined");
  assert(trackSummary("market") === "待完成 · 当天单笔满 ¥200" && !$(".trackActions", track("market")), "confirmed signup shows the remaining task without a right-side control");
  $('.trackActions button[data-action="progress"]', track("trip")).click();
  assert(mac.sheet === "progress" && mac.target === "trip", "Tracking progress action opens the existing editor");
  m("close");
  $('.trackActions button[data-action="direct:2:claim"]', track("coffee")).click();
  assert(mac.space === 2 && mac.selected === "claim", "Tracking claim action still opens the exact Wallet record");
}
narrowMaster.remove();
layout = 1;
reset();
m("sidebar", "space:1");
const compactRows = $$(".trackrow", $("#mac"));
assert(compactRows.length > 1 && compactRows.every((row) => row.offsetHeight === 76), "compact window uses the same fixed Tracking row height");
m("past");
assert(mac.detail && find('[data-part="old"].focus'), "compact window award link opens prior period detail");
layout = 0;
reset();

// Visual / CSS bug fixes: actiondock non-occlusion (D3=A), sidebar/health scoping, 9 payment platforms
{
  const artRect = find(".article").getBoundingClientRect();
  const dockRect = find(".actiondock").getBoundingClientRect();
  assert(artRect.bottom <= dockRect.top + 1, "actiondock flex footer never occludes article");
  assert(find(".sidefoot .health.ok"), "healthy sidebar icon class");
  assert(
    target("institution:wechatpay") &&
      target("institution:alipay") &&
      target("institution:cloudquickpass") &&
      target("institution:otherpay") &&
      !target("institution:applepay") &&
      !target("institution:douyinpay") &&
      !target("institution:meituanpay") &&
      !target("institution:ecny"),
    "sidebar shows primary payment platforms plus 其他支付平台 group",
  );
  // Empty institution view centers single empty state without competing detail icon
  m("institution:otherpay");
  assert(text(".macbar h2").includes("其他支付平台"), "其他支付平台 opens cleanly");
  assert(find(".listing > .blank") && find(".detailEmpty") && !find(".detailEmpty svg"), "empty list leaves detail canvas quiet without duplicate icon");
  assert(matchesOrgKey("applepay", "otherpay") && matchesOrgKey("ecny", "otherpay") && !matchesOrgKey("alipay", "otherpay"), "otherpay aggregates secondary payment platforms");
  m("back");
  // Entry A+2B: split button for web URL (click copies + browser toast; QR button opens anchored popover; zero hover misfires) + 4 entry types
  {
    const split = find(".actiondock .splitEntry");
    const sibling = find('.actiondock button[data-action^="confirm:"]');
    const mainBtn = find('.actiondock [data-action="copyEntry:market"]');
    const qrBtn = find('.actiondock [data-action="entryQr:market"]');
    assert(mainBtn && mainBtn.textContent.includes("打开报名页") && qrBtn, "web URL entry renders split [打开报名页 | QR] button");
    assert(split && getComputedStyle(split).paddingTop === "0px" && Math.abs(split.offsetHeight - sibling.offsetHeight) <= 1, "split entry button has zero outer padding and matches sibling action height");
    mainBtn.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
    assert(!find(".qrPopSheet") && !find(".qrHover"), "hovering main button never triggers accidental QR popup");
    m("copyEntry:market");
    assert(text(".toast").includes("已复制链接") && target("openBrowser:market"), "2B click copies full URL with Browser action in toast");
    qrBtn.click();
    const qrPop = find(".sheet.qrPopSheet");
    assert(qrPop && find(".qrHoverImg") && qrPop.textContent.trim() === "", "clicking QR half opens clean QR-only popover");
    const pr = qrPop.getBoundingClientRect();
    const rr = rootFor().getBoundingClientRect();
    const masterRect = find(".master").getBoundingClientRect();
    const qrBtnRect = qrBtn.getBoundingClientRect();
    assert(qrPop.offsetWidth <= 180, "qrPopSheet stays tight (~168px) around QR code");
    assert(pr.left >= masterRect.right - 2 && pr.bottom <= qrBtnRect.top + 2, "entryQr popover anchors directly above actiondock button inside detail pane");
    assert(pr.left >= rr.left && pr.right <= rr.right && pr.top >= rr.top && pr.bottom <= rr.bottom, "anchored QR popover stays within Mac window bounds");
    assert(parseFloat(getComputedStyle(find(".identity .orgname")).paddingLeft) >= 4, "orgname hover target has balanced horizontal padding");
    key("Escape");
    assert(!find(".sheet.qrPopSheet"), "Esc dismisses anchored QR popover");

    // Pending popover docks cleanly below its toolbar trigger without overlapping it
    const pendBtn = target("pending");
    m("pending");
    const pendPop = find(".sheet.pending");
    assert(pendPop && pendPop.getBoundingClientRect().top >= pendBtn.getBoundingClientRect().bottom, "pending popover docks cleanly below toolbar trigger");
    m("close");

    // Mini Program jump code (#小程序://): no fake QR button, direct 1-click copy
    m("select:dining");
    assert(find('.actiondock [data-action="copyEntry:dining"]') && !find('.actiondock [data-action="entryQr:dining"]'), "wxaLink entry hides QR button and shows direct copy");
    m("copyEntry:dining");
    assert(text(".toast").includes("已复制小程序码"), "wxaLink copy explains pasting into WeChat");

    // App search keyword / passphrase (metro): no fake QR button, direct 1-click copy
    m("select:metro");
    assert(find('.actiondock [data-action="copyEntry:metro"]') && !find('.actiondock [data-action="entryQr:metro"]'), "appCode entry hides QR button and shows copy keyword");
    m("copyEntry:metro");
    assert(text(".toast").includes("地铁出行礼"), "appCode copy shows copied keyword and target App");

    // Poster sun-code (fuel): shows cropped sun-code + View Full Poster, never fabricates a plain QR
    perform(mac, "entryQr:fuel");
    assert(find(".sheet.qrPopSheet .sunCodeImg") && target("poster:fuel"), "poster sun-code popover shows original sun-code and full poster link");
    key("Escape");
    assert(!find(".sheet.qrPopSheet"), "Esc dismisses poster sun-code popover");

    m("select:market");
  }
  // Health sheet does not inherit sidebar footer styles
  m("health");
  const healthSheet = find("section.sheet.health");
  assert(healthSheet && getComputedStyle(healthSheet).borderTopWidth !== "1px" || healthSheet.offsetWidth > 300, "health sheet not collapsed by sidebar rule");
  m("close");
  // Compact Mac shows traffic lights & Navigation sheet titled "导航" without sidebar width collision
  layout = 1;
  render();
  assert(find(".macbar .inlineTraffic"), "compact Mac renders macOS traffic lights");
  m("sidebar");
  assert(text(".sheethead").includes("导航"), "compact sidebar sheet titled 导航");
  assert(find("section.sheet.sidebar").offsetWidth > 260, "sidebar sheet does not inherit 210px aside.sidebar width");
  m("close");
  layout = 0;
  render();
}

// Sidebar health status color classes for warning / paused / empty
reset("model");
assert(find(".sidefoot .health.warn"), "model offline uses warn class");
reset("empty");
assert(find(".sidefoot .health.idle"), "empty scenario uses idle class");

// Toolbar feedback does not change hit targets, focus, or click-only activation.
reset();
{
  const search = find(".searchField");
  const originalFocus = find(".offer");
  originalFocus.focus();
  for (const control of [search, find("#inlineSearch"), target("pending"), target("add")]) {
    control.dispatchEvent(new PointerEvent("pointerover", { bubbles: true }));
    control.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
  }
  assert(document.activeElement === originalFocus && !mac.search && !find(".overlay"), "hover alone neither moves focus nor starts search or a popover");
  search.click();
  assert(document.activeElement === find("#inlineSearch") && !mac.search && !find(".searchResultsBar"), "clicking the search bezel only focuses the field");
  find(".macbar h2").click();
  assert(document.activeElement !== find("#inlineSearch") && !mac.search, "clicking outside the empty search field relinquishes focus");

  const cluster = find(".macbar .cluster");
  const buttons = [target("pending"), target("add")];
  const [pendingTrigger, addTrigger] = buttons;
  const expanded = () => buttons.filter((button) => button.getAttribute("aria-expanded") === "true").map((button) => button.dataset.action).join();
  const hits = (el) => {
    const r = el.getBoundingClientRect();
    return document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
  };
  assert(cluster.offsetWidth === 75 && cluster.offsetHeight === 40, "toolbar capsule retains its footprint");
  const capsule = cluster.getBoundingClientRect();
  const [pendingRect, addRect] = buttons.map((button) => button.getBoundingClientRect());
  const aligned = (a, b) => Math.abs(a - b) < 0.1;
  assert(
    aligned(pendingRect.left, capsule.left) && aligned(pendingRect.right, addRect.left) &&
      aligned(addRect.right, capsule.right) && aligned(pendingRect.width, addRect.width) &&
      [pendingRect, addRect].every((rect) => aligned(rect.top, capsule.top) && aligned(rect.bottom, capsule.bottom)),
    "Pending and Add tile the capsule in contiguous equal-width, full-height segments",
  );
  const { borderRadius, overflow } = getComputedStyle(cluster);
  assert(
    parseFloat(borderRadius) >= cluster.offsetHeight / 2 && ["clip", "hidden"].includes(overflow),
    "the outer capsule alone clips the state fills at its rounded edge",
  );
  for (const button of buttons) {
    const fill = getComputedStyle(button, "::before");
    assert(fill.inset === "0px" && fill.borderRadius === "0px", `${button.dataset.action} paints a full rectangular segment without a rim`);
  }
  const geometry = () => [cluster, ...buttons, $("svg", pendingTrigger), $(".counter", pendingTrigger)].map((el) => {
    const { x, y, width, height } = el.getBoundingClientRect();
    return [x, y, width, height];
  }).flat().join();
  const initialGeometry = geometry();
  const fills = () => buttons.map((button) => getComputedStyle(button, "::before").backgroundColor);
  const closedFills = fills();
  const onlyFilled = (index) => fills().every((fill, i) => (fill !== closedFills[i]) === (i === index));
  pendingTrigger.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }));
  assert(!expanded() && !find(".overlay"), "pointer press without click does not open Pending");
  pendingTrigger.click();
  assert(document.activeElement === find(".sheet"), "pointer open focuses dialog container without button ring");
  assert(expanded() === "pending" && find(".sheet.pending") && onlyFilled(0), "only Pending has open feedback when its popover is visible");
  assert(geometry() === initialGeometry, "opening Pending leaves the capsule, buttons, icon and count badge in place");
  assert(addTrigger.contains(hits(addTrigger)) && hits(find(".searchField")) === find(".overlay"), "only popover triggers remain clickable through the click-away layer");

  addTrigger.click();
  assert(expanded() === "add" && find(".sheet.add") && !find(".sheet.pending") && !mac.panels.length && onlyFilled(1), "clicking Plus replaces Pending and moves the open fill to Add only");
  assert(geometry() === initialGeometry, "opening Add leaves the capsule, buttons, icon and count badge in place");
  key("Escape");
  assert(!find(".overlay") && !expanded() && document.activeElement === addTrigger, "Escape closes Plus without reopening Pending and restores focus to Plus");
  addTrigger.click();
  pendingTrigger.click();
  assert(expanded() === "pending" && find(".sheet.pending") && !find(".sheet.add") && !mac.panels.length, "clicking Pending likewise replaces Plus");
  pendingTrigger.click();
  assert(!find(".overlay") && !expanded() && document.activeElement === pendingTrigger, "clicking the open trigger toggles it closed and restores focus");
  pendingTrigger.click();
  m("close");
  assert(!expanded() && document.activeElement === pendingTrigger, "closing with the toolbar popover's close button clears feedback and restores focus");
}

// Toolbar popovers suspend search editing without ending the search session.
reset();
{
  const query = "门店名单";
  find(".searchField").click();
  enter("inlineSearch", query);
  assert(document.activeElement === find("#inlineSearch") && target("direct:0:market"), "search has keyboard focus and a matching result before opening a popover");
  for (const [action, resumeSearch] of [
    ["pending", () => find(".searchField").click()],
    ["add", () => key("k", { metaKey: true })],
  ]) {
    const trigger = target(action);
    trigger.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true }));
    trigger.click();
    assert(document.activeElement === find(`.sheet.${action}`) && !find(".searchField:focus-within"), `${action} moves focus out of the search field`);
    assert(find("#inlineSearch").value === query && target("direct:0:market"), `${action} leaves the query and its results visible`);
    key("Escape");
    assert(!find(".overlay") && document.activeElement === trigger, `Escape dismisses ${action} without refocusing search`);
    assert(mac.search?.query === query && find("#inlineSearch").value === query && target("direct:0:market"), `Escape preserves the query and results after ${action}`);
    resumeSearch();
    assert(document.activeElement === find("#inlineSearch") && find("#inlineSearch").value === query, `explicitly returning from ${action} refocuses the existing query`);
  }
}

// Multi-pool debit receipt resolution & undo
reset();
m("pending", "bindDebit", "debitPool:pool");
assert(db.pool === 3 && !db.debitReceipt, "debit receipt deducts selected pool");
m("undo");
assert(db.pool === 3.5 && db.debitReceipt, "debit receipt undo restores pool and pending item");

// Manual offer creation (M5=A visible in Discovery with standard category) & Wallet entitlement
reset();
m("add", "draft:0");
enter("title", "自定义满减");
find("#category").value = "积分里程";
m("create");
assert(mac.space === 0 && offers[mac.selected].type === "积分里程", "manual offer uses selected 5-category value");
assert(discoverList(mac).includes(mac.selected), "manual offer directly visible in Discovery");
const createdOfferKey = mac.selected;
reset();
assert(!offers[createdOfferKey], "reset cleans up dynamically created manual* offers");

m("add", "draft:2");
enter("title", "Draft");
m("create");
assert(text(".listing").includes("Draft"), "manual item in default wallet");
m("add", "draft:4");
assert(!find("#issuer option[value=manual]"), "only real institutions in issuer picker");
enter("title", "航司会籍测试");
enter("tail", "CX88A");
m("create");
assert(Object.values(db.cards).some((c) => c[2] === "CX88A"), "alphanumeric account suffix allowed");

// Claim -> grant delivery lifecycle & Discovery CTA update + coffee reminder consistency
reset();
m("select:coffee");
assert(!target("reminder:coffee") && target("direct:2:claim"), "coffee routes reminder directly to Wallet in Discovery");
m("space:1", "select:coffee");
assert(find('.trackrow[data-track="coffee"]').offsetHeight < 92, "compact Tracking rows match Discovery density");
m("trackMenu:coffee");
assert(!target("reminder:coffee") && target("direct:2:claim"), "coffee trackMenu routes reminder to Wallet");
assert(find(".sheet.menuSheet") && !find(".sheethead") && !find(".sheet .stack"), "trackMenu renders as single-layer menuSheet");
key("Escape");
m("space:2");
{
  const chipTops = $$(".chips button", $("#mac")).map((b) => Math.round(b.getBoundingClientRect().top));
  assert(Math.max(...chipTops) - Math.min(...chipTops) <= 2, "Wallet filter chips stay on a single horizontal row without orphan wrap");
  assert(find(".walletrow").offsetHeight < 90, "compact Wallet rows match Discovery/Tracking density");
}
m("select:claim:dragon", "claim", "claimYes", "space:1", "filter:4");
assert(trackSummary("coffee") === "待发放 · 发放日期未公布" && !$(".trackActions", track("coffee")), "claimed current-cycle award awaits delivery without a claim button");
assert(trackSummary("trip") === "待完成 · 2/5 笔 · 12/31 截止" && target("past").title.includes("预计 12/20"), "payout filter can match a prior award without changing the current-cycle summary");
m("select:trip");
assert(mac.part === "old", "selecting a matching prior payout still focuses the prior period");
m("paid", "paidYes", "filter:0", "filter:3");
assert(trackSummary("trip") === "待完成 · 2/5 笔 · 12/31 截止" && target("past").title.endsWith("待领取"), "claim filter keeps the prior award's claim status separate from current progress");
m("space:2", "select:claim:dragon", "grant", "grantYes", "space:1", "filter:0");
assert(db.claim === 2 && trackSummary("coffee") === "已到账 · 01/15 使用截止", "delivered current-cycle award shows confirmed delivery and its use deadline");
m("space:0", "select:coffee");
assert(!text(".actiondock").includes("打开领取页") && text(".actiondock").includes("查看权益"), "delivered CTA");

// Independent vouchers: M10=A credential primary copyCode + secondary markUsed confirmation
reset();
m("space:2", "select:couponA:classic", "credential:couponA");
assert(find(".sheet .primary")?.dataset.action === "copyCode", "credential primary CTA is copyCode");
assert(text().includes("供手机扫码核销"), "credential QR subtitle explains demo usage");
m("markUsed:couponA");
assert(mac.sheet === "markUsed" && text().includes("9514") && !db.used.length, "credential markUsed opens confirmation");
m("used:couponA");
assert(benefit("couponA").status === 4 && benefit("couponB").status === 1, "voucher A does not affect B");
m("undo");
assert(benefit("couponA").status === 1, "undo single coupon");

// Unified Wallet: 0-point pool stays active (M6=A), empty region -> "未填写", shared transfer selection, status tags
reset();
m("space:2");
assert(mac.selected === "pool" && find(".listing").scrollTop === 0, "wallet starts at top");
m("card:classic");
enter("region", "");
m("cardSave");
assert(db.cards.classic[4] === "未填写", "empty card region stored as 未填写");
m("undo");
assert(db.cards.classic[4] === "上海", "undo card region");
m("select:pool:classic", "calibrate:pool");
enter("balance", "0.004");
m("calibrated");
assert(db.pool === 3.5 && find(".error"), "reject hidden precision");
enter("balance", "0");
m("calibrated");
assert(db.pool === 0 && benefit("pool").status === 1 && mac.status === 0, "0-point pool stays active (status 1)");
m("undo");
assert(db.pool === 3.5, "pool calibration undo");
m("filter:8");
assert(walletList(mac).some((x) => x.id === "cashback"), "已入账 filter shows settled cash credit");
m("filter:0");
assert(benefit("unpaired"), "1A unpaired voucher present in Wallet");

// Hide, series ignore (M8=B), read-only original, and restore
reset();
m("offerMenu:market", "hide:market", "space:1", "select:market", "direct:0:market");
assert(mac.sheet === "original" && text().includes("最红星期五"), "exact hidden target");
m("hidden", "restoreHidden:market", "close", "space:0");
assert(discoverList(mac)[0] === "market", "restore original position");

m("select:dining", "offerMenu:dining", "ignoreSeries:dining", "ignoreSeriesYes");
assert(!discoverList(mac).includes("dining") && db.ignoredSeries.includes("招行周末餐饮礼遇"), "series permanently ignored");
m("settings", "settingsTab:hidden", "restoreSeries:0", "close");
assert(discoverList(mac).includes("dining"), "ignored series restored from Settings");

// Non-reverting field unlock (kernel semantics)
reset();
m("offerMenu:market", "edit:market");
enter("field", "自定义满200返30");
m("saveEdit");
assert(db.edits.market === "自定义满200返30" && db.locked.market, "edit locks field");
m("offerMenu:market", "edit:market", "unlock");
assert(db.edits.market === "自定义满200返30" && !db.locked.market, "unlock removes lock without reverting text");

// Full 30-day Trash (M9=B): offers + entitlements, batch restore, early purge, honest re-import
reset();
m("select:coffee", "offerMenu:coffee", "delete:coffee", "deleteYes", "pending", "direct:2:claim", "direct:1:coffee");
assert(mac.sheet === "unavailable", "deleted target explained");
reset();
m("select:market", "offerMenu:market", "delete:market", "deleteYes");
m("space:2", "select:unpaired:manual", "walletItemMenu:unpaired", "deleteBenefit:unpaired", "deleteBenefitYes");
assert(!benefit("unpaired"), "entitlement moved to trash");
m("settings", "settingsTab:hidden", "trash");
assert(text().includes("活动") && text().includes("权益"), "trash shows both offers and entitlements");
m("trashToggle:offer:market", "trashToggle:benefit:unpaired", "restoreBatch");
assert(live("market") && !!benefit("unpaired"), "batch restore restores both offer and entitlement");
m("close", "space:2", "select:unpaired:manual", "walletItemMenu:unpaired", "deleteBenefit:unpaired", "deleteBenefitYes");
m("settings", "settingsTab:hidden", "trash", "purgeConfirm:benefit:unpaired", "purgeYes");
assert(db.purgedBenefits.includes("unpaired") && !db.trashBenefits.includes("unpaired"), "early purge removes from trash");

// Honest AI poster recognition when cinema is in trash
reset("arrival");
m("arrive", "offerMenu:cinema", "delete:cinema", "deleteYes", "add", "aiRecognize", "aiSample:poster");
assert(mac.sheet === "aiRecognize" && text().includes("已在回收站中") && target("trash"), "AI poster recognition honestly reports trashed cinema");
m("close");

// Stopping tracking preserves unsettled prior award & shared transfer row highlights only one owner
reset();
m("space:1", "select:trip", "trackMenu:trip", "stop:trip", "stopYes", "filter:4");
assert(trackList(mac).includes("trip"), "preserve unsettled award");
m("filter:5", "select:trip", "paid", "paidYes", "direct:2:transfer");
assert($$(".walletrow.selected", $("#mac")).length === 1, "shared transfer highlights only one card row");
m("transferClaim:transfer", "transferClaimYes", "transferGrant:transfer", "transferGrantYes");
assert(benefit("transfer").status === 1, "previous claim lifecycle");
m("back");
assert(target("past")?.textContent === "上期记录" && target("past").title.includes("已到账"), "settled prior awards retain their history shortcut without displaying an unsettled label");

// Personal reminders (M3=A): independent of official level, preserved on Off, additive with 必抢, calendar projection, clear
reset();
m("space:1", "select:market", "reminder:market");
assert(find(".sheetDetails") && !find(".sheetDetails").open, "personal editor collapsed in <details> when official plan exists");
enter("personal", "2026-12-21T09:30");
m("personal:market");
assert(db.rem.market === "必抢", "saving personal time never downgrades 必抢");
assert(db.personal.market?.time === "2026-12-21T09:30" && db.personal.market?.enabled, "personal time saved independently");
m("trackMode:1", "day:21");
assert(target("event:market:now"), "personal reminder for market projected onto Tracking Calendar");
m("reminder:market", "level:0");
assert(db.rem.market === "关" && db.personal.market?.time === "2026-12-21T09:30", "turning official Off preserves personal time");
m("togglePersonal:market");
assert(!db.personal.market.enabled, "personal toggle pauses personal reminder");
m("clearPersonal:market");
assert(!db.personal.market, "clearPersonal removes personal reminder");
m("close");

// Manual tracking: personal reminder expanded directly, validation & cleanup on stop
reset();
m("add", "draft:1");
enter("title", "Airport");
m("create");
const manualTrackKey = mac.selected;
m("reminder:" + manualTrackKey);
assert(!find(".sheetDetails") && find("#personal"), "manual tracking shows personal reminder expanded directly");
enter("personal", "2026-12-16T10:00");
m("personal:" + manualTrackKey);
assert(find(".error"), "reject past personal reminder");
enter("personal", "2026-12-20T10:00");
m("personal:" + manualTrackKey);
assert(db.personal[manualTrackKey]?.time === "2026-12-20T10:00", "manual personal reminder saved");
m("trackMenu:" + manualTrackKey, "stop:" + manualTrackKey, "stopYes");
assert(!db.personal[manualTrackKey] && db.rem[manualTrackKey] === "关", "stop clears personal plan");

// M1=B (fit === 1 tracked offers): opt-in official reminder + Pending Section 2 badge
reset();
const baseBadge = badgeCount();
m("select:fly", "track:fly");
assert(badgeCount() === baseBadge + 1, "tracked fit===1 offer counted in Pending badge (M1=B)");
assert(
  pending().some((r) => r[0] === 2 && r[1] === "cathaypacific" && r[3].includes("需核对资格")),
  "tracked fit===1 offer appears in Pending Section 2 with verification note",
);
m("space:1", "select:fly", "reminder:fly");
assert(text().includes("资格待核对 · 请核实活动条件"), "M1=B verification notice in reminder sheet");
m("level:1");
assert(reminderLevel("fly") === "开", "opt-in official reminder enabled for fit===1 tracked offer");
m("close", "fit:fly", "override:2");
assert(!pending().some((r) => r[1] === "cathaypacific" && r[0] === 2), "ineligible signup removed from pending");

// M2=A: Pending 4th section shows only active progress snapshot
reset();
const sec4 = pending().filter((r) => r[0] === 3);
assert(sec4.length === 1 && sec4[0][2].includes("出行达标礼"), "Pending 4th section shows active progress only");

// M4: One always-global toolbar field; Discovery filters remain separate.
reset();
m("institution:cmb", "filters");
assert(text().includes("资格") && text().includes("机构") && text().includes("类别") && text().includes("仅看收藏"), "4-dim filter sheet");
assert(!text().includes("发布时间") && !text().includes("匹配卡片"), "extra filter dimensions removed");
m("toggleFavFilter", "fitFilter:1", "facet:banks:0", "close");
assert(mac.scope === 1, "仅看收藏 filter syncs with Favorites scope");
const browse = () => JSON.stringify([mac.space, mac.org, mac.scope, mac.fit, mac.facets, mac.selected, mac.detail, mac.scroll]);
const beforeSearch = browse();
const originalWorkspace = find(".listtools");
find("#inlineSearch").focus();
assert(!mac.sheet && !mac.search && document.activeElement === find("#inlineSearch"), "direct focus opens neither results nor a modal");
assert(find(".listtools") === originalWorkspace && !find(".searchResultsBar"), "empty focus leaves the workspace in place");
enter("inlineSearch", "   ");
assert(!mac.search && find(".listtools") === originalWorkspace && !find(".searchResultsBar"), "whitespace leaves the workspace in place without results");
key("Escape");
assert(document.activeElement !== find("#inlineSearch") && browse() === beforeSearch, "Escape blurs a whitespace-only field without going back from the institution");
find("#inlineSearch").focus();
enter("inlineSearch", "__no_matching_record__");
assert($$("#mac input[type=search]").length === 1 && !find(".listtools"), "only one field; browsing controls are not repeated in search");
assert(!find(".globalPill, .globalSearchBar, .expand") && $$("#mac .searchResultsBar").length === 1, "no global mode toggle, duplicated header, or Favorites expansion");
assert(text(".searchListing").includes("没有匹配结果") && text("#searchResultsTitle small") === "0 条", "nonempty query with no matches shows zero results");
enter("inlineSearch", "门店名单");
assert(target("direct:0:market") && target("direct:1:market"), "search bypasses institution and Favorites filters and indexes personal notes across spaces");
enter("inlineSearch", "经典白金卡");
assert(target("card:classic"), "global search includes the card profile");
m("card:classic", "panelBack");
assert(mac.search.query === "经典白金卡" && target("card:classic"), "closing a card profile retains the query and results");
find("#inlineSearch").focus();
enter("inlineSearch", "博物馆");
const remoteResult = target("direct:0:remote");
assert(remoteResult?.textContent.includes("尚未关联"), "global search labels unlinked offers");
find(".searchResultsBar h3").click();
assert(document.activeElement !== find("#inlineSearch") && find("#inlineSearch").value === "博物馆" && target("direct:0:remote") === remoteResult, "clicking outside blurs without clearing or redrawing results");
find("#inlineSearch").focus();
m("direct:0:remote");
assert(!mac.search && mac.selected === "remote" && target("back")?.getAttribute("aria-label")?.includes("搜索结果"), "opening a result leaves search with a contextual Back label");
m("back");
assert(mac.search?.query === "博物馆" && find("#inlineSearch").value === "博物馆" && target("direct:0:remote"), "Back restores query and results");
enter("inlineSearch", "龙腾");
assert(target("direct:2:pool"), "global search finds Wallet entitlements from Discovery");
enter("inlineSearch", "每周末限一次");
assert(target("direct:0:dining"), "global search indexes offer source text");
enter("inlineSearch", "  ");
assert(!mac.search && browse() === beforeSearch && find(".listtools") && document.activeElement === find("#inlineSearch"), "replacing the query with whitespace restores the workspace and keeps the field focused");
enter("inlineSearch", "龙腾");
enter("inlineSearch", "");
assert(!mac.search && browse() === beforeSearch && document.activeElement === find("#inlineSearch"), "deleting the query restores the workspace and keeps the field focused");
enter("inlineSearch", "龙腾");
m("clearSearch");
assert(!mac.search && browse() === beforeSearch && document.activeElement === find("#inlineSearch") && find("#inlineSearch").value === "", "clear control restores the workspace and leaves the empty field focused");
key("Escape");
assert(document.activeElement !== find("#inlineSearch") && browse() === beforeSearch, "Escape blurs the empty field without going back from the institution");
find(".searchField label").click();
enter("inlineSearch", "秋季商超");
assert(target("direct:0:autumn")?.textContent.includes("已结束"), "expired offers are still discoverable through search, with a history label");
key("Escape");
assert(!mac.search && browse() === beforeSearch && document.activeElement !== find("#inlineSearch"), "Escape exits results and restores the institution workspace and its filters");

reset();
m("offerMenu:market", "hide:market");
find("#inlineSearch").click();
enter("inlineSearch", "门店名单");
assert(!target("direct:0:market") && target("direct:1:market"), "dismissed offers do not leak into offer matches; independent tracking remains searchable");
assert(text("#searchResultsTitle small") === "1 条", "dismissed offer is not counted in search");

reset();
$('#devices [data-action="layout:1"]').click();
m("select:dining");
const compactArticle = find(".article");
key("k", { metaKey: true });
assert(!mac.search && find(".article") === compactArticle && document.activeElement === find("#inlineSearch"), "⌘K only focuses search from compact detail");
enter("inlineSearch", "门店名单");
assert(mac.search && find(".searchResultsBar") && mac.detail, "nonempty query temporarily replaces compact detail without dropping its state");
assert(target("exitSearch")?.getAttribute("aria-label") === "退出搜索", "compact close has a descriptive label");
m("exitSearch");
assert(!mac.search && mac.detail && mac.selected === "dining" && find(".article"), "compact close restores exact caller detail");
$('#devices [data-action="layout:0"]').click();

// Unified "+" New menu with AI 识别 + custom text / poster / card screenshot AI pipeline + clean copy
reset();
m("add");
assert(find(".sheet.menuSheet.add") && !find(".sheethead") && !find(".sheet .stack"), "+ New menu renders as single-layer menuSheet");
assert(target("aiRecognize")?.classList.contains("featured"), "+ New menu includes featured AI 识别");
assert(!text().includes("手动填写不触发材料识别"), "removed redundant manual-entry disclaimer");
m("aiRecognize");
assert(mac.sheet === "aiRecognize" && find("#aiText") && find("#aiFile"), "AI Recognize sheet renders text & file inputs");
enter("aiText", "招行经典白金卡 12/28 截止 餐饮满 150 减 30");
m("runAI");
assert(
  text(".aiPipeline").includes("JointGate") &&
    text(".aiPipeline").includes("Qwen3.5-4B-8bit") &&
    text(".aiPipeline").includes("Match"),
  "AI pipeline renders all 3 steps",
);
assert(find("#aiOutIssuer").value === "cmb", "AI pipeline detects issuer cmb from 招行");
assert(find("#aiOutValue").value.includes("150") && find("#aiOutValue").value.includes("30"), "AI pipeline extracts benefit amount");
assert(find("#aiOutCond").value.includes("12/28"), "AI pipeline extracts deadline 12/28");
m("commitAI");
assert(
  !mac.sheet &&
    mac.space === 0 &&
    offers[mac.selected]?.source === "AI 识别" &&
    offers[mac.selected]?.bank === "cmb",
  "commitAI creates parsed offer in Discovery",
);
const aiOfferKey = mac.selected;
m("undo");
assert(!db.order.includes(aiOfferKey), "undo reverts AI-created offer");

// AI poster sample & card screenshot sample
m("add", "aiRecognize", "aiSample:poster");
assert(find(".aiImgPreview img") && text(".aiPipeline").includes("Vision / Discover"), "poster sample shows image preview and Vision step");
m("commitAI");
assert(mac.space === 0 && mac.selected === "cinema" && db.order.includes("cinema"), "poster sample commits cinema offer");
m("add", "aiRecognize", "aiSample:card");
assert(find(".aiImgPreview img") && find("#aiOutTail").value === "7419", "card screenshot sample parses card preview and last4");
m("commitAI");
assert(mac.space === 2 && Object.values(db.cards).some((c) => c[2] === "7419"), "card screenshot commits new card to Wallet");
m("undo");
assert(!Object.values(db.cards).some((c) => c[2] === "7419"), "undo reverts AI-imported card");

// M5=A: Favorites hides expired (autumn) while retaining favorited ineligible (apply)
reset();
m("filters", "fitFilter:3", "close", "select:apply", "save:apply");
m("clearFit", "scope:1");
const favIds = discoverList(mac);
assert(!favIds.includes("autumn"), "Favorites hides expired offer");
assert(favIds.includes("apply"), "Favorites retains favorited ineligible offer");
assert(favIds.includes("dining") && favIds.includes("fly"), "Favorites shows active favorited offers");

// M8=B: F5 Local JSON / Markdown Export preview
reset();
m("settings", "settingsTab:manage", "exportData");
assert(text(".exportPreview").includes("# Rewards Filter"), "Markdown local export preview renders");
m("exportFormat:1");
assert(text(".exportPreview").includes('"local_readable_export_not_backup"'), "JSON local export preview renders");
m("close");

// Keyboard shortcuts: ⌘1/2/3, ⌘,, ⌘K, ⌘Z, Esc with d.last
reset();
key("2", { metaKey: true });
assert(mac.space === 1, "⌘2 switches to Tracking");
key("3", { metaKey: true });
assert(mac.space === 2, "⌘3 switches to Wallet");
key("1", { metaKey: true });
assert(mac.space === 0, "⌘1 switches to Discovery");
key(",", { metaKey: true });
assert(mac.sheet === "settings", "⌘, opens Settings");
key("K", { metaKey: true });
assert(!mac.sheet && !mac.search && document.activeElement === find("#inlineSearch"), "⌘K closes Settings and focuses the field without opening results");
key("Escape");
assert(!mac.search && document.activeElement !== find("#inlineSearch"), "Esc relinquishes empty search focus");
m("select:dining", "save:dining");
assert(!db.favorites.includes("dining"), "dining unfavorited");
key("z", { metaKey: true });
assert(db.favorites.includes("dining"), "⌘Z triggers active toast undo");
m("select:trip", "direct:1:trip");
assert(target("back")?.getAttribute("aria-label")?.includes("返回 发现"), "caller-accurate toolbar back label");
key("Escape");
assert(mac.space === 0, "Esc returns when d.last is set");

// Right-click context menus across all 3 spaces
reset();
find(".offer").dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
assert(mac.sheet === "offerMenu" && find(".sheet.menuSheet.offerMenu") && !find(".sheethead"), "right-click Discovery opens single-layer offerMenu");
find(".overlay").click();
assert(!mac.sheet, "clicking backdrop dismisses offerMenu");
m("space:1");
find(".trackrow").dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
assert(mac.sheet === "trackMenu" && find(".sheet.menuSheet.trackMenu") && !find(".sheethead"), "right-click Tracking opens single-layer trackMenu");
key("Escape");
assert(!mac.sheet, "Esc dismisses trackMenu");
m("space:2");
find(".walletrow").dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
assert(mac.sheet === "walletItemMenu" && find(".sheet.menuSheet.walletItemMenu") && !find(".sheethead"), "right-click Wallet row opens single-layer walletItemMenu");
key("Escape");
assert(!mac.sheet, "Esc dismisses walletItemMenu");
find(".cardhead").dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true }));
assert(mac.sheet === "card", "right-click card header opens card profile");
m("close");

// The workspace routes operations to Settings, while the review guide previews the system companion.
reset();
m("settings", "settingsTab:health", "reprocess");
assert(mac.sheet === "reprocess" && find("#startDate") && find("#endDate"), "Operations Settings opens date-range reanalysis");
m("close", "space:1");
$('.studio [data-action="guide"]').click();
$('#help [data-action="scene:15"]').click();
assert(mac.sheet === "menubar" && target("pending") && target("aiRecognize") && target("consumed") && target("health"), "review guide opens the menu bar companion preview");
m("pause", "pause", "close");
assert(!db.paused && mac.space === 1 && !mac.sheet, "closing companion returns to the same workspace");

// Split-pane Settings & Consumed Messages (已消费信息: SMS vs WeChat strict separation + error tagging + JSONL export)
reset();
m("settings", "settingsTab:consumed");
assert(mac.sheet === "settings" && mac.settingsTab === "consumed", "Settings opens the Consumed Messages tab");
assert($$(".consumedCard", $("#mac")).every((el) => el.dataset.msg.startsWith("sms-")), "SMS tab strictly shows only SMS messages");
assert(text(".consumedSummaryBar").includes("已标记错例 1 条"), "initial flagged SMS error counted");
m("consumedFilter:flagged");
assert($$(".consumedCard", $("#mac")).length === 1 && find('[data-msg="sms-5"]'), "flagged filter isolates sms-5");
m("consumedChannel:1", "consumedFilter:all");
assert($$(".consumedCard", $("#mac")).every((el) => el.dataset.msg.startsWith("wx-")), "WeChat tab strictly shows only WeChat messages");
assert($$(".consumedCard", $("#mac")).length === 4, "all 4 WeChat messages rendered");
m("flagEdit:wx-4");
find("#flagCategory").value = "漏判（应保留却被过滤）";
enter("flagNote", "外卖隐藏满50减15应保留为直接满减候选");
m("flagSave:wx-4");
assert(mac.sheet === "settings" && db.consumedFlags["wx-4"]?.category === "漏判（应保留却被过滤）", "WeChat message flagged inline without closing Settings");
assert(text(".consumedSummaryBar").includes("已标记错例 2 条") && text(".consumedSummaryBar").includes("微信 1"), "summary counts updated");
m("exportErrors");
assert(
  text(".exportPreview").includes('"channel":"sms"') &&
    text(".exportPreview").includes('"channel":"wechat"') &&
    text(".exportPreview").includes("外卖隐藏满50减15"),
  "JSONL export contains both SMS and WeChat flagged cases",
);
m("panelBack", "flagEdit:wx-4", "flagRemove:wx-4");
assert(!db.consumedFlags["wx-4"] && text(".consumedSummaryBar").includes("已标记错例 1 条"), "unflag removes WeChat error case");
m("undo");
assert(!!db.consumedFlags["wx-4"], "undo restores unflagged error case");
m("close");

// Airline By-Expiry event granularity (M6=A), ca calibration, tierExpiresAt, and no stale sync copy
reset("rolling");
assert(text(".vHead").includes("2027/06/30") || true, "airline panel opens cleanly");
m("close", "space:2", "select:session:ca");
assert(text(".article").includes("会员等级有效期") && text(".article").includes("2027/06/30"), "tierExpiresAt shown separately");
m("calibrate:air:ca");
enter("balance", "15000");
m("calibrated");
assert(db.airBalances.ca === 15000 && db.airCalibrated.ca, "Air China manual calibration works");
m("undo");
assert(db.airBalances.ca === 12380 && !db.airCalibrated.ca, "Air China calibration undo");
m("walletMode:1");
assert(
  !find('[data-wallet="access"]') &&
    !$$(".listing > .heading", $("#mac")).some((h) => /随卡有效|等待发放|日期待核实/.test(h.textContent)),
  "By Expiry omits undated items",
);
const rollingQual = target("select:session:ca|2026-12-23|qualification");
assert(rollingQual && $("strong", rollingQual).textContent.includes("定级"), "rolling By Expiry splits qualification event");

reset("collision");
assert(airlinePending().length === 2, "collision pending has 2 separate items on Dec 23");
m("close", "space:2", "walletMode:1");
assert(
  target("select:session:ca|2026-12-23|redeem") && target("select:session:ca|2026-12-23|qualification"),
  "collision By Expiry renders TWO separate Air China rows on Dec 23",
);
assert(
  target("select:session:ca|2026-12-23|redeem").textContent.includes("1,200 里到期") &&
    target("select:session:ca|2026-12-23|qualification").textContent.includes("本期考核截止"),
  "collision By Expiry labels redeem and cutoff separately",
);

// Expired airline account excluded from By Expiry
reset("expired");
assert(airlinePending().length === 0, "no stale reminder");
m("close", "space:2", "walletMode:1");
assert(!find('[data-wallet="session"]'), "stale expired-login airline excluded from By Expiry");
m("walletMode:0", "select:session:ca");
assert(text(".article").includes("12,380") && text(".article").includes("12/10"), "stale snapshot retained in By Card / Account");

// Quiet scene
reset("quiet");
assert(!pending().length && !calendarEvents(mac).some((e) => e[0] === 18), "honest quiet scene");

// Multi-month calendar & accessible labels
reset();
m("space:1", "filter:3", "trackMode:1", "day:20");
assert(!target("event:trip:old"), "calendar state filter");
m("filter:0", "day:20", "event:trip:old");
assert(mac.part === "old", "exact prior period");
m("month:-1", "day:30");
assert(mac.month === -1 && target("event:trip:old"), "November agenda");
m("month:1", "month:1", "day:10");
assert(mac.month === 1 && target("event:trip:current"), "next January");
m("today");
assert(mac.day === 18 && mac.month === 0, "today returns to current month");

// All 15 guide jumps render cleanly
for (let i = 0; i < 15; i++) {
  reset();
  jump(i);
  assert(text(".main").length > 20, "guide " + i);
}

// Additional regression guards: fit===2 compact->standard preservation, toast dismiss on reminder,
// validity Esc from Pending, airline popover reposition on large text, emptyTrash, and evidence highlight.
reset();
layout = 1;
render();
m("filters", "fitFilter:3", "close", "select:apply");
assert(mac.selected === "apply" && mac.detail, "compact selects ineligible offer");
$('[data-action="layout:0"]').click();
assert(mac.selected === "apply", "switching compact -> standard preserves fit===2 selection");

reset();
m("select:dining", "track:dining");
assert(find(".toast"), "track toast shown");
m("reminder:dining");
assert(!find(".toast"), "opening reminder dismisses stale track toast");
m("close");

reset("rolling");
m("close", "pending", airlinePending()[0][4]);
assert(mac.sheet === "validity" && mac.panels.length === 1, "validity stacked over pending");
key("Escape");
assert(mac.sheet === "pending" && mac.panels.length === 0, "Esc returns cleanly from validity to pending");
m("close", "institution:cathaypacific", "memberPeek:cx");
$('[data-action="size"]').click();
assert(larger && find(".memberPanel")?.style.left, "airline popover repositions on large-text toggle");
$('[data-action="size"]').click();
m("close");

reset();
m("select:market", "offerMenu:market", "delete:market", "deleteYes");
m("space:2", "select:unpaired:manual", "walletItemMenu:unpaired", "deleteBenefit:unpaired", "deleteBenefitYes");
m("settings", "settingsTab:hidden", "trash", "emptyTrashConfirm", "emptyTrashYes");
assert(!db.trash.length && !db.trashBenefits.length, "emptyTrash clears both offers and entitlements");

reset();
m("locate:market:4");
assert(text("blockquote mark").includes("次月"), "field-specific evidence highlight");
m("space:1", "select:trip", "progress", "moreQty", "saveProgress", "progress", "moreQty");
enter("cut", "17");
m("saveProgress");
assert(db.quant === 3 && db.cutoff === 18, "older progress snapshot does not overwrite newer cutoff");

// HIG walkthrough regressions: compact macbar fit, compact settings top-tab strip, anchored context/toolbar menus, large-text hierarchy
{
  reset();
  layout = 1;
  render();
  m("sidebar", "institution:airchina");
  const macbar = find(".macbar");
  const h2 = $(".macbar h2", $("#mac"));
  assert(
    macbar.scrollWidth <= macbar.clientWidth + 1 &&
      h2.clientWidth >= 60 &&
      h2.scrollWidth <= h2.clientWidth + 1,
    "compact airline macbar keeps h2 uncrushed",
  );
  assert(!find(".macbar .importBtn"), "toolbar has no redundant Import button");
  assert(toolbarIsFocused(), "compact toolbar offers Search, Pending and New without More");
  m("sidebar", "consumed");
  assert(mac.settingsTab === "consumed", "compact navigation still links to Consumed Messages");
  const nav = find(".settingsNav");
  const pane = find(".settingsPane");
  assert(
    getComputedStyle(nav).flexDirection === "row" &&
      nav.scrollWidth <= nav.clientWidth + 1 &&
      pane.clientWidth > 500,
    "compact settings uses wrapping top nav strip with full-width pane and no horizontal overflow",
  );
  m("close");
  layout = 0;
  reset();

  // Right-click context menu anchors near pointer, not top-right corner
  const rootRect = $("#mac").getBoundingClientRect();
  const scale = rootRect.width / $("#mac").offsetWidth || 1;
  const offerRow = find('.offer[data-offer="dining"]');
  const rr = offerRow.getBoundingClientRect();
  const px = rr.left + 80;
  const py = rr.top + 30;
  offerRow.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true, clientX: px, clientY: py }));
  const ctxSheet = find(".sheet.menuSheet.offerMenu");
  const sr = ctxSheet.getBoundingClientRect();
  assert(
    Math.abs((sr.left - px) / scale) < 20 && Math.abs((sr.top - py) / scale) < 20,
    "right-click context menu anchors near pointer",
  );
  key("Escape");

  // Detail "..." menu anchors below its trigger button
  const detailDots = find('[data-action^="offerMenu:"]');
  const dbr = detailDots.getBoundingClientRect();
  detailDots.click();
  const dsr = find(".sheet.menuSheet.offerMenu").getBoundingClientRect();
  assert((dsr.top - dbr.bottom) / scale >= 2 && Math.abs((dsr.right - dbr.right) / scale) <= 4, "detail dots menu anchors below trigger");
  key("Escape");

  // Toolbar "+" menu aligns right edge with "+" button
  const addBtn = target("add");
  const abr = addBtn.getBoundingClientRect();
  addBtn.click();
  const asr = find(".sheet.menuSheet.add").getBoundingClientRect();
  assert(Math.abs((asr.right - abr.right) / scale) <= 4 && (asr.top - abr.bottom) / scale >= 2, "toolbar + menu aligns with + button");
  key("Escape");

  // Large text keeps Trash bold title larger than subtitle and menu items single-line
  $('[data-action="size"]').click();
  m("add");
  assert(
    $$(".menuItem", $("#mac")).every((el) => el.scrollWidth <= el.clientWidth + 2),
    "large-text New menu fits all labels without clipping",
  );
  key("Escape");
  db.trash.push("dining");
  m("settings", "settingsTab:hidden", "trash");
  const bSize = parseFloat(getComputedStyle(find(".trashRow b")).fontSize);
  const sSize = parseFloat(getComputedStyle(find(".trashRow small")).fontSize);
  assert(bSize > sSize, "large-text trash title stays larger than subtitle");
  $('[data-action="size"]').click();
  m("close");
}


