// Secondary navigation and transient surfaces. No external actions are performed.
function menu(a, leading, title, sub = "", end = "") {
  return button(
    a,
    `<span class="leading">${leading}</span><span class="grow"><b>${title}</b>${sub ? `<small>${sub}</small>` : ""}</span>${end || icon("right", 14)}`,
    "menurow",
  );
}
function menuItem(a, key, title, end = "", cls = "") {
  return button(
    a,
    `<span class="menuIcon">${icon(key, 15)}</span><span class="grow">${title}</span>${end ? `<span class="menuEnd">${end}</span>` : ""}`,
    cls ? `menuItem ${cls}` : "menuItem",
  );
}
const menuSep = '<hr class="menuSep">';
const line = (a, key, title, sub = "", end = "") => menu(a, icon(key), title, sub, end);
const selectMenu = (prefix, values, active) =>
  stack(
    values
      .map((v, j) =>
        line(
          `${prefix}:${j}`,
          active === j ? "check" : "minus",
          v,
          "",
          active === j ? tag("当前", "blue") : " ",
        ),
      )
      .join(""),
  );
const helpText = (text) => `<p class="helptext">${text}</p>`;
const input = (id, label, value = "", placeholder = "", type = "text") =>
  `<label class="input">${label}<input id="${id}" type="${type}" value="${esc(value)}" placeholder="${placeholder}" autocomplete="off"></label>`;
const primary = (a, t) => action(a, t, "primary");
const saveBar = (a, t = "保存") =>
  `<div class="savebar">${button("panelBack", "取消", "neutral")}${primary(a, t)}</div>`;
const navAdd = ["优惠", "跟踪", "权益", "卡片", "账户 / 会籍"];

function searchResults(d, q, global = true) {
  const result = (space, id, label, desc, k) =>
    menu("direct:" + space + ":" + id, logo(k), esc(label), esc(desc));
  const hits = global
    ? db.order.filter((id) => !hidden(id) && !offers[id]?.expired && !seriesIgnored(id) && matches(matchText(offers[id]), q))
    : discoverList({ ...d, query: q });
  const searchSpace = global ? { org: "", filter: [], status: 0, query: q } : { ...d, query: q };
  const track = trackList(searchSpace),
    items = global
      ? benefits().filter((x) => matches(benefitSearchText(x), q))
      : walletList(searchSpace);
  let html = "";
  if ((global || d.space === 0) && hits.length) {
    html +=
      heading(!global && d.scope ? "收藏" : "发现", `<small>${hits.length}</small>`) +
      stack(
        hits
          .map((id) => {
            const x = offers[id];
            return result(
              0,
              id,
              db.edits[id] || x.value,
              x.unrelated ? "尚未关联" : `${orgName(x)} · ${fitNames[fitOf(id)]}`,
              x.bank,
            );
          })
          .join(""),
      );
  }
  if ((global || d.space === 1) && track.length)
    html +=
      heading("跟踪", `<small>${track.length}</small>`) +
      stack(
        track
          .map((id) =>
            result(
              1,
              id,
              offers[id].name,
              db.stopped.includes(id) ? "已停止 · " + offers[id].period : offers[id].period,
              offers[id].bank,
            ),
          )
          .join(""),
      );
  if ((global || d.space === 2) && items.length)
    html +=
      heading("卡包 · 权益", `<small>${items.length}</small>`) +
      stack(items.map((x) => result(2, x.id, x.name, x.value, x.bank)).join(""));
  const cards = Object.keys(db.cards).filter(
    (k) =>
      (global || matchesOrgKey(db.cards[k][0], d.org)) &&
      matches([cardName(k), issuers[db.cards[k][0]], aliases[db.cards[k][0]], db.cards[k][0]].join(" "), q),
  );
  if ((global || d.space === 2) && cards.length)
    html +=
      heading("卡包 · 资料", `<small>${cards.length}</small>`) +
      stack(
        cards
          .map((k) => menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), issuers[db.cards[k][0]]))
          .join(""),
      );
  return html || blank("没有匹配结果", "试试其他关键词，或退出全局搜索。");
}

function pendingSheet() {
  const all = pending();
  if (!all.length) return blank("现在没有待办", "临近的权益和已跟踪场次会在这里出现。");
  return ["待确认", "临期权益", "报名与开抢", "进行中"]
    .map((title, j) => {
      const rows = all.filter((x) => x[0] === j);
      return rows.length
        ? heading(title, j === 1 || j === 2 ? "<small>未来 7 天</small>" : "") +
            stack(
              rows
                .map(([, bank, t, s, a, end]) =>
                  menu(a, logo(bank), t, s, `<span class="blueText">${end}</span>`),
                )
                .join(""),
            )
        : "";
    })
    .join("");
}

function healthPane(inSettings = false) {
  const status = (title, t, failed = false) => kv(title, tag(t, failed ? "warm" : "positive"));
  const flagCount = Object.keys(db.consumedFlags).length;
  return (
    "<h3>Mac 运行中心</h3>" +
    status("短信权限", scenario === "permission" ? "未授权" : "已授权", scenario === "permission") +
    status(
      "本机识别",
      scenario === "model" ? "离线" : db.paused ? "暂停" : "就绪",
      scenario === "model" || db.paused,
    ) +
    kv(
      "实时采集",
      scenario === "empty" ? "待配置" : scenario === "permission" ? "等待授权" : "10:03 已读取",
    ) +
    kv(
      "历史扫描",
      scenario === "empty" ? "尚未开始" : scenario === "scan" ? "短信 126 / 480 · 海报 8 / 32" : "已完成",
    ) +
    kv("资料库", "仅本机 SQLite") +
    stack(
      line(
        inSettings ? "settingsTab:consumed" : "consumed",
        "flag",
        "已消费信息 · 错例标记",
        `短信 / 微信分栏查看 · 已标错例 ${flagCount} 条`,
      ) +
        line("pause", "clock", db.paused ? "继续识别" : "暂停识别", "短信采集不受影响") +
        line(inSettings ? "settingsTab:sources" : "sources", "gear", "检查数据源与本机模型") +
        line("retry", "reset", "重试失败项目") +
        line("reprocess", "calendar", "按日期重新分析"),
    )
  );
}

function sourcesPane() {
  return (
    "<h3>数据源与本机模型</h3>" +
    stack(
      menu("setup", icon("note"), "短信与 iMessage", "授权后读取本地来信", tag(scenario === "permission" ? "未授权" : "已授权", scenario === "permission" ? "warm" : "positive")) +
        menu("setup", icon("globe"), "wx-db（微信）", "拉取已选群聊与公众号", tag("已接入", "blue")) +
        menu("reprocess", icon("layers"), "oMLX · d3-flash-oQ4e + Qwen3.5-4B-8bit", "本机常驻识别", tag(scenario === "model" ? "离线" : "就绪", scenario === "model" ? "warm" : "positive")),
    ) +
    stack(line("setup", "layers", "首次使用引导", "初始化数据源与扫描流程"))
  );
}

