const rootFor = () => $("#mac");
const field = (d, id) => $("#" + id, rootFor())?.value.trim() || "";
const toggle = (arr, v) => (arr.includes(v) ? arr.filter((t) => t !== v) : [...arr, v]);
const invalid = (d, msg) => {
  const body = $(".sheetbody", rootFor());
  $(".error", body)?.remove();
  body.insertAdjacentHTML("beforeend", `<p class="error">${msg}</p>`);
  body.scrollTop = body.scrollHeight;
};
function reveal() {
  const list = $(".listing", rootFor()),
    row = $(".item.selected", rootFor());
  if (list && row) {
    const a = row.getBoundingClientRect(),
      b = list.getBoundingClientRect();
    if (a.bottom > b.bottom || a.top < b.top) list.scrollTop += row.offsetTop - list.offsetTop - 35;
  }
}
function go(d, n, id = "", org = "", part = "") {
  dismissNotice();
  const last = {
    ...d,
    sheet: d.sheet === "search" ? "search" : "",
    panels: [],
    articleScroll: $(".article", rootFor())?.scrollTop || 0,
  };
  Object.assign(d, session(), {
    last,
    space: n,
    selected: id,
    org,
    part,
    detail: !!id && narrow(),
    wallet: d.wallet,
    byOrg: d.byOrg,
    showSide: d.showSide,
    fold: d.fold,
    warning: d.warning,
    airKey: d.airKey,
    settingsTab: d.settingsTab,
    consumedChannel: d.consumedChannel,
  });
  if (n === 2 && id && [4, 5, 7, 8].includes(benefit(id)?.status)) d.status = benefit(id).status;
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
    const last = d.last;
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
  dismissNotice();
  for (const k of Object.keys(offers)) if (k.startsWith("manual")) delete offers[k];
  rootFor().replaceChildren();
  db = initial();
  scenario = next;
  mac = session();
  if (["rolling", "cycle", "partial", "expired", "collision"].includes(next)) {
    db.airMode = next;
    go(mac, 0, "", "airchina");
    mac.sheet = "validity";
    mac.target = "ca";
    mac.airKey = "ca";
    mac.airFromPeek = true;
  }
  if (next === "setup") mac.sheet = "setup";
  if (next === "quiet") {
    db.receipts = false;
    db.debitReceipt = false;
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
    db.debitReceipt = false;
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
        const lineEl = document.createElement(index === i ? "mark" : "span");
        lineEl.textContent = sentence;
        return lineEl;
      }),
    );
    hint.textContent = label + " · 已标出对应原句";
  } else {
    hint.textContent = label + " · 未定位到独立原句，请核对整段原文。";
  }
}
function previewDebit(d) {
  const v = Number(field(d, "useQty")),
    eligible = v > 0 && v <= db.pool && validPoints(v);
  const root = rootFor();
  $("#remainder", root).textContent = eligible
    ? `使用后剩余 ${number(db.pool - v)} 点`
    : "请填写不超过余额的正数，最多两位小数。";
  $('[data-action="deduct"]', root).disabled = !eligible;
}
function validSuffix(value, isAccount) {
  if (!value) return true;
  return isAccount ? /^[A-Za-z0-9-]{2,16}$/.test(value) : /^\d{4}$/.test(value);
}
function create(d, id) {
  const title = field(d, "title"),
    desc = field(d, "desc"),
    tail = field(d, "tail"),
    issuer = field(d, "issuer"),
    category = field(d, "category") || "直接满减",
    key = "manual" + ++seq;
  if (!title) return invalid(d, "请填写名称。");
  const isAccount = +id === 4;
  if (!validSuffix(tail, isAccount))
    return invalid(
      d,
      isAccount ? "会员号 / 账号尾号可留空，或填写 2–16 位字母数字。" : "尾号应为四位数字，或留空。",
    );
  change(
    d,
    () => {
      db.changed = true;
      if (+id <= 1) {
        offers[key] = {
          bank: "manual",
          id: key,
          series: title,
          name: title,
          value: title,
          type: category,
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
  if (+id <= 2) reveal();
  if (+id > 2) {
    const l = $(".listing", rootFor());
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
      ["search", "全局搜索", "招行、龙腾、里程、尚未关联的活动"],
      ["upload", "导入材料", "活动或卡片预览，不读取本机"],
      ["note", "手动新建", "不触发识别，保存在内存示例"],
      ["gear", "设置与运行", "分栏设置、提醒、来源、导出与回收站"],
      ["layers", "初次使用", "本机数据源配置与扫描引导"],
      ["camera", "原图定位", "放大合成海报与报名码"],
      ["globe", "会员账户", "里程、航段、同日合并提醒"],
      ["flag", "已消费信息", "短信 / 微信分栏查看并标记错例"],
    ]
      .map(([k, t, u], i) => line("scene:" + i, k, t, u))
      .join(
        "",
      )}</div><p class="fine">本页不是实际应用。外部入口、导入、AI 与系统通知均为模拟。所有编辑都仅在内存中。支持 ↑ ↓ 浏览、⌘1/2/3 切换空间、⌘K 全局搜索、⌘, 设置、⌘N 新建、⌘I 导入、⌘Z 撤销、右键菜单与 Esc 返回。</p>`;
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
  if (j === 10) {
    mac.sheet = "settings";
    mac.settingsTab = "health";
  }
  if (j === 12) {
    go(mac, 0, "fuel");
    mac.sheet = "poster";
    mac.target = "fuel";
  }
  if (j === 14) {
    mac.sheet = "settings";
    mac.settingsTab = "consumed";
  }
  render();
}

function perform(d, command) {
  const [a, v, z, part] = command.split(":"),
    n = Number(v),
    id = d.target,
    root = rootFor();
  remember();
  if (d.sheet && !validPanel(d)) {
    close(d, true);
    notify(d, "记录已更新，请重新查看");
    return;
  }
  if (
    [
      "select",
      "event",
      "past",
      "back",
      "scope",
      "trackMode",
      "walletMode",
      "day",
      "today",
      "month",
      "reminder",
    ].includes(a)
  )
    dismissNotice();
  switch (a) {
    case "markUsed": {
      const coupon = benefit(v);
      if (
        (!d.sheet || ["credential", "walletItemMenu"].includes(d.sheet)) &&
        d.space === 2 &&
        coupon?.status === 1 &&
        coupon.code
      ) {
        d.selected = v;
        return sheet(d, "markUsed", v);
      }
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
      d.airFromPeek = a === "validity" && d.sheet === "memberPeek";
      return sheet(d, a, key);
    }
    case "panelBack":
      return close(d);
    case "layout":
      layout = n;
      if (
        layout !== 1 &&
        !offers[mac.selected]?.unrelated &&
        !(mac.space === 0 && offers[mac.selected] && fitOf(mac.selected) === 2)
      )
        mac.detail = false;
      break;
    case "night":
      night = !night;
      studio();
      fit();
      if (isAccountPanel(mac.sheet)) showAirPanel(mac);
      return;
    case "contrast":
      contrast = !contrast;
      studio();
      fit();
      if (isAccountPanel(mac.sheet)) showAirPanel(mac);
      return;
    case "size":
      larger = !larger;
      studio();
      fit();
      if (isAccountPanel(mac.sheet)) showAirPanel(mac);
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
    case "orgspace": {
      const last = d.last;
      go(d, n, "", d.org);
      d.last = last;
      break;
    }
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
        d.detail = narrow();
        d.last = null;
        break;
      }
      d.selected = v;
      if (d.space === 2 && d.wallet) {
        d.airEvent = z || "";
        d.source = "";
      } else {
        d.source = z || "";
        d.airEvent = "";
      }
      d.part = "";
      d.detail = narrow();
      d.last = null;
      break;
    case "clearFilters":
      d.facets = {};
      d.fit = d.status = 0;
      d.filter = [];
      d.query = "";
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
          const key = a === "hide" ? "hidden" : "trash";
          if (!db[key].includes(item)) db[key].push(item);
          if (!d.space && d.selected === item) d.detail = false;
        },
        a === "hide" ? "已隐藏这条活动" : "已移入回收站",
      );
      return;
    }
    case "ignoreSeriesYes": {
      const seriesName = offers[id]?.series || offers[id]?.name;
      if (!seriesName) return;
      change(
        d,
        () => {
          if (!db.ignoredSeries.includes(seriesName)) db.ignoredSeries.push(seriesName);
          if (!d.space && offers[d.selected]?.series === seriesName) d.detail = false;
        },
        `已永久忽略系列「${seriesName}」`,
      );
      return;
    }
    case "restoreSeries": {
      const name = db.ignoredSeries[n];
      if (!name) return;
      change(
        d,
        () => {
          db.ignoredSeries = db.ignoredSeries.filter((_, i) => i !== n);
        },
        `已恢复系列「${name}」`,
        null,
        true,
      );
      return;
    }
    case "restoreHidden": {
      change(
        d,
        () => {
          db.hidden = db.hidden.filter((k) => k !== v);
        },
        "已恢复至原时间位置",
        null,
        true,
      );
      return;
    }
    case "deleteBenefitYes": {
      change(
        d,
        () => {
          if (!db.trashBenefits.includes(id)) db.trashBenefits.push(id);
          if (d.space === 2 && d.selected === id) {
            d.detail = false;
            d.selected = "";
          }
        },
        "权益已移入回收站",
      );
      return;
    }
    case "trashToggle": {
      const key = `${v}:${z}`;
      d.trashPicked = toggle(d.trashPicked || [], key);
      showSheet(d);
      return;
    }
    case "restoreTrash": {
      change(
        d,
        () => {
          if (v === "offer") db.trash = db.trash.filter((k) => k !== z);
          else db.trashBenefits = db.trashBenefits.filter((k) => k !== z);
          d.trashPicked = (d.trashPicked || []).filter((t) => t !== `${v}:${z}`);
        },
        v === "offer" ? "已恢复活动至原位置" : "已恢复权益至卡包",
        null,
        true,
      );
      return;
    }
    case "restoreBatch": {
      const picked = [...(d.trashPicked || [])];
      if (!picked.length) return;
      change(
        d,
        () => {
          for (const key of picked) {
            const [kind, itemId] = key.split(":");
            if (kind === "offer") db.trash = db.trash.filter((k) => k !== itemId);
            else db.trashBenefits = db.trashBenefits.filter((k) => k !== itemId);
          }
          d.trashPicked = [];
        },
        `已批量恢复 ${picked.length} 项记录`,
        null,
        true,
      );
      return;
    }
    case "purgeConfirm":
      return sheet(d, "purgeConfirm", `${v}|${z}`);
    case "purgeYes": {
      const [kind, itemId] = id.split("|");
      change(
        d,
        () => {
          if (kind === "offer") {
            db.trash = db.trash.filter((k) => k !== itemId);
            if (!db.purgedOffers.includes(itemId)) db.purgedOffers.push(itemId);
          } else {
            db.trashBenefits = db.trashBenefits.filter((k) => k !== itemId);
            if (!db.purgedBenefits.includes(itemId)) db.purgedBenefits.push(itemId);
          }
          d.trashPicked = (d.trashPicked || []).filter((t) => t !== `${kind}:${itemId}`);
        },
        "已彻底删除",
      );
      return;
    }
    case "emptyTrashYes": {
      change(
        d,
        () => {
          for (const k of db.trash) if (!db.purgedOffers.includes(k)) db.purgedOffers.push(k);
          for (const k of db.trashBenefits) if (!db.purgedBenefits.includes(k)) db.purgedBenefits.push(k);
          db.trash = [];
          db.trashBenefits = [];
          d.trashPicked = [];
        },
        "回收站已清空",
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
      if (v !== "coffee")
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
        "已停止后续跟踪，清理个人提醒并保留历史",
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
      const cut = Number(field(d, "cut"));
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
    case "day": {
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
      break;
    }
    case "event":
      d.selected = v;
      d.part = z;
      d.detail = narrow();
      break;
    case "past":
      d.selected = "trip";
      d.part = "old";
      d.detail = narrow();
      break;
    case "walletMode":
      d.wallet = n;
      d.airEvent = "";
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
        () => notify(d, "已复制示例券码 " + benefit(id).code),
        () => notify(d, "已复制示例券码 " + benefit(id).code),
      );
      return;
    case "copyExport": {
      const payload = v === "errors" ? errorJsonlPayload() : localExportPayload(d.exportFormat);
      navigator.clipboard?.writeText(payload).then(
        () => notify(d, v === "errors" ? "已复制错例 JSONL" : "已复制本地导出内容"),
        () => notify(d, v === "errors" ? "已复制错例 JSONL" : "已复制本地导出内容"),
      );
      return;
    }
    case "exportFormat":
      d.exportFormat = n;
      showSheet(d);
      return;
    case "preset":
      $("#useQty", root).value = v;
      previewDebit(d);
      return;
    case "deduct": {
      const qty = Number(field(d, "useQty"));
      if (!(qty > 0 && qty <= db.pool) || !validPoints(qty))
        return invalid(d, "请按实际余额填写，最多两位小数。");
      change(
        d,
        () => {
          db.pool = Math.round((db.pool - qty) * 100) / 100;
          db.ledger.unshift(`12/18 · 手动扣减　−${number(qty)} 点`);
        },
        `共享剩余 ${number(db.pool - qty)} 点`,
      );
      return;
    }
    case "calibrated": {
      const raw = field(d, "balance"),
        val = Number(raw);
      const isPool = id === "pool";
      if (isPool && !validPoints(val)) return invalid(d, "余额最多保留两位小数。");
      if (!raw || !Number.isFinite(val) || val < 0 || val > 1e8 || (!isPool && !Number.isInteger(val)))
        return invalid(d, "请输入有效的非负余额。");
      change(
        d,
        () => {
          if (isPool) {
            db.pool = val;
            db.ledger.unshift(`12/18 · 手动校准　${number(val)} 点`);
          } else if (id === "miles") {
            db.miles = val;
            db.calibrated = true;
          } else if (id.startsWith("air:")) {
            const key = id.slice(4);
            db.airBalances[key] = val;
            db.airCalibrated[key] = true;
          }
        },
        "已手动校准",
      );
      return;
    }
    case "complete":
      db.complete = !db.complete;
      return showSheet(d);
    case "cardSave": {
      const t = field(d, "tail"),
        region = field(d, "region") || "未填写",
        isAccount = db.cards[id][3].includes("账户");
      if (!validSuffix(t, isAccount))
        return invalid(
          d,
          isAccount ? "会员号 / 账号尾号可留空，或填写 2–16 位字母数字。" : "尾号可留空，或填写四位数字。",
        );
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
      change(
        d,
        () => {
          db.edits[id] = field(d, "field");
          db.locked[id] = true;
        },
        "已修改并锁定",
      );
      return;
    case "unlock":
      change(d, () => delete db.locked[id], "已解除锁定（允许后续重新分析更新）");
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
    case "debitPool":
    case "ignoreDebit":
      change(
        d,
        () => {
          db.debitReceipt = false;
          if (v === "pool" && db.pool >= 0.5) {
            db.pool = Math.round((db.pool - 0.5) * 100) / 100;
            db.ledger.unshift("12/18 · 回执确认扣减　−0.5 点");
          }
        },
        v === "pool" ? "已确认扣减贵宾厅 0.5 点" : v === "other" ? "已确认归属其他服务池" : "已忽略这条扣减回执",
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
      render();
      return;
    }
    case "personal": {
      const t = field(d, "personal");
      if (!t || t <= "2026-12-18T10:05")
        return invalid(d, "请选择晚于示例当前时间（12 月 18 日 10:05）的个人时间。");
      db.personal[id] = { time: t, enabled: true };
      close(d, true);
      render();
      notify(d, "已保存个人提醒 · 与官方规则叠加");
      return;
    }
    case "togglePersonal": {
      if (!db.personal[v]) return;
      db.personal[v].enabled = !db.personal[v].enabled;
      render();
      notify(d, db.personal[v].enabled ? "已开启个人提醒" : "已暂停个人提醒");
      return;
    }
    case "clearPersonal": {
      delete db.personal[v];
      render();
      notify(d, "已清除个人提醒时间");
      return;
    }
    case "settingsTab":
      d.settingsTab = v || "health";
      d.consumedEdit = "";
      showSheet(d);
      return;
    case "consumed":
      d.settingsTab = "consumed";
      d.consumedEdit = "";
      if (d.sheet === "settings") {
        showSheet(d);
        return;
      }
      return sheet(d, "settings");
    case "consumedChannel":
      d.consumedChannel = n === 1 ? "wechat" : "sms";
      d.consumedEdit = "";
      showSheet(d);
      return;
    case "consumedFilter":
      d.consumedFilter = v || "all";
      d.consumedEdit = "";
      showSheet(d);
      return;
    case "flagEdit":
      d.consumedEdit = d.consumedEdit === v ? "" : v;
      showSheet(d);
      return;
    case "flagCancel":
      d.consumedEdit = "";
      showSheet(d);
      return;
    case "flagSave": {
      const category = field(d, "flagCategory") || errorCategories[0];
      const note = field(d, "flagNote");
      change(
        d,
        () => {
          db.consumedFlags[v] = { category, note, at: "12/18 10:05" };
          d.consumedEdit = "";
        },
        "已标记消费错例",
        null,
        true,
      );
      return;
    }
    case "flagRemove":
      change(
        d,
        () => {
          delete db.consumedFlags[v];
          d.consumedEdit = "";
        },
        "已取消错例标记",
        null,
        true,
      );
      return;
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
    case "fitFilter":
    case "toggleFavFilter": {
      const top = $(".sheetbody", root)?.scrollTop || 0;
      if (a === "resetFacets") {
        d.facets = {};
        d.fit = 0;
        d.scope = 0;
        d.expanded = false;
      } else if (a === "fitFilter") d.fit = n;
      else if (a === "toggleFavFilter") {
        d.scope = 1 - d.scope;
        d.expanded = false;
      } else {
        const picks = toggle(d.facets[v] || [], dimensions[v][1][+z]);
        if (picks.length) d.facets[v] = picks;
        else delete d.facets[v];
      }
      d.scroll = 0;
      render();
      if ($(".sheetbody", root)) $(".sheetbody", root).scrollTop = top;
      return;
    }
    case "clearFit":
      d.fit = 0;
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
      if (airlineAction(d, a, v)) {
        if (lastInputWasKeyboard) {
          const selected = $('.memberPanel [aria-pressed="true"],.memberPanel .vFull', root);
          const focus = a === "airPick" ? $('.airAccounts [aria-selected="true"]', root) : selected;
          focus?.focus({ preventScroll: true });
        }
        return;
      }
      return sheet(d, a, z ? `${v}:${z}` : v);
  }
  render();
  if (
    [
      "direct",
      "filter",
      "trackMode",
      "walletMode",
      "arrive",
      "event",
      "space",
      "past",
      "order",
      "scope",
      "day",
    ].includes(a)
  )
    reveal();
}

document.addEventListener("pointerdown", () => {
  lastInputWasKeyboard = false;
});

document.addEventListener("contextmenu", (e) => {
  const offerEl = e.target.closest(".offer");
  if (offerEl) {
    e.preventDefault();
    return perform(mac, "offerMenu:" + offerEl.dataset.offer);
  }
  const trackEl = e.target.closest(".trackrow");
  if (trackEl?.dataset.track) {
    e.preventDefault();
    return perform(mac, "trackMenu:" + trackEl.dataset.track);
  }
  const walletEl = e.target.closest(".walletrow");
  if (walletEl?.dataset.wallet) {
    e.preventDefault();
    return perform(mac, "walletItemMenu:" + walletEl.dataset.wallet);
  }
  const cardEl = e.target.closest(".cardhead");
  if (cardEl?.dataset.card) {
    e.preventDefault();
    return perform(mac, "card:" + cardEl.dataset.card);
  }
});

document.addEventListener("click", (e) => {
  if (e.target.matches(".overlay")) return perform(mac, "close");
  const b = e.target.closest("[data-action]");
  if (!b) return;
  if (b.closest(".device")) b.focus({ preventScroll: true });
  perform(mac, b.dataset.action);
});

document.addEventListener("change", (e) => {
  if (e.target.id !== "scenario") return;
  if (e.target.value === "arrival" && scenario === "normal" && db.newCount) {
    remember();
    const root = rootFor(),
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
  if (e.target.id === "inlineSearch") {
    mac.query = e.target.value;
    mac.expanded = false;
    mac.scroll = 0;
    render();
    return;
  }
  if (e.target.id === "q") {
    mac.term = e.target.value;
    $("#hits", rootFor()).innerHTML = searchResults(mac, mac.term, mac.global);
  }
  if (e.target.id === "useQty") previewDebit(mac);
});

document.addEventListener("keydown", (e) => {
  lastInputWasKeyboard = true;
  if ($("#help").open) return;
  const d = mac;
  const mod = e.metaKey || e.ctrlKey;
  const keyLower = e.key.toLowerCase();

  if (e.key === "Escape") {
    if (d.sheet === "validity" && d.airFromPeek) perform(d, "backToAccount");
    else if (d.sheet) perform(d, "panelBack");
    else if (d.detail || d.org || d.last) perform(d, "back");
    return;
  }
  if (d.sheet && e.key === "Tab") {
    const targets = $$(".sheet :is(button,input,select,textarea,summary):not(:disabled)", rootFor()).filter(
      (x) => x.getClientRects().length,
    );
    if (!targets.length) return;
    const i = targets.indexOf(e.target);
    e.preventDefault();
    targets[(i + (e.shiftKey ? -1 : 1) + targets.length) % targets.length].focus();
    return;
  }
  if (mod && keyLower === "k") {
    e.preventDefault();
    if (d.sheet && d.sheet !== "search") close(d, true);
    perform(d, "search:global");
    return;
  }
  if (mod && ["1", "2", "3"].includes(e.key)) {
    e.preventDefault();
    if (d.sheet) close(d, true);
    perform(d, "space:" + (Number(e.key) - 1));
    return;
  }
  if (mod && e.key === ",") {
    e.preventDefault();
    if (d.sheet && d.sheet !== "settings") close(d, true);
    perform(d, "settings");
    return;
  }
  if (mod && keyLower === "n") {
    e.preventDefault();
    if (d.sheet) close(d, true);
    perform(d, "add");
    return;
  }
  if (mod && keyLower === "i") {
    e.preventDefault();
    if (d.sheet) close(d, true);
    perform(d, "import");
    return;
  }
  const isEl = e.target instanceof Element;
  if (d.sheet && e.key === "Enter" && isEl && e.target.matches("input:not(#q):not(#inlineSearch),select")) {
    const submit = $(".sheet .savebar .primary:not(:disabled)", rootFor());
    if (submit) {
      e.preventDefault();
      submit.click();
      return;
    }
  }
  if (isEl && e.target.matches("input,textarea,select")) return;
  if (mod && keyLower === "z" && undoEntry) {
    e.preventDefault();
    perform(d, "undo");
    return;
  }
  if (e.key === "Enter" && isEl && e.target.matches(".item")) e.target.click();
  if (!d.sheet && !narrow() && ["ArrowDown", "ArrowUp"].includes(e.key)) {
    const list = $$(".mac .listing .item");
    if (!list.length) return;
    e.preventDefault();
    const idx = list.findIndex((row) => row.classList.contains("selected"));
    list[Math.max(0, Math.min(list.length - 1, idx + (e.key === "ArrowDown" ? 1 : -1)))].click();
    reveal();
  }
});

window.addEventListener("resize", () => {
  if (innerWidth <= 740 && layout !== 1) {
    layout = 1;
    render();
  } else fit();
});
render();
