const rootFor = () => $("#mac");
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
  Object.assign(d, session(), {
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
    warning: d.warning,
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
    Object.assign(d, last, { warning: d.warning });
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
  clearTimeout(notices.get(mac));
  rootFor(mac).replaceChildren();
  db = initial();
  scenario = next;
  mac = session();
  if (["rolling", "cycle", "partial", "expired", "collision"].includes(next)) {
    db.airMode = next;
    go(mac, 0, "", "airchina");
    mac.sheet = "validity";
    mac.target = "ca";
    mac.airKey = "ca";
  }
  if (next === "setup") mac.sheet = "setup";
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
    mac.selected = "";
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
          status: 1,
        });
      } else db.cards[key] = [issuer, title, tail, +id === 3 ? "银行卡" : "会员账户", "未填写"];
    },
    "已保存示例",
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
    `<div class="between"><h2>设计稿导览</h2>${tool("close", "closeGuide", "关闭")}</div><p>示例时间为 2026 年 12 月 18 日。点击场景直接定位，或切换标准 / 窄窗口浏览。</p><div class="guideGrid">${[
      ["discover", "发现与原文", "看条件、收藏、来源与笔记"],
      ["track", "跨期跟踪", "本月进度和上月待发"],
      ["calendar", "日历", "从预计日期返回 11 月奖励"],
      ["wallet", "统一卡包", "两卡共享、卡片资料与使用"],
      ["ticket", "独立凭证", "查看示例券码，操作可撤销"],
      ["todo", "近期待办", "行动角标与回执归属"],
      ["globe", "机构全貌", "先看优惠，再查参与和权益"],
      ["search", "全局搜索", "招行、里程、尚未关联的活动"],
      ["upload", "导入材料", "活动或卡片预览，不读取本机"],
      ["note", "手动新建", "不触发识别，保存在内存示例"],
      ["gear", "设置与运行", "提醒、来源、运行中心与回收站"],
      ["layers", "初次使用", "本机数据源配置与扫描引导"],
      ["camera", "原图定位", "放大合成海报与报名码"],
      ["globe", "会员账户", "里程、航段、同日合并提醒"],
    ]
      .map(([k, t, u], i) => line("scene:" + i, k, t, u))
      .join(
        "",
      )}</div><p class="fine">本页不是实际应用。外部入口、导入、AI 与系统通知均为模拟。所有编辑都仅在内存中。支持 ↑ ↓ 浏览、⌘K 全局搜索、右键活动菜单与 Esc 返回。</p>`;
  $("#help").showModal();
}
function jump(j) {
  $("#help").close();
  if (j === 12 && scenario === "scan") reset();
  if (j === 13) return reset("rolling");
  if (j === 11) {
    reset("setup");
    return;
  }
  if (["setup", "empty", "quiet"].includes(scenario) || (j === 4 && db.used.includes("couponA"))) reset();
  mac.panels = [];
  mac.sheet = "";
  mac.target = "";
  if (j === 0) go(mac, 0);
  if (j === 1) go(mac, 1, "trip");
  if (j === 2) {
    go(mac, 1);
    mac.mode = 1;
    mac.day = 20;
    mac.part = "old";
    mac.selected = "trip";
  }
  if (j === 3) {
    go(mac, 2, "pool");
    mac.wallet = 0;
    mac.source = "classic";
  }
  if (j === 4) {
    go(mac, 2, "couponA");
    mac.sheet = "credential";
    mac.target = "couponA";
  }
  if (j === 5) mac.sheet = "pending";
  if (j === 6) go(mac, 0, "", "cmb");
  if (j === 7) {
    mac.sheet = "search";
    mac.global = true;
    mac.term = "招行";
  }
  if (j === 8) mac.sheet = "import";
  if (j === 9) mac.sheet = "add";
  if (j === 10) mac.sheet = "health";
  if (j === 12) {
    go(mac, 0, "fuel");
    mac.sheet = "poster";
    mac.target = "fuel";
  }
  render();
}
function act(d, command) {
  return perform(d, command);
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
  switch (a) {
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
      if (layout !== 1 && !offers[mac.selected]?.unrelated) mac.detail = false;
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
      if (layout === 1) return sheet(d, "sidebar");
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
      db.newCount = false;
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
          if (!d.space && d.selected === item) d.detail = false;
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
          db.cards[id][2] = t;
          db.cards[id][4] = region;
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
      notify(d, "已保存个人提醒 · 不修改官方时间");
      return;
    }
    case "quiet":
      db.quiet = !db.quiet;
      showSheet(d);
      return;
    case "pause":
      db.paused = !db.paused;
      render();
      return;
    case "retry":
      scenario = "normal";
      render();
      notify(d, "示例任务已重新排队");
      return;
    case "startScan":
      reset("scan");
      return;
    case "finishSetup":
      reset();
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
      if (v === "fuel" && scenario !== "scan") return sheet(d, "poster", v);
      return sheet(d, "open", v);
    case "close":
      close(d, !d.panels.some((p) => isAccountPanel(p.sheet)));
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
document.addEventListener("contextmenu", (e) => {
  let el = e.target.closest(".offer");
  if (el) {
    e.preventDefault();
    act(mac, "offerMenu:" + el.dataset.offer);
  }
});
document.addEventListener("click", (e) => {
  if (e.target.matches(".overlay")) return act(mac, "close");
  const b = e.target.closest("[data-action]");
  if (!b) return;
  if (b.closest(".device")) b.focus({ preventScroll: true });
  act(mac, b.dataset.action);
});
document.addEventListener("change", (e) => {
  if (e.target.id !== "scenario") return;
  if (e.target.value === "arrival" && scenario === "normal" && db.newCount) {
    remember();
    const root = rootFor(mac),
      list = $(".listing", root);
    let anchor = null;
    if (list && list.scrollTop > 0) {
      const top = list.getBoundingClientRect().top;
      const row = $$(".offer", list).find((el) => el.getBoundingClientRect().bottom > top);
      if (row) anchor = { id: row.dataset.offer, y: row.getBoundingClientRect().top };
    }
    scenario = "arrival";
    render();
    if (anchor) {
      const newList = $(".listing", root),
        row = $(`[data-offer="${anchor.id}"]`, root);
      if (row && newList.clientHeight)
        newList.scrollTop +=
          ((row.getBoundingClientRect().top - anchor.y) * newList.offsetHeight) /
          newList.getBoundingClientRect().height;
    }
    remember();
  } else reset(e.target.value);
});
document.addEventListener("input", (e) => {
  if (e.target.id === "q") {
    mac.term = e.target.value;
    $("#hits", rootFor(mac)).innerHTML = searchResults(mac, mac.term, mac.global);
  }
  if (e.target.id === "useQty") previewDebit(mac);
});
document.addEventListener("keydown", (e) => {
  if ($("#help").open) return;
  const d = mac;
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
  if (!d.sheet && !narrow(d) && ["ArrowDown", "ArrowUp"].includes(e.key)) {
    const list = $$(".mac .listing .item");
    if (!list.length) return;
    e.preventDefault();
    let idx = list.findIndex((row) => row.classList.contains("selected"));
    list[Math.max(0, Math.min(list.length - 1, idx + (e.key === "ArrowDown" ? 1 : -1)))].click();
    reveal(d);
  }
});
window.addEventListener("resize", () => {
  if (innerWidth <= 740 && layout !== 1) {
    layout = 1;
    render();
  } else fit();
});
render();
