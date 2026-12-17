// Single-Mac workspace navigation over local fixture records.
function studio() {
  $("#brandmark").innerHTML = icon("ticket", 21);
  $("#devices").innerHTML = segment("layout", [icon("mac", 16) + " 标准窗口", "窄窗口"], layout);
  $("#appearance").innerHTML =
    tool(night ? "today" : "moon", "night", night ? "浅色" : "深色") +
    button("guide", icon("layers", 15) + " 导览", "guide");
  const scenes = {
    normal: "日常浏览",
    arrival: "新活动到达",
    quiet: "暂无待办",
    empty: "首次扫描前",
    scan: "正在扫描",
    permission: "短信权限未开",
    model: "本机模型离线",
    setup: "初次设置",
    rolling: "航司 · 分批到期",
    cycle: "航司 · 统一考核日",
    collision: "航司 · 同日到期与考核",
    partial: "航司 · 缺少明细",
    expired: "航司 · 登录失效",
  };
  $("#studioFooter").innerHTML =
    `<div class="studioNotes">${icon("info", 15)}<span>12/18 10:05</span><span class="wide">单机本地工作区</span></div><div class="flex"><label class="selector"><select id="scenario" aria-label="场景">${Object.entries(
      scenes,
    )
      .map(([k, t]) => `<option value="${k}" ${scenario === k ? "selected" : ""}>${t}</option>`)
      .join(
        "",
      )}</select>${icon("down", 13)}</label>${button("contrast", "增强对比", contrast ? "selected" : "")}${button("size", "大字", larger ? "selected" : "")}${tool("reset", "reset", "重置")}</div>`;
  document.body.className = [
    night ? "night" : "",
    contrast ? "opaque" : "",
    larger ? "large" : "",
    layout === 1 ? "compact" : "",
  ].join(" ");
}
function fit() {
  const board = $("#board"),
    stage = $("#stage");
  const small = innerWidth <= 740;
  const scale = Math.min(
    (stage.clientWidth - (small ? 20 : 56)) / board.offsetWidth,
    (stage.clientHeight - (small ? 25 : 48)) / board.offsetHeight,
    1.55,
  );
  board.style.transform = `translate(-50%, -50%) scale(${scale})`;
}
const narrow = () => layout === 1;
const screenTitle = (d) => (d.org ? issuers[d.org] : spaces[d.space]);
const badgeCount = () => pending().filter((x) => x[0] !== 3).length;
function backLabel(d) {
  if (d.detail && !d.last?.returnDirect) return "返回 " + screenTitle(d);
  if (d.last) {
    if (d.last.globalSearch) return "返回 全局搜索";
    return "返回 " + screenTitle(d.last);
  }
  if (d.org) return "返回 " + spaces[d.space];
  return "返回 发现";
}
function taskButton() {
  const n = badgeCount();
  return button(
    "pending",
    icon("todo", 19) + (n ? `<span class="counter">${n}</span>` : ""),
    "icon task",
    `待办汇总，${n} 项`,
  );
}
function sidebar(d) {
  const healthState =
    ["model", "permission"].includes(scenario) || db.paused
      ? "warn"
      : scenario === "empty"
        ? "idle"
        : "ok";
  const healthText = ["model", "permission"].includes(scenario)
    ? "查看运行异常"
    : db.paused
      ? "识别已暂停"
      : scenario === "empty"
        ? "数据源待配置"
        : "短信 · 本地识别正常";
  return `<aside class="sidebar"><div class="traffic"><i></i><i></i><i></i>${tool("panel", "sidebar", "收起侧栏", 17)}</div><div class="scroll grow">${spaces.map((t, i) => button("space:" + i, icon(spaceIcons[i], 19) + t, `nav ${d.space === i && !d.org ? "active" : ""}`)).join("")}${groups.map(([name, ...keys], n) => `<section class="navgroup">${button("group:" + n, name + icon(d.fold.includes(n) ? "right" : "down", 13), "grouplabel")}${d.fold.includes(n) ? "" : keys.map((k) => button("institution:" + k, logo(k) + issuers[k], `nav issuer ${d.org === k ? "active" : ""}`)).join("")}</section>`).join("")}</div><div class="sidefoot">${button("settings", icon("gear", 17) + "设置", "nav")}<hr class="sideSep">${button("health", icon(healthState === "warn" ? "warn" : "check", 15) + healthText, "health " + healthState)}</div></aside>`;
}
function macbar(d) {
  const noSide = !d.showSide || layout === 1;
  const globalOn = Boolean(d.globalSearch);
  const globalBtn = `<button data-action="toggleGlobal" class="globalPill${globalOn ? " on" : ""}" aria-pressed="${globalOn}" aria-label="${globalOn ? "退出全局搜索" : "全局搜索 (⌘K)"}" title="${globalOn ? "退出全局搜索 (Esc)" : "全局搜索 (⌘K)"}">全局</button>`;
  return `<div class="macbar">${noSide ? `<div class="traffic inlineTraffic" aria-hidden="true"><i></i><i></i><i></i></div>${tool("panel", "sidebar", layout === 1 ? "导航" : "展开侧栏")}` : ""}${d.org || d.last || (narrow() && d.detail) ? tool("left", "back", backLabel(d)) : ""}<h2>${screenTitle(d)}</h2>${accountButton(d)}<div class="grow"></div><div class="searchField${globalOn ? " global" : ""}">${icon("search", 15)}<input id="inlineSearch" type="search" value="${esc(d.query)}" placeholder="${globalOn ? "全局搜索 发现 / 跟踪 / 卡包…" : `筛选${screenTitle(d)}…`}" aria-label="${globalOn ? "全局搜索" : "筛选当前列表"}" autocomplete="off">${d.query ? button("clearQ", icon("close", 12), "searchClear", "清除搜索") : ""}${globalBtn}</div><div class="glass cluster">${taskButton()}${tool("plus", "add", "新建")}${tool("dots", "more", "更多")}</div></div>`;
}
function banner(d) {
  if (!d.warning) return "";
  const problems = {
    model: "本机识别暂停 · 短信仍在采集",
    permission: "未授权读取短信 · 可继续手动导入",
    scan: "并行扫描中 · 短信 126 / 480　海报 8 / 32",
  };
  if (d.space === 0 && problems[scenario])
    return `<div class="warning">${icon(scenario === "scan" ? "clock" : "info", 16)}${problems[scenario]}<div class="grow"></div>${button("health", "查看", "text")}${tool("close", "dismissWarning", "收起提示", 13)}</div>`;
  return "";
}
function listTools(d) {
  const orgSwitch = d.org
    ? segment("orgspace", isAirline(d) ? ["优惠", "跟踪"] : ["优惠", "跟踪", "卡片权益"], d.space)
    : "";
  let controls = "";
  if (!d.space)
    controls = `${segment("scope", ["发现", "收藏"], d.scope)}<div class="grow"></div>${button("order", icon(d.byOrg ? "cards" : "clock", 15) + (d.byOrg ? "按机构" : "按时间") + icon("down", 11), "subtle")}${tool("filter", "filters", "筛选")}`;
  if (d.space === 1)
    controls =
      segment("trackMode", ["列表", "日历"], d.mode) +
      `<div class="grow"></div><small>${d.mode ? "" : "最近加入优先"}</small>`;
  if (d.space === 2)
    controls =
      segment("walletMode", ["按卡片 / 账户", "按到期"], d.wallet) +
      `<div class="grow"></div>${button("walletMenu", "管理", "text")}`;
  let chips = "";
  if (d.space === 1) {
    const filters = ["全部", ...phases];
    chips = `<div class="chips">${filters.map((n, i) => button("filter:" + i, n, (i === 0 ? !d.filter.length : d.filter.includes(i - 1)) ? "active" : "")).join("")}</div>`;
  } else if (d.space === 2) {
    chips = `<div class="chips">${walletFilterChips.map((s) => button("filter:" + s, states[s], d.status === s ? "active" : "")).join("")}</div>`;
  }
  const tokens =
    d.query || (!d.space && (d.fit || Object.keys(d.facets).length))
      ? `<div class="tokens">${d.query ? button("clearQ", esc(d.query) + icon("close", 12), "token") : ""}${!d.space && d.fit ? button("clearFit", (fitNames[d.fit - 1] || "含不适用") + icon("close", 12), "token") : ""}${
          !d.space
            ? Object.entries(d.facets)
                .map(([k, values]) =>
                  values
                    .map((t) =>
                      button(
                        "facet:" + k + ":" + dimensions[k][1].indexOf(t),
                        (issuers[t] || t) + icon("close", 12),
                        "token",
                      ),
                    )
                    .join(""),
                )
                .join("")
            : ""
        }</div>`
      : "";
  return `${orgSwitch ? `<div class="orgswitch">${orgSwitch}</div>` : ""}<div class="listtools">${controls}</div>${chips}${tokens}`;
}
function offerRow(d, id) {
  const x = offers[id],
    saved = db.favorites.includes(id),
    fit = fitOf(id);
  const mark = (name, label, filled = false) =>
    `<span role="img" title="${label}" aria-label="${label}">${icon(name, 14, filled)}</span>`;
  const condition =
    fit === 0
      ? x.shortCondition || x.cond
      : `<span class="fitIssue">${fitNames[fit]}</span> · ${db.fit[id] === undefined ? x.match : "手动判断"}`;
  const due =
    x.nearDeadline &&
    (fit === 0 || id === "coffee") &&
    !db.confirmed.includes(id) &&
    !(id === "market" && db.skipped.includes("now")) &&
    !(id === "coffee" && db.claim);
  return `<div class="item offer ${!narrow() && d.selected === id ? "selected" : ""}" data-action="select:${id}" tabindex="0" data-offer="${id}">
    ${logo(x.bank)}<div class="grow">
      <div class="meta">${orgName(x)}<span class="grow"></span>${d.byOrg ? x.date : ""}${saved ? mark("star", "已收藏", true) : ""}${isTrack(id) ? mark("track", "已跟踪") : ""}</div>
      <div class="benefit">${esc(db.edits[id] || x.value)}</div>
      <div class="desc">${condition}${due ? ` · ${x.when}` : ""}</div>
      ${x.change ? `<div class="change">${icon("reset", 13)} ${x.change}</div>` : ""}
    </div></div>`;
}
function feed(d) {
  const ids = discoverList(d, d.expanded),
    more = d.scope && d.query && !d.expanded ? discoverList(d, true).length - ids.length : 0;
  let last = "";
  const html = ids
    .map((id) => {
      const x = offers[id],
        key = d.byOrg ? issuers[x.bank] : x.date;
      const h =
        key !== last
          ? heading(
              d.byOrg
                ? key
                : { "12/18": "今天 · 12 月 18 日", "12/17": "昨天 · 12 月 17 日" }[key] ||
                    key.replace("/", " 月 ") + " 日",
            )
          : "";
      last = key;
      return h + offerRow(d, id);
    })
    .join("");
  return `${scenario === "arrival" && db.newCount && !d.scope && !d.query && !d.org && facetMatch(offers.cinema, "cinema", d.facets) && [0, 1, 4].includes(d.fit) ? `<div class="arrival">${button("arrive", icon("up", 15) + "1 条新活动", "primary")}</div>` : ""}${more ? button("expand", `发现里另有 ${more} 条匹配 · 展开`, "expand") : ""}${d.expanded ? button("collapseQ", "已扩展到发现 · 返回收藏", "expand") : ""}${html || emptyList(d)}`;
}
function walletExpiryList(d) {
  const nonAir = walletList(d).filter((x) => !x.airKey && x.rank < 500 && x.status !== 6);
  const air = airlineExpiryItems().filter(
    (x) =>
      matchesOrgKey(x.bank, d.org) &&
      (d.status === 0 ? true : d.status === 1) &&
      matches(benefitSearchText(x), d.query),
  );
  return [...nonAir, ...air].sort((a, b) => a.rank - b.rank);
}
function walletRow(d, x, source) {
  const byExpiry = d.wallet && x.expiryValue;
  const selectArg = d.wallet ? x.eventKey || "" : source;
  const isSelected =
    !narrow() &&
    d.selected === x.id &&
    (d.wallet
      ? !x.eventKey || !d.airEvent || d.airEvent === x.eventKey
      : x.owners.length <= 1 || (d.source || x.owners[0]) === source);
  return `<div class="item walletrow ${isSelected ? "selected" : ""}" data-action="select:${x.id}:${selectArg}" data-wallet="${x.id}"${x.eventKey ? ` data-air-event="${x.eventKey}"` : ""} tabindex="0">${d.wallet ? logo(x.bank) : `<span class="symbolBox">${icon({ pool: "layers", miles: "globe", claim: "ticket", session: "globe", access: "cards", member: "person" }[x.id] || "ticket", 18)}</span>`}<div class="grow"><div class="between"><b>${esc(x.name)}</b><strong>${esc(byExpiry ? x.expiryValue : x.value)}</strong></div><div class="desc">${esc(byExpiry ? x.expiryDesc : x.desc)}</div><div class="statuses">${tag(states[x.status], statusTone(x.status))} ${esc(byExpiry ? x.expiryWhen : x.when)}${db.mute.includes(x.id) ? " · 已静音" : ""}</div></div></div>`;
}
function walletRows(d) {
  let html = "";
  if (d.wallet) {
    const items = walletExpiryList(d);
    let last = "";
    for (const x of items) {
      const k =
        x.status === 4
          ? "已使用"
          : x.status === 5
            ? "已过期"
            : x.status === 7
              ? "已兑现"
              : x.status === 8
                ? "已入账"
                : x.rank <= 7
                  ? "未来 7 天"
                  : x.rank <= 13
                    ? "12 月底"
                    : x.rank <= 45
                      ? "2027 年 1 月"
                      : "更晚到期";
      if (k !== last) html += heading(k);
      last = k;
      html += walletRow(d, x, "");
    }
    if (items.length && d.status === 0) {
      html += `<p class="fine walletNote">仅列有明确日期的权益与已核实航司日程。随卡有效、待核实日期及登录失效快照请在「按卡片 / 账户」查看。</p>`;
    }
  } else {
    const items = walletList(d);
    for (const id of [...Object.keys(db.cards), "manual"]) {
      const card = db.cards[id],
        arr = items.filter((x) => (id === "manual" ? !x.owners.length : x.owners.includes(id)));
      if (d.org && !matchesOrgKey(card?.[0], d.org)) continue;
      if (!arr.length && (!card || d.status || !matches(cardName(id) + " " + issuers[card[0]], d.query)))
        continue;
      html += card
        ? `<div class="cardhead" data-card="${id}">${button(arr.length ? "fold:" + id : "card:" + id, logo(card[0]) + `<span class="grow"><b>${esc(cardName(id))}</b><small>${issuers[card[0]]} · ${arr.length ? card[3] : "暂无已记录权益"}</small></span>` + (arr.length ? icon(d.collapsed.includes(id) ? "right" : "down", 13) : ""), "cardtitle")}${button("card:" + id, "资料", "text")}</div>`
        : heading("独立权益");
      if (!d.collapsed.includes(id))
        html += arr
          .sort((a, b) => Number(b.id === "pool") - Number(a.id === "pool"))
          .map((x) => walletRow(d, x, id))
          .join("");
    }
  }
  return html || emptyList(d);
}
function firstWalletItem(d, items) {
  if (d.wallet) {
    const expiry = walletExpiryList(d);
    d.airEvent = expiry[0]?.eventKey || "";
    return expiry[0]?.id;
  }
  for (const id of Object.keys(db.cards)) {
    if (d.collapsed.includes(id)) continue;
    const group = items.filter((x) => x.owners.includes(id));
    if (group.length) {
      d.source = id;
      return (group.find((x) => x.id === "pool") || group[0]).id;
    }
  }
  return items.find((x) => !x.owners.length)?.id;
}
function emptyList(d) {
  const filtered =
    d.query ||
    (!d.space && (d.fit || Object.keys(d.facets).length)) ||
    (d.space === 1 && d.filter.length) ||
    (d.space === 2 && d.status);
  if (filtered) return blank("没有匹配结果", "试试调整搜索范围或筛选条件。", "clearFilters");
  if (!d.space && d.scope) return blank("暂无收藏", "在活动详情点星标，即可在这里回看。");
  return blank(
    (d.org ? screenTitle(d) + " · " : "") + ["暂无相关优惠", "暂无跟踪记录", "暂无卡片或权益"][d.space],
    d.space === 1 ? "在优惠详情中加入跟踪，或手动记录。" : "有新记录时会显示在这里。",
    "add",
  );
}
function blank(title, desc, a = "", extra = "") {
  return `<div class="blank">${icon("layers", 30)}<h3>${title}</h3><p>${desc}</p>${a ? button(a, a === "clearFilters" ? "清除筛选" : "新建", "secondary") : ""}${extra}</div>`;
}
function list(d) {
  if (d.globalSearch) {
    return `<div class="master"><div class="globalSearchBar"><span>${icon("search", 14)}全局搜索 · 跨发现、跟踪与卡包</span>${button("exitGlobal", "退出全局", "text")}</div><div class="scroll listing globalListing">${searchResults(d, d.query, true)}</div></div>`;
  }
  const html =
    scenario === "empty" && !db.changed
      ? blank(
          "还没有记录",
          "从本机设置数据源，或先手动记录。",
          "add",
          action("setupNext", "配置来源并开始扫描", "primary"),
        )
      : d.space === 0
        ? feed(d)
        : d.space === 1
          ? d.mode
            ? calendar(d)
            : trackList(d)
                .map((id) => trackRow(d, id))
                .join("") || emptyList(d)
          : walletRows(d);
  return `<div class="master">${listTools(d)}<div class="scroll listing">${html}</div></div>`;
}
function disclosure(title, html, name, open = false) {
  return `<details data-section="${name}" ${open ? "open" : ""}><summary>${title}${icon("right", 15)}</summary><div class="disclosed">${html}</div></details>`;
}
function recHeader(x, actions = "") {
  return `<div class="identity">${logo(x.bank)}<div class="grow">${button("institution:" + x.bank, orgName(x) + icon("right", 12), "orgname")}<small>${esc(x.name)}</small></div>${actions}</div>`;
}
function sectionBody(d, body, actions = "") {
  return `<div class="reader"><div class="scroll article">${body}</div>${actions ? `<div class="actiondock"><div class="actionbar">${actions}</div></div>` : ""}</div>`;
}
function offerDetail(d, id) {
  const x = offers[id],
    fit = fitOf(id),
    st = isTrack(id),
    joined = db.confirmed.includes(id),
    canConfirm = canEnroll(id);
  const head = recHeader(
    x,
    tool("star", "save:" + id, "收藏", 19, db.favorites.includes(id)) +
      tool("dots", "offerMenu:" + id, "活动操作"),
  );
  const posterReady = id === "fuel" && scenario !== "scan";
  const sourceAction = id === "fuel" ? (posterReady ? "poster" : "evidence") : "locate";
  const facts = `<div class="factlinks">${[
    ["适用条件", x.cond],
    ["活动时间", x.term],
    ["参与方式", x.rule],
    ["次数与限制", x.limit],
    ["奖励发放", x.reward],
  ]
    .map(([k, v], index) =>
      button(
        `${sourceAction}:${id}:${index}`,
        `<span>${k}</span><span>${v}</span>${icon("right", 13)}`,
        "fact",
      ),
    )
    .join("")}</div>`;
  const extras =
    (posterReady
      ? button(
          "poster:fuel",
          `<img src="${poster}" alt=""><span>原始海报 · 报名码<small>点开放大并定位</small></span>${icon("right", 15)}`,
          "posterPreview",
        )
      : x.customPoster
        ? `<div class="posterPreview customPosterPreview"><img src="${x.customPoster}" alt="已附活动图片"><span>AI 识别原始图片<small>已随记录保存在本机</small></span></div>`
        : "") +
    disclosure(
      x.bank === "manual" ? "个人记录原文" : "官方原文",
      `<small>${x.source} · ${x.change ? "12/16" : x.date}</small><blockquote>${x.quote}</blockquote><p class="sourceHint" role="status"></p>${button("evidence:" + id, "查看依据 " + icon("right", 12), "text")}`,
      "source",
    ) +
    (x.community ? disclosure("社区反馈 · 非官方", `<p>${x.community}</p>`, "community") : "") +
    disclosure(
      "我的笔记",
      `<p class="personal">${esc(db.notes[id] || "尚无笔记")}</p>${button("note:" + id, "编辑笔记", "text")}`,
      "notes",
    ) +
    disclosure(
      "参与入口和材料",
      entryMaterialsHtml(id, x),
      "materials",
    );
  const handledClaim = id === "coffee" && db.claim > 0;
  const when = handledClaim
    ? db.claim === 1
      ? "已领取 · 等待发放"
      : db.used.includes("claim")
        ? "咖啡券已使用"
        : "咖啡券已到账"
    : id === "market" && (joined || db.skipped.includes("now"))
      ? `${joined ? "本场已报名" : "本场已跳过"} · ${db.skipped.includes("next") ? "下场已跳过" : "12/25 10:00 下场开抢"}`
      : joined && id === "fly"
        ? "本期已登记"
        : x.when;
  const main = handledClaim
    ? actButton("direct:2:claim", "查看权益")
    : x.bank === "manual"
      ? actButton("note:" + id, "编辑笔记")
      : fit === 2
        ? actButton("fit:" + id, "查看判断")
        : fit === 1
          ? actButton("evidence:" + id, "核对条件")
          : entryActionControl(id, joined ? "查看活动页" : x.entry, true);
  const other = canConfirm
    ? action("confirm:" + id, "我已报名")
    : st
      ? action("direct:1:" + id, "查看跟踪")
      : action("track:" + id, "加入跟踪");
  const trackStrip = st
    ? `<div class="tracklink">${button("direct:1:" + id, icon("track", 16) + (joined ? "本期已报名" : "已跟踪") + icon("right", 12), "text")}${
        id === "coffee"
          ? button(
              "direct:2:claim",
              "卡包提醒 · " + (db.mute.includes("claim") ? "已静音" : "独立提醒"),
              "text",
            )
          : button("reminder:" + id, "提醒 · " + reminderSummaryLabel(id), "text")
      }</div>`
    : "";
  return sectionBody(
    d,
    `${head}<div class="eyebrow">${x.type}　·　${x.date} ${x.at} 发布 ${db.locked[id] ? tag("已锁定", "muted") : ""}</div><h1>${esc(db.edits[id] || x.value)}</h1><div class="deadline">${icon("clock", 16)} ${when} <span>·</span> ${x.pace}</div>${x.change ? `<div class="change">${x.change}</div>` : ""}<section class="matchbox"><div class="flex">${fitPill(fit)}<b class="grow">${db.fit[id] !== undefined ? "手动判断" : x.match}</b>${button("fit:" + id, "调整", "text")}</div>${db.fit[id] === undefined ? `<p>${x.why}</p>` : disclosure("原自动判断 · " + fitNames[x.fit], `<p>${x.why}</p>`, "automatic")}</section>${trackStrip}${heading("活动规则")}${facts}${extras}`,
    main + other,
  );
}
function actButton(a, t, ext = false) {
  return action(a, t + (ext ? " " + icon("external", 15) : ""), "primary");
}
function entryActionControl(id, labelOverride = "", primary = true) {
  const info = entryInfo(id);
  const cls = primary ? "primary" : "secondary";
  if (info.kind === "url") {
    const label = labelOverride || info.label || "打开报名页";
    return `<div class="splitEntry ${cls}">${button("copyEntry:" + id, esc(label), "splitMain")}${button("entryQr:" + id, icon("qr", 15), "splitQr", `aria-label="显示二维码"`)}</div>`;
  }
  if (info.kind === "posterSun") {
    return action("entryQr:" + id, icon("qr", 15) + " 扫码报名", cls);
  }
  if (info.kind === "wxaLink") {
    return action("copyEntry:" + id, icon("copy", 14) + " 复制小程序码", cls);
  }
  const copyCaption = info.path ? "复制搜索词" : "复制口令";
  return action("copyEntry:" + id, icon("copy", 14) + " " + copyCaption, cls);
}
function entryMaterialsHtml(id, x) {
  const info = entryInfo(id);
  const sourceLine = `<p>${id !== "fuel" ? (x.customPoster ? "已附本机识别图片。" : "本条为文字来源。") : scenario === "scan" ? "海报正在加载…" : "活动海报已缓存。"}</p>`;
  if (info.kind === "url") {
    return `<p>官方网页链接 · ${esc(x.entry)}</p><div class="entryLinkBox"><code>${esc(info.value)}</code></div><div class="inlineactions">${button("copyEntry:" + id, icon("copy", 14) + " 复制链接", "text")}${button("entryQr:" + id, icon("qr", 14) + " 显示二维码", "text")}${button("openBrowser:" + id, "浏览器打开 " + icon("external", 14), "text")}</div>${sourceLine}`;
  }
  if (info.kind === "wxaLink") {
    return `<p>微信小程序跳转码 · 粘贴到微信即可打开</p><div class="entryLinkBox"><code>${esc(info.value)}</code></div><div class="inlineactions">${button("copyEntry:" + id, icon("copy", 14) + " 复制小程序码", "text")}</div>${sourceLine}`;
  }
  if (info.kind === "posterSun") {
    return `<p>海报原图小程序码 · 微信扫码直达</p><div class="inlineactions">${button("entryQr:" + id, icon("qr", 14) + " 查看原图小程序码", "text")}${button("poster:" + id, "查看完整海报", "text")}</div>${sourceLine}`;
  }
  return `<p>App 参与路径 · ${esc(info.path || info.value)}</p><div class="entryLinkBox"><code>${esc(info.value)}</code></div><div class="inlineactions">${button("copyEntry:" + id, icon("copy", 14) + " " + (info.path ? "复制搜索词" : "复制口令"), "text")}</div>${sourceLine}`;
}
function benefitDetail(d, id) {
  const x = benefit(id);
  if (!x) return blank("权益不可用", "该权益可能已移入回收站。");
  if (x.airKey) return airlineDetail(d, id);
  let actions = "",
    info = "",
    unit = x.type;
  if (id === "pool") {
    unit = "共享剩余";
    info =
      (db.pool > 0 ? "" : `<div class="callout">余额已用完，可随时校准或查看流水。</div>`) +
      kv("到期日", "2026/12/23 · 18:00") +
      heading("关联卡片") +
      x.owners
        .map((k) => menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), db.cards[k][3]))
        .join("") +
      heading("最近变动", button("ledger", "全部流水 " + icon("right", 13), "text")) +
      `<p>${db.ledger[0]}</p>`;
    actions = action("calibrate:pool", "校准余额") + (db.pool ? actButton("use", "记录使用") : "");
  } else if (id === "transfer") {
    info = kv("获得资格", "11 月出行达标礼") + kv("当前状态", x.desc) + kv("时间", x.when);
    actions =
      db.transfer === 0
        ? actButton("transferClaim:transfer", "我已领取")
        : db.transfer === 1
          ? actButton("transferGrant:transfer", "确认已到账")
          : action("direct:1:trip:old", "查看上期记录");
  } else if (id === "claim" && db.claim < 2) {
    info =
      kv("当前状态", x.desc) +
      kv("领取期限", "12/19 18:00") +
      kv("所属活动", "冬日咖啡礼 · 12 月期") +
      action("direct:1:coffee", "查看跟踪");
    actions = db.claim
      ? actButton("grant", "确认已到账")
      : entryActionControl("coffee", "打开领取页", false) + actButton("claim", "我已领取");
  } else if (x.code) {
    info =
      kv("有效期", x.when) +
      kv("凭证尾号", x.code.slice(-4)) +
      kv("使用规则", "指定门店使用，不能叠加其他抵扣券。") +
      (id === "claim"
        ? kv("来源", "冬日咖啡礼 · 12 月期")
        : id === "unpaired"
          ? kv("来源", "独立入账凭证（待配对）")
          : kv(
              "同批到账",
              `共 2 张 · 剩余 ${["couponA", "couponB"].filter((k) => !db.used.includes(k) && benefit(k)).length} 张`,
            ));
    if (x.status === 1)
      actions = actButton("credential:" + id, "查看券码") + action("markUsed:" + id, "标记已用");
  } else
    info =
      kv("有效期", esc(x.when)) +
      kv("使用条件", esc(x.desc)) +
      kv("依据", x.id === "member" ? "12/10 手动确认" : x.status === 8 ? "账单入账记录" : "个人权益记录");
  if (!x.owners.length) info += kv("归属", "独立权益 · 未关联卡片");
  else if (id !== "pool")
    info +=
      heading("归属") +
      x.owners
        .map((k) =>
          db.cards[k]
            ? menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), db.cards[k][3])
            : "<p>手动添加 · 未关联卡片</p>",
        )
        .join("");
  if ([1, 2].includes(x.status) && x.rank < 100)
    info += button(
      "mute:" + id,
      icon("bell", 15) + (db.mute.includes(id) ? "恢复此项提醒" : "静音此项提醒"),
      "text bottomlink",
    );
  return sectionBody(
    d,
    recHeader(
      x,
      tag(states[x.status], statusTone(x.status)) + tool("dots", "walletItemMenu:" + id, "权益操作"),
    ) + `<h1>${esc(x.name)}</h1><div class="balance">${esc(x.value)} <small>${unit}</small></div>${info}`,
    actions,
  );
}
function drawDevice(d) {
  const root = rootFor(),
    priorArticle = $(".article", root);
  const oldKey = root.dataset.key,
    oldTop = priorArticle?.scrollTop || 0;
  const oldSections = $$("details[open]", root).map((x) => x.dataset.section);
  const oldSidebar = $("aside.sidebar .scroll", root)?.scrollTop || 0;
  const oldChips = $(".chips", root)?.scrollLeft || 0;
  const key = () => [d.space, d.org, d.selected, d.part, d.mode].join("/");
  const listIds =
    d.space === 0
      ? discoverList(d, d.expanded)
      : d.space === 1
        ? d.mode
          ? calendarEvents(d)
              .filter((e) => e[0] === d.day)
              .map((e) => e[1])
          : trackList(d)
        : (d.wallet ? walletExpiryList(d) : walletList(d)).map((x) => x.id);
  if (d.space === 2 && !d.detail && !listIds.includes(d.selected))
    d.selected = firstWalletItem(d, walletList(d)) || "";
  const deletedTracking = d.space === 1 && d.selected && !live(d.selected);
  const keepDirectOffer =
    d.space === 0 &&
    d.detail &&
    d.selected &&
    offers[d.selected] &&
    !hidden(d.selected) &&
    (offers[d.selected].unrelated || fitOf(d.selected) === 2);
  if (d.space !== 2 && !listIds.includes(d.selected) && !d.detail && !deletedTracking && !keepDirectOffer)
    d.selected = listIds[0] || "";
  if (d.detail && ((d.space === 2 && !benefit(d.selected)) || (d.space !== 2 && !offers[d.selected]))) {
    d.detail = false;
    d.selected = listIds[0] || "";
  }
  if (!d.space && d.detail && hidden(d.selected)) {
    d.detail = false;
    d.selected = listIds[0] || "";
  }
  const detail =
    scenario === "empty" && !db.changed
      ? `<div class="detailEmpty" aria-hidden="true"></div>`
      : !d.selected
        ? listIds.length
          ? `<div class="detailEmpty"><p>未选择项目</p></div>`
          : `<div class="detailEmpty" aria-hidden="true"></div>`
        : d.space === 0
          ? offerDetail(d, d.selected)
          : deletedTracking
            ? sectionBody(
                d,
                blank("活动已移入回收站", "恢复活动后才能继续操作。", "", action("trash", "查看回收站")),
              )
            : d.space === 1
              ? trackDetail(d, d.selected)
              : benefitDetail(d, d.selected);
  const contents = `<div class="content ${d.space === 1 && d.mode ? "calendarMode" : ""}">${narrow() ? (d.detail ? detail : list(d)) : list(d) + detail}</div>`;

  root.innerHTML = `${d.showSide && layout !== 1 ? sidebar(d) : ""}<div class="main">${macbar(d)}${banner(d)}${contents}</div>`;
  if ($(".listing", root)) $(".listing", root).scrollTop = d.scroll;
  if (d.part) {
    const p = $(`[data-part="${d.part}"]`, root),
      article = $(".article", root);
    if (p && article)
      article.scrollTop +=
        p.getBoundingClientRect().bottom > article.getBoundingClientRect().bottom
          ? p.offsetTop - article.offsetTop - 10
          : 0;
  }
  if ($("aside.sidebar .scroll", root)) $("aside.sidebar .scroll", root).scrollTop = oldSidebar;
  if ($(".chips", root)) $(".chips", root).scrollLeft = oldChips;
  if (oldKey === key() && priorArticle && $(".article", root)) {
    for (const det of $$("details", root)) det.open = oldSections.includes(det.dataset.section);
    $(".article", root).scrollTop = oldTop;
  }
  if (d.articleScroll && $(".article", root)) {
    $(".article", root).scrollTop = d.articleScroll;
    d.articleScroll = 0;
  }
  root.dataset.key = key();
}
