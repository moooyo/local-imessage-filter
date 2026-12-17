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
    sheet: "",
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
    "已保存",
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

const sampleCardImage =
  "data:image/svg+xml;charset=utf-8," +
  encodeURIComponent(
    `<svg xmlns="http://www.w3.org/2000/svg" width="320" height="190" viewBox="0 0 320 190">` +
      `<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#1f3b6e"/><stop offset="100%" stop-color="#0d1b36"/></linearGradient></defs>` +
      `<rect width="320" height="190" rx="16" fill="url(#g)"/>` +
      `<text x="24" y="42" fill="#ffffff" font-family="-apple-system,PingFang SC,sans-serif" font-size="16" font-weight="600">招商银行 · 信用卡</text>` +
      `<text x="24" y="72" fill="#9fc2ff" font-family="-apple-system,PingFang SC,sans-serif" font-size="13">自由人生白金卡 · 银联主卡</text>` +
      `<text x="24" y="138" fill="#ffffff" font-family="ui-monospace,Menlo,monospace" font-size="20" letter-spacing="2">6225  ****  ****  7419</text>` +
      `<text x="24" y="166" fill="#9fc2ff" font-family="-apple-system,PingFang SC,sans-serif" font-size="11">已核卡 · 有效期 08/30</text>` +
      `</svg>`,
  );

function detectIssuer(raw) {
  const lower = (raw || "").toLowerCase();
  for (const [k, name] of Object.entries(issuers)) {
    if (k === "other" || k === "manual") continue;
    if (lower.includes(name.toLowerCase()) || lower.includes(k)) return k;
    const als = (aliases[k] || "").toLowerCase().split(/\s+/).filter(Boolean);
    if (als.some((token) => lower.includes(token))) return k;
  }
  return "manual";
}