function notificationPane() {
  return (
    "<h3>提醒与免打扰</h3>" +
    stack(line("quiet", "moon", "免打扰", db.quiet ? "23:00–08:00 · 已开启" : "已关闭")) +
    kv("通知方式", "Mac 本地通知") +
    kv("卡包与航司到期", "提前 7 天、1 天") +
    kv("跟踪截止", "提前 1 天、1 小时") +
    kv("定时开抢", "提前 10 分钟") +
    kv("未发复查", "逾期次日及第 8 天")
  );
}

function managePane() {
  return (
    "<h3>卡包与本地导出</h3>" +
    stack(
      line(
        "complete",
        "check",
        "初始持卡录入",
        db.complete ? "已完成 · 点按改为未完成" : "未完成 · 缺少卡片仅表示未知",
      ) +
        line("add", "plus", "新增卡片、账户或权益") +
        line("aiRecognize", "spark", "AI 识别银行截图", "核对后再录入") +
        line("exportData", "download", "导出数据（JSON / Markdown）", "导出为 JSON 或 Markdown"),
    )
  );
}

function hiddenPane() {
  const hiddenHtml = db.hidden.length
    ? stack(
        db.hidden
          .map((k) =>
            menu("restoreHidden:" + k, logo(offers[k].bank), esc(offers[k].name), "", tag("恢复", "blue")),
          )
          .join(""),
      )
    : helpText("暂无单条隐藏的活动。");
  const seriesHtml = db.ignoredSeries.length
    ? stack(
        db.ignoredSeries
          .map((name, i) =>
            menu("restoreSeries:" + i, icon("minus"), esc(name), "已永久忽略该系列后续活动", tag("恢复", "blue")),
          )
          .join(""),
      )
    : helpText("暂无永久忽略的系列。可在活动菜单选择「永久忽略此系列」。");
  const trashCount = db.trash.length + db.trashBenefits.length;
  return (
    heading("不感兴趣（单条隐藏）", `<small>${db.hidden.length} 条</small>`) +
    hiddenHtml +
    heading("已忽略系列", `<small>${db.ignoredSeries.length} 个</small>`) +
    seriesHtml +
    heading("回收站 · 30 天") +
    stack(
      line(
        "trash",
        "trash",
        "打开回收站",
        trashCount ? `活动 ${db.trash.length} 条 · 权益 ${db.trashBenefits.length} 条` : "当前为空",
      ),
    )
  );
}

function consumedFlagCounts() {
  const flags = Object.keys(db.consumedFlags);
  let sms = 0,
    wechat = 0;
  for (const id of flags) {
    const msg = consumedMessages.find((m) => m.id === id);
    if (msg?.channel === "sms") sms++;
    else if (msg?.channel === "wechat") wechat++;
  }
  return { total: sms + wechat, sms, wechat };
}

function consumedView(d) {
  const chan = d.consumedChannel === "wechat" ? "wechat" : "sms";
  const filter = d.consumedFilter || "all";
  const smsAll = consumedMessages.filter((m) => m.channel === "sms");
  const wxAll = consumedMessages.filter((m) => m.channel === "wechat");
  const currentAll = chan === "sms" ? smsAll : wxAll;
  const counts = consumedFlagCounts();
  const chanFlagCount = chan === "sms" ? counts.sms : counts.wechat;
  const visible = currentAll.filter((m) => {
    if (filter === "flagged") return Boolean(db.consumedFlags[m.id]);
    if (filter === "all") return true;
    return m.outcome === filter;
  });

  const summaryBar = `<div class="consumedSummaryBar"><div><b>已标记错例 ${counts.total} 条</b><small>短信 ${counts.sms} · 微信 ${counts.wechat}</small></div>${action("exportErrors", icon("download", 14) + "导出错例 JSONL", counts.total ? "primary" : "neutral")}</div>`;
  const channelTabs = segment(
    "consumedChannel",
    [`短信 · ${smsAll.length}`, `微信 · ${wxAll.length}`],
    chan === "wechat" ? 1 : 0,
  );
  const channelNote = `<p class="consumedChannelHint">${chan === "sms" ? "来源：macOS 信息（SMS / iMessage）· 本地读取" : "来源：wx-db API（已选微信群 / 聊天）"}</p>`;
  const filters = [
    ["all", "全部"],
    ["ingested", "已入库"],
    ["filtered", "已过滤忽略"],
    ["failed", "识别失败"],
    ["flagged", `已标记错例 (${chanFlagCount})`],
  ];
  const chips = `<div class="chips consumedChips">${filters.map(([k, label]) => button("consumedFilter:" + k, label, filter === k ? "active" : "")).join("")}</div>`;

  const cards = visible.length
    ? visible
        .map((m) => {
          const flag = db.consumedFlags[m.id];
          const editing = d.consumedEdit === m.id;
          const editForm = editing
            ? `<div class="flagForm"><label class="input">错误类型<select id="flagCategory">${errorCategories
                .map((cat) => `<option value="${esc(cat)}"${flag?.category === cat ? " selected" : ""}>${esc(cat)}</option>`)
                .join("")}</select></label><label class="input">备注 / 预期结果（用于后续优化 Prompt）<textarea id="flagNote" rows="2" placeholder="说明应如何提取、过滤或归属…">${esc(flag?.note || "")}</textarea></label><div class="inlineactions">${primary("flagSave:" + m.id, "保存错例")}${flag ? button("flagRemove:" + m.id, "取消标记", "text dangerText") : ""}${button("flagCancel", "收起", "neutral")}</div></div>`
            : "";
          return `<article class="consumedCard${flag ? " flagged" : ""}" data-msg="${m.id}"><div class="between consumedMeta"><div class="consumedWho"><b>${esc(m.sender)}</b>${tag(m.outcomeLabel, m.tone)}${flag ? tag("错例 · " + flag.category, "danger") : ""}</div><small>${m.at}</small></div><p class="consumedNote">${esc(m.summary)}</p>${flag?.note ? `<p class="consumedFlagNote">错例备注：${esc(flag.note)}</p>` : ""}<details class="consumedRaw"><summary>查看原始消息 ${icon("right", 13)}</summary><blockquote>${esc(m.text)}</blockquote></details><div class="between consumedActions">${m.link ? button(m.link, "打开关联记录 " + icon("right", 12), "text") : "<span></span>"}${button("flagEdit:" + m.id, icon("flag", 14) + (flag ? "已标错例 · 编辑" : "标记消费错误"), flag ? "secondary" : "neutral")}</div>${editForm}</article>`;
        })
        .join("")
    : blank("当前筛选下没有消息", "切换渠道标签或筛选条件查看其他已消费信息。");

  return summaryBar + channelTabs + channelNote + chips + `<div class="consumedList">${cards}</div>`;
}

