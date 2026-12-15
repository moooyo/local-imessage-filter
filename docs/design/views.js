// Device-local navigation over shared fixture records.
function studio() {
  $("#brandmark").innerHTML = icon("ticket", 21);
  $("#devices").innerHTML = segment(
    "layout",
    ["双端", icon("mac", 16) + " Mac", icon("phone", 16) + " iPhone", "窄窗口"],
    layout,
  );
  $("#appearance").innerHTML =
    tool(night ? "today" : "moon", "night", night ? "浅色" : "深色") +
    button("guide", icon("layers", 15) + " 导览", "guide");
  const scenes = {
    normal: "日常浏览",
    arrival: "新活动到达",
    quiet: "暂无待办",
    empty: "首次扫描前",
    scan: "正在扫描",
    offline: "手机离线",
    permission: "短信权限未开",
    model: "本机模型离线",
    sync: "同步异常",
    setup: "初次设置",
  };
  $("#studioFooter").innerHTML =
    `<div class="studioNotes">${icon("info", 15)}<span>示例数据 · 12/18 10:05</span><span class="wide">两端独立浏览，共享记录</span></div><div class="flex"><label class="selector"><select id="scenario" aria-label="场景">${Object.entries(
      scenes,
    )
      .map(([k, t]) => `<option value="${k}" ${scenario === k ? "selected" : ""}>${t}</option>`)
      .join(
        "",
      )}</select>${icon("down", 13)}</label>${button("contrast", "增强对比", contrast ? "selected" : "")}${button("size", "大字", larger ? "selected" : "")}${tool("reset", "reset", "重置示例")}</div>`;
  document.body.className = [
    night ? "night" : "",
    contrast ? "opaque" : "",
    larger ? "large" : "",
    layout === 3 ? "compact" : "",
  ].join(" ");
  $("#mac").hidden = layout === 2;
  $(".shell").hidden = layout === 1 || layout === 3;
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
const narrow = (d) => d.phone || layout === 3;
const screenTitle = (d) => (d.org ? issuers[d.org] : spaces[d.space]);
const badgeCount = (d) => pending(d).filter((x) => x[0] !== 3).length;
function taskButton(d) {
  let n = badgeCount(d);
  return button(
    "pending",
    icon("todo", d.phone ? 22 : 19) + (n ? `<span class="counter">${n}</span>` : ""),
    "icon task",
    `待办汇总，${n} 项`,
  );
}
function sidebar(d) {
  return `<aside class="sidebar"><div class="traffic"><i></i><i></i><i></i>${tool("panel", "sidebar", "收起侧栏", 17)}</div><div class="scroll grow">${spaces.map((t, i) => button("space:" + i, icon(spaceIcons[i], 19) + t, `nav ${d.space === i && !d.org ? "active" : ""}`)).join("")}${groups.map(([name, ...keys], n) => `<section class="navgroup">${button("group:" + n, name + icon(d.fold.includes(n) ? "right" : "down", 13), "grouplabel")}${d.fold.includes(n) ? "" : keys.map((k) => button("institution:" + k, logo(k) + issuers[k], `nav issuer ${d.org === k ? "active" : ""}`)).join("")}</section>`).join("")}</div><div class="sidefoot">${button("settings", icon("gear", 17) + "设置", "nav")}${button("health", icon(["model", "permission", "sync"].includes(scenario) ? "warn" : "check", 15) + (["model", "permission", "sync"].includes(scenario) ? "查看运行异常" : db.paused ? "识别已暂停" : db.sync ? "短信 · 识别 · 同步正常" : "本地模式 · 同步关闭"), "health")}</div></aside>`;
}
function macbar(d) {
  return `<div class="macbar">${!d.showSide || layout === 3 ? tool("panel", "sidebar", "侧栏") : ""}${d.org || d.last || (narrow(d) && d.detail) ? tool("left", "back", "返回") : ""}<h2>${screenTitle(d)}</h2><div class="grow"></div>${button("import", icon("upload", 16) + "导入", "lightbtn")}${button("search", icon("search", 16) + "搜索<kbd>⌘ K</kbd>", "searchField")}<div class="glass cluster">${taskButton(d)}${tool("plus", "add", "手动新建")}${tool("dots", "more", "更多")}</div></div>`;
}
function phonebar(d) {
  return `<div class="phoneStatus"><b>10:05</b><span class="island"></span><span class="flex">${icon(d.offline ? "offline" : "wifi", 17)}<span class="battery"></span></span></div><div class="phonebar">${d.detail || d.org ? button("back", icon("left", 17) + (d.detail ? screenTitle(d) : "返回"), "back glass") : button("settings", icon("person", 23), "icon glass", "个人与设置")}<div class="grow"></div><div class="glass cluster">${tool("search", "search", "搜索", 20)}${taskButton(d)}${tool("dots", "more", "更多", 20)}</div></div>`;
}
function dock(d) {
  return `<div class="dock"><div class="glass tabs">${spaces.map((t, i) => button("space:" + i, icon(spaceIcons[i], 23) + t, d.space === i ? "active" : "")).join("")}</div>${button("add", icon("plus", 25), "glass create", "新建")}</div>`;
}
function banner(d) {
  if (!d.warning) return "";
  const problems = {
    offline: "离线 · 已保存的更改将在联网后同步",
    sync: "iCloud 暂不可用 · 仍可使用本地资料",
    model: "本机识别暂停 · 短信仍在采集",
    permission: "未授权读取短信 · 可继续手动导入",
    scan: "并行扫描中 · 短信 126 / 480　海报 8 / 32",
  };
  if (d.offline || scenario === "sync" || (!d.phone && d.space === 0 && problems[scenario]))
    return `<div class="warning">${icon(scenario === "scan" ? "clock" : "info", 16)}${problems[d.offline ? "offline" : scenario]}<div class="grow"></div>${button("health", "查看", "text")}${tool("close", "dismissWarning", "收起提示", 13)}</div>`;
  return "";
}
function listTools(d) {
  const orgSwitch = d.org ? segment("orgspace", ["优惠", "跟踪", "卡片权益"], d.space) : "";
  const top = d.phone
    ? `<div class="phoneHeading"><h1>${screenTitle(d)}</h1>${d.org ? "" : button("institutions", icon("globe", 16) + " 机构", "text")}</div>`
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
  const filters = d.space === 1 && !d.mode ? ["全部", ...phases] : d.space === 2 ? states : [];
  const chips = filters.length
    ? `<div class="chips">${filters.map((n, i) => button("filter:" + i, n, (d.space === 1 ? (i === 0 ? !d.filter.length : d.filter.includes(i - 1)) : d.status === i) ? "active" : "")).join("")}</div>`
    : "";
  const tokens =
    d.query || (!d.space && (d.fit || d.bank || Object.keys(d.facets).length))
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
        }${!d.space && d.bank ? button("clearBank", issuers[d.bank] + icon("close", 12), "token") : ""}</div>`
      : "";
  return `${top}${orgSwitch ? `<div class="orgswitch">${orgSwitch}</div>` : ""}<div class="listtools">${controls}</div>${chips}${tokens}`;
}
function offerRow(d, id) {
  const x = offers[id],
    saved = db.favorites.includes(id),
    fit = fitOf(id);
  const mark = (name, label, filled = false) =>
    `<span role="img" title="${label}" aria-label="${label}">${icon(name, 14, filled)}</span>`;
  const condition = fit === 0
    ? x.shortCondition || x.cond
    : `<span class="fitIssue">${fitNames[fit]}</span> · ${db.fit[id] === undefined ? x.match : "手动判断"}`;
  const due = x.nearDeadline && !db.confirmed.includes(id) &&
    !(id === "market" && db.skipped.includes("now")) && !(id === "coffee" && db.claim);
  const row = `<div class="item offer ${!narrow(d) && d.selected === id ? "selected" : ""}" data-action="select:${id}" tabindex="0" data-offer="${id}">
    ${logo(x.bank)}<div class="grow">
      <div class="meta">${orgName(x)}<span class="grow"></span>${d.byOrg ? x.date : ""}${saved ? mark("star", "已收藏", true) : ""}${isTrack(id) ? mark("track", "已跟踪") : ""}</div>
      <div class="benefit">${esc(db.edits[id] || x.value)}</div>
      <div class="desc">${condition}${due ? ` · ${x.when}` : ""}</div>
      ${x.change ? `<div class="change">${icon("reset", 13)} ${x.change}</div>` : ""}
    </div></div>`;
  if (!d.phone) return row;
  return `<div class="swipewrap"><div class="swipeactions">${button("save:" + id, icon("star", 18, saved) + (saved ? "取消" : "收藏"))}${button("track:" + id, icon("track") + (isTrack(id) ? "查看" : "跟踪"))}</div>${row}</div>`;
}
function feed(d) {
  const ids = discoverList(d, d.expanded),
    more = d.scope && d.query && !d.expanded ? discoverList(d, true).length - ids.length : 0;
  let last = "";
  const html = ids
    .map((id) => {
      let x = offers[id],
        key = d.byOrg ? issuers[x.bank] : x.date;
      let h =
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
  return `${scenario === "arrival" && db.newCount && !d.scope && !d.query && !d.bank && !d.org && facetMatch(offers.cinema, "cinema", d.facets) && [0, 1, 4].includes(d.fit) ? `<div class="arrival">${button("arrive", icon("up", 15) + "1 条新活动", "primary")}</div>` : ""}${more ? button("expand", `发现里另有 ${more} 条匹配 · 展开`, "expand") : ""}${d.expanded ? button("collapseQ", "已扩展到发现 · 返回收藏", "expand") : ""}${html || blank("没有匹配活动", "试试清空筛选，或切换浏览范围。", "clearFilters")}`;
}
function trackRow(d, id) {
  let x = offers[id],
    p = phase(id),
    info = x.period,
    detail = x.when,
    extra = "",
    quick = "",
    next = db.skipped.includes("now"),
    joined = db.confirmed.includes(id);
  if (id === "trip") {
    info = `12 月 · 已记 ${db.quant} / 5 笔`;
    detail = `截至 12/${db.cutoff} · 12/31 达标截止`;
    quick = action("progress", "记进度");
    if (!db.paid || d.filter.includes(4))
      extra = button(
        "past",
        "11 月 · 2 次接送机资格" + (db.paid ? "已到账" : "待发放") + icon("right", 12),
        "previous",
      );
  } else if (id === "market") {
    info = joined ? "12/18 已报名" : next ? "12/18 已跳过" : "今天 12:00 报名截止";
    detail = db.skipped.includes("next") ? "下场已跳过" : "下场 12/25 · 10:00 开抢";
    if (!joined && !next) quick = action("confirm:market", "我已报名");
  } else if (id === "coffee") {
    info = ["¥25 咖啡券资格", "已领取，尚未到账", "已确认到账"][db.claim];
    detail = db.claim ? "12 月期 · 冬日咖啡礼" : "明天 18:00 领取截止";
  }
  return `<div class="item trackrow ${!narrow(d) && d.selected === id ? "selected" : ""}" data-action="select:${id}" tabindex="0">${logo(x.bank)}<div class="grow"><div class="meta">${issuers[x.bank]}<div class="grow"></div>${tag(phases[joined && id === "market" ? 1 : p[0]], p[0] === 0 || p[0] === 2 ? "warm" : "blue")}</div><div class="benefit">${x.name}</div><div class="between"><span>${info}</span>${quick}</div><div class="desc">${detail}</div>${extra}</div></div>`;
}
function calendar(d) {
  let events = calendarEvents().filter(
    (x) => hasOrg(offers[x[1]], d.org) && matches(matchText(offers[x[1]]), d.query),
  );
  let selected = events.filter((e) => e[0] === d.day);
  return `<div class="calendar"><div class="between"><b>2026 年 12 月</b>${button("day:18", "今天", "text")}</div><div class="month">${[..."一二三四五六日"].map((w) => `<small>${w}</small>`).join("")}<span></span>${Array.from(
    { length: 31 },
    (_, j) => {
      let n = j + 1,
        e = events.find((t) => t[0] === n);
      return button(
        "day:" + n,
        `<b>${n}</b>${e ? `<span class="${e[3] === "old" ? "infoDay" : ""}">${d.phone ? (e[3] === "old" ? "预计" : "办理") : e[2]}</span>` : ""}`,
        `${n === d.day ? "chosen " : ""}${n === 18 ? "today" : ""}`,
      );
    },
  ).join(
    "",
  )}</div>${heading(`12 月 ${d.day} 日`)}${selected.map((e) => menu("event:" + e[1] + ":" + e[3], logo(offers[e[1]].bank), offers[e[1]].name, e[2] + (e[3] === "old" ? " · 11 月期 · 仅供参考" : ""))).join("") || '<p class="dim">这天没有安排。</p>'}</div>`;
}
function walletRow(d, x, source) {
  let miles = x.id === "miles" && d.wallet && !db.calibrated;
  return `<div class="item walletrow ${!narrow(d) && d.selected === x.id && (d.wallet || x.id !== "pool" || (d.source || "classic") === source) ? "selected" : ""}" data-action="select:${x.id}:${source}" tabindex="0">${d.wallet ? logo(x.bank) : `<span class="symbolBox">${icon({ pool: "layers", miles: "globe", claim: "ticket", session: "globe", access: "cards", member: "person" }[x.id] || "ticket", 18)}</span>`}<div class="grow"><div class="between"><b>${esc(x.name)}</b><strong>${miles ? "1,200 里将到期" : esc(x.value)}</strong></div><div class="desc">${miles ? "账户共 " + x.value : esc(x.desc)}</div><div class="statuses">${tag(x.status === 6 ? "待续签" : states[x.status], x.status === 1 ? "positive" : [2, 6].includes(x.status) ? "warm" : "muted")} ${miles ? "12/31 到期" : x.status === 6 ? "批次未知" : esc(x.when)}${db.mute.includes(x.id) ? " · 已静音" : ""}</div></div></div>`;
}
function walletRows(d) {
  let items = walletList(d),
    html = "";
  if (d.wallet) {
    let last = "";
    for (let x of items) {
      let k =
        x.status === 4
          ? "已使用"
          : x.status === 5
            ? "已过期"
            : x.rank <= 7
              ? "未来 7 天"
              : x.rank <= 13
                ? "12 月底"
                : x.rank < 100
                  ? "2027 年 1 月"
                  : x.rank === 500
                    ? "随卡有效"
                    : x.rank === 600
                      ? "等待发放"
                      : "日期待核实";
      if (k !== last) html += heading(k);
      last = k;
      html += walletRow(d, x, "");
    }
  } else {
    for (let id of [...Object.keys(db.cards), "manual"]) {
      let card = db.cards[id],
        arr = items.filter((x) => x.owners.includes(id));
      if (d.org && card?.[0] !== d.org) continue;
      if (!arr.length && (!card || d.status || !matches(cardName(id) + " " + issuers[card[0]], d.query)))
        continue;
      html += card
        ? `<div class="cardhead">${button(arr.length ? "fold:" + id : "profile:" + id, logo(card[0]) + `<span class="grow"><b>${esc(cardName(id))}</b><small>${issuers[card[0]]} · ${arr.length ? card[3] : "暂无已记录权益"}</small></span>` + (arr.length ? icon(d.collapsed.includes(id) ? "right" : "down", 13) : ""), "cardtitle")}${button("profile:" + id, "资料", "text")}</div>`
        : heading("独立权益");
      if (!d.collapsed.includes(id))
        html += arr
          .sort((a, b) => Number(b.id === "pool") - Number(a.id === "pool"))
          .map((x) => walletRow(d, x, id))
          .join("");
    }
  }
  return html || blank("未找到权益", "调整状态或清除筛选后再试。", "clearFilters");
}
function blank(title, desc, a = "") {
  return `<div class="blank">${icon("layers", 30)}<h3>${title}</h3><p>${desc}</p>${a ? button(a, a === "clearFilters" ? "清除筛选" : "手动新建", "secondary") : ""}</div>`;
}
function list(d) {
  let html =
    scenario === "empty" && !db.changed
      ? blank("还没有记录", "可以手动新建，或在 Mac 完成数据源设置。", "add")
      : d.space === 0
        ? feed(d)
        : d.space === 1
          ? d.mode
            ? calendar(d)
            : trackList(d)
                .map((id) => trackRow(d, id))
                .join("") || blank("没有匹配的跟踪", "调整状态筛选或从发现加入活动。", "clearFilters")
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
  return `<div class="reader"><div class="scroll article">${body}</div>${actions ? `<div class="actiondock"><div class="glass actionbar">${actions}</div></div>` : ""}</div>`;
}
function offerDetail(d, id) {
  const x = offers[id],
    fit = fitOf(id),
    st = isTrack(id),
    joined = db.confirmed.includes(id),
    canConfirm = st && x.manual && !joined && fit === 0 && (id !== "market" || !db.skipped.includes("now"));
  const head = recHeader(
    x,
    tool("star", "save:" + id, "收藏", 19, db.favorites.includes(id)) +
      tool("dots", "offerMenu:" + id, "活动操作"),
  );
  const facts = `<div class="factlinks">${[
    ["适用条件", x.cond],
    ["活动时间", x.term],
    ["参与方式", x.rule],
    ["次数与限制", x.limit],
    ["奖励发放", x.reward],
  ]
    .map(([k, v]) =>
      button(
        (id === "fuel" ? "poster:" : "locate:") + id,
        `<span>${k}</span><span>${v}</span>${icon("right", 13)}`,
        "fact",
      ),
    )
    .join("")}</div>`;
  const extras =
    (id === "fuel"
      ? button(
          "poster:fuel",
          `<img src="${poster}" alt=""><span>原始海报 · 报名码<small>点开放大并定位</small></span>${icon("right", 15)}`,
          "posterPreview",
        )
      : "") +
    disclosure(
      x.bank === "manual" ? "个人记录原文" : "官方原文",
      `<small>${x.source} · ${x.change ? "12/16" : x.date}</small><blockquote>${x.quote}</blockquote>${button("evidence:" + id, "定位原文 " + icon("right", 12), "text")}`,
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
      `<p>官方入口 · ${x.entry}</p>${button("open:" + id, "打开原链接 " + icon("external", 14), "text")}<p>${scenario === "scan" ? "海报正在加载…" : d.offline ? "原图未缓存，联网后查看。" : id === "fuel" ? "示例海报已缓存。" : "本条为文字来源。"}</p>`,
      "materials",
    );
  const main =
    fit === 2
      ? actButton("fit:" + id, "查看判断")
      : fit === 1
        ? actButton("evidence:" + id, "核对条件")
        : actButton("open:" + id, joined ? "查看活动页" : x.entry, true);
  let other = canConfirm
    ? action("confirm:" + id, "我已报名")
    : st
      ? action("direct:1:" + id, "查看跟踪")
      : action("track:" + id, "加入跟踪");
  return sectionBody(
    d,
    `${head}<div class="eyebrow">${x.type}　·　${x.date} ${x.at} 发布 ${db.edits[id] ? tag("已锁定", "muted") : ""}</div><h1>${esc(db.edits[id] || x.value)}</h1><div class="deadline">${icon("clock", 16)} ${x.when} <span>·</span> ${x.pace}</div>${x.change ? `<div class="change">${x.change}</div>` : ""}<section class="matchbox"><div class="flex">${fitPill(fit)}<b class="grow">${db.fit[id] !== undefined ? "手动判断" : x.match}</b>${button("fit:" + id, "调整", "text")}</div><p>${x.why}</p></section>${st ? `<div class="tracklink">${button("direct:1:" + id, icon("track", 16) + (joined ? "本期已报名" : "已跟踪") + icon("right", 12), "text")}${button("reminder:" + id, "提醒 · " + (db.rem[id] || "关"), "text")}</div>` : ""}${heading("活动规则")}${facts}${extras}`,
    main + other,
  );
}
function actButton(a, t, ext = false) {
  return action(a, t + (ext ? " " + icon("external", 15) : ""), "primary");
}
function periodBlock(d, key, t, state, html) {
  return `<section class="period ${d.part === key ? "focus" : ""}" data-part="${key}"><div class="between"><b>${t}</b>${state}</div>${html}</section>`;
}
function trackDetail(d, id) {
  const x = offers[id];
  let content = "",
    status = tag("进行中", "positive");
  if (id === "market")
    content = ["now", "next"]
      .map((k, j) => {
        let skip = db.skipped.includes(k),
          done = !j && db.confirmed.includes(id);
        return periodBlock(
          d,
          k,
          (j ? "12/25" : "12/18") + " 周五场",
          tag(
            skip ? "已跳过" : done ? "已报名" : j ? "尚未开放" : "报名中",
            skip ? "muted" : done ? "positive" : "warm",
          ),
          `<p>10:00 开抢 · 12:00 报名截止</p><div class="inlineactions">${skip ? action("resume:" + k, "恢复本场") : done ? "仅确认本场报名，尚未确认达标。" : (j ? "" : actButton("open:" + id, "打开报名页") + action("confirm:" + id, "我已报名")) + button("skip:" + k, "跳过本场", "text")}</div>`,
        );
      })
      .join("");
  else if (id === "trip")
    content =
      periodBlock(
        d,
        "current",
        "12 月期 · 已报名",
        status,
        `<h2>${db.quant} / 5 笔</h2><p>截至 12/${db.cutoff} · 每笔满 ¥500 · 12/31 达标截止</p>${db.quant >= 5 ? "<p>个人记录达到目标，等待官方确认。</p>" : ""}${action("progress", "记录进度")}`,
      ) +
      periodBlock(
        d,
        "old",
        "11 月期 · 已达标",
        tag(db.paid ? "已到账" : "待发放", "muted"),
        `<h3>2 次接送机资格</h3><p>${db.paid ? "已确认发放，可在卡包查看。" : "预计 12/20 发放 · 正常等待，不是最晚承诺日。"}</p>${db.paid ? action("direct:2:transfer", "查看权益") : action("paid", "确认已到账")}`,
      ) +
      disclosure("12 月进度记录", db.progressLog.map((s) => `<p>${s}</p>`).join(""), "logs");
  else if (id === "coffee")
    content = periodBlock(
      d,
      "claim",
      "12 月期",
      tag(["待领取", "待发放", "已到账"][db.claim], "blue"),
      `<p>${benefit("claim").desc}</p>${action("direct:2:claim", "查看卡包记录")}`,
    );
  else
    content = periodBlock(
      d,
      "current",
      x.period,
      tag(
        phase(id)
          .map((n) => phases[n])
          .join(" · "),
        "blue",
      ),
      `<p>${x.rule}</p><p>${x.when}</p>`,
    );
  return sectionBody(
    d,
    recHeader(x, tool("dots", "trackMenu:" + id, "跟踪操作")) +
      `<h1>${x.name}</h1><p>${esc(db.edits[id] || x.value)} · ${x.pace}</p>${content}<p class="fine">${x.limit}</p>`,
    action("direct:0:" + id, "查看原活动") +
      (id === "coffee"
        ? action("direct:2:claim", "查看权益")
        : action(
            "reminder:" + id,
            icon("bell", 17) + "提醒 · " + (db.rem[id] || "关"),
            db.rem[id] && db.rem[id] !== "关" ? "primary" : "neutral",
          )),
  );
}
function benefitDetail(d, id) {
  let x = benefit(id),
    stale = id === "session",
    actions = "",
    info = "",
    unit = x.type;
  if (id === "pool") {
    unit = "共享剩余";
    info =
      `<div class="callout">两张卡共用一份余额，使用只扣一次。</div>` +
      kv("到期日", "2026/12/23 · 18:00") +
      heading("关联卡片") +
      x.owners
        .map((k) => menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), db.cards[k][3]))
        .join("") +
      heading("最近变动", button("ledger", "全部流水 " + icon("right", 13), "text")) +
      `<p>${db.ledger[0]}</p>`;
    actions = action("calibrate:pool", "校准余额") + (db.pool ? actButton("use", "记录使用") : "");
  } else if (id === "miles" || stale) {
    unit = stale ? "上次确认余额" : db.calibrated ? "手动校准" : "可用里程";
    info = stale
      ? '<div class="callout">登录已失效。请在 Mac 续签，不代表余额为零。</div>'
      : '<div class="callout">' +
        (db.calibrated ? "上次官方批次待复核。" : "本月到期的是其中 1,200 里。") +
        "</div>";
    info +=
      kv("会员等级", stale ? "普卡" : "银卡") +
      kv("定级里程", stale ? "未知" : "18,400 里") +
      kv("定级航段", stale ? "未知" : "12.5 航段") +
      kv("官方刷新", stale ? "12/10 08:15" : "12/18 08:40") +
      heading("官方到期批次") +
      (stale ? "尚未获取" : kv("12/31", "1,200 里") + kv("次年 03/31", "2,600 里"));
    actions =
      (!stale ? action("calibrate:miles", "校准里程") : "") +
      (!d.phone ? actButton("air", stale ? "续签账户" : "刷新里程") : action("health", "查看状态"));
  } else if (id === "claim" && db.claim < 2) {
    info =
      kv("当前状态", x.desc) +
      kv("领取期限", "12/19 18:00") +
      kv("所属活动", "冬日咖啡礼 · 12 月期") +
      action("direct:1:coffee", "查看跟踪");
    actions = db.claim
      ? actButton("grant", "确认已到账")
      : action("open:coffee", "打开领取页") + actButton("claim", "我已领取");
  } else if (x.code) {
    info =
      kv("有效期", x.when) +
      kv("凭证尾号", x.code.slice(-4)) +
      kv("使用规则", "指定门店使用，不能叠加其他抵扣券。") +
      (id === "claim"
        ? kv("来源", "冬日咖啡礼 · 12 月期")
        : kv(
            "同批到账",
            `共 2 张 · 剩余 ${["couponA", "couponB"].filter((k) => !db.used.includes(k)).length} 张`,
          ));
    if (x.status === 1)
      actions = actButton("credential:" + id, "查看券码") + action("used:" + id, "标记已用");
  } else
    info =
      kv("有效期", esc(x.when)) +
      kv("使用条件", esc(x.desc)) +
      kv("依据", x.id === "member" ? "12/10 手动确认" : "个人权益记录");
  if (id !== "pool")
    info +=
      heading("归属") +
      x.owners
        .map((k) =>
          db.cards[k]
            ? menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), db.cards[k][3])
            : "<p>手动添加 · 未关联卡片</p>",
        )
        .join("");
  if ((x.status === 1 && x.rank < 100) || x.status === 2)
    info += button(
      "mute:" + id,
      icon("bell", 15) + (db.mute.includes(id) ? "恢复此项提醒" : "静音此项提醒"),
      "text bottomlink",
    );
  return sectionBody(
    d,
    recHeader(x, tag(x.status === 6 ? "待续签" : states[x.status], x.status === 1 ? "positive" : "warm")) +
      `<h1>${esc(x.name)}</h1><div class="balance">${esc(x.value)} <small>${unit}</small></div>${info}`,
    actions,
  );
}
function drawDevice(d) {
  const root = rootFor(d),
    priorArticle = $(".article", root);
  const oldKey = root.dataset.key,
    oldTop = priorArticle?.scrollTop || 0;
  const oldSections = $$("details[open]", root).map((x) => x.dataset.section);
  const oldSidebar = $(".sidebar .scroll", root)?.scrollTop || 0;
  const oldChips = $(".chips", root)?.scrollLeft || 0;
  const key = () => [d.space, d.org, d.selected, d.part, d.mode].join("/");
  const listIds =
    d.space === 0
      ? discoverList(d, d.expanded)
      : d.space === 1
        ? d.mode
          ? calendarEvents()
              .filter(
                (e) =>
                  e[0] === d.day && hasOrg(offers[e[1]], d.org) && matches(matchText(offers[e[1]]), d.query),
              )
              .map((e) => e[1])
          : trackList(d)
        : walletList(d).map((x) => x.id);
  if (!listIds.includes(d.selected) && !d.detail) d.selected = listIds[0] || "";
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
      ? blank("准备就绪", "从手动新建开始，或导入一份示例材料。")
      : !d.selected
        ? blank("暂无选择", "选择一项查看详细信息。")
        : d.space === 0
          ? offerDetail(d, d.selected)
          : d.space === 1
            ? trackDetail(d, d.selected)
            : benefitDetail(d, d.selected);
  const contents = `<div class="content ${d.space === 1 && d.mode ? "calendarMode" : ""}">${narrow(d) ? (d.detail ? detail : list(d)) : list(d) + detail}</div>`;

  root.innerHTML = d.phone
    ? phonebar(d) + banner(d) + contents + (d.detail ? "" : dock(d)) + '<div class="homebar"></div>'
    : `${d.showSide && layout !== 3 ? sidebar(d) : ""}<div class="main">${macbar(d)}${banner(d)}${contents}</div>`;
  if ($(".listing", root)) $(".listing", root).scrollTop = d.scroll;
  if (d.part) {
    let p = $(`[data-part="${d.part}"]`, root),
      article = $(".article", root);
    if (p && article)
      article.scrollTop +=
        p.getBoundingClientRect().bottom > article.getBoundingClientRect().bottom
          ? p.offsetTop - article.offsetTop - 10
          : 0;
  }
  if ($(".sidebar .scroll", root)) $(".sidebar .scroll", root).scrollTop = oldSidebar;
  if ($(".chips", root)) $(".chips", root).scrollLeft = oldChips;
  if (oldKey === key() && priorArticle && $(".article", root)) {
    for (const detail of $$("details", root)) detail.open = oldSections.includes(detail.dataset.section);
    $(".article", root).scrollTop = oldTop;
  }
  root.dataset.key = key();
  if (d.sheet) showSheet(d);
}