function runAIPipeline(ai) {
  const raw = (ai.text || "").trim();
  const hasImg = Boolean(ai.image);
  const steps = [
    "JointGate · d3-flash-oQ4e",
    `${hasImg ? "Vision / Discover" : "Discover / Extract"} · Qwen3.5-4B-8bit`,
    "Match · 查重与归属",
  ];
  const looksOffer = /(满\s*[¥￥]?\d+|减\s*[¥￥]?\d+|返\s*[¥￥]?\d+|里程|积分|立减|半价|折|券|抢购|报名|达标|观影|电影票|加油|餐饮)/.test(
    raw,
  );
  const looksCard =
    ai.sampleKind === "card" ||
    (!looksOffer && /(尾号|卡号|主卡|副卡|信用卡|白金卡|金卡|核卡)/.test(raw)) ||
    (hasImg && !raw && /card|卡/i.test(ai.imageName || ""));

  if (looksCard) {
    let bank = detectIssuer(raw);
    if (bank === "manual") bank = "cmb";
    const nameMatch = raw.match(
      /([一-龥A-Za-z0-9]{2,12}(?:白金卡|钻石卡|无限卡|金卡|普卡|联名卡|汽车卡|信用卡))/,
    );
    const cardName = nameMatch
      ? nameMatch[1].replace(/^(?:招商银行|招行|建设银行|建行|交通银行|交行|工商银行|工行)/, "") || nameMatch[1]
      : "自由人生白金卡";
    const tailMatch = raw.match(/(?:尾号|卡号|\*{4})\s*[:：]?\s*(\d{4})/) || raw.match(/\b(\d{4})\b/);
    const tail = tailMatch ? tailMatch[1] : ai.sampleKind === "card" ? "7419" : "";
    const cardType = /visa/i.test(raw)
      ? "Visa · 主卡"
      : /master/i.test(raw)
        ? "Mastercard · 主卡"
        : raw.includes("副卡")
          ? "银联 · 副卡"
          : "银联 · 主卡";
    const existingCard =
      Object.keys(db.cards).find((k) => db.cards[k][0] === bank && db.cards[k][1] === cardName) || "";
    return {
      kind: "card",
      bank,
      cardName,
      tail,
      cardType,
      existingCard,
      steps,
      note: existingCard ? "按机构与卡种匹配到已有资料" : "核对机构、卡种与主副卡后录入",
    };
  }

  if (ai.sampleKind === "poster" || /观影|电影票/.test(raw)) {
    const dedup = !live("cinema")
      ? "trash"
      : hidden("cinema")
        ? "hidden"
        : db.order.includes("cinema")
          ? "merge"
          : "new";
    return {
      kind: "offer",
      matchId: "cinema",
      dedup,
      bank: "alipay",
      title: offers.cinema.name,
      value: offers.cinema.value,
      type: offers.cinema.type,
      cond: `${offers.cinema.when} · ${offers.cinema.cond}`,
      when: offers.cinema.when,
      fit: 0,
      match: offers.cinema.match,
      steps,
      note: dedup === "merge" ? "命中已有活动，仅合并来源" : "视觉模型已提取海报字段",
    };
  }

  const bank = detectIssuer(raw);
  const type = /(抢购|开抢|秒杀|定时)/.test(raw)
    ? "定时抢购"
    : /(里程|积分|亚万|知音|飞行|航段)/.test(raw)
      ? "积分里程"
      : /(达标|累计|挑战|满\s*\d+\s*笔)/.test(raw)
        ? "达标挑战"
        : /(新户|首刷|办卡|核卡)/.test(raw)
          ? "办卡礼"
          : "直接满减";

  let value = "";
  const mFull = raw.match(
    /(餐饮|超市|商超|加油|打车|外卖|观影|电影|门店|线下|单笔)?\s*满\s*[¥￥]?\s*(\d+(?:\.\d+)?)\s*(?:元)?\s*(?:立)?(减|返)\s*[¥￥]?\s*(\d+(?:\.\d+)?\s*%?)/,
  );
  if (mFull) {
    const scene = mFull[1] && mFull[1] !== "单笔" ? mFull[1] : "";
    const amt = mFull[4].trim();
    value = `${scene}满 ¥${mFull[2]} ${mFull[3]} ${amt.includes("%") ? amt : "¥" + amt}`;
  } else {
    const mCut = raw.match(/(?:立减|直减|减)\s*[¥￥]?\s*(\d+(?:\.\d+)?)/);
    const mBonus = raw.match(/(?:加赠|赠送|返)\s*([\d,]+\s*(?:里程|积分|元|刷卡金|点))/);
    const mDisc = raw.match(/([\d.]+\s*折|第二张半价|买一送一)/);
    if (mCut) value = `立减 ¥${mCut[1]}`;
    else if (mBonus) value = `加赠 ${mBonus[1]}`;
    else if (mDisc) value = mDisc[1];
    else value = raw ? raw.slice(0, 26) : "海报活动优惠";
  }

  const mDate = raw.match(/(\d{1,2})\s*[\/月-]\s*(\d{1,2})(?:日)?(?:\s*(\d{1,2}:\d{2}))?\s*(截止|前|结束)?/);
  const when = mDate ? `${mDate[1]}/${mDate[2]}${mDate[3] ? " " + mDate[3] : ""} 截止` : "12/31 截止";

  const namedCard = Object.values(db.cards).find((c) => raw.includes(c[1]));
  const bankCard = namedCard || Object.values(db.cards).find((c) => c[0] === bank);
  const sceneWord = (raw.match(/(餐饮|超市|商超|加油|打车|外卖|观影|出行|咖啡|飞行)/) || [])[1] || "";
  const extraLimit = (raw.match(/(每[周月日]限\s*\d+\s*次|指定[一-龥]{2,6})/) || [])[1] || "";

  const condParts = [when, namedCard ? namedCard[1] : bankCard ? bankCard[1] : "", extraLimit].filter(Boolean);
  const cond = condParts.join(" · ") || "条件待核实";

  const title =
    namedCard && sceneWord
      ? `${namedCard[1]} · ${sceneWord}${type === "直接满减" ? "满减" : type}`
      : bank !== "manual" && sceneWord
        ? `${issuers[bank]} · ${sceneWord}${type === "直接满减" ? "礼遇" : type}`
        : bank !== "manual"
          ? `${issuers[bank]} · ${type}`
          : raw.slice(0, 16) || "新识别活动";

  const existingId =
    db.order.find(
      (k) =>
        live(k) &&
        !hidden(k) &&
        offers[k] &&
        (offers[k].name === title || (offers[k].bank === bank && (db.edits[k] || offers[k].value) === value)),
    ) || "";

  return {
    kind: "offer",
    matchId: existingId,
    dedup: existingId ? "merge" : "new",
    bank,
    title,
    value,
    type,
    cond,
    when,
    fit: bankCard ? 0 : 1,
    match: bankCard ? bankCard[1] : "待核实",
    steps,
    note: existingId
      ? "命中已有活动，确认后合并来源"
      : bankCard
        ? `已关联持卡 · ${bankCard[1]}`
        : "入库后可继续调整资格与规则",
  };
}