function errorJsonlPayload() {
  return Object.entries(db.consumedFlags)
    .map(([id, flag]) => {
      const msg = consumedMessages.find((m) => m.id === id);
      if (!msg) return "";
      return JSON.stringify({
        id: msg.id,
        channel: msg.channel,
        sender: msg.sender,
        at: msg.at,
        verdict: msg.outcomeLabel,
        text: msg.text,
        error_category: flag.category,
        note: flag.note || "",
      });
    })
    .filter(Boolean)
    .join("\n");
}

function localExportPayload(format) {
  const activeOffers = db.order
    .filter((id) => !hidden(id) && !offers[id]?.expired && !seriesIgnored(id))
    .map((id) => offers[id]);
  const activeTracked = trackList({ org: "", filter: [], query: "" }).map((id) => offers[id]);
  const activeBenefits = benefits();
  if (format === 1) {
    return JSON.stringify(
      {
        exported_at: "2026-12-18T10:05:00+08:00",
        scope: "local_readable_export_not_backup",
        counts: {
          offers: activeOffers.length,
          tracking: activeTracked.length,
          entitlements: activeBenefits.length,
          cards: Object.keys(db.cards).length,
        },
        offers: activeOffers.slice(0, 3).map((x) => ({
          id: x.id,
          issuer: issuers[x.bank],
          category: x.type,
          value: db.edits[x.id] || x.value,
          fit: fitNames[fitOf(x.id)],
          when: x.when,
        })),
        entitlements: activeBenefits.slice(0, 3).map((b) => ({
          id: b.id,
          name: b.name,
          value: b.value,
          status: states[b.status],
        })),
      },
      null,
      2,
    );
  }
  return [
    "# Rewards Filter 本地导出摘要（2026-12-18）",
    "",
    `> 共 ${activeOffers.length} 条活动 · ${activeTracked.length} 条跟踪 · ${activeBenefits.length} 项权益 · ${Object.keys(db.cards).length} 张卡片/账户`,
    "",
    "## 精选优惠",
    ...activeOffers.slice(0, 4).map((x) => `- **${issuers[x.bank]} · ${x.name}**：${db.edits[x.id] || x.value}（${fitNames[fitOf(x.id)]} · ${x.when}）`),
    "",
    "## 当前权益",
    ...activeBenefits.slice(0, 4).map((b) => `- **${b.name}**：${b.value}（${states[b.status]} · ${b.when}）`),
  ].join("\n");
}

function settingsSplitView(d) {
  const tab = d.settingsTab || "health";
  const flagCount = Object.keys(db.consumedFlags).length;
  const tabs = [
    ["health", "list", "运行与状态", ""],
    ["consumed", "flag", "已消费信息", flagCount ? String(flagCount) : ""],
    ["sources", "globe", "数据源与模型", ""],
    ["notification", "bell", "提醒与免打扰", ""],
    ["manage", "cards", "卡包与导出", ""],
    ["hidden", "trash", "隐藏与回收站", ""],
  ];
  const pane =
    tab === "consumed"
      ? consumedView(d)
      : tab === "sources"
        ? sourcesPane()
        : tab === "notification"
          ? notificationPane()
          : tab === "manage"
            ? managePane()
            : tab === "hidden"
              ? hiddenPane()
              : healthPane(true);
  return `<div class="settingsLayout"><nav class="settingsNav" aria-label="设置分类">${tabs
    .map(
      ([k, ic, label, badge]) =>
        `<button data-action="settingsTab:${k}" class="settingsTab${tab === k ? " active" : ""}" aria-current="${tab === k ? "page" : "false"}">${icon(ic, 16)}<span class="grow">${label}</span>${badge ? `<span class="tabBadge">${badge}</span>` : ""}</button>`,
    )
    .join("")}</nav><div class="settingsPane scroll">${pane}</div></div>`;
}

function trashSheet(d) {
  const offerItems = db.trash.filter((k) => offers[k]);
  const benefitItems = db.trashBenefits
    .map((k) => allBenefits().find((b) => b.id === k))
    .filter(Boolean);
  if (!offerItems.length && !benefitItems.length) {
    return blank("回收站为空", "已删除的活动与独立权益会在这里保留 30 天。");
  }
  const picked = d.trashPicked || [];
  const row = (kind, id, bank, name, sub) => {
    const key = `${kind}:${id}`;
    const on = picked.includes(key);
    return `<div class="trashRow">${button(
      `trashToggle:${kind}:${id}`,
      on ? icon("tick", 14) : "",
      `trashCheck${on ? " on" : ""}`,
      on ? "取消选择" : "选择此项",
    )}${logo(bank)}<div class="grow"><b>${esc(name)}</b><small>${esc(sub)} · 30 天内可恢复</small></div><div class="trashBtns">${button(`restoreTrash:${kind}:${id}`, "恢复", "text")}${button(`purgeConfirm:${kind}:${id}`, "彻底删除", "text dangerText")}</div></div>`;
  };
  let html = "";
  if (offerItems.length) {
    html +=
      heading("活动", `<small>${offerItems.length} 条</small>`) +
      stack(offerItems.map((k) => row("offer", k, offers[k].bank, offers[k].name, orgName(offers[k]))).join(""));
  }
  if (benefitItems.length) {
    html +=
      heading("权益", `<small>${benefitItems.length} 项</small>`) +
      stack(benefitItems.map((b) => row("benefit", b.id, b.bank, b.name, `${b.type} · ${b.value}`)).join(""));
  }
  const batchBar = `<div class="between trashBar"><button data-action="restoreBatch" class="primary"${picked.length ? "" : " disabled"}>批量恢复所选${picked.length ? ` (${picked.length})` : ""}</button>${button("emptyTrashConfirm", "清空回收站", "text dangerText")}</div>`;
  return html + batchBar;
}

