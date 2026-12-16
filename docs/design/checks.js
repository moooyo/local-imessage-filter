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
    const el = target(d, a);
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