function handleAIImageFile(file) {
  if (!file) return;
  const reader = new FileReader();
  reader.onload = () => {
    mac.aiDraft = mac.aiDraft || emptyAiDraft();
    mac.aiDraft.image = String(reader.result || "");
    mac.aiDraft.imageName = file.name || "剪贴板图片.png";
    mac.aiDraft.sampleKind = "";
    mac.aiDraft.result = runAIPipeline(mac.aiDraft);
    showSheet(mac);
  };
  reader.readAsDataURL(file);
}

function commitAI(d) {
  const ai = d.aiDraft || emptyAiDraft();
  const res = ai.result;
  if (!res) return;
  if (res.kind === "card") {
    const issuer = field(d, "aiOutIssuer") || res.bank || "cmb";
    const cName = field(d, "aiOutCardName");
    const tail = field(d, "aiOutTail");
    const cType = field(d, "aiOutCardType") || "银联 · 主卡";
    if (!cName) return invalid(d, "请填写卡种名称。");
    if (!validSuffix(tail, false)) return invalid(d, "尾号应为四位数字，或留空。");
    const dup = Object.keys(db.cards).find((k) => db.cards[k][0] === issuer && db.cards[k][1] === cName);
    if (dup) {
      d.aiDraft = emptyAiDraft();
      close(d, true);
      notify(d, "已有相同卡片记录，未重复录入");
      return;
    }
    const key = "manual" + ++seq;
    change(
      d,
      () => {
        db.changed = true;
        db.cards[key] = [issuer, cName, tail, cType, "未填写"];
        d.aiDraft = emptyAiDraft();
      },
      "已录入卡片至卡包",
      () => {
        go(d, 2);
        d.wallet = 0;
        d.detail = false;
      },
    );
    const l = $(".listing", rootFor());
    if (l) l.scrollTop = l.scrollHeight;
    return;
  }

  const title = field(d, "aiOutTitle");
  const value = field(d, "aiOutValue");
  const issuer = field(d, "aiOutIssuer") || res.bank || "manual";
  const category = field(d, "aiOutType") || res.type || "直接满减";
  const cond = field(d, "aiOutCond") || res.cond || "条件待核实";
  if (!title || !value) return invalid(d, "请填写活动名称和收益与门槛。");

  if (res.matchId === "cinema") {
    if (!live("cinema")) return sheet(d, "unavailable", "cinema");
    if (hidden("cinema")) return sheet(d, "original", "cinema");
    change(
      d,
      () => {
        db.changed = true;
        if (!db.order.includes("cinema")) db.order.unshift("cinema");
        db.newCount = false;
        d.aiDraft = emptyAiDraft();
      },
      res.dedup === "merge" ? "已合并来源至已有活动" : "AI 识别已入库",
      () => move(d, 0, "cinema"),
    );
    return;
  }

  if (res.dedup === "merge" && res.matchId && offers[res.matchId]) {
    const targetId = res.matchId;
    change(
      d,
      () => {
        db.changed = true;
        if (value !== offers[targetId].value) db.edits[targetId] = value;
        d.aiDraft = emptyAiDraft();
      },
      "已合并来源至已有活动",
      () => move(d, 0, targetId),
    );
    return;
  }

  const key = "manual" + ++seq;
  const when = res.when || "12/31 截止";
  const matchedCard = Object.values(db.cards).find((c) => c[0] === issuer);
  change(
    d,
    () => {
      db.changed = true;
      offers[key] = {
        bank: issuer,
        id: key,
        series: title,
        name: title,
        value,
        type: category,
        period: "本期",
        fit: matchedCard ? 0 : 1,
        match: matchedCard ? matchedCard[1] : "待核实",
        why: matchedCard
          ? `你的${matchedCard[1]}符合该机构活动要求，具体名额与门店以官方为准。`
          : "已由本机 AI 从输入材料提取，资格待核实。",
        at: "10:05",
        date: "12/18",
        when,
        cond,
        shortCondition: cond,
        pace: "按活动细则",
        rule: ai.text.trim() || "请核对活动原图及官方入口规则。",
        term: when,
        limit: "以官方活动细则为准。",
        reward: value,
        source: "AI 识别",
        quote: ai.text.trim() || "已通过本机视觉模型从图片材料中提取。",
        entry: "查看说明",
        customPoster: ai.image || "",
      };
      db.order.unshift(key);
      d.aiDraft = emptyAiDraft();
    },
    "AI 识别已入库",
    () => go(d, 0, key),
  );
  reveal();
}
function guide() {
  $("#help").innerHTML =
    `<div class="between"><h2>设计稿导览</h2>${tool("close", "closeGuide", "关闭")}</div><p>当前基准日期为 2026 年 12 月 18 日。点击场景直接定位，或切换标准 / 窄窗口浏览。</p><div class="guideGrid">${[
      ["discover", "发现与原文", "看条件、收藏、来源与笔记"],
      ["track", "跨期跟踪", "本月进度和上月待发"],
      ["calendar", "日历", "从预计日期返回 11 月奖励"],
      ["wallet", "统一卡包", "两卡共享、卡片资料与使用"],
      ["ticket", "独立凭证", "查看核销券码，操作可撤销"],
      ["todo", "近期待办", "行动角标与回执归属"],
      ["globe", "机构全貌", "先看优惠，再查参与和权益"],
      ["search", "全局搜索", "原位跨发现、跟踪与卡包搜索"],
      ["spark", "AI 识别", "粘贴文案、链接或图片，自动解析入库"],
      ["plus", "新建与录入", "AI 识别或手动新建优惠、跟踪、权益与卡片"],
      ["gear", "设置与运行", "分栏设置、提醒、来源、导出与回收站"],
      ["layers", "初次使用", "本机数据源配置与扫描引导"],
      ["camera", "原图定位", "放大活动海报与报名码"],
      ["globe", "会员账户", "里程、航段、同日合并提醒"],
      ["flag", "已消费信息", "短信 / 微信分栏查看并标记错例"],
    ]
      .map(([k, t, u], i) => line("scene:" + i, k, t, u))
      .join(
        "",
      )}</div><p class="fine">支持 ↑ ↓ 浏览、⌘1/2/3 切换空间、⌘K 全局搜索、⌘, 设置、⌘N 新建、⌘I AI 识别、⌘Z 撤销、右键菜单与 Esc 返回。</p>`;
  const help = $("#help");
  help.showModal();
  if (!lastInputWasKeyboard) help.focus({ preventScroll: true });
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
  mac.globalSearch = false;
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
    mac.globalSearch = true;
    mac.query = "招行";
    if (narrow()) mac.detail = false;
  }
  if (j === 8) mac.sheet = "aiRecognize";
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
      if (d.org && d.org !== "otherpay" && +v > 2) $("#issuer", root).value = d.org;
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
      else if ($(".overlay.popover", root)) positionPopover(mac, root, $(".overlay.popover", root), $(".overlay.popover .sheet", root));
      return;
    case "contrast":
      contrast = !contrast;
      studio();
      fit();
      if (isAccountPanel(mac.sheet)) showAirPanel(mac);
      else if ($(".overlay.popover", root)) positionPopover(mac, root, $(".overlay.popover", root), $(".overlay.popover .sheet", root));
      return;
    case "size":
      larger = !larger;
      studio();
      fit();
      if (isAccountPanel(mac.sheet)) showAirPanel(mac);
      else if ($(".overlay.popover", root)) positionPopover(mac, root, $(".overlay.popover", root), $(".overlay.popover .sheet", root));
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
        () => notify(d, "已复制券码 " + benefit(id).code),
        () => notify(d, "已复制券码 " + benefit(id).code),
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
        return invalid(d, "请选择晚于当前时间（12 月 18 日 10:05）的个人时间。");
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
      notify(d, "失败任务已重新排队");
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
    case "import":
      return sheet(d, "aiRecognize");
    case "aiPickFile":
      $("#aiFile", root)?.click();
      return;
    case "aiRemoveImg":
      d.aiDraft = d.aiDraft || emptyAiDraft();
      d.aiDraft.image = "";
      d.aiDraft.imageName = "";
      if (d.aiDraft.sampleKind === "poster" || d.aiDraft.sampleKind === "card") d.aiDraft.sampleKind = "";
      d.aiDraft.result = d.aiDraft.text.trim() ? runAIPipeline(d.aiDraft) : null;
      showSheet(d);
      return;
    case "aiClear":
      d.aiDraft = emptyAiDraft();
      showSheet(d);
      return;
    case "aiSample": {
      d.aiDraft = emptyAiDraft();
      d.aiDraft.sampleKind = v;
      if (v === "text") {
        d.aiDraft.text = "【招商银行】经典白金卡 12/28 截止，指定餐饮门店单笔满 150 元立减 30 元，每周限 1 次。";
      } else if (v === "poster") {
        d.aiDraft.image = poster;
        d.aiDraft.imageName = "周末观影礼海报.png";
        d.aiDraft.text = "周末购买指定场次双人电影票，支付宝立减 25 元，12/27 截止。";
      } else if (v === "card") {
        d.aiDraft.image = sampleCardImage;
        d.aiDraft.imageName = "招行信用卡截图.png";
        d.aiDraft.text = "招商银行 自由人生白金卡 银联主卡 尾号 7419";
      }
      d.aiDraft.result = runAIPipeline(d.aiDraft);
      showSheet(d);
      return;
    }
    case "runAI": {
      d.aiDraft = d.aiDraft || emptyAiDraft();
      const textEl = $("#aiText", root);
      if (textEl) d.aiDraft.text = textEl.value;
      if (!d.aiDraft.text.trim() && !d.aiDraft.image) return invalid(d, "请先粘贴活动文案或图片。");
      d.aiDraft.result = runAIPipeline(d.aiDraft);
      showSheet(d);
      return;
    }
    case "commitAI":
      commitAI(d);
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
    case "toggleGlobal":
      d.globalSearch = !d.globalSearch;
      d.scroll = 0;
      d.expanded = false;
      if (d.globalSearch && narrow()) d.detail = false;
      render();
      if (d.globalSearch) {
        const inp = $("#inlineSearch", root);
        if (inp) {
          inp.focus({ preventScroll: true });
          inp.setSelectionRange(inp.value.length, inp.value.length);
        }
      }
      return;
    case "exitGlobal":
      d.globalSearch = false;
      d.scroll = 0;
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
    case "copyEntry": {
      const url = entryUrl(v);
      try {
        navigator.clipboard?.writeText(url).catch(() => {});
      } catch {}
      return notify(d, "已复制链接");
    }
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

