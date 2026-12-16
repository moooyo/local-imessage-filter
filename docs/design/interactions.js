const rootFor = (d) => (d.phone ? $("#phone") : $("#mac"));
const field = (d, id) => $("#" + id, rootFor(d))?.value.trim() || "";
const toggle = (arr, v) => (arr.includes(v) ? arr.filter((t) => t !== v) : [...arr, v]);
const invalid = (d, msg) => {
  const body = $(".sheetbody", rootFor(d));
  $(".error", body)?.remove();
  body.insertAdjacentHTML("beforeend", `<p class="error">${msg}</p>`);
  body.scrollTop = body.scrollHeight;
};
function reveal(d) {
  let list = $(".listing", rootFor(d)),
    row = $(".item.selected", rootFor(d));
  if (list && row) {
    let a = row.getBoundingClientRect(),
      b = list.getBoundingClientRect();
    if (a.bottom > b.bottom || a.top < b.top) list.scrollTop += row.offsetTop - list.offsetTop - 35;
  }
}
function go(d, n, id = "", org = "", part = "") {
  dismissNotice(d);
  const last = {
    ...d,
    sheet: d.sheet === "search" ? "search" : "",
    panels: [],
    articleScroll: $(".article", rootFor(d))?.scrollTop || 0,
  };
  Object.assign(d, session(d.phone), {
    last,
    space: n,
    selected: id,
    org,
    part,
    detail: !!id && narrow(d),
    wallet: d.wallet,
    byOrg: d.byOrg,
    showSide: d.showSide,
    fold: d.fold,
    offline: d.offline,
    warning: d.warning,
    deferArrival: d.deferArrival,
    airKey: d.airKey,
  });
  if (n === 2 && id && [4, 5].includes(benefit(id)?.status)) d.status = benefit(id).status;
  if (n === 0 && id && (offers[id]?.unrelated || hidden(id) || fitOf(id) === 2)) d.detail = true;
  if (n === 1 && id && db.stopped.includes(id) && !hasUnsettled(id)) d.filter = [4];
}
function back(d) {
  if (d.detail && !d.last?.returnDirect) {
    d.detail = false;
    d.part = "";
    return;
  }
  if (d.last) {
    let last = d.last;
    Object.assign(d, last, { offline: d.offline, warning: d.warning, deferArrival: d.deferArrival });
    return;
  }
  go(d, 0);
  d.last = null;
}
function move(d, n, id, part = "") {
  go(d, n, id, "", part);
  d.last.returnDirect = true;
}
function reset(next = "normal") {
  for (const d of [mac, phone]) {
    clearTimeout(notices.get(d));
    rootFor(d).replaceChildren();
  }
  detached = null;
  db = library = initial();
  scenario = next;
  mac = session(false);
  phone = session(true);
  current = layout === 2 ? phone : mac;
  phone.offline = next === "offline";
  if (phone.offline) disconnect();
  if (["rolling", "cycle", "partial", "expired", "collision"].includes(next)) {
    db.airMode = next;
    for (const d of [mac, phone]) {
      go(d, 0, "", "airchina");
      d.sheet = "validity";
      d.target = "ca";
      d.airKey = "ca";
    }
  }
  if (next === "setup") {
    mac.sheet = "setup";
    phone.sheet = "setup";
  }
  if (next === "quiet") {
    db.receipts = false;
    db.airMode = "quiet";
    db.skipped = ["now", "next"];
    db.rem.market = "关";
    db.pool = 0;
    db.ledger.unshift("12/18 · 已用完");
    db.used = ["couponA"];
    db.claim = 2;
    db.tracked = ["market", "coffee"];
    db.paid = true;
    mac.sheet = "pending";
    phone.sheet = "pending";
  }
  if (next === "empty") {
    db.order = [];
    db.tracked = [];
    db.favorites = [];
    db.receipts = false;
    db.cards = {};
    db.empty = true;
    db.claim = 2;
    db.pool = 0;
    db.used = ["couponA", "couponB"];
    mac.selected = phone.selected = "";
  }
  render();
}
const validPoints = (v) =>
  Number.isFinite(v) && Math.abs(v * 100 - Math.round(v * 100)) < 1e-6 && (v === 0 || v >= 0.01);