function aiRecognizeSheet(d) {
  const ai = d.aiDraft || (d.aiDraft = emptyAiDraft());
  const hasInput = Boolean(ai.text.trim() || ai.image);
  const res = ai.result;

  const imgPreview = ai.image
    ? `<div class="aiImgPreview"><img src="${ai.image}" alt="待识别图片"><div class="grow"><b>${esc(ai.imageName || "已粘贴图片")}</b><small>将由本机视觉模型提取字段</small></div>${button("aiRemoveImg", icon("close", 13) + " 移除图片", "text")}</div>`
    : "";

  const inputSection =
    `<div class="aiDropArea">` +
    `<textarea id="aiText" rows="3" placeholder="粘贴或输入活动文案、短信、链接，或按 ⌘V 粘贴截图 / 拖入图片…">${esc(ai.text)}</textarea>` +
    imgPreview +
    `<input id="aiFile" type="file" accept="image/*" hidden>` +
    `<div class="aiToolbar">` +
    `<div class="aiSamples"><small>快捷样本</small>` +
    button("aiSample:text", "活动文案", "aiChip" + (ai.sampleKind === "text" ? " on" : "")) +
    button("aiSample:poster", "活动海报", "aiChip" + (ai.sampleKind === "poster" ? " on" : "")) +
    button("aiSample:card", "银行卡截图", "aiChip" + (ai.sampleKind === "card" ? " on" : "")) +
    `</div>` +
    `<div class="aiInputBtns">` +
    button("aiPickFile", icon("camera", 14) + " 选择图片", "neutral") +
    (hasInput || res ? button("aiClear", "清空", "text") : "") +
    `<button data-action="runAI" class="primary"${hasInput ? "" : " disabled"}>${icon("spark", 15)} 开始 AI 识别</button>` +
    `</div></div></div>`;

  if (!res) {
    return inputSection;
  }

  const pipelineBar = `<div class="aiPipeline">${res.steps
    .map((st) => `<span class="aiStep">${icon("check", 13)}<span>${esc(st)}</span></span>`)
    .join('<span class="aiArrow" aria-hidden="true">›</span>')}</div>`;

  const issuerOptions = [
    ...Object.entries(issuers).filter(([k]) => k !== "other" && k !== "manual"),
    ["manual", "个人记录 / 其他机构"],
  ]
    .map(([k, v]) => `<option value="${k}"${res.bank === k ? " selected" : ""}>${esc(v)}</option>`)
    .join("");

  let reviewHtml = "";
  let commitAction = "commitAI";
  let commitLabel = res.kind === "card" ? "确认录入卡片" : "确认入库";

  if (res.kind === "card") {
    const dupTag = res.existingCard
      ? tag("已有记录 · 不重复新增", "blue")
      : tag("新增卡片", "positive");
    if (res.existingCard) {
      commitAction = "card:" + res.existingCard;
      commitLabel = "查看已有卡片";
    }
    reviewHtml =
      `<div class="aiResult"><div class="between aiResultHead"><span>${tag("银行卡资料", "blue")} ${dupTag}</span><small>${esc(res.note)}</small></div>` +
      `<div class="aiGrid2">` +
      `<label class="input">机构<select id="aiOutIssuer">${issuerOptions}</select></label>` +
      input("aiOutCardType", "卡组织 / 主副卡", res.cardType, "如：银联 · 主卡") +
      `</div>` +
      `<div class="aiGrid2">` +
      input("aiOutCardName", "卡种名称", res.cardName, "如：自由人生白金卡") +
      input("aiOutTail", "尾号（4 位数字，选填）", res.tail, "如：7419") +
      `</div></div>`;
  } else {
    let dupTag = tag("新增活动", "positive");
    if (res.dedup === "trash") {
      dupTag = tag("已在回收站中 · 需先恢复原记录", "warm");
      commitAction = "trash";
      commitLabel = "前往回收站";
    } else if (res.dedup === "hidden") {
      dupTag = tag("已在不感兴趣中隐藏 · 可先恢复", "warm");
      commitAction = "hidden";
      commitLabel = "查看已隐藏活动";
    } else if (res.dedup === "merge") {
      dupTag = tag("命中已有活动 · 合并来源", "blue");
      commitLabel = "确认合并来源";
    }
    const typeOptions = offerCategories
      .map((c) => `<option value="${c}"${res.type === c ? " selected" : ""}>${c}</option>`)
      .join("");
    reviewHtml =
      `<div class="aiResult"><div class="between aiResultHead"><span>${tag("优惠活动", "blue")} ${dupTag}</span><small>${esc(res.note)}</small></div>` +
      input("aiOutTitle", "名称", res.title, "活动名称") +
      input("aiOutValue", "收益与门槛", res.value, "如：餐饮满 ¥150 减 ¥30") +
      `<div class="aiGrid2">` +
      `<label class="input">机构<select id="aiOutIssuer">${issuerOptions}</select></label>` +
      `<label class="input">类别<select id="aiOutType">${typeOptions}</select></label>` +
      `</div>` +
      input("aiOutCond", "截止 / 条件", res.cond, "如：12/28 截止 · 经典白金卡") +
      `</div>`;
  }

  return inputSection + pipelineBar + reviewHtml + saveBar(commitAction, commitLabel);
}