let qrHoverTimer = 0;
let qrHoverOfferId = "";
function hideQrHover() {
  clearTimeout(qrHoverTimer);
  qrHoverTimer = 0;
  qrHoverOfferId = "";
  $(".qrHover", rootFor())?.remove();
}
function scheduleHideQrHover() {
  clearTimeout(qrHoverTimer);
  qrHoverTimer = setTimeout(hideQrHover, 140);
}
function showQrHover(btn) {
  const cmd = btn?.dataset?.action || "";
  if (!cmd.startsWith("open:") || mac.sheet) return;
  const offerId = cmd.slice(5);
  const x = offers[offerId];
  if (!x) return;
  clearTimeout(qrHoverTimer);
  qrHoverTimer = 0;
  const root = rootFor();
  if (qrHoverOfferId === offerId && $(".qrHover", root)) return;
  hideQrHover();
  qrHoverOfferId = offerId;
  const pop = document.createElement("div");
  pop.className = "qrHover";
  pop.setAttribute("role", "tooltip");
  pop.dataset.qrOffer = offerId;
  pop.innerHTML = `<img class="qrHoverImg" alt="${esc(x.entry)}二维码" src="${qr}">`;
  root.appendChild(pop);
  const rootRect = root.getBoundingClientRect();
  const scale = rootRect.width / root.offsetWidth || 1;
  const r = btn.getBoundingClientRect();
  const btnLeft = (r.left - rootRect.left) / scale;
  const btnTop = (r.top - rootRect.top) / scale;
  const btnBottom = (r.bottom - rootRect.top) / scale;
  const btnCenterX = btnLeft + r.width / scale / 2;
  const popW = pop.offsetWidth || 156;
  const popH = pop.offsetHeight || 156;
  const margin = 12;
  const gap = 10;
  const left = Math.max(margin, Math.min(root.offsetWidth - popW - margin, btnCenterX - popW / 2));
  let top = btnTop - popH - gap;
  if (top < 54) {
    top = Math.min(root.offsetHeight - popH - margin, btnBottom + gap);
    pop.classList.add("below");
  }
  const caretX = Math.max(20, Math.min(popW - 20, btnCenterX - left));
  pop.style.left = Math.round(left) + "px";
  pop.style.top = Math.round(top) + "px";
  pop.style.setProperty("--caret-x", Math.round(caretX) + "px");
}
document.addEventListener("mouseover", (e) => {
  if (e.target.closest(".qrHover")) {
    clearTimeout(qrHoverTimer);
    qrHoverTimer = 0;
    return;
  }
  const btn = e.target.closest('.device [data-action^="open:"]');
  if (btn) showQrHover(btn);
});
document.addEventListener("mouseout", (e) => {
  const fromTrigger = e.target.closest('.device [data-action^="open:"], .qrHover');
  if (!fromTrigger) return;
  const toTrigger = e.relatedTarget?.closest?.('.device [data-action^="open:"], .qrHover');
  if (!toTrigger) scheduleHideQrHover();
});
document.addEventListener("focusin", (e) => {
  if (!lastInputWasKeyboard) return;
  const btn = e.target.closest('.device [data-action^="open:"]');
  if (btn) showQrHover(btn);
});
document.addEventListener("focusout", (e) => {
  if (e.target.closest('.device [data-action^="open:"]')) hideQrHover();
});
document.addEventListener("scroll", hideQrHover, true);