function highlightEvidence(section, offer, index) {
  const quote = $("blockquote", section),
    hint = $(".sourceHint", section);
  if (!quote || !hint) return;
  const labels = ["适用条件", "活动时间", "参与方式", "次数与限制", "奖励发放"];
  const label = labels[index] || "该字段";
  if (offer.passages?.[index]) {
    quote.replaceChildren(
      ...offer.passages.map((sentence, i) => {
        const line = document.createElement(index === i ? "mark" : "span");
        line.textContent = sentence;
        return line;
      }),
    );
    hint.textContent = label + " · 已标出对应原句";
  } else {
    hint.textContent = label + " · 未定位到独立原句，请核对整段原文。";
  }
}
function previewDebit(d) {
  let v = Number(field(d, "useQty")),
    eligible = v > 0 && v <= db.pool && validPoints(v);
  let root = rootFor(d);
  $("#remainder", root).textContent = eligible
    ? `使用后剩余 ${number(db.pool - v)} 点`
    : "请填写不超过余额的正数，最多两位小数。";
  $('[data-action="deduct"]', root).disabled = !eligible;
}
function create(d, id) {
  const title = field(d, "title"),
    desc = field(d, "desc"),
    tail = field(d, "tail"),
    issuer = field(d, "issuer"),
    key = "manual" + ++seq;
  if (!title) return invalid(d, "请填写名称。");
  if (tail && !/^\d{4}$/.test(tail)) return invalid(d, "尾号应为四位数字，或留空。");
  const photo = $("#attached", rootFor(d))?.dataset.added;
  change(
    d,
    () => {
      db.changed = true;
      if (+id <= 1) {
        offers[key] = {
          bank: "manual",
          id: key,
          name: title,
          value: title,
          type: "手动",
          period: "本期",
          fit: 1,
          match: "待核实",
          why: "仅根据手动填写的内容记录。",
          at: "10:05",
          date: "12/18",
          when: "时间待补",
          cond: "个人记录",
          pace: "未指定频次",
          rule: esc(desc) || "尚未补充",
          term: "未填写",
          limit: "未填写",
          reward: "未填写",
          source: "个人提供",
          quote: esc(desc) || "无原文",
          entry: "查看说明",
        };
        db.order.unshift(key);
        if (+id === 1) db.tracked.unshift(key);
        if (photo) db.notes[key] = "已附示例照片，不触发识别。";
      } else if (+id === 2) {
        db.custom.push({
          id: key,
          bank: "manual",
          owners: [],
          value: "已记录",
          name: title,
          type: "独立权益",
          rank: 700,
          when: "日期待补",
          desc: desc || "手动记录",
          photo: !!photo,
          status: 1,
        });
      } else db.cards[key] = [issuer, title, tail, +id === 3 ? "银行卡" : "会员账户", "未填写"];
    },
    d.offline ? "已存本机 · 待同步" : "已保存示例",
    () => {
      if (+id <= 2) go(d, +id, key);
      else {
        go(d, 2);
        d.wallet = 0;
        d.detail = false;
      }
    },
  );
  if (+id <= 2) reveal(d);
  if (+id > 2) {
    let l = $(".listing", rootFor(d));
    if (l) l.scrollTop = l.scrollHeight;
  }
}
issuers.manual = "个人记录";
function guide() {
  $("#help").innerHTML =
    `<div class="between"><h2>设计稿导览</h2>${tool("close", "closeGuide", "关闭")}</div><p>示例时间为 2026 年 12 月 18 日。点击场景直接定位，或在两端独立浏览。</p><div class="guideGrid">${[
      ["discover", "发现与原文", "看条件、收藏、来源与笔记"],
      ["track", "跨期跟踪", "本月进度和上月待发"],
      ["calendar", "日历", "从预计日期返回 11 月奖励"],
      ["wallet", "统一卡包", "两卡共享、卡片资料与使用"],
      ["ticket", "独立凭证", "查看示例券码，操作可撤销"],
      ["todo", "近期待办", "两端角标与回执归属"],
      ["globe", "机构全貌", "先看优惠，再查参与和权益"],
      ["search", "全局搜索", "招行、里程、尚未关联的活动"],
      ["upload", "Mac 导入", "活动或卡片预览，不读取本机"],
      ["note", "手动新建", "手机可离线创建并模拟附图"],
      ["gear", "设置与运行", "同步、提醒、来源和回收站"],
      ["layers", "初次使用", "本地建库与 iCloud 接入"],
      ["camera", "原图定位", "放大合成海报与报名码"],
      ["globe", "会员账户", "里程、航段、同日合并提醒"],
    ]
      .map(([k, t, u], i) => line("scene:" + i, k, t, u))
      .join(
        "",
      )}</div><p class="fine">本页不是实际应用。外部入口、拍照、导入、AI、系统通知和同步均为模拟。所有编辑都仅在内存中。Mac 使用 ↑ ↓ 浏览、⌘K 搜索，Esc 返回。iPhone 可以轻扫或长按活动。</p>`;
  $("#help").showModal();
}
function jump(j) {
  $("#help").close();
  if (j === 12 && (phone.offline || scenario === "scan")) reset();
  if (j === 13) return reset("rolling");
  if (j === 11) {
    reset("setup");
    return;
  }
  if (j === 8 && layout === 2) layout = innerWidth < 810 ? 3 : 1;
  if (["setup", "empty", "quiet"].includes(scenario) || (j === 4 && db.used.includes("couponA"))) reset();
  for (const d of [mac, phone]) {
    d.panels = [];
    d.sheet = "";
    d.target = "";
    if (j === 0) go(d, 0);
    if (j === 1) go(d, 1, "trip");
    if (j === 2) {
      go(d, 1);
      d.mode = 1;
      d.day = 20;
      d.part = "old";
      d.selected = "trip";
    }
    if (j === 3) {
      go(d, 2, "pool");
      d.wallet = 0;
      d.source = "classic";
    }
    if (j === 4) {
      go(d, 2, "couponA");
      d.sheet = "credential";
      d.target = "couponA";
    }
    if (j === 5) d.sheet = "pending";
    if (j === 6) go(d, 0, "", "cmb");
    if (j === 7) {
      d.sheet = "search";
      d.global = true;
      d.term = "招行";
    }
    if (j === 8) d.sheet = d.phone ? "" : "import";
    if (j === 9) d.sheet = "add";
    if (j === 10) d.sheet = d.phone ? "settings" : "health";
    if (j === 12) {
      go(d, 0, "fuel");
      d.sheet = "poster";
      d.target = "fuel";
    }
  }
  render();
}
function act(d, command) {
  current = d;
  return onDevice(d, () => perform(d, command));
}
function perform(d, command) {
  const [a, v, z, part] = command.split(":"),
    n = Number(v),
    id = d.target,
    root = rootFor(d);
  remember();
  if (d.sheet && !validPanel(d)) {
    close(d, true);
    notify(d, "记录已更新，请重新查看");
    return;
  }
  if (
    ["select", "event", "past", "back", "scope", "trackMode", "walletMode", "day", "today", "month"].includes(
      a,
    )
  )
    dismissNotice(d);
  if (["saveProgress", "cardSave", "calibrated"].includes(a)) {
    const required = { saveProgress: "progress", cardSave: "card", calibrated: "calibrate" }[a];
    if (d.sheet !== required || !d.formBase) return;
    if (reviewForm(d)) {
      $(".revisionNotice", root)?.scrollIntoView({ block: "nearest" });
      return;
    }
  }
  switch (a) {
    case "reloadForm":
    case "keepForm": {
      if (!d.formBase || !reviewForm(d)) return;
      const latest = formSnapshot(d.sheet, id);
      if (a === "reloadForm") {
        if (d.sheet === "calibrate") $("#balance", root).value = latest.balance;
        if (d.sheet === "progress") {
          d.qty = latest.qty;
          $("#qty", root).textContent = d.qty + " 笔";
          $("#cut", root).value = latest.cut;
        }
        if (d.sheet === "card")
          for (const k of ["tail", "region"])
            if (latest[k] !== d.formBase[k]) $("#" + k, root).value = latest[k];
      }
      d.formBase = latest;
      $(".revisionNotice", root)?.remove();
      $(".savebar .primary", root)?.focus();
      return;
    }
    case "markUsed": {
      const coupon = benefit(v);
      if (!d.sheet && d.space === 2 && d.selected === v && coupon?.status === 1 && coupon.code)
        return sheet(d, "markUsed", v);
      return;
    }
    case "confirm":
      if (canEnroll(v)) return sheet(d, "confirm", v);
      return notify(d, "当前场次已变化，无法确认报名");
    case "progress":
      if (d.space === 1 && live("trip") && isTrack("trip")) return sheet(d, "progress", "trip");
      return;
    case "draft": {
      sheet(d, "draft", v);
      if (d.org && +v > 2) $("#issuer", root).value = d.org;
      return;
    }
    case "memberPeek":
    case "validity": {
      const key = v || (d.org === "airchina" ? "ca" : "cx");
      if (a === "memberPeek" && isAccountPanel(d.sheet) && d.target === key) return close(d, true);
      if (!db.cards[key]) return sheet(d, "manage");
      d.metric = 0;
      d.airDate = z || "";
      d.airKind = part || "";
      d.airKey = key;
      return sheet(d, a, key);
    }
    case "panelBack":
      return close(d);
    case "layout":
      layout = n;
      if (layout !== 3 && !offers[mac.selected]?.unrelated) mac.detail = false;
      current = layout === 2 ? phone : mac;
      break;
    case "night":
      night = !night;
      studio();
      fit();
      return;
    case "contrast":
      contrast = !contrast;
      studio();
      fit();
      return;
    case "size":
      larger = !larger;
      studio();
      fit();
      return;
    case "guide":
      guide();
      return;
    case "closeGuide":
      $("#help").close();
      return;
    case "scene":
      jump(n);
      return;
    case "reset":
      reset();
      return;
    case "space":
      go(d, n);
      d.last = null;
      break;
    case "back":
      back(d);
      break;
    case "sidebar":
      if (layout === 3) return sheet(d, "sidebar");
      d.showSide = !d.showSide;
      break;
    case "group":
      d.fold = toggle(d.fold, n);
      break;
    case "institution":
      go(d, 0, "", v);
      break;
    case "orgspace":
      {
        const last = d.last;
        go(d, n, "", d.org);
        d.last = last;
      }
      break;
    case "direct":
      if (
        (n === 0 && !live(z)) ||
        (n === 1 && (!live(z) || (!isTrack(z) && !db.stopped.includes(z)))) ||
        (n === 2 && !benefit(z))
      )
        return sheet(d, "unavailable", z);
      if (n === 0 && hidden(z)) return sheet(d, "original", z);
      move(d, n, z, part);
      break;
    case "scope":
      d.detail = false;
      d.scope = n;
      d.scroll = 0;
      d.expanded = false;
      break;
    case "order":
      d.byOrg = 1 - d.byOrg;
      d.scroll = 0;
      break;
    case "select":
      if (d.space === 1 && v === "trip" && d.filter.includes(3) && !d.filter.includes(1)) {
        d.selected = v;
        d.part = "old";
        d.detail = narrow(d);
        break;
      }
      d.selected = v;
      d.source = z || "";
      d.part = "";
      d.detail = narrow(d);
      if (d.last) d.last.returnDirect = false;
      break;
    case "clearFilters":
      d.facets = {};
      d.fit = d.status = 0;
      d.filter = [];
      d.query = d.bank = "";
      d.expanded = false;
      break;
    case "dismissWarning":
      d.warning = false;
      break;
    case "arrive":
      if (!db.order.includes("cinema")) db.order.unshift("cinema");
      if (db.newCount && !detached) (d.phone ? mac : phone).deferArrival = true;
      db.newCount = false;
      d.deferArrival = false;
      d.scroll = 0;
      d.selected = "cinema";
      break;
    case "star":
    case "save": {
      if (!offers[v]) return;
      const was = db.favorites.includes(v);
      change(
        d,
        () => {
          db.favorites = toggle(db.favorites, v);
          if (was && d.scope && d.selected === v) d.detail = false;
        },
        was ? "已取消收藏" : "已收藏",
      );
      return;
    }
    case "hide":
    case "deleteYes": {
      const item = a === "hide" ? v : id;
      change(
        d,
        () => {
          let key = a === "hide" ? "hidden" : "trash";
          if (!db[key].includes(item)) db[key].push(item);
          for (const panel of detached ? [d] : [mac, phone])
            if (!panel.space && panel.selected === item) panel.detail = false;
        },
        a === "hide" ? "已隐藏这条活动" : "已移入回收站",
      );
      return;
    }
    case "restore": {
      const key = d.sheet === "trash" ? "trash" : "hidden";
      change(
        d,
        () => {
          db[key] = db[key].filter((k) => k !== v);
        },
        "已恢复至原时间位置",
      );
      return;
    }
    case "track": {
      if (isTrack(v)) {
        move(d, 1, v);
        break;
      }
      change(
        d,
        () => {
          db.stopped = db.stopped.filter((k) => k !== v);
          db.tracked.unshift(v);
          db.rem[v] = "关";
          delete db.personal[v];
        },
        "已加入跟踪 · 提醒关",
      );
      $(".toast", root)?.insertAdjacentHTML("beforeend", button("reminder:" + v, "设置提醒", "text"));
      return;
    }
    case "stopYes":
      change(
        d,
        () => {
          if (!db.stopped.includes(id)) db.stopped.unshift(id);
          delete db.personal[id];
          db.tracked = db.tracked.filter((t) => t !== id);
          db.rem[id] = "关";
          d.detail = false;
        },
        "已停止后续跟踪，保留历史",
      );
      return;
    case "joined":
      if (d.sheet === "confirm" && canEnroll(id)) change(d, () => db.confirmed.push(id), "已确认本期报名");
      return;
    case "skip":
    case "resume": {
      const offer = ["now", "next"].includes(v) ? "market" : v;
      if (
        !live(offer) ||
        !isTrack(offer) ||
        (v !== "next" && db.confirmed.includes(offer)) ||
        (a === "skip") === db.skipped.includes(v)
      )
        return;
      change(
        d,
        () => {
          db.skipped = toggle(db.skipped, v);
          if (a === "skip" && offer !== "market") {
            db.rem[offer] = "关";
            delete db.personal[offer];
          }
        },
        a === "skip" ? "仅跳过这一场" : "本场已恢复",
      );
      return;
    }
    case "less":
    case "moreQty":
      d.qty = Math.max(0, d.qty + (a === "less" ? -1 : 1));
      $("#qty", root).textContent = d.qty + " 笔";
      return;
    case "saveProgress": {
      let cut = Number(field(d, "cut"));
      change(
        d,
        () => {
          db.progressLog.unshift(`12/${cut} · 手动记录 ${d.qty} 笔`);
          if (cut >= db.cutoff) {
            db.quant = d.qty;
            db.cutoff = cut;
          }
        },
        cut < db.cutoff ? "已补记，保留较新进度" : "已记录 12 月进度",
      );
      return;
    }
    case "paidYes":
      if (d.sheet === "paid" && !db.paid)
        change(
          d,
          () => {
            db.paid = true;
          },
          "11 月资格已到账",
        );
      return;
    case "transferClaimYes":
    case "transferGrantYes": {
      const claim = a === "transferClaimYes";
      if (d.sheet === (claim ? "transferClaim" : "transferGrant") && db.transfer === (claim ? 0 : 1))
        change(
          d,
          () => {
            db.transfer++;
            d.status = 0;
          },
          claim ? "已领取，等待服务发放" : "接送机服务已到账",
        );
      return;
    }
    case "claimYes":
    case "grantYes":
      if (d.sheet !== (a === "claimYes" ? "claim" : "grant") || db.claim !== (a === "claimYes" ? 0 : 1))
        return;
      change(
        d,
        () => {
          db.claim = a === "claimYes" ? 1 : 2;
          db.mute = db.mute.filter((k) => k !== "claim");
          d.status = 0;
        },
        a === "claimYes" ? "领取已记录，等待发放" : "券已到账，01/15 到期",
      );
      return;
    case "filter":
      if (d.space === 1) d.filter = n ? toggle(d.filter, n - 1) : [];
      else d.status = n;
      d.scroll = 0;
      d.part = "";
      break;
    case "trackMode":
      d.mode = n;
      d.scroll = 0;
      break;
    case "month":
    case "today":
    case "day":
      {
        if (a === "month") {
          d.month += n;
          d.day = 1;
        } else if (a === "today") {
          d.month = 0;
          d.day = 18;
        } else d.day = n;
        const event = calendarEvents(d).find((e) => e[0] === d.day);
        d.part = event?.[3] || "";
        d.selected = event?.[1] || "";
        d.scroll = 0;
      }
      break;
    case "event":
      d.selected = v;
      d.part = z;
      d.detail = narrow(d);
      break;
    case "past":
      d.selected = "trip";
      d.part = "old";
      d.detail = narrow(d);
      break;
    case "walletMode":
      d.wallet = n;
      d.scroll = 0;
      break;
    case "fold":
      d.collapsed = toggle(d.collapsed, v);
      break;
    case "mute":
      change(
        d,
        () => (db.mute = toggle(db.mute, v)),
        db.mute.includes(v) ? "已恢复提醒" : "已静音，待办仍保留",
      );
      return;
    case "used":
      if (
        ["credential", "markUsed"].includes(d.sheet) &&
        id === v &&
        benefit(v)?.status === 1 &&
        !db.used.includes(v)
      )
        change(
          d,
          () => {
            db.used.push(v);
            d.status = 4;
          },
          "已标记这张券为已用",
        );
      return;
    case "copyCode":
      navigator.clipboard?.writeText(benefit(id).code).then(
        () => notify(d, "已复制示例券码"),
        () => notify(d, "请手动复制示例码"),
      );
      return;
    case "preset":
      $("#useQty", root).value = v;
      previewDebit(d);
      return;
    case "deduct": {
      let qty = Number(field(d, "useQty"));
      if (!(qty > 0 && qty <= db.pool) || !validPoints(qty))
        return invalid(d, "请按实际余额填写，最多两位小数。");
      change(
        d,
        () => {
          db.pool = Math.round((db.pool - qty) * 100) / 100;
          db.ledger.unshift(`12/18 · 手动扣减　−${number(qty)} 点`);
          if (!db.pool) d.status = 4;
        },
        `共享剩余 ${number(db.pool - qty)} 点`,
      );
      return;
    }
    case "calibrated": {
      let raw = field(d, "balance"),
        val = Number(raw);
      if (id === "pool" && !validPoints(val)) return invalid(d, "余额最多保留两位小数。");
      if (!raw || !Number.isFinite(val) || val < 0 || val > 1e8 || (id === "miles" && !Number.isInteger(val)))
        return invalid(d, "请输入有效的非负余额。");
      change(
        d,
        () => {
          db[id] = val;
          if (id === "pool") {
            db.ledger.unshift(`12/18 · 手动校准　${number(val)} 点`);
            d.status = val ? 0 : 4;
          } else db.calibrated = true;
        },
        "已手动校准",
      );
      return;
    }
    case "complete":
      db.complete = !db.complete;
      return showSheet(d);
    case "cardSave": {
      let t = field(d, "tail"),
        region = field(d, "region");
      if (t && !/^\d{4}$/.test(t)) return invalid(d, "尾号可留空，或填写四位数字。");
      change(
        d,
        () => {
          if (t !== d.formBase.tail) db.cards[id][2] = t;
          if (region !== d.formBase.region) db.cards[id][4] = region;
        },
        "资料已保存，权益保留",
      );
      return;
    }
    case "override":
      change(
        d,
        () => {
          if (n === 0) delete db.fit[id];
          else db.fit[id] = n === 1 ? 0 : 2;
        },
        n ? "已记录个人判断" : "已恢复自动判断",
      );
      return;
    case "saveNote":
      change(d, () => (db.notes[id] = field(d, "memo")), "已保存个人笔记");
      return;
    case "saveEdit":
      if (!field(d, "field")) return invalid(d, "请填写收益。");
      change(d, () => (db.edits[id] = field(d, "field")), "已修改并锁定");
      return;
    case "unlock":
      change(d, () => delete db.edits[id], "已解锁");
      return;
    case "bound":
    case "ignoreReceipt":
      if (v && (!receiptCandidates.includes(v) || !live(v)))
        return invalid(d, "请先恢复对应活动，再核对回执。");
      change(
        d,
        () => {
          db.receipts = false;
          if (v) {
            if (!db.stopped.includes(v) && !db.tracked.includes(v)) db.tracked.unshift(v);
            if (!db.confirmed.includes(v)) db.confirmed.push(v);
          }
        },
        v ? "已核对回执" : "已忽略这条回执",
      );
      return;
    case "importClassic":
      return change(
        d,
        () => {
          db.cards.classic ??= structuredClone(baseCards.classic);
          db.changed = true;
        },
        "已录入卡片",
        () => go(d, 2),
      );
    case "diff": {
      if (d.sheet === "reprocess") {
        const start = field(d, "startDate"),
          end = field(d, "endDate");
        if (!start || !end || start > end) return invalid(d, "请选择有效范围，开始日期不能晚于结束日期。");
      }
      return sheet(d, "diff");
    }
    case "commitImport":
      if (!live("cinema")) return sheet(d, "unavailable", "cinema");
      if (hidden("cinema")) return sheet(d, "original", "cinema");
      change(
        d,
        () => {
          db.changed = true;
          if (!db.order.includes("cinema")) db.order.unshift("cinema");
          db.newCount = false;
        },
        "导入完成，无重复活动",
        () => move(d, 0, "cinema"),
      );
      return;
    case "level": {
      const l = ["关", "开", "必抢"][n];
      db.rem[id] = l;
      if (l === "关") delete db.personal[id];
      showSheet(d);
      render();
      return;
    }
    case "personal": {
      const t = field(d, "personal");
      if (!t || t <= "2026-12-18T10:05")
        return invalid(d, "请选择晚于示例当前时间（12 月 18 日 10:05）的个人时间。");
      db.personal[id] = t;
      db.rem[id] = "开";
      close(d, true);
      render();
      notify(d, "已保存在本机 · 不修改官方时间");
      return;
    }
    case "primary":
      db.primary = n;
      showSheet(d);
      return;
    case "quiet":
      db.quiet = !db.quiet;
      showSheet(d);
      return;
    case "reconnect":
      return reconnect(d);
    case "toggleSync":
      if (!db.sync) return reconnect(d);
      disconnect();
      library.sync = detached.local.sync = false;
      render();
      return;
    case "pause":
      db.paused = !db.paused;
      render();
      return;
    case "retry":
      if (phone.offline) return reconnect(d);
      scenario = "normal";
      render();
      notify(d, "示例任务已重新排队");
      return;
    case "cache":
      notify(d, "已清理示例缓存，保留待上传内容");
      return;
    case "startScan":
      reset("scan");
      return;
    case "finishSetup":
      reset();
      return;
    case "camera":
      $("#attached", root).textContent = "已附 1 张示例照片 · 不触发 AI";
      $("#attached", root).dataset.added = "1";
      return;
    case "create":
      create(d, id);
      return;
    case "facet":
    case "resetFacets":
    case "fitFilter": {
      let top = $(".sheetbody", root)?.scrollTop || 0;
      if (a === "resetFacets") {
        d.facets = {};
        d.fit = 0;
      } else if (a === "fitFilter") d.fit = n;
      else {
        const picks = toggle(d.facets[v] || [], dimensions[v][1][+z]);
        if (picks.length) d.facets[v] = picks;
        else delete d.facets[v];
      }
      d.scroll = 0;
      render();
      if ($(".sheetbody", root)) $(".sheetbody", root).scrollTop = top;
      return;
    }
    case "bank":
      d.bank = v;
      d.scroll = 0;
      render();
      return;
    case "clearFit":
      d.fit = 0;
      break;
    case "clearBank":
      d.bank = "";
      break;
    case "clearQ":
      d.query = "";
      d.expanded = false;
      break;
    case "searchScope":
      d.global = !!n;
      showSheet(d);
      return;
    case "applySearch":
    case "expandSearch":
      d.query = d.term;
      d.expanded = a === "expandSearch";
      d.detail = false;
      d.scroll = 0;
      close(d);
      break;
    case "expand":
      d.expanded = true;
      break;
    case "collapseQ":
      d.expanded = false;
      break;
    case "undo":
      return undo(d);
    case "zoom": {
      const image = $(".posterImage", root);
      image.classList.toggle("zoom");
      const frame = image.parentElement;
      frame.scrollLeft = (image.offsetWidth - frame.clientWidth) / 2;
      frame.scrollTop = image.offsetHeight * 0.68 - frame.clientHeight / 2;
      return;
    }
    case "locate": {
      const section = $('details[data-section="source"]', root);
      const article = $(".article", root);
      section.open = true;
      highlightEvidence(section, offers[v], Number(z));
      $("summary", section).focus({ preventScroll: true });
      article.scrollTop +=
        ((section.getBoundingClientRect().top - article.getBoundingClientRect().top) * article.offsetHeight) /
          article.getBoundingClientRect().height -
        22;
      return;
    }
    case "open":
      if (v === "fuel" && !d.offline && scenario !== "scan") return sheet(d, "poster", v);
      return sheet(d, "open", v);
    case "close":
      close(d, !d.panels.some((p) => isAccountPanel(p.sheet)));
      return;
    case "tall":
      d.tall = !d.tall;
      $(".sheet", root)?.classList.toggle("tall", d.tall);
      return;
    default:
      if (airlineAction(d, a, v, z)) {
        const selected = $('.memberPanel [aria-pressed="true"],.memberPanel .vFull', root);
        const focus = a === "airPick" ? $('.airAccounts [aria-selected="true"]', root) : selected;
        focus?.focus({ preventScroll: true });
        return;
      }
      return sheet(d, a, v);
  }
  render();
  if (["direct", "filter", "mode", "event", "space", "past", "order", "scope", "day"].includes(a)) reveal(d);
}
let press = null,
  hold,
  suppress = 0;
