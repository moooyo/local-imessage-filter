// Injected into a disposable copy by scripts/check-design.mjs. Not loaded by the preview.
let checks = 0;
const assert = (ok, label) => {
  if (!ok) throw Error(label);
  checks++;
};
const find = (d, s) => $(s, rootFor(d));
const target = (d, a) => find(d, `[data-action="${a}"]`);
function tap(d, ...actions) {
  for (const a of actions) {
    const el = $(`[data-action="${a}"]`, find(d, ".overlay") || rootFor(d));
    assert(el, `Missing ${a} on ${d.phone ? "iPhone" : "Mac"} ${d.space} ${d.selected} ${d.sheet}`);
    el.click();
  }
}
const m = (...args) => tap(mac, ...args),
  p = (...args) => tap(phone, ...args);
function enter(d, k, v) {
  const el = find(d, "#" + k);
  assert(el, "Missing field " + k);
  el.value = v;
  el.dispatchEvent(new Event("input", { bubbles: true }));
}
const text = (d, selector = ".sheet") => find(d, selector)?.textContent || "";
const noMotion = document.createElement("style");
noMotion.textContent = "*{transition:none!important;animation:none!important}";
document.head.append(noMotion);
layout = 0;
reset();
assert(badgeCount(mac) === badgeCount(phone) + 1, "Mac-only receipt");
assert(find(mac, ".offer").offsetHeight < 105 && find(phone, ".offer").offsetHeight < 110, "compact rows");
p("add", "draft:2");
enter(phone, "title", "Draft");
p("camera");
m("save:market");
assert(
  field(phone, "title") === "Draft" && find(phone, "#attached").dataset.added,
  "peer draft and attachment",
);
m("undo");
assert(field(phone, "title") === "Draft", "peer undo does not close editor");
p("create");
assert(text(phone, ".article").includes("示例照片"), "attached photo visible");
p("back");
assert(text(phone, ".listing").includes("Draft"), "manual item in default wallet");
m("save:market");
p("settings", "notification", "primary:2");
m("undo");
assert(db.primary === 2 && phone.sheet === "notification", "scoped undo");
reset();
for (const tapDevice of [m, p]) tapDevice("space:2", "select:claim:dragon", "claim");
m("claimYes", "grant", "grantYes");
assert(!target(phone, "claimYes"), "stale claim closed");
act(phone, "claimYes");
assert(db.claim === 2, "no claim reversal");
m("space:0", "select:coffee");
assert(!text(mac, ".actiondock").includes("打开领取页"), "delivered CTA");
reset();
for (const h of [m, p]) h("space:2", "select:couponA:classic", "credential:couponA");
m("used:couponA");
assert(!target(phone, "used:couponA") && benefit("couponB").status === 1, "credential withdrawn once");
m("undo");
assert(benefit("couponA").status === 1, "undo single coupon");
reset();
m("space:2");
assert(mac.selected === "pool" && find(mac, ".listing").scrollTop === 0, "wallet starts at top");
m("card:plain");
assert(find(mac, "#tail"), "empty profile");
m("close", "select:pool:classic", "calibrate:pool");
enter(mac, "balance", "0.004");
m("calibrated");
assert(db.pool === 3.5 && find(mac, ".error"), "reject hidden precision");
m("close", "use", "deduct");
assert(db.pool === 3, "shared balance");
m("undo");
assert(db.pool === 3.5, "pool undo");
reset();
m("offerMenu:market", "hide:market", "space:1", "select:market", "direct:0:market");
assert(mac.sheet === "original" && text(mac).includes("最红星期五"), "exact hidden target");
reset();
m(
  "select:coffee",
  "offerMenu:coffee",
  "delete:coffee",
  "deleteYes",
  "pending",
  "direct:2:claim",
  "direct:1:coffee",
);
assert(mac.sheet === "unavailable", "deleted target explained");
reset();
m("space:1", "select:trip", "trackMenu:trip", "stop:trip", "stopYes", "filter:4");
assert(trackList(mac).includes("trip"), "preserve unsettled award");
m(
  "filter:5",
  "select:trip",
  "paid",
  "paidYes",
  "direct:2:transfer",
  "transferClaim:transfer",
  "transferClaimYes",
  "transferGrant:transfer",
  "transferGrantYes",
);
assert(benefit("transfer").status === 1, "previous claim lifecycle");
reset();
m(
  "select:winterDining",
  "track:winterDining",
  "space:1",
  "select:winterDining",
  "trackMenu:winterDining",
  "stop:winterDining",
  "stopYes",
  "pending",
  "bind",
  "bound:winterDining",
);
assert(
  !isTrack("winterDining") && db.confirmed.includes("winterDining"),
  "receipt does not restart stopped plan",
);
reset();
m("confirm:market");
p("space:1", "select:market", "skip:now");
assert(!target(mac, "joined"), "skipped confirmation dismissed");
act(mac, "joined");
assert(!db.confirmed.includes("market"), "stale confirmation rejected");
reset();
m("space:1", "select:market", "skip:next", "reminder:market");
assert(!text(mac).includes("本期没有剩余场次"), "open occurrence");
reset();
m("select:fly", "track:fly", "fit:fly", "override:2");
assert(!pending(mac).some((r) => r[1] === "cathaypacific" && r[0] === 2), "ineligible signup");
reset();
m("filters", "fitFilter:4", "close", "select:market", "fit:market", "override:2");
assert(find(mac, ".matchbox details:not([open])"), "automatic explanation isolated");
reset();
m("institution:cmb", "orgspace:2", "search");
enter(mac, "q", "国泰");
assert(!target(mac, "card:cx"), "issuer-scoped account search");
m("searchScope:1");
assert(target(mac, "card:cx"), "global account search");
reset();
m("offerMenu:market", "edit:market");
enter(mac, "field", "12345");
m("saveEdit");
p("search");
enter(phone, "q", "12345");
assert(target(phone, "direct:0:market"), "edited benefit indexed");
reset();
p("scope:1", "search");
enter(phone, "q", "博物馆");
p("searchScope:1", "direct:0:remote", "back");
assert(phone.sheet === "search" && field(phone, "q") === "博物馆" && phone.scope === 1, "search stack");
p("close", "select:dining", "save:dining");
assert(phone.scope === 1 && !phone.detail, "favorite context");
reset("arrival");
find(phone, ".listing").scrollTop = 200;
m("arrive");
assert(!target(phone, "select:cinema") && find(phone, ".listing").scrollTop === 200, "peer reading anchor");
p("arrive");
assert(target(phone, "select:cinema") && phone.scroll === 0, "explicit arrival");
reset();
m("pending");
assert(find(mac, ".sheet").contains(document.activeElement), "focus on open");
m("close");
assert(document.activeElement.dataset.action === "pending", "restore focus");
m("settings", "notification", "panelBack");
assert(mac.sheet === "settings", "settings stack");
reset("empty");
m("health");
assert(text(mac).includes("尚未开始"), "scan not started");
m("close", "import", "importCards");
assert(!target(mac, "card:classic"), "no phantom profile");
m("importClassic");
assert(!!db.cards.classic, "import first card");
reset("quiet");
assert(
  !pending(mac).length && !pending(phone).length && !calendarEvents(mac).some((e) => e[0] === 18),
  "honest quiet scene",
);
reset("offline");
p("select:fuel");
assert(!target(phone, "poster:fuel"), "offline poster");
p("back", "add", "draft:1");
enter(phone, "title", "Airport");
p("create");
const key = phone.selected;
assert(!db.tracked.includes(key) && text(phone, ".article").includes("Airport"), "offline privacy");
p("reminder:" + key);
enter(phone, "personal", "2026-12-16T10:00");
p("personal:" + key);
assert(find(phone, ".error"), "reject past reminder");
enter(phone, "personal", "2026-12-20T10:00");
p("personal:" + key);
p("back");
assert(text(phone, ".listing").includes("Airport"), "manual title");
p("settings", "sync", "reconnect");
assert(db.tracked.includes(key) && !phone.offline, "offline reconnect");
reset();
m("settings", "sync", "toggleSync", "close", "save:market");
assert(!find(phone, "[data-offer=market] [aria-label=已收藏]"), "sync off isolation");
m("settings", "sync", "toggleSync");
assert(find(phone, "[data-offer=market] [aria-label=已收藏]"), "sync on");
reset();
m("space:1", "filter:3", "trackMode:1", "day:20");
assert(!target(mac, "event:trip:old"), "calendar state filter");
m("filter:0", "day:20", "event:trip:old");
assert(mac.part === "old", "exact prior period");
m("month:-1", "day:30");
assert(mac.month === -1 && target(mac, "event:trip:old"), "November agenda");
m("month:1", "month:1", "day:10");
assert(mac.month === 1 && target(mac, "event:trip:current"), "next January");
m("today");
assert(mac.day === 18 && mac.month === 0, "today returns to current month");
reset();
p("space:2", "select:claim:dragon", "direct:1:coffee", "direct:2:claim", "back", "back");
assert(phone.space === 2 && phone.selected === "claim" && phone.detail, "nested cross-space return");
reset();
p("space:1", "select:market", "reminder:market");
enter(phone, "personal", "2026-12-20T10:30");
p("personal:market", "trackMenu:market", "stop:market", "stopYes");
assert(!db.personal.market && db.rem.market === "关", "stop clears personal plan");
reset();
p("add", "draft:4");
assert(!find(phone, "#issuer option[value=manual]"), "only real institutions");
reset();
p("search", "searchScope:1");
enter(phone, "q", "unmatched-000");
assert(!text(phone, "#hits").includes("切到全局"), "correct global empty hint");
reset();
m("institution:applepay");
assert(!target(mac, "clearFilters"), "empty issuer");
m("orgspace:1", "orgspace:2", "back");
assert(!mac.org, "return across institution tabs");
reset();
m("locate:market:4");
assert(text(mac, "blockquote mark").includes("次月"), "field-specific evidence");
m("locate:market:3");
assert(text(mac, "blockquote mark").includes("储值"), "second field evidence");
reset();
m("settings", "reprocess");
enter(mac, "startDate", "2026-12-22");
m("diff");
assert(find(mac, ".error"), "reversed dates");
reset();
reset("arrival");
for (const d of [mac, phone]) {
  assert(
    target(d, "arrive").getBoundingClientRect().bottom <=
      find(d, ".listing .heading").getBoundingClientRect().top + 1,
    "banner clears date heading",
  );
}
reset();
for (const id of ["market", "dining"]) {
  const item = find(phone, `[data-offer="${id}"]`);
  for (const [type, x] of [
    ["pointerdown", 250],
    ["pointermove", 55],
    ["pointerup", 50],
  ])
    item.dispatchEvent(new PointerEvent(type, { bubbles: true, clientX: x, clientY: 170 }));
}
assert($$(".swiped").length === 1, "only one open swipe row");
suppress = 0;
p("select:dining");
assert(!$(".swiped") && !phone.detail, "tap content closes swipe");
reset();
m("select:market", "offerMenu:market", "hide:market", "more", "hidden", "restore:market");
assert(discoverList(mac)[0] === "market", "restore original position");
reset();
m("space:1", "select:trip", "progress", "moreQty", "saveProgress", "progress", "moreQty");
enter(mac, "cut", "17");
m("saveProgress");
assert(db.quant === 3 && db.cutoff === 18, "old progress cannot replace the latest snapshot");
// Test both real entry points; opening the details action is not a silent mutation.
for (const click of [m, p]) {
  reset();
  const device = click === m ? mac : phone;
  click("space:2", "select:couponA:classic", "markUsed:couponA");
  assert(
    device.sheet === "markUsed" && text(device).includes("9514") && !db.used.length,
    "confirm the exact voucher",
  );
  click("panelBack", "markUsed:couponA", "used:couponA");
  assert(benefit("couponA").status === 4 && benefit("couponB").status === 1, "direct voucher use");
  click("undo");
  assert(!db.used.length, "direct use is reversible");
}
reset();
m("space:2", "select:couponA:classic", "markUsed:couponA");
p("space:2", "select:couponA:classic", "credential:couponA", "used:couponA");
assert(!mac.sheet && db.used.length === 1, "peer invalidates the other use path");
reset();
m("space:2", "select:couponA:classic", "credential:couponA", "used:couponA");
p("space:2", "select:couponB:classic", "credential:couponB", "used:couponB");
m("undo");
assert(db.used.length === 1 && db.used[0] === "couponB", "undo A preserves B");
p("undo");
assert(!db.used.length, "peer can independently undo B");
reset();
m("space:1", "select:market", "skip:now");
p("space:1", "select:market", "skip:next");
m("undo");
assert(
  db.skipped.length === 1 && db.skipped[0] === "next" && pending(mac).some((e) => e[4].endsWith(":now")),
  "undo one occurrence",
);
assert(reminderLevel("market") === "开", "current slot reminder active again");
reset();
m("space:1", "select:market", "skip:next");
p("space:1", "select:market", "skip:now");
m("undo");
assert(
  db.skipped.length === 1 && db.skipped[0] === "now" && reminderLevel("market") === "必抢",
  "reverse independent undo restores the remaining drop",
);
reset();
m("select:winterDining", "track:winterDining");
p("select:winterDining", "confirm:winterDining", "joined");
m("undo");
assert(
  isTrack("winterDining") && db.confirmed.includes("winterDining") && trackList(mac).includes("winterDining"),
  "peer enrollment retains tracking",
);
reset();
p("space:1", "select:market");
m("offerMenu:market", "delete:market", "deleteYes");
assert(
  !target(phone, "skip:next") &&
    !target(phone, "confirm:market") &&
    text(phone, ".article").includes("回收站"),
  "deleted activity becomes read-only",
);
act(phone, "skip:next");
act(phone, "confirm:market");
assert(!db.skipped.length && !phone.sheet, "late tap cannot mutate deleted occurrence");
p("trash", "restore:market");
assert(target(phone, "skip:next"), "restored record available again");
reset();
m("space:2", "select:pool:classic", "calibrate:pool");
const calibrationPanel = find(mac, ".overlay");
p("space:2", "select:pool:air", "use", "deduct");
assert(find(mac, ".overlay.retained") === calibrationPanel, "peer update retains the open calibration panel");
m("calibrated");
assert(
  db.pool === 3 && field(mac, "balance") === "3.5" && find(mac, ".revisionNotice"),
  "stale calibration held",
);
m("reloadForm");
assert(field(mac, "balance") === "3" && !find(mac, ".revisionNotice"), "load updated balance");
reset();
m("space:2", "card:classic");
enter(mac, "region", "苏州");
p("space:2", "card:classic");
enter(phone, "tail", "7788");
p("cardSave");
m("cardSave");
assert(db.cards.classic[2] === "7788" && db.cards.classic[4] === "苏州", "card saves only edited fields");
m("undo");
assert(db.cards.classic[2] === "7788" && db.cards.classic[4] === "上海", "undo card field not card tuple");
reset();
m("space:2", "card:classic");
p("space:2", "card:classic");
enter(mac, "tail", "2121");
enter(phone, "tail", "3456");
p("cardSave");
m("cardSave");
assert(
  db.cards.classic[2] === "3456" && field(mac, "tail") === "2121" && find(mac, ".revisionNotice"),
  "conflicting edits require review",
);
m("keepForm");
assert(db.cards.classic[2] === "3456", "review does not commit");
m("cardSave");
assert(db.cards.classic[2] === "2121", "explicit correction");
reset();
m("space:1", "select:trip", "progress", "moreQty");
p("space:1", "select:trip", "progress", "moreQty", "moreQty", "saveProgress");
m("saveProgress");
assert(db.quant === 4 && mac.qty === 3 && find(mac, ".revisionNotice"), "stale counter held");
m("keepForm");
p("progress", "moreQty", "saveProgress");
m("saveProgress");
assert(db.quant === 5 && find(mac, ".revisionNotice"), "newer change invalidates review");
m("reloadForm");
assert(mac.qty === 5 && !find(mac, ".revisionNotice"), "reload latest progress");
p("trackMenu:trip", "stop:trip", "stopYes");
act(mac, "saveProgress");
assert(!mac.sheet && db.quant === 5, "stop invalidates pending progress");
reset("offline");
m("space:2", "select:couponA:classic", "credential:couponA", "used:couponA");
p(
  "space:2",
  "select:couponB:classic",
  "credential:couponB",
  "used:couponB",
  "back",
  "settings",
  "sync",
  "reconnect",
);
assert(
  !phone.offline && db.used.length === 2 && db.used.includes("couponA") && db.used.includes("couponB"),
  "offline different vouchers",
);
reset("offline");
for (const click of [p, m]) {
  click("add", "draft:1");
  enter(click === p ? phone : mac, "title", click === p ? "Mobile" : "Desktop");
  click("create");
}
const createdIds = [phone.selected, mac.selected];
p("back", "settings", "sync", "reconnect");
assert(
  !phone.offline &&
    createdIds.every((id) => db.order.includes(id) && db.tracked.includes(id)) &&
    new Set(db.tracked).size === db.tracked.length,
  "offline distinct tracking records",
);
reset("offline");
m("space:2", "card:classic");
p("space:2", "card:classic");
enter(mac, "region", "杭州");
enter(phone, "tail", "7755");
m("cardSave");
p("cardSave", "settings", "sync", "reconnect");
assert(
  !phone.offline && db.cards.classic[2] === "7755" && db.cards.classic[4] === "杭州",
  "offline different fields",
);
reset("offline");
m("space:2", "card:classic");
p("space:2", "card:classic");
enter(mac, "tail", "9911");
enter(phone, "tail", "7755");
m("cardSave");
p("cardSave", "settings", "sync", "reconnect");
assert(
  phone.offline && db.cards.classic[2] === "9911" && detached.local.cards.classic[2] === "7755",
  "real conflict leaves each copy intact",
);
reset();
layout = 3;
render();
m("select:dining", "track:dining");
assert(find(mac, ".toast"), "toast visible on source");
m("back");
assert(!find(mac, ".toast"), "route clears temporary notice");
layout = 0;
// One actionable qualifying change per account/day, not one per unit or reminder.
reset("rolling");
const upcoming = airlinePending(mac);
assert(
  upcoming.length === 1 && upcoming[0].join(" ").includes("1.5") && upcoming[0].join(" ").includes("800"),
  "same-day merged pending",
);
assert(
  airPlanDates("2026-12-23").includes("12/16") && airPlanDates("2026-12-23").includes("12/22"),
  "day leads",
);
const count = badgeCount(mac);
const keep = find(phone, ".memberPanel");
p("metric:3");
assert(
  keep === find(phone, ".memberPanel") && !text(phone, ".vList").includes("800 里") && mac.metric === 0,
  "local filter without sheet remount",
);
p("backToAccount", "card:ca", "panelBack");
assert(phone.sheet === "memberPeek", "return to account");
m("close", "space:2", "select:session:ca", "mute:session");
assert(badgeCount(mac) === count, "air mute does not suppress badge");
m("memberPeek:ca", "close");
assert(mac.space === 2 && mac.selected === "session", "wallet origin preserved");
m("pending", upcoming[0][4]);
assert(mac.sheet === "validity" && mac.airDate === "2026-12-23", "exact pending day");
reset("collision");
assert(
  airlinePending(mac).length === 2 &&
    text(mac, ".vList").includes("1,200") &&
    text(mac, ".vList").includes("考核截止"),
  "redemption and cutoff coexist",
);
for (const [d, kind] of [
  [mac, "redeem"],
  [phone, "qualification"],
]) {
  tap(d, "close", "pending", "validity:ca:2026-12-23:" + kind);
  const day = find(d, ".vDateGroup.focus");
  assert(
    $$(".vEvent", day).length === 2 &&
      $$(".vEvent.focus", day).length === 1 &&
      $(".vEvent[aria-current=true]", day)?.dataset.airKind === kind,
    "same-day event target " + kind,
  );
  tap(d, "metric:1");
  assert(!find(d, ".vEvent.focus") && !d.airKind, "switching scope clears event focus");
}
reset("rolling");
p("close", "pending", "validity:ca:2026-12-23:qualification");
assert($$("#phone .vEvent.focus").length === 2, "combined qualification highlights both units");
p("close", "space:2", "walletMode:1");
const qualificationRow = target(phone, "select:session:");
assert(
  $("strong", qualificationRow).textContent.includes("定级") &&
    qualificationRow.textContent.includes("800") &&
    qualificationRow.textContent.includes("1.5"),
  "expiry summary labels both qualification units",
);
p("space:1", "trackMode:1");
for (const [date, label] of [
  [18, "本场报名"],
  [20, "预计发放"],
  [25, "下场开抢"],
]) {
  const day = target(phone, "day:" + date);
  assert(
    day.textContent.replace(/\s/g, "").includes(label) && day.getAttribute("aria-label").includes(label),
    "visible and accessible calendar action " + date,
  );
}
reset("cycle");
m("metric:1");
assert(!text(mac, ".vFine").includes("考核截止"), "scope-specific explanation");
reset("partial");
m("metric:2");
assert(!find(mac, ".vDateGroup") && find(mac, ".vMissing"), "no fabricated dates");
reset("expired");
assert(airlinePending(mac).length === 0 && target(mac, "air") && !target(phone, "air"), "no stale reminder");
m("close", "space:2", "select:session:ca");
assert(
  text(mac, ".article").includes("12,380") && text(mac, ".article").includes("12/10"),
  "last good wallet snapshot",
);
reset();
m("institution:cathaypacific", "memberPeek:cx", "openMetric:1", "backToAccount");
assert(mac.org === "cathaypacific" && mac.airKey === "cx", "keep active airline");
for (let i = 0; i < 14; i++) {
  reset();
  jump(i);
  assert(text(mac, ".main").length > 20 && text(phone, ".content").length > 10, "guide " + i);
}