function pointAnchor(e, fallbackEl) {
  const root = rootFor();
  const rootRect = root.getBoundingClientRect();
  const scale = rootRect.width / root.offsetWidth || 1;
  if (e.clientX || e.clientY) {
    return {
      kind: "point",
      x: (e.clientX - rootRect.left) / scale,
      y: (e.clientY - rootRect.top) / scale,
    };
  }
  const r = fallbackEl.getBoundingClientRect();
  return {
    kind: "point",
    x: (r.left + Math.min(r.width * 0.5, 120) - rootRect.left) / scale,
    y: (r.top + Math.min(r.height * 0.5, 28) - rootRect.top) / scale,
  };
}

document.addEventListener("contextmenu", (e) => {
  const offerEl = e.target.closest(".offer");
  if (offerEl) {
    e.preventDefault();
    mac.popoverAnchor = pointAnchor(e, offerEl);
    return perform(mac, "offerMenu:" + offerEl.dataset.offer);
  }
  const trackEl = e.target.closest(".trackrow");
  if (trackEl?.dataset.track) {
    e.preventDefault();
    mac.popoverAnchor = pointAnchor(e, trackEl);
    return perform(mac, "trackMenu:" + trackEl.dataset.track);
  }
  const walletEl = e.target.closest(".walletrow");
  if (walletEl?.dataset.wallet) {
    e.preventDefault();
    mac.popoverAnchor = pointAnchor(e, walletEl);
    return perform(mac, "walletItemMenu:" + walletEl.dataset.wallet);
  }
  const cardEl = e.target.closest(".cardhead");
  if (cardEl?.dataset.card) {
    e.preventDefault();
    return perform(mac, "card:" + cardEl.dataset.card);
  }
});

