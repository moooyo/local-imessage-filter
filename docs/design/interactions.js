const rootFor = (d) => (d.phone ? $("#phone") : $("#mac"));
const field = (d, id) => $("#" + id, rootFor(d))?.value.trim() || "";
const toggle = (arr, v) => (arr.includes(v) ? arr.filter((t) => t !== v) : [...arr, v]);
const invalid = (d, msg) => {
  const body = $(".sheetbody", rootFor(d));
  $(".error", body)?.remove();
  body.insertAdjacentHTML("beforeend", `<p class="error">${msg}</p>`);
  body.scrollTop = body.scrollHeight;
};
function remember() {
  for (const d of [mac, phone]) {
    let l = $(".listing", rootFor(d));
    if (l) d.scroll = l.scrollTop;
  }
}
function render() {
  studio();
  drawDevice(mac);
  drawDevice(phone);
  fit();
}
function sheet(d, key, target = "") {
  d.sheet = key;
  d.target = target;
  d.tall = false;
  if (key === "progress") d.qty = db.quant;
  if (key === "search") {
    d.term = d.query;
    d.global = target === "global";
  }
  showSheet(d);
}
function close(d) {
  d.sheet = "";
  d.tall = false;
  $(".overlay", rootFor(d))?.remove();
}
function notify(d, text, a = "", caption = "撤销") {
  clearTimeout(toastTimer);
  $$(".toast").forEach((e) => e.remove());
  rootFor(d).insertAdjacentHTML(
    "beforeend",
    `<div class="toast glass" role="status">${icon("check", 16)}${text}${a ? button(a, caption, "text") : ""}</div>`,
  );
  toastTimer = setTimeout(() => {
    $$(".toast").forEach((e) => e.remove());
    rollback = null;
  }, 6500);
}
function change(d, fn, msg, after) {
  rollback = { data: structuredClone(db), mac: structuredClone(mac), phone: structuredClone(phone) };
  fn();
  close(d);
  if (after) after();
  render();
  notify(d, msg, "undo");
}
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
  const last = { ...d, sheet: "", last: null };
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
  });
  if (n === 2 && id && [4, 5].includes(benefit(id)?.status)) d.status = benefit(id).status;
  if (n === 0 && id && (offers[id]?.unrelated || hidden(id) || fitOf(id) === 2)) d.detail = true;
  if (n === 1 && id && part === "old") d.part = "old";
}
function back(d) {
  if (d.detail && !d.last?.returnDirect) {
    d.detail = false;
    d.part = "";
    return;
  }
  if (d.last) {
    let last = d.last;
    Object.assign(d, last, { last: null });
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
  clearTimeout(toastTimer);
  rollback = null;
  db = initial();
  scenario = next;
  mac = session(false);
  phone = session(true);
  current = layout === 2 ? phone : mac;
  phone.offline = next === "offline";
  if (next === "setup") {
    mac.sheet = "setup";
    phone.sheet = "setup";
  }
  if (next === "quiet") {
    db.receipts = false;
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
function previewDebit(d) {
  let v = Number(field(d, "useQty")),
    eligible = v > 0 && v <= db.pool && Math.abs(v * 100 - Math.round(v * 100)) < 1e-6;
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
          name: "手动记录",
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
          status: 1,
        });
      } else db.cards[key] = [issuer, title, tail, +id === 3 ? "银行卡" : "会员账户", "未填写"];
    },
    d.offline ? "已存本机 · 待同步" : "已保存示例",
    () => {
      if (+id <= 2) move(d, +id, key);
      else {
        go(d, 2);
        d.wallet = 0;
        d.detail = false;
      }
    },
  );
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
    ]
      .map(([k, t, u], i) => line("scene:" + i, k, t, u))
      .join(
        "",
      )}</div><p class="fine">本页不是实际应用。外部入口、拍照、导入、AI、系统通知和同步均为模拟。所有编辑都仅在内存中。Mac 使用 ↑ ↓ 浏览、⌘K 搜索，Esc 返回。iPhone 可以轻扫或长按活动。</p>`;
  $("#help").showModal();
}
function jump(j) {
  $("#help").close();
  if (j === 11) {
    reset("setup");
    return;
  }
  if (j === 8 && layout === 2) layout = innerWidth < 810 ? 3 : 1;
  if (["setup", "empty", "quiet"].includes(scenario) || (j === 4 && db.used.includes("couponA"))) reset();
  for (const d of [mac, phone]) {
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
  const [a, v, z, part] = command.split(":"),
    n = Number(v),
    id = d.target,
    root = rootFor(d);
  remember();
  switch (a) {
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
      go(d, n, "", d.org);
      break;
    case "direct":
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
      d.fit = d.scope = d.status = 0;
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
          if (was && d.scope) d.scope = 0;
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
          for (const panel of [mac, phone]) if (!panel.space && panel.selected === item) panel.detail = false;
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
          db.tracked.unshift(v);
          db.rem[v] = "关";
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
          db.tracked = db.tracked.filter((t) => t !== id);
          db.rem[id] = "关";
          d.detail = false;
        },
        "已停止后续跟踪，保留历史",
      );
      return;
    case "joined":
      if (!db.confirmed.includes(id)) change(d, () => db.confirmed.push(id), "已确认本期报名");
      return;
    case "skip":
    case "resume":
      change(d, () => (db.skipped = toggle(db.skipped, v)), a === "skip" ? "仅跳过这一场" : "本场已恢复");
      return;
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
      change(
        d,
        () => {
          db.paid = true;
          if (!benefit("transfer"))
            db.custom.push({
              id: "transfer",
              bank: "cmb",
              owners: ["classic", "air"],
              name: "11 月接送机领取资格",
              type: "领取资格",
              desc: "上期奖励 · 两卡共享",
              value: "2 次",
              status: 2,
              when: "领取日期待核实",
              rank: 620,
            });
        },
        "11 月资格已到账",
      );
      return;
    case "claimYes":
    case "grantYes":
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
    case "day":
      d.day = n;
      d.part = calendarEvents().find((e) => e[0] === n)?.[3] || "";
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
      if (!db.used.includes(v))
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
      if (!(qty > 0 && qty <= db.pool)) return;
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
            if (!db.tracked.includes(v)) db.tracked.unshift(v);
            if (!db.confirmed.includes(v)) db.confirmed.push(v);
          }
        },
        v ? "已核对回执" : "已忽略这条回执",
      );
      return;
    case "commitImport":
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
      render();
      return;
    }
    case "personal": {
      const t = field(d, "personal");
      if (!t) return invalid(d, "选一个个人时间。");
      db.personal[id] = t;
      db.rem[id] = "开";
      close(d);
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
    case "toggleSync":
      db.sync = !db.sync;
      render();
      return;
    case "pause":
      db.paused = !db.paused;
      render();
      return;
    case "retry":
      scenario = "normal";
      phone.offline = false;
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
      if (rollback) {
        db = rollback.data;
        Object.assign(mac, rollback.mac, { sheet: "" });
        Object.assign(phone, rollback.phone, { sheet: "" });
        rollback = null;
        render();
        notify(d, "已撤销");
      }
      return;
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
      $("summary", section).focus({ preventScroll: true });
      article.scrollTop +=
        ((section.getBoundingClientRect().top - article.getBoundingClientRect().top) * article.offsetHeight) /
          article.getBoundingClientRect().height -
        22;
      return;
    }
    case "open":
      if (v === "fuel") return sheet(d, "poster", v);
      return sheet(d, "open", v);
    case "close":
      close(d);
      return;
    case "tall":
      d.tall = !d.tall;
      $(".sheet", root)?.classList.toggle("tall", d.tall);
      return;
    default:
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
      sheet(phone, "offerMenu", row.dataset.offer);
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
    press.row.parentElement.classList.toggle("swiped", e.clientX < press.x);
    suppress = Date.now() + 300;
  }
  press = null;
});
document.addEventListener("contextmenu", (e) => {
  let el = e.target.closest(".offer");
  if (el) {
    e.preventDefault();
    sheet(el.closest(".phone") ? phone : mac, "offerMenu", el.dataset.offer);
  }
});
document.addEventListener("click", (e) => {
  if (Date.now() < suppress) return;
  if (e.target.matches(".overlay")) return close(e.target.closest(".phone") ? phone : mac);
  const b = e.target.closest("[data-action]");
  if (!b) return;
  const d = b.closest(".phone") ? phone : b.closest(".mac") ? mac : current;
  act(d, b.dataset.action);
});
document.addEventListener("change", (e) => {
  if (e.target.id !== "scenario") return;
  if (e.target.value === "arrival" && scenario === "normal" && db.newCount) {
    remember();
    scenario = "arrival";
    render();
  } else reset(e.target.value);
});
document.addEventListener("input", (e) => {
  const d = e.target.closest(".phone") ? phone : mac;
  if (e.target.id === "q") {
    d.term = e.target.value;
    $("#hits", rootFor(d)).innerHTML = searchResults(d, d.term, d.global);
  }
  if (e.target.id === "useQty") previewDebit(d);
});
document.addEventListener("keydown", (e) => {
  if ($("#help").open) return;
  const d = e.target.closest(".phone") ? phone : e.target.closest(".mac") ? mac : current;
  if (e.key === "Escape") {
    if (d.sheet) close(d);
    else if (d.detail || d.org) act(d, "back");
    return;
  }
  if (e.target.matches("input,textarea,select")) return;
  if (e.key === "Enter" && e.target.matches(".item")) e.target.click();
  if ((e.metaKey || e.ctrlKey) && e.key === "k") {
    e.preventDefault();
    sheet(d, "search", "global");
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
  if (innerWidth <= 740 && layout === 0) {
    layout = 2;
    current = phone;
    render();
  } else fit();
});
render();