function sheetData(d) {
  const id = d.target,
    x = offers[id],
    ent = benefit(id),
    card = db.cards[id];
  const form = (caption, html, save, label) => [caption, html + saveBar(save, label)];
  switch (d.sheet) {
    case "unavailable":
      return [
        "无法打开原记录",
        helpText("原记录已删除或已移出当前列表。") +
          (db.trash.includes(id) || db.trashBenefits.includes(id)
            ? action("trash", "查看回收站")
            : action("close", "返回")),
      ];
    case "original":
      return [
        "原活动 · 已隐藏",
        `<h3>${esc(x.name)}</h3><p>${esc(db.edits[id] || x.value)}</p><p>${x.rule}</p><blockquote>${x.quote}</blockquote>` +
          action("hidden", "管理已隐藏活动"),
      ];
    case "pending":
      return ["待办汇总", pendingSheet()];
    case "bind":
      return [
        "核对报名回执",
        "<h3>招商银行 · 今天 09:42</h3>" +
          helpText(
            "“您已成功报名 12 月冬日加赠活动。” 回执未注明挑战类别。请选择实际报名的项目，不确定时可以先关闭。",
          ) +
          stack(
            receiptCandidates
              .map((k) => line("bound:" + k, "track", offers[k].name, offers[k].period))
              .join(""),
          ) +
          button("ignoreReceipt", "忽略这条回执", "text"),
      ];
    case "bindDebit":
      return [
        "核对核销扣减归属",
        "<h3>招商银行 · 今天 09:56</h3>" +
          helpText("“您刚核销出行贵宾权益 0.5 次。” 该行名下有 2 个共享权益池，请确认实际扣减哪一项：") +
          stack(
            line("debitPool:pool", "layers", "机场贵宾厅服务", `当前剩余 ${number(db.pool)} 点 · 扣减 0.5 点`) +
              line("debitPool:other", "ticket", "其他接送机 / 礼宾服务池", "标记已核对，不扣减贵宾厅点数"),
          ) +
          button("ignoreDebit", "忽略这条扣减回执", "text"),
      ];
    case "filters":
      return [
        "筛选发现",
        heading("资格") +
          selectMenu("fitFilter", ["默认 · 适用与待定", "适用", "待定", "查看不适用", "所有资格"], d.fit) +
          Object.entries(dimensions)
            .map(
              ([k, [title, vals]]) =>
                heading(title) +
                `<div class="filterset">${vals.map((v, j) => button("facet:" + k + ":" + j, issuers[v] || v, d.facets[k]?.includes(v) ? "active" : "")).join("")}</div>`,
            )
            .join("") +
          heading("收藏范围") +
          stack(
            line(
              "toggleFavFilter",
              d.scope ? "check" : "star",
              "仅看收藏",
              d.scope ? "已开启 · 隐藏已过期，保留已收藏不适用项" : "当前显示全部发现活动",
              tag(d.scope ? "已开启" : "关", d.scope ? "blue" : "muted"),
            ),
          ) +
          `<div class="savebar">${button("resetFacets", "重置条件", "neutral")}${primary("close", "查看 " + discoverList(d, d.expanded).length + " 项")}</div>`,
      ];
    case "institutions":
    case "sidebar":
      return [
        d.sheet === "sidebar" ? "导航" : "机构直达",
        (d.sheet === "sidebar"
          ? stack(spaces.map((n, i) => line("space:" + i, spaceIcons[i], n)).join(""))
          : "") +
          groups
            .map(
              ([title, ...keys]) =>
                heading(title) +
                stack(keys.map((k) => menu("institution:" + k, logo(k), issuers[k])).join("")),
            )
            .join("") +
          (d.sheet === "sidebar"
            ? heading("工作区与运行") +
              stack(
                line("settings", "gear", "设置", "运行、数据源、提醒与导出") +
                  line("consumed", "flag", "已消费信息", `短信 / 微信分栏 · ${Object.keys(db.consumedFlags).length} 条错例`) +
                  line("health", "list", "运行状态", db.paused ? "识别已暂停" : "短信 · 本地识别正常"),
              )
            : ""),
      ];
    case "more": {
      const flagCount = Object.keys(db.consumedFlags).length;
      const sideHidden = !d.showSide || layout === 1;
      return [
        "更多",
        menuItem(
          "consumed",
          "flag",
          "已消费信息",
          flagCount ? `<span class="menuPill danger">${flagCount} 错例</span>` : "",
        ) +
          menuItem("hidden", "eye", "不感兴趣与忽略系列") +
          menuItem("trash", "trash", "回收站") +
          menuSep +
          menuItem("reprocess", "reset", "重新分析") +
          menuItem("exportData", "download", "导出 JSON / Markdown") +
          menuSep +
          menuItem("menubar", "layers", "菜单栏伴随窗口") +
          (sideHidden ? menuItem("settings", "gear", "设置", "<kbd>⌘,</kbd>") : ""),
      ];
    }
    case "menubar":
      return [
        "Rewards Filter",
        `<div class="between menubarStatus"><small>关闭主窗口后仍在后台运行</small>${button("pause", db.paused ? "继续" : "暂停", "text")}</div>` +
          menuSep +
          menuItem("pending", "todo", "待办汇总", badgeCount() ? `<span class="menuPill">${badgeCount()}</span>` : "") +
          menuItem("aiRecognize", "spark", "AI 识别", "<kbd>⌘I</kbd>") +
          menuItem("consumed", "flag", "已消费信息") +
          menuItem("health", "check", "运行状态") +
          menuSep +
          menuItem("close", "mac", "回到工作区"),
      ];
    case "offerMenu":
      return [
        x.name,
        menuItem("note:" + id, "edit", "我的笔记") +
          menuItem("edit:" + id, "lock", "修改收益与锁定") +
          menuItem("fit:" + id, "cards", "资格判定") +
          menuSep +
          menuItem("summary:" + id, "layers", "按需总结") +
          menuItem("merge:" + id, "link", "合并或按来源拆分") +
          menuItem("reprocess:" + id, "reset", "重新分析") +
          menuSep +
          menuItem("hide:" + id, "eye", "不感兴趣") +
          menuItem("ignoreSeries:" + id, "minus", "永久忽略此系列", "", "danger") +
          menuItem("delete:" + id, "trash", "移入回收站", "", "danger"),
      ];
    case "ignoreSeries":
      return form(
        "永久忽略此系列？",
        `<h3>${esc(x.series || x.name)}</h3>` +
          helpText("此后不再在发现页展示该系列活动，可在设置中恢复。"),
        "ignoreSeriesYes",
        "永久忽略系列",
      );
    case "walletItemMenu": {
      if (!ent) return ["权益操作", helpText("该权益已不在当前卡包中。")];
      const topItems =
        (ent.status === 1 && ent.code
          ? menuItem("credential:" + id, "ticket", "查看券码") + menuItem("markUsed:" + id, "check", "标记已用")
          : "") +
        ([1, 2].includes(ent.status) && ent.rank < 100
          ? menuItem("mute:" + id, "bell", db.mute.includes(id) ? "恢复此项提醒" : "静音此项提醒")
          : "");
      const bottomItem = ent.airKey
        ? menuItem("memberPeek:" + ent.airKey, "person", "打开会员账户速览")
        : menuItem("deleteBenefit:" + id, "trash", "移入回收站", "", "danger");
      return [ent.name, topItems + (topItems ? menuSep : "") + bottomItem];
    }
    case "deleteBenefit":
      if (!ent) return ["移入回收站", helpText("该权益已删除。")];
      return form(
        "将权益移入回收站？",
        `<h3>${esc(ent.name)} · ${esc(ent.value)}</h3>` +
          helpText("保留 30 天，可在回收站恢复。"),
        "deleteBenefitYes",
        "移入回收站",
      );
    case "summary":
      return [
        "按需总结",
        `<h3>${esc(x.name)}</h3><p>${x.rule}${x.limit}</p>` +
          helpText("AI 辅助摘要，以原文为准。") +
          button("evidence:" + id, "核对原文", "text"),
      ];
    case "merge":
      return [
        "来源管理",
        stack(
          line("diff", "link", "合并到另一活动", "先检查日期、规则和个人字段冲突") +
            line("diff", "layers", "按来源拆分", "将选定来源拆分为独立活动"),
        ),
      ];
    case "poster":
      if (scenario === "scan") return ["活动海报", helpText("海报正在加载…")];
      return [
        "海报 · 报名入口",
        `<div class="posterFrame"><div class="posterImage"><img src="${poster}" alt="加油礼活动海报，报名二维码在下方"><span></span></div></div>` +
          action("zoom", "放大 / 还原") +
          helpText("标注区域为报名入口。"),
      ];
    case "evidence":
      return [
        "原文与依据",
        `<h3>${x.source}</h3><small>${orgName(x)} · ${x.change ? "12/16" : x.date}</small><blockquote>${x.quote}</blockquote>${id !== "fuel" ? "" : scenario === "scan" ? helpText("海报正在加载…") : button("poster:fuel", "查看原图与报名码", "text")}${x.community ? heading("社区反馈 · 非官方") + `<p>${x.community}</p>` : ""}`,
      ];
    case "entryQr": {
      const info = entryInfo(id);
      if (info.kind === "posterSun") {
        return [
          "扫码报名",
          `<div class="qrPopBody"><div class="qrPopWhite">${sunCodeSvg}</div><div class="qrPopActions">${button("poster:" + id, "查看完整海报", "secondary")}</div></div>`,
        ];
      }
      return [
        x.entry || "扫码打开",
        `<div class="qrPopBody"><div class="qrPopWhite"><img class="qrHoverImg" alt="${esc(x.entry)}二维码" src="${qr}"></div><div class="entryLinkBox"><code>${esc(info.value)}</code></div><div class="qrPopActions">${button("copyEntry:" + id, "复制链接", "primary")}${button("openBrowser:" + id, "浏览器打开", "secondary")}</div></div>`,
      ];
    }
    case "open": {
      const info = entryInfo(id);
      return [
        x.entry || "打开官方入口",
        `<div class="coupon"><h3>${esc(x.name)}</h3>${info.kind === "url" ? `<img class="qr" alt="${esc(x.entry)}二维码" src="${qr}">` : info.kind === "posterSun" ? `<div class="qrPopWhite" style="margin:14px auto 8px">${sunCodeSvg}</div>` : ""}<div class="entryLinkBox"><code>${esc(info.value)}</code></div></div>` +
          `<div class="savebar">${button("close", "关闭", "neutral")}${info.kind === "posterSun" ? primary("poster:" + id, "查看完整海报") : primary("copyEntry:" + id, info.kind === "wxaLink" ? "复制小程序码" : "复制链接")}</div>`,
      ];
    }
    case "fit":
      return [
        "我的资格",
        `<p>${db.fit[id] === undefined ? "" : "原自动判断："}${x.why}</p>` +
          selectMenu(
            "override",
            ["自动判断 · " + fitNames[x.fit], "手动标为适用", "手动标为不适用"],
            db.fit[id] === undefined ? 0 : db.fit[id] === 0 ? 1 : 2,
          ),
      ];
    case "note":
      return form(
        "我的笔记",
        `<textarea id="memo" aria-label="个人笔记" placeholder="补充自己的记录…">${esc(db.notes[id])}</textarea>`,
        "saveNote",
      );
    case "edit":
      return form(
        "修改收益",
        input("field", "收益与门槛", db.edits[id] || x.value) +
          (db.locked[id] ? button("unlock", "解除锁定", "text") : "") +
          helpText("修改后将锁定该字段。"),
        "saveEdit",
        "保存并锁定",
      );
    case "trash":
      return ["回收站 · 30 天", trashSheet(d)];
    case "purgeConfirm": {
      const [kind, itemId] = id.split("|");
      const name =
        kind === "offer"
          ? offers[itemId]?.name || itemId
          : allBenefits().find((b) => b.id === itemId)?.name || itemId;
      return form(
        "彻底删除此项？",
        `<h3>${esc(name)}</h3>` + helpText("提前彻底删除后无法从回收站恢复。"),
        "purgeYes",
        "确认彻底删除",
      );
    }
    case "emptyTrashConfirm":
      return form(
        "清空回收站？",
        helpText(
          `将永久清除回收站中的 ${db.trash.length} 条活动与 ${db.trashBenefits.length} 项权益，此操作不可撤销。`,
        ),
        "emptyTrashYes",
        "确认清空",
      );
    case "hidden":
      return ["不感兴趣与忽略系列", hiddenPane()];
    case "delete":
      return form(
        "移入回收站？",
        helpText(esc(x.name) + " · 保留 30 天，可在回收站恢复。"),
        "deleteYes",
        "移入回收站",
      );
    case "trackMenu":
      return [
        x.name,
        db.stopped.includes(id)
          ? menuItem("track:" + id, "track", "重新加入跟踪")
          : (id === "coffee"
              ? menuItem("direct:2:claim", "bell", "在卡包管理提醒")
              : menuItem("reminder:" + id, "bell", "设置提醒")) +
              menuSep +
              menuItem("stop:" + id, "close", "停止跟踪", "", "danger"),
      ];
    case "stop":
      return form(
        "停止跟踪？",
        helpText("停止后续场次安排，保留已有记录。"),
        "stopYes",
        "停止跟踪",
      );
    case "reminder":
      return ["活动提醒", reminderSheet(d, id)];
    case "confirm":
      return form(
        "已在官方渠道报名成功？",
        `<h3>${esc(x.name)} · ${x.period}</h3>` +
          helpText(id === "market" ? "仅确认 12/18 场，下周需单独报名。" : "确认记录本期报名状态。"),
        "joined",
        "确认已报名",
      );
    case "progress":
      return form(
        "12 月期 · 记录进度",
        "<h3>月度出行达标礼</h3>" +
          helpText("目标 5 笔，每笔满 ¥500。") +
          `<div class="stepper">${tool("minus", "less", "减少")}<b id="qty">${d.qty} 笔</b>${tool("plus", "moreQty", "增加")}</div><label class="input">截至日期<select id="cut"><option value="18">12 月 18 日</option><option value="17">12 月 17 日</option></select></label>`,
        "saveProgress",
        "记录进度",
      );
    case "paid":
      return form(
        "11 月期 · 确认到账？",
        helpText("确认 11 月 2 次接送机资格已到账。"),
        "paidYes",
        "确认到账",
      );
    case "transferClaim":
      return form(
        "已领取接送机资格？",
        helpText("记录已领取接送机资格。"),
        "transferClaimYes",
        "确认领取",
      );
    case "transferGrant":
      return form(
        "接送机服务已到账？",
        helpText("确认 2 次共享接送机服务已到账。"),
        "transferGrantYes",
        "确认到账",
      );
    case "claim":
      return form(
        "已领取冬日咖啡礼？",
        helpText("记录已领取冬日咖啡礼。"),
        "claimYes",
        "我已领取",
      );
    case "grant":
      return form(
        "确认咖啡券已到账？",
        helpText("确认 ¥25 咖啡券（尾号 6201，有效至 2027/01/15）已到账。"),
        "grantYes",
        "确认到账",
      );
    case "markUsed":
      return form(
        "确认标记已用？",
        `<h3>${esc(ent.name)} · ${esc(ent.value)}</h3>` +
          helpText("尾号 " + esc(ent.code.slice(-4))),
        "used:" + id,
        "确认已用",
      );
    case "credential":
      return [
        "查看券码",
        `<div class="coupon"><h3>${esc(ent.name)} · ${esc(ent.value)}</h3>${id === "couponA" ? `<img class="qr" alt="核销券码" src="${qr}">` : ""}<div class="codeText">${esc(ent.code)}</div><p>可供手机扫码核销</p></div>` +
          primary("copyCode", icon("copy", 16) + " 复制券码") +
          `<div class="credentialSub">${action("markUsed:" + id, "标记这张已用", "secondary")}</div>`,
      ];
    case "use":
      return form(
        "记录使用",
        `<h3>贵宾厅 · 两卡共享 ${number(db.pool)} 点</h3>${input("useQty", "已使用点数", "0.5", "输入实际消耗", "number")}<div class="inlineactions">${action("preset:0.5", "0.5 点")}${action("preset:1", "1 点")}</div><div id="remainder"></div>`,
        "deduct",
        "确认扣减",
      );
    case "calibrate": {
      const isAir = id.startsWith("air:");
      const airKey = isAir ? id.slice(4) : id === "miles" ? "cx" : "";
      const currentVal =
        id === "pool"
          ? db.pool
          : id === "miles"
            ? db.miles
            : (db.airBalances?.[airKey] ?? "");
      const label = id === "pool" ? "实际剩余点数" : "实际剩余可兑换里程";
      const sub = airKey && airAllAccounts()[airKey] ? `<h3>${esc(airAllAccounts()[airKey].name)}</h3>` : "";
      return form(
        "手动校准",
        sub + input("balance", label, currentVal, "请输入当前余额", "number"),
        "calibrated",
        "保存余额",
      );
    }
    case "air":
      return [
        "航司账户",
        helpText("刷新当前账户的官方余额与有效期。"),
      ];
    case "ledger":
      return [
        "共享额度流水",
        `<h3>剩余 ${number(db.pool)} 点</h3>` +
          db.ledger.map((x) => `<p class="logline">${x}</p>`).join(""),
      ];
    case "card":
      if (!card) return ["资料不可用", helpText("这项资料尚未录入。") + action("add", "手动新建")];
      return form(
        "资料 · " + issuers[card[0]],
        `<h3>${esc(card[1])}</h3>${kv("类型", card[3])}${input("tail", card[3].includes("账户") ? "会员号 / 账号尾号（选填，支持字母数字）" : "尾号（可选，4 位数字）", card[2])}${input("region", "地区", card[4] === "未填写" ? "" : card[4], "留空则记为「未填写」")}${id === "air" ? button("card:cx", "关联会籍 · 亚洲万里通 ›", "text") : ""}${id === "cx" ? button("card:air", "关联卡片 · 航空联名卡 ›", "text") : ""}` +
          button("impact:" + id, "查看换卡或停用影响", "text"),
        "cardSave",
      );
    case "impact":
      return [
        "变更前核对",
        `<h3>${esc(cardName(id))}</h3>` +
          helpText("换卡保留关联与流水；停用仅影响随卡特权，保留已有凭证与历史。") +
          kv(
            "关联记录",
            benefits()
              .filter((x) => x.owners.includes(id))
              .map((x) => esc(x.name))
              .join("、") || "无",
          ) +
          button("card:" + id, "回到资料", "text"),
      ];
    case "walletMenu":
    case "manage":
      return ["卡包管理", managePane()];
    case "add":
      return [
        "新建",
        menuItem("aiRecognize", "spark", "AI 识别", "<kbd>⌘I</kbd>", "featured") +
          menuSep +
          navAdd
            .map((n, j) => menuItem("draft:" + j, ["discover", "track", "wallet", "cards", "person"][j], n))
            .join(""),
      ];
    case "aiRecognize":
    case "import":
      return ["AI 识别", aiRecognizeSheet(d)];
    case "draft":
      return form(
        "新建" + navAdd[+id],
        input("title", "名称", "", "请输入名称") +
          (+id <= 1
            ? `<label class="input">类别<select id="category">${offerCategories.map((c) => `<option value="${c}">${c}</option>`).join("")}</select></label>` +
              input("desc", "说明（选填）", "", "条件、期限或笔记")
            : +id > 2
              ? `<label class="input">机构<select id="issuer">${Object.entries(issuers)
                  .filter(([k]) => k !== "other" && k !== "manual" && k !== "otherpay")
                  .map(([k, v]) => `<option value="${k}">${v}</option>`)
                  .join("")}</select></label>` +
                input("tail", +id === 4 ? "会员号 / 账号尾号（选填，支持字母数字）" : "尾号（选填，4 位数字）")
              : input("desc", "说明（选填）", "", "条件、期限或笔记")),
        "create",
        "保存",
      );
    case "settings":
      return ["设置", settingsSplitView(d)];
    case "health":
      return ["运行状态", healthPane(false)];
    case "notification":
      return ["提醒与免打扰", notificationPane()];
    case "sources":
      return ["数据源与本机模型", sourcesPane()];
    case "exportErrors": {
      const counts = consumedFlagCounts();
      const payload = errorJsonlPayload();
      return [
        "导出错例 JSONL",
        kv("错例总数", `${counts.total} 条（短信 ${counts.sms} · 微信 ${counts.wechat}）`) +
          (payload
            ? `<pre class="exportPreview">${esc(payload)}</pre>` +
              primary("copyExport:errors", icon("copy", 15) + " 复制 JSONL")
            : blank("暂无已标记错例", "在「已消费信息」中为短信或微信消息标记错例后即可导出。")),
      ];
    }
    case "exportData": {
      const fmt = Number(d.exportFormat) || 0;
      const payload = localExportPayload(fmt);
      return [
        "导出数据（JSON / Markdown）",
        segment("exportFormat", ["Markdown 摘要", "JSON 结构化"], fmt) +
          kv(
            "当前资料统计",
            `活动 ${db.order.filter((k) => !hidden(k) && !offers[k]?.expired && !seriesIgnored(k)).length} · 跟踪 ${trackList({ org: "", filter: [], query: "" }).length} · 权益 ${benefits().length} · 卡片 ${Object.keys(db.cards).length}`,
          ) +
          `<pre class="exportPreview">${esc(payload)}</pre>` +
          primary("copyExport:data", icon("copy", 15) + (fmt ? " 复制 JSON" : " 复制 Markdown")),
      ];
    }
    case "importOffer": {
      const inTrash = !live("cinema");
      const isHidden = live("cinema") && hidden("cinema");
      const exists = db.order.includes("cinema");
      const resultText = inTrash
        ? "已在回收站中 · 需先恢复原记录"
        : isHidden
          ? "已在不感兴趣中隐藏 · 可先恢复"
          : exists
            ? "已存在 · 不重复添加"
            : "新增 1 条活动";
      const actionKey = inTrash ? "trash" : isHidden ? "hidden" : "commitImport";
      const actionLabel = inTrash ? "前往回收站" : isHidden ? "查看已隐藏活动" : "确认导入";
      return form(
        "核对导入",
        `<h3>周末观影礼</h3><p>${offers.cinema.value}</p>` +
          kv("来源", "活动海报") +
          kv("结果", resultText),
        actionKey,
        actionLabel,
      );
    }
    case "importCards":
      return form(
        "核对卡片",
        (db.cards.classic
          ? stack(line("card:classic", "cards", esc(cardName("classic")), "已有记录 · 不重复新增"))
          : kv("新增卡片", "经典白金卡 · 6031")) + helpText("请核对机构、卡种与主副卡信息。"),
        db.cards.classic ? "close" : "importClassic",
        db.cards.classic ? "完成核对" : "确认录入",
      );
    case "reprocess":
      return form(
        "重新分析",
        input("startDate", "开始日期", "2026-12-12", "", "date") +
          input("endDate", "结束日期", "2026-12-18", "", "date") +
          (x ? button("diffOne", "仅分析当前活动", "text") : ""),
        "diff",
        "预览差异",
      );
    case "diffOne":
    case "diff":
      return [
        "核对变更差异",
        kv("截止日期", "12/18 → 12/31") +
          kv("个人笔记", "已锁定 · 不覆盖") +
          kv("重复证据", "合并来源，不新增活动") +
          action("close", "结束预览"),
      ];
    case "setup":
      return [
        "欢迎使用 Rewards Filter",
        stack(
          line("setupNext", "plus", "配置本机数据源并扫描", "信息、wx-db 与本机 oMLX 模型") +
            line("finishSetup", "layers", "先进入工作区", "稍后再配置来源和通知"),
        ),
      ];
    case "setupNext":
      return [
        "选择来源",
        stack(
          line("sources", "note", "信息 · 需要完全磁盘访问权限") +
            line("sources", "layers", "本机 oMLX", "本机常驻识别"),
        ) +
          helpText("可选配置外部快速 API 加速首次全量扫描。") +
          primary("startScan", "开始扫描"),
      ];
    default:
      return ["操作说明", helpText("当前暂无可用操作。")];
  }
}