document.addEventListener("click", (e) => {
  hideQrHover();
  if (e.target.matches(".overlay")) return perform(mac, "close");
  const b = e.target.closest("[data-action]");
  if (!b) return;
  const cmd = b.dataset.action;
  const head = cmd.split(":")[0];
  if (["more", "add", "pending", "offerMenu", "trackMenu", "walletItemMenu"].includes(head)) {
    const root = rootFor();
    const rootRect = root.getBoundingClientRect();
    const scale = rootRect.width / root.offsetWidth || 1;
    const r = b.getBoundingClientRect();
    mac.popoverAnchor = {
      kind: "rect",
      action: cmd,
      left: (r.left - rootRect.left) / scale,
      right: (r.right - rootRect.left) / scale,
      top: (r.top - rootRect.top) / scale,
      bottom: (r.bottom - rootRect.top) / scale,
    };
  }
  if (b.closest(".device")) b.focus({ preventScroll: true });
  perform(mac, cmd);
});

document.addEventListener("change", (e) => {
  if (e.target.id === "aiFile") {
    const file = e.target.files?.[0];
    if (file) handleAIImageFile(file);
    return;
  }
  if (e.target.id === "aiOutIssuer" && mac.aiDraft?.result) {
    mac.aiDraft.result.bank = e.target.value;
    return;
  }
  if (e.target.id === "aiOutType" && mac.aiDraft?.result) {
    mac.aiDraft.result.type = e.target.value;
    return;
  }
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
  if (e.target.id === "aiText") {
    mac.aiDraft = mac.aiDraft || emptyAiDraft();
    mac.aiDraft.text = e.target.value;
    mac.aiDraft.sampleKind = "";
    const runBtn = $('[data-action="runAI"]', rootFor());
    if (runBtn) runBtn.disabled = !mac.aiDraft.text.trim() && !mac.aiDraft.image;
    return;
  }
  if (mac.aiDraft?.result) {
    const map = {
      aiOutTitle: "title",
      aiOutValue: "value",
      aiOutCond: "cond",
      aiOutCardName: "cardName",
      aiOutTail: "tail",
      aiOutCardType: "cardType",
    };
    if (map[e.target.id]) {
      mac.aiDraft.result[map[e.target.id]] = e.target.value;
      return;
    }
  }
  if (e.target.id === "useQty") previewDebit(mac);
});