document.addEventListener("pointerdown", (e) => {
  const root = e.target.closest(".device");
  if (root) current = root.id === "phone" ? phone : mac;
  const row = e.target.closest(".phone .offer");
  if (e.target.closest(".grab")) press = { handle: true, y: e.clientY };
  if (!row) return;
  press = { row, x: e.clientX, y: e.clientY };
  hold = setTimeout(() => {
    if (press?.row === row) {
      act(phone, "offerMenu:" + row.dataset.offer);
      suppress = Date.now() + 500;
      press = null;
    }
  }, 520);
});
document.addEventListener("pointermove", (e) => {
  if (press?.row && Math.hypot(e.clientX - press.x, e.clientY - press.y) > 8) clearTimeout(hold);
});
document.addEventListener("pointercancel", () => {
  press = null;
  clearTimeout(hold);
});
document.addEventListener("pointerup", (e) => {
  clearTimeout(hold);
  if (!press) return;
  if (press.handle && Math.abs(e.clientY - press.y) > 20) {
    phone.tall = e.clientY < press.y;
    $(".phone .sheet")?.classList.toggle("tall", phone.tall);
    suppress = Date.now() + 300;
  }
  if (press.row && Math.abs(e.clientX - press.x) > 28 && Math.abs(e.clientY - press.y) < 32) {
    $$(".swiped").forEach((el) => el.classList.remove("swiped"));
    press.row.parentElement.classList.toggle("swiped", e.clientX < press.x);
    suppress = Date.now() + 300;
  }
  press = null;
});
document.addEventListener("contextmenu", (e) => {
  let el = e.target.closest(".offer");
  if (el) {
    e.preventDefault();
    act(el.closest(".phone") ? phone : mac, "offerMenu:" + el.dataset.offer);
  }
});
document.addEventListener("click", (e) => {
  if (Date.now() < suppress) return;
  if (e.target.matches(".overlay")) return act(e.target.closest(".phone") ? phone : mac, "close");
  const revealed = e.target.closest(".swiped .offer");
  if (revealed) {
    revealed.parentElement.classList.remove("swiped");
    return;
  }
  const b = e.target.closest("[data-action]");
  if (!b) return;
  const d = b.closest(".phone") ? phone : b.closest(".mac") ? mac : current;
  if (b.closest(".device")) b.focus({ preventScroll: true });
  act(d, b.dataset.action);
});
document.addEventListener("change", (e) => {
  if (e.target.id !== "scenario") return;
  if (e.target.value === "arrival" && scenario === "normal" && db.newCount) {
    remember();
    const anchors = [mac, phone].map((d) => {
      const root = rootFor(d),
        list = $(".listing", root);
      if (!list || list.scrollTop === 0) return null;
      const top = list.getBoundingClientRect().top;
      const row = $$(".offer", list).find((el) => el.getBoundingClientRect().bottom > top);
      return row && { d, id: row.dataset.offer, y: row.getBoundingClientRect().top };
    });
    scenario = "arrival";
    render();
    for (const anchor of anchors) {
      if (!anchor) continue;
      const { d, id, y } = anchor,
        root = rootFor(d),
        list = $(".listing", root),
        row = $(`[data-offer="${id}"]`, root);
      if (row && list.clientHeight)
        list.scrollTop +=
          ((row.getBoundingClientRect().top - y) * list.offsetHeight) / list.getBoundingClientRect().height;
    }
    remember();
  } else reset(e.target.value);
});
document.addEventListener("input", (e) => {
  const d = e.target.closest(".phone") ? phone : mac;
  if (e.target.id === "q") {
    d.term = e.target.value;
    $("#hits", rootFor(d)).innerHTML = onDevice(d, () => searchResults(d, d.term, d.global));
  }
  if (e.target.id === "useQty") onDevice(d, () => previewDebit(d));
});
document.addEventListener("keydown", (e) => {
  if ($("#help").open) return;
  const d = e.target.closest(".phone") ? phone : e.target.closest(".mac") ? mac : current;
  if (e.key === "Escape") {
    if (d.sheet === "validity" && !d.airDate) act(d, "backToAccount");
    else if (d.sheet) act(d, "panelBack");
    else if (d.detail || d.org) act(d, "back");
    return;
  }
  if (d.sheet && e.key === "Tab") {
    const targets = $$(".sheet :is(button,input,select,textarea,summary):not(:disabled)", rootFor(d)).filter(
      (x) => x.getClientRects().length,
    );
    if (!targets.length) return;
    const i = targets.indexOf(e.target);
    e.preventDefault();
    targets[(i + (e.shiftKey ? -1 : 1) + targets.length) % targets.length].focus();
    return;
  }
  if (e.target.matches("input,textarea,select")) return;
  if (e.key === "Enter" && e.target.matches(".item")) e.target.click();
  if ((e.metaKey || e.ctrlKey) && e.key === "k") {
    e.preventDefault();
    act(d, "search:global");
    return;
  }
  if (d === mac && !d.sheet && !narrow(d) && ["ArrowDown", "ArrowUp"].includes(e.key)) {
    const list = $$(".mac .listing .item");
    if (!list.length) return;
    e.preventDefault();
    let idx = list.findIndex((row) => row.classList.contains("selected"));
    list[Math.max(0, Math.min(list.length - 1, idx + (e.key === "ArrowDown" ? 1 : -1)))].click();
    reveal(d);
  }
});
window.addEventListener("resize", () => {
  if (innerWidth <= 740 && layout !== 2) {
    layout = 2;
    current = phone;
    render();
  } else fit();
});
render();