function positionPopover(d, root, overlay, panel) {
  if (!overlay || !panel || d.sheet === "menubar") return;
  const rootRect = root.getBoundingClientRect();
  const scale = rootRect.width / root.offsetWidth || 1;
  const rootW = root.offsetWidth;
  const rootH = root.offsetHeight;
  const margin = 12;

  function findVisibleTrigger(actionName) {
    if (!actionName) return null;
    const matches = $$(`[data-action="${CSS.escape(actionName)}"]`, root).filter((el) => {
      const r = el.getBoundingClientRect();
      return (
        r.width > 0 &&
        r.height > 0 &&
        r.bottom > rootRect.top &&
        r.top < rootRect.bottom &&
        r.right > rootRect.left &&
        r.left < rootRect.right
      );
    });
    return (
      matches.find((el) => el.closest(".actiondock, .inlineactions, .macbar")) ||
      matches.find((el) => !el.closest("details")) ||
      matches[0] ||
      $(`[data-action="${CSS.escape(actionName)}"]`, root)
    );
  }

  let anchor = d.popoverAnchor;
  if (!anchor) {
    const fallbackAction = ["add", "more", "pending"].includes(d.sheet)
      ? d.sheet
      : d.target
        ? `${d.sheet}:${d.target}`
        : "";
    const liveEl = findVisibleTrigger(fallbackAction);
    if (liveEl) {
      const r = liveEl.getBoundingClientRect();
      anchor = {
        kind: "rect",
        action: fallbackAction,
        left: (r.left - rootRect.left) / scale,
        right: (r.right - rootRect.left) / scale,
        top: (r.top - rootRect.top) / scale,
        bottom: (r.bottom - rootRect.top) / scale,
      };
    }
  }
  if (!anchor) return;

  overlay.classList.add("anchored");
  const gap = 6;
  const naturalH = panel.scrollHeight || panel.offsetHeight;
  let left, top, maxH;

  if (anchor.kind === "point") {
    maxH = Math.max(160, rootH - margin * 2);
    panel.style.maxHeight = `${maxH}px`;
    const panelW = panel.offsetWidth;
    const panelH = Math.min(panel.offsetHeight, maxH);
    left = anchor.x + panelW <= rootW - margin ? anchor.x : anchor.x - panelW;
    top = anchor.y + panelH <= rootH - margin ? anchor.y : anchor.y - panelH;
  } else {
    const spaceBelow = Math.max(0, rootH - (anchor.bottom + gap) - margin);
    const spaceAbove = Math.max(0, anchor.top - gap - margin);
    const placeBelow = spaceBelow >= naturalH || (spaceBelow >= 260 && spaceBelow >= spaceAbove);
    maxH = Math.max(160, Math.floor(placeBelow ? spaceBelow : spaceAbove));
    panel.style.maxHeight = `${maxH}px`;
    const panelW = panel.offsetWidth;
    const panelH = Math.min(panel.offsetHeight, maxH);
    left = anchor.right - panelW;
    top = placeBelow ? anchor.bottom + gap : anchor.top - panelH - gap;
  }

  const finalW = panel.offsetWidth;
  const finalH = Math.min(panel.offsetHeight, maxH);
  left = Math.min(Math.max(left, margin), Math.max(margin, rootW - finalW - margin));
  top = Math.min(Math.max(top, margin), Math.max(margin, rootH - finalH - margin));
  panel.style.left = `${Math.round(left)}px`;
  panel.style.top = `${Math.round(top)}px`;
}