document.addEventListener("paste", (e) => {
  if (!["aiRecognize", "import"].includes(mac.sheet)) return;
  const items = e.clipboardData?.items;
  if (!items) return;
  for (const item of items) {
    if (item.type?.startsWith("image/")) {
      e.preventDefault();
      const file = item.getAsFile();
      if (file) handleAIImageFile(file);
      return;
    }
  }
});

document.addEventListener("dragover", (e) => {
  const zone = e.target instanceof Element ? e.target.closest(".aiDropArea") : null;
  if (!zone) return;
  e.preventDefault();
  zone.classList.add("dragging");
});

document.addEventListener("dragleave", (e) => {
  const zone = e.target instanceof Element ? e.target.closest(".aiDropArea") : null;
  if (zone) zone.classList.remove("dragging");
});

document.addEventListener("drop", (e) => {
  const zone = e.target instanceof Element ? e.target.closest(".aiDropArea") : null;
  if (!zone) return;
  e.preventDefault();
  zone.classList.remove("dragging");
  const file = [...(e.dataTransfer?.files || [])].find((f) => f.type.startsWith("image/"));
  if (file) handleAIImageFile(file);
});

document.addEventListener("keydown", (e) => {
  lastInputWasKeyboard = true;
  if ($("#help").open) return;
  const d = mac;
  const mod = e.metaKey || e.ctrlKey;
  const keyLower = e.key.toLowerCase();

  if (e.key === "Escape") {
    if ($(".qrHover", rootFor())) {
      hideQrHover();
      return;
    }
    if (d.sheet === "validity" && d.airFromPeek) perform(d, "backToAccount");
    else if (d.sheet) perform(d, "panelBack");
    else if (d.globalSearch) perform(d, "exitGlobal");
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
    if (d.sheet) close(d, true);
    d.globalSearch = true;
    d.scroll = 0;
    if (narrow()) d.detail = false;
    render();
    const inp = $("#inlineSearch", rootFor());
    if (inp) {
      inp.focus({ preventScroll: true });
      inp.setSelectionRange(inp.value.length, inp.value.length);
    }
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
