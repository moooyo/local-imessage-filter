// Injected into a disposable copy by scripts/check-design.mjs. Not loaded by the preview.
let checks = 0;
const assert = (ok, label) => {
  if (!ok) throw Error(label);
  checks++;
};
const find = (s) => $(s, $("#mac"));
const target = (a) => find(`[data-action="${a}"]`);
function m(...actions) {
  for (const a of actions) {
    const el = $(`[data-action="${a}"]`, find(".overlay") || $("#mac"));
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
const text = (selector = ".sheet") => find(selector)?.textContent || "";
const noMotion = document.createElement("style");
noMotion.textContent = "*{transition:none!important;animation:none!important}";
document.head.append(noMotion);

layout = 0;
reset();
assert(!$("#phone"), "no iPhone viewport in single-Mac prototype");
assert(pending(mac).some((r) => r[0] === 0 && r[4] === "bind"), "Mac receipt confirmation included");
assert(find(".offer").offsetHeight < 105, "compact Discovery rows");

// Manual entitlement creation & Wallet visibility
m("add", "draft:2");
enter("title", "Draft");
m("create");
assert(text(".listing").includes("Draft"), "manual item in default wallet");
m("add", "draft:4");
assert(!find("#issuer option[value=manual]"), "only real institutions in issuer picker");
m("close");

// Claim -> grant delivery lifecycle & Discovery CTA update
reset();
m("space:2", "select:claim:dragon", "claim", "claimYes", "grant", "grantYes");
assert(db.claim === 2, "claim delivered");
m("space:0", "select:coffee");
assert(!text(".actiondock").includes("打开领取页") && text(".actiondock").includes("查看权益"), "delivered CTA");

// Independent vouchers: credential sheet, direct markUsed confirmation, and scoped undo
reset();
m("space:2", "select:couponA:classic", "credential:couponA", "used:couponA");
assert(benefit("couponA").status === 4 && benefit("couponB").status === 1, "voucher A does not affect B");
m("undo");
assert(benefit("couponA").status === 1, "undo single coupon");
m("markUsed:couponA");
assert(mac.sheet === "markUsed" && text().includes("9514") && !db.used.length, "confirm the exact voucher");
m("panelBack", "markUsed:couponA", "used:couponA");
assert(benefit("couponA").status === 4 && benefit("couponB").status === 1, "direct voucher use");
m("undo");
assert(!db.used.length, "direct use is reversible");

// Unified Wallet: starts at top, empty card profile, 2-decimal precision, shared pool deduction & undo
reset();
m("space:2");
assert(mac.selected === "pool" && find(".listing").scrollTop === 0, "wallet starts at top");
m("card:plain");
assert(find("#tail"), "empty profile editable");
m("close", "select:pool:classic", "calibrate:pool");
enter("balance", "0.004");
m("calibrated");
assert(db.pool === 3.5 && find(".error"), "reject hidden precision");
m("close", "use", "deduct");
assert(db.pool === 3, "shared balance deducted");
m("undo");
assert(db.pool === 3.5, "pool undo");
m("card:classic");
enter("region", "苏州");
m("cardSave");
assert(db.cards.classic[2] === "6031" && db.cards.classic[4] === "苏州", "card saves edited region");
m("undo");
assert(db.cards.classic[2] === "6031" && db.cards.classic[4] === "上海", "undo card field");

// Hide, read-only original, and restore to original position
reset();
m("offerMenu:market", "hide:market", "space:1", "select:market", "direct:0:market");
assert(mac.sheet === "original" && text().includes("最红星期五"), "exact hidden target");
m("hidden", "restore:market", "space:0");
assert(discoverList(mac)[0] === "market", "restore original position");

// Delete to trash, unavailable deep link, read-only deleted tracking, and restore
reset();
m("select:coffee", "offerMenu:coffee", "delete:coffee", "deleteYes", "pending", "direct:2:claim", "direct:1:coffee");
assert(mac.sheet === "unavailable", "deleted target explained");
reset();
m("select:market", "offerMenu:market", "delete:market", "deleteYes", "space:1");
assert(!trackList(mac).includes("market"), "deleted activity removed from active tracking");
m("settings", "trash", "restore:market");
assert(trackList(mac).includes("market"), "restored record available again");

// Stopping tracking preserves unsettled prior award & prior-period claim lifecycle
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

// Binding a receipt to a stopped campaign records enrollment without restarting tracking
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
assert(!isTrack("winterDining") && db.confirmed.includes("winterDining"), "receipt does not restart stopped plan");

// Skipping occurrences & reminder levels
reset();
m("space:1", "select:market", "skip:next", "reminder:market");
assert(!text().includes("本期没有剩余可提醒场次"), "skipping next keeps current occurrence open");
assert(reminderLevel("market") === "开", "current slot reminder active when next skipped");
m("close", "undo");
assert(reminderLevel("market") === "必抢", "undo restores must-grab level");

// Personal reminder time validation & cleanup on stop
reset();
m("add", "draft:1");
enter("title", "Airport");
m("create");
const manualTrackKey = mac.selected;
assert(db.tracked.includes(manualTrackKey) && text(".article").includes("Airport"), "manual tracking title");
m("reminder:" + manualTrackKey);
enter("personal", "2026-12-16T10:00");
m("personal:" + manualTrackKey);
assert(find(".error"), "reject past personal reminder");
enter("personal", "2026-12-20T10:00");
m("personal:" + manualTrackKey);
assert(db.personal[manualTrackKey] === "2026-12-20T10:00" && db.rem[manualTrackKey] === "开", "personal reminder saved");
m("trackMenu:" + manualTrackKey, "stop:" + manualTrackKey, "stopYes");
assert(!db.personal[manualTrackKey] && db.rem[manualTrackKey] === "关", "stop clears personal plan");

// Eligibility override & automatic explanation collapse
reset();
m("select:fly", "track:fly", "fit:fly", "override:2");
assert(!pending(mac).some((r) => r[1] === "cathaypacific" && r[0] === 2), "ineligible signup removed from pending");
reset();
m("filters", "fitFilter:4", "close", "select:market", "fit:market", "override:2");
assert(find(".matchbox details:not([open])"), "automatic explanation isolated");

// Scoped vs global search, edited benefit indexing, favorites search stack, and empty global hint
reset();
m("institution:cmb", "orgspace:2", "search");
enter("q", "国泰");
assert(!target("card:cx"), "issuer-scoped account search");
m("searchScope:1");
assert(target("card:cx"), "global account search");
reset();
m("offerMenu:market", "edit:market");
enter("field", "12345");
m("saveEdit", "search");
enter("q", "12345");
assert(target("direct:0:market"), "edited benefit indexed");
reset();
m("scope:1", "search");
enter("q", "博物馆");
m("searchScope:1", "direct:0:remote", "back");
assert(mac.sheet === "search" && field(mac, "q") === "博物馆" && mac.scope === 1, "search stack preserved");
m("close", "select:dining", "save:dining");
assert(mac.scope === 1 && !mac.detail, "favorite context preserved");
m("search", "searchScope:1");
enter("q", "unmatched-000");
assert(!text("#hits").includes("切到全局"), "correct global empty hint");

// Focus management, settings stack (without sync), and quiet hours toggle
reset();
m("pending");
assert(find(".sheet").contains(document.activeElement), "focus on open");
m("close");
assert(document.activeElement.dataset.action === "pending", "restore focus");
m("settings");
assert(!target("sync"), "no CloudKit sync setting in single-Mac");
m("notification");
assert(!target("primary:0") && text().includes("Mac 本地通知"), "Mac-only notification settings");
m("quiet", "panelBack");
assert(mac.sheet === "settings" && !db.quiet, "settings stack and quiet toggle");

// Empty library health & first card import
reset("empty");
m("health");
assert(text().includes("尚未开始") && !text().includes("最近同步"), "Mac-only health center");
m("close", "import", "importCards");
assert(!target("card:classic"), "no phantom profile");
m("importClassic");
assert(!!db.cards.classic, "import first card");

// Quiet scene
reset("quiet");
assert(!pending(mac).length && !calendarEvents(mac).some((e) => e[0] === 18), "honest quiet scene");

// Multi-month calendar, filter sync, and accessible labels
reset();
m("space:1", "filter:3", "trackMode:1", "day:20");
assert(!target("event:trip:old"), "calendar state filter");
m("filter:0", "day:20", "event:trip:old");
assert(mac.part === "old", "exact prior period");
for (const [date, label] of [
  [18, "本场报名"],
  [20, "预计发放"],
  [25, "下场开抢"],
]) {
  const day = target("day:" + date);
  assert(
    day.textContent.replace(/\s/g, "").includes(label) && day.getAttribute("aria-label").includes(label),
    "visible and accessible calendar action " + date,
  );
}
m("month:-1", "day:30");
assert(mac.month === -1 && target("event:trip:old"), "November agenda");
m("month:1", "month:1", "day:10");
assert(mac.month === 1 && target("event:trip:current"), "next January");
m("today");
assert(mac.day === 18 && mac.month === 0, "today returns to current month");

// Empty issuer & institution tab return
reset();
m("institution:applepay");
assert(!target("clearFilters"), "empty issuer");
m("orgspace:1", "orgspace:2", "back");
assert(!mac.org, "return across institution tabs");

// Field-specific evidence highlighting
reset();
m("locate:market:4");
assert(text("blockquote mark").includes("次月"), "field-specific evidence");
m("locate:market:3");
assert(text("blockquote mark").includes("储值"), "second field evidence");

// Reprocess date validation
reset();
m("settings", "reprocess");
enter("startDate", "2026-12-22");
m("diff");
assert(find(".error"), "reversed dates");

// Arrival banner geometry & explicit arrival
reset("arrival");
assert(
  target("arrive").getBoundingClientRect().bottom <= find(".listing .heading").getBoundingClientRect().top + 1,
  "banner clears date heading",
);
m("arrive");
assert(target("select:cinema") && mac.scroll === 0, "explicit arrival");

// Older progress snapshot cannot overwrite newer cutoff
reset();
m("space:1", "select:trip", "progress", "moreQty", "saveProgress", "progress", "moreQty");
enter("cut", "17");
m("saveProgress");
assert(db.quant === 3 && db.cutoff === 18, "old progress cannot replace the latest snapshot");

// Compact Mac window: nested cross-space return & toast cleared on navigation
reset();
layout = 1;
render();
m("select:dining", "track:dining");
assert(find(".toast"), "toast visible on source");
m("back");
assert(!find(".toast"), "route clears temporary notice");
m("sidebar", "space:2", "select:claim:dragon", "direct:1:coffee", "direct:2:claim", "back", "back");
assert(mac.space === 2 && mac.selected === "claim" && mac.detail, "nested cross-space return in compact Mac");
layout = 0;

// Airline membership, validity timeline, same-day consolidation, and expiry summary
reset("rolling");
const upcoming = airlinePending();
assert(
  upcoming.length === 1 && upcoming[0].join(" ").includes("1.5") && upcoming[0].join(" ").includes("800"),
  "same-day merged pending",
);
assert(airPlanDates("2026-12-23").includes("12/16") && airPlanDates("2026-12-23").includes("12/22"), "day leads");
const count = badgeCount(mac);
const keep = find(".memberPanel");
m("metric:3");
assert(keep === find(".memberPanel") && !text(".vList").includes("800 里"), "local filter without sheet remount");
m("backToAccount", "card:ca", "panelBack");
assert(mac.sheet === "memberPeek", "return to account");
m("close", "space:2", "select:session:ca", "mute:session");
assert(badgeCount(mac) === count, "air mute does not suppress badge");
m("memberPeek:ca", "close");
assert(mac.space === 2 && mac.selected === "session", "wallet origin preserved");
m("pending", upcoming[0][4]);
assert(mac.sheet === "validity" && mac.airDate === "2026-12-23", "exact pending day");
assert($$("#mac .vEvent.focus").length === 2, "combined qualification highlights both units");
m("close", "space:2", "walletMode:1");
const qualificationRow = target("select:session:");
assert(
  $("strong", qualificationRow).textContent.includes("定级") &&
    qualificationRow.textContent.includes("800") &&
    qualificationRow.textContent.includes("1.5"),
  "expiry summary labels both qualification units",
);

reset("collision");
assert(
  airlinePending().length === 2 && text(".vList").includes("1,200") && text(".vList").includes("考核截止"),
  "redemption and cutoff coexist",
);
for (const kind of ["redeem", "qualification"]) {
  m("close", "pending", "validity:ca:2026-12-23:" + kind);
  const day = find(".vDateGroup.focus");
  assert(
    $$(".vEvent", day).length === 2 &&
      $$(".vEvent.focus", day).length === 1 &&
      $(".vEvent[aria-current=true]", day)?.dataset.airKind === kind,
    "same-day event target " + kind,
  );
  m("metric:1");
  assert(!find(".vEvent.focus") && !mac.airKind, "switching scope clears event focus");
}

reset("cycle");
m("metric:1");
assert(!text(".vFine").includes("考核截止"), "scope-specific explanation");

reset("partial");
m("metric:2");
assert(!find(".vDateGroup") && find(".vMissing"), "no fabricated dates");

reset("expired");
assert(airlinePending().length === 0 && target("air"), "no stale reminder and Mac re-login available");
m("close", "space:2", "select:session:ca");
assert(text(".article").includes("12,380") && text(".article").includes("12/10"), "last good wallet snapshot");

reset();
m("institution:cathaypacific", "memberPeek:cx", "openMetric:1", "backToAccount");
assert(mac.org === "cathaypacific" && mac.airKey === "cx", "keep active airline");

// All 14 guide jumps render cleanly
for (let i = 0; i < 14; i++) {
  reset();
  jump(i);
  assert(text(".main").length > 20, "guide " + i);
}