function showSheet(d) {
  const root = $("#mac");
  const prior = $(".overlay", root);
  const retained = !!prior;
  if (!d.sheet) {
    prior?.remove();
    return;
  }
  if (isAccountPanel(d.sheet)) {
    if (prior && !$(".memberPanel", prior)) prior.remove();
    showAirPanel(d);
    focusPanel(d, retained);
    return;
  }
  prior?.remove();
  const [title, body] = sheetData(d);
  const isMenu = ["more", "add", "offerMenu", "trackMenu", "walletItemMenu"].includes(d.sheet);
  const isQrPop = d.sheet === "entryQr";
  const namedMenu = ["offerMenu", "trackMenu", "walletItemMenu"].includes(d.sheet);
  const pop = isMenu || isQrPop || ["pending", "menubar"].includes(d.sheet);
  const markup = isMenu
    ? `<div class="overlay popover"><section role="dialog" tabindex="-1" aria-label="${esc(title)}" class="sheet menuSheet ${d.sheet}"><div class="scroll menuBody">${namedMenu ? `<div class="menuTitle">${esc(title)}</div>` : ""}${body}</div></section></div>`
    : isQrPop
      ? `<div class="overlay popover"><section role="dialog" tabindex="-1" aria-label="${esc(title)}" class="sheet qrPopSheet ${d.sheet}">${body}</section></div>`
      : `<div class="overlay ${pop ? "popover" : ""}"><section role="dialog" tabindex="-1" aria-label="${esc(title)}" class="sheet ${d.sheet}"><div class="sheethead">${d.panels.length ? tool("left", "panelBack", "返回上一级", 16) : ""}<h2 class="grow">${esc(title)}</h2>${tool("close", "close", "关闭", 16)}</div><div class="scroll sheetbody">${body}</div></section></div>`;
  root.insertAdjacentHTML("beforeend", markup);
  const overlay = $(".overlay", root);
  overlay.dataset.target = d.target;
  if (pop) positionPopover(d, root, overlay, $(".sheet", overlay));
  focusPanel(d, retained);
  if (d.sheet === "use") previewDebit(d);
}
