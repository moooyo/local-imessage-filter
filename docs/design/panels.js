// Secondary navigation and transient surfaces. No external actions are performed.
function menu(a, leading, title, sub = "", end = "") {
  return button(
    a,
    `<span class="leading">${leading}</span><span class="grow"><b>${title}</b>${sub ? `<small>${sub}</small>` : ""}</span>${end || icon("right", 14)}`,
    "menurow",
  );
}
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
function searchResults(d, q, global) {
  const result = (space, id, label, desc, k) =>
    menu("direct:" + space + ":" + id, logo(k), esc(label), esc(desc));
  const hits = global
    ? db.order.filter((id) => !hidden(id) && matches(matchText(offers[id]), q))
    : discoverList({ ...d, query: q });
  const searchSpace = global ? { org: "", filter: [], status: 0, query: q } : { ...d, query: q };
  const track = trackList(searchSpace),
    items = global
      ? benefits().filter((x) =>
          matches(
            [
              x.name,
              x.desc,
              x.value,
              issuers[x.bank],
              aliases[x.bank],
              x.owners.map(cardName).join(" "),
              x.type,
            ].join(" "),
            q,
          ),
        )
      : walletList(searchSpace);
  let html = "";
  if (global || d.space === 0) {
    const extra = !global && d.scope ? discoverList({ ...d, query: q }, true).length - hits.length : 0;
    if (extra > 0) html += button("expandSearch", `发现中另有 ${extra} 条 · 保留条件展开`, "expand");
    if (hits.length)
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
      heading("跟踪") +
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
      heading("卡包 · 权益") + stack(items.map((x) => result(2, x.id, x.name, x.value, x.bank)).join(""));
  const cards = Object.keys(db.cards).filter(
    (k) =>
      (global || !d.org || db.cards[k][0] === d.org) &&
      matches([cardName(k), issuers[db.cards[k][0]], aliases[db.cards[k][0]], db.cards[k][0]].join(" "), q),
  );
  if ((global || d.space === 2) && cards.length)
    html +=
      heading("卡包 · 资料") +
      stack(
        cards
          .map((k) => menu("card:" + k, logo(db.cards[k][0]), esc(cardName(k)), issuers[db.cards[k][0]]))
          .join(""),
      );
  return html || blank("没有匹配结果", global ? "试试其他关键词。" : "换个关键词或切到全局。");
}
function pendingSheet(d) {
  let all = pending(d);
  if (!all.length) return blank("现在没有待办", "临近的权益和已跟踪场次会在这里出现。");
  return (
    ["待确认", "临期权益", "报名与开抢", "进度与资格 · 不计入角标"]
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
      .join("") + helpText("角标只计算行动项。关闭提醒或静音，不会移除待办。")
  );
}
function settings(d) {
  return (
    stack(
      (d.phone
        ? ""
        : line("health", "list", "运行中心", db.paused ? "已暂停" : "采集、识别及任务状态") +
          line("sources", "note", "数据源与本机模型", "信息、wx-db、oMLX") +
          line("reprocess", "reset", "重新分析", "单条或按日期范围")) +
        line("notification", "bell", "提醒与免打扰", db.quiet ? "23:00–08:00" : "免打扰已关") +
        line("sync", "cloud", "iCloud 同步", db.sync ? "已开启" : "已关闭") +
        line("manage", "cards", "卡包资料", "卡片、账户、初始录入") +
        line("hidden", "eye", "不感兴趣", `${db.hidden.length} 条已隐藏`) +
        line("trash", "trash", "回收站", "保留 30 天") +
        line("setup", "layers", d.phone ? "连接设备" : "首次使用引导", "演示初始化流程"),
    ) + helpText("设置仅在本次预览中生效。")
  );
}
function health(d) {
  const status = (title, t, failed = false) => kv(title, tag(t, failed ? "warm" : "positive"));
  return (
    `<h3>${d.phone ? "此 iPhone" : "Mac 运行中心"}</h3>` +
    (!d.phone
      ? status("短信权限", scenario === "permission" ? "未授权" : "已授权", scenario === "permission") +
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
        )
      : "") +
    status(
      "同步",
      scenario === "sync" ? "暂不可用" : d.offline ? "离线" : db.sync ? "已同步" : "关闭",
      scenario === "sync" || d.offline,
    ) +
    kv("最近同步", "09:40") +
    kv("待上传", pendingEdits(d) + " 项") +
    (d.phone
      ? (d.offline ? action("reconnect", "模拟恢复联网") : "") + action("sync", "缓存与同步")
      : stack(
          line("pause", "clock", db.paused ? "继续识别" : "暂停识别", "短信采集不受影响") +
            line("sources", "gear", "检查权限与模型") +
            line("retry", "reset", "重试失败项目") +
            line("reprocess", "calendar", "按日期重新分析"),
        )) +
    helpText("本机示例 · 只展示必要状态与失败原因。")
  );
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
        helpText("原记录已删除或不在当前跟踪中。不会改选其他活动。") +
          (db.trash.includes(id) ? action("trash", "查看回收站") : action("close", "返回")),
      ];
    case "original":
      return [
        "原活动 · 已隐藏",
        `<h3>${esc(x.name)}</h3><p>${esc(db.edits[id] || x.value)}</p><p>${x.rule}</p><blockquote>${x.quote}</blockquote>` +
          helpText("只读查看不会重新加入发现。") +
          action("hidden", "管理已隐藏活动"),
      ];
    case "pending":
      return ["待办汇总", pendingSheet(d)];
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
    case "search":
      return [
        "离线搜索",
        segment("searchScope", [!d.space && d.scope ? "收藏" : screenTitle(d), "全局"], Number(d.global)) +
          `<div class="searchbox">${icon("search")}<input autofocus id="q" placeholder="试试招行、里程、博物馆" aria-label="搜索关键词" value="${esc(d.term)}"></div>${!d.global ? button("applySearch", "在当前列表中查看", "text") : ""}<div id="hits">${searchResults(d, d.term, d.global)}</div>`,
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
          helpText("同组满足任一项，不同组需同时满足。仅应用于本次浏览。") +
          `<div class="savebar">${button("resetFacets", "重置条件", "neutral")}${primary("close", "查看 " + discoverList(d, d.expanded).length + " 项")}</div>`,
      ];
    case "institutions":
    case "sidebar":
      return [
        "机构直达",
        (d.sheet === "sidebar"
          ? stack(spaces.map((n, i) => line("space:" + i, spaceIcons[i], n)).join(""))
          : "") +
          groups
            .map(
              ([title, ...keys]) =>
                heading(title) +
                stack(keys.map((k) => menu("institution:" + k, logo(k), issuers[k])).join("")),
            )
            .join(""),
      ];
    case "more":
      return [
        "更多",
        stack(
          line("hidden", "eye", "不感兴趣", "查看或恢复已隐藏活动") +
            line("institutions", "globe", "机构直达") +
            line("settings", "gear", "设置") +
            line("health", "cloud", "运行状态") +
            (d.phone ? "" : line("menubar", "layers", "菜单栏伴随窗口")),
        ),
      ];
    case "menubar":
      return [
        "Rewards Filter",
        `<div class="between"><small>关闭主窗口后仍在后台运行</small>${button("pause", db.paused ? "继续" : "暂停", "text")}</div>` +
          stack(
            line("pending", "todo", "待办汇总", badgeCount(d) + " 项行动") +
              line("import", "upload", "快速导入") +
              line("health", "check", "运行状态") +
              line("close", "mac", "回到工作区"),
          ),
      ];
    case "offerMenu":
      return [
        esc(x.name),
        stack(
          line("note:" + id, "edit", "我的笔记") +
            line("edit:" + id, "lock", "修改收益与锁定字段") +
            line("fit:" + id, "cards", "资格判定") +
            (d.phone
              ? ""
              : line("summary:" + id, "layers", "按需总结") +
                line("merge:" + id, "link", "合并或按来源拆分") +
                line("reprocess:" + id, "reset", "重新分析")) +
            line("hide:" + id, "eye", "不感兴趣", "隐藏此活动，保留收藏、跟踪和权益") +
            line("delete:" + id, "trash", "移入回收站", "30 天内可恢复"),
        ),
      ];
    case "summary":
      return [
        "按需总结",
        `<h3>${esc(x.name)}</h3><p>${x.rule}${x.limit}</p>` +
          helpText("示例摘要，未调用模型。仅辅助阅读，不是官方依据。") +
          button("evidence:" + id, "核对原文", "text"),
      ];
    case "merge":
      return [
        "来源管理",
        stack(
          line("diff", "link", "合并到另一活动", "先检查日期、规则和个人字段冲突") +
            line("diff", "layers", "按来源拆分", "已拆分内容不应被自动合回"),
        ) + helpText("正式应用在写入前展示差异，未确定归属的个人事实需要单独核对。"),
      ];
    case "poster":
      if (d.offline || scenario === "scan")
        return ["活动海报", helpText(d.offline ? "原图未缓存，联网后查看。" : "海报正在加载…")];
      return [
        "海报 · 报名入口",
        `<div class="posterFrame"><div class="posterImage"><img src="${poster}" alt="示例加油礼活动海报，报名二维码在下方"><span></span></div></div>` +
          action("zoom", "放大 / 还原") +
          helpText("合成测试海报 · 标注的是报名入口，不是个人核销码。"),
      ];
    case "evidence":
      return [
        "原文与依据",
        `<h3>${x.source}</h3><small>${orgName(x)} · ${x.change ? "12/16" : x.date}</small><blockquote>${x.quote}</blockquote>${id !== "fuel" ? "" : d.offline ? helpText("原图未缓存，联网后查看。") : scenario === "scan" ? helpText("海报正在加载…") : button("poster:fuel", "查看原图与报名码", "text")}${x.community ? heading("社区反馈 · 非官方") + `<p>${x.community}</p>` : ""}` +
          helpText("本页使用虚构的原文片段，不代表真实活动。"),
      ];
    case "open":
      return [
        d.offline ? "需要网络" : "打开官方入口",
        `<h3>${esc(x.name)}</h3>` +
          helpText(
            d.offline
              ? "外部页面暂时不可用，已缓存的规则仍可查看。"
              : "原型不会打开真实外链。返回后不会自动标为报名、领取或已用。",
          ) +
          primary("close", "返回活动"),
      ];
    case "fit":
      return [
        "我的资格",
        `<p>${db.fit[id] === undefined ? "" : "原自动判断："}${x.why}</p>` +
          selectMenu(
            "override",
            ["自动判断 · " + fitNames[x.fit], "手动标为适用", "手动标为不适用"],
            db.fit[id] === undefined ? 0 : db.fit[id] === 0 ? 1 : 2,
          ) +
          helpText("改判只影响个人判断，不修改官方规则。"),
      ];
    case "note":
      return form(
        "我的笔记",
        `<textarea id="memo" aria-label="个人笔记" placeholder="补充自己的记录…">${esc(db.notes[id])}</textarea>` +
          helpText("独立保留，不随活动重新分析改写。"),
        "saveNote",
      );
    case "edit":
      return form(
        "修改收益",
        input("field", "收益与门槛", db.edits[id] || x.value) +
          (db.edits[id] ? button("unlock", "解锁并恢复示例原值", "text") : "") +
          helpText("手动修改后锁定本字段。"),
        "saveEdit",
        "保存并锁定",
      );
    case "trash":
    case "hidden": {
      const trash = d.sheet === "trash",
        ids = trash ? db.trash : db.hidden;
      return [
        trash ? "回收站 · 30 天" : "不感兴趣",
        ids.length
          ? stack(
              ids
                .map((k) =>
                  menu("restore:" + k, logo(offers[k].bank), esc(offers[k].name), "", tag("恢复", "blue")),
                )
                .join(""),
            )
          : blank("没有记录", trash ? "已删除项目会在这里保留 30 天。" : "隐藏的活动可在这里恢复。"),
      ];
    }
    case "delete":
      return form(
        "移入回收站？",
        helpText(esc(x.name) + " · 独立权益不随活动删除。可在 30 天内恢复。"),
        "deleteYes",
        "移入回收站",
      );
    case "trackMenu":
      return [
        esc(x.name),
        stack(
          db.stopped.includes(id)
            ? line("track:" + id, "track", "重新加入跟踪", "只安排本期后续场次，默认关闭提醒")
            : line("reminder:" + id, "bell", "设置提醒") +
                line("stop:" + id, "close", "停止跟踪", "结束未来安排，不删除已获得权益"),
        ),
      ];
    case "stop":
      return form(
        "停止跟踪？",
        helpText("不撤销已完成的报名，不删除历史或已到账的权益。"),
        "stopYes",
        "停止跟踪",
      );
    case "reminder":
      return ["活动提醒", reminderSheet(d, id)];
    case "confirm":
      return form(
        "已在官方渠道报名成功？",
        `<h3>${esc(x.name)} · ${x.period}</h3>` +
          helpText(
            id === "market"
              ? "只记录这一场，不代你报名。下周仍需单独报名。"
              : "只记录这一期，不代你报名，也不确认已达标。",
          ),
        "joined",
        "确认已报名",
      );
    case "progress":
      return form(
        "12 月期 · 记录进度",
        "<h3>月度出行达标礼</h3>" +
          helpText("累计目标 5 笔，每笔满 ¥500。记录个人统计，不自动确认达标。") +
          `<div class="stepper">${tool("minus", "less", "减少")}<b id="qty">${d.qty} 笔</b>${tool("plus", "moreQty", "增加")}</div><label class="input">截至日期<select id="cut"><option value="18">12 月 18 日</option><option value="17">12 月 17 日</option></select></label>`,
        "saveProgress",
        "记录进度",
      );
    case "paid":
      return form(
        "11 月期 · 确认到账？",
        helpText("仅确认上期 2 次接送机资格已到账，不改变本月进度。"),
        "paidYes",
        "确认到账",
      );
    case "transferClaim":
      return form(
        "已领取接送机资格？",
        helpText("仅记录领取，不代表服务已到账。"),
        "transferClaimYes",
        "确认领取",
      );
    case "transferGrant":
      return form(
        "接送机服务已到账？",
        helpText("确认 11 月奖励的两次共享服务已实际发放。"),
        "transferGrantYes",
        "确认到账",
      );
    case "claim":
      return form(
        "已领取冬日咖啡礼？",
        helpText("这里只记录领取。实际到账前不会生成可用券。"),
        "claimYes",
        "我已领取",
      );
    case "grant":
      return form(
        "确认咖啡券已到账？",
        helpText("示例券面额 ¥25，尾号 6201，可使用至 2027/01/15。原领取期限单独保留。"),
        "grantYes",
        "确认到账",
      );
    case "markUsed":
      return form(
        "确认标记已用？",
        `<h3>${esc(ent.name)} · ${esc(ent.value)}</h3>` +
          helpText(`仅标记尾号 ${esc(ent.code.slice(-4))} 的这张券，不影响同批其他券。`),
        "used:" + id,
        "确认已用",
      );
    case "credential":
      return [
        "查看券码",
        `<div class="coupon"><h3>${ent.name} · ${ent.value}</h3>${id === "couponA" ? `<img class="qr" alt="虚构示例券码" src="${qr}">` : ""}${button("copyCode", ent.code + " " + icon("copy", 16), "code")}<p>虚构示例 · 不可核销</p></div>` +
          primary("used:" + id, "标记这张已用"),
      ];
    case "use":
      return form(
        "记录使用",
        `<h3>贵宾厅 · 两卡共享 ${number(db.pool)} 点</h3>${input("useQty", "已使用点数", "0.5", "输入实际消耗", "number")}<div class="inlineactions">${action("preset:0.5", "0.5 点")}${action("preset:1", "1 点")}</div><div id="remainder"></div>`,
        "deduct",
        "确认扣减",
      );
    case "calibrate":
      return form(
        "手动校准",
        input("balance", "实际剩余" + (id === "pool" ? "点数" : "里程"), db[id], "", "number") +
          helpText("修正当前余额，不再扣减一次。手动记录不代表官方刷新。"),
        "calibrated",
        "保存余额",
      );
    case "air":
      return [
        "航司账户",
        helpText("此处演示 Mac 官方刷新或续签入口，不访问真实账户。没有新数据时保留上次余额和时间。"),
      ];
    case "ledger":
      return [
        "共享额度流水",
        `<h3>剩余 ${number(db.pool)} 点</h3>` +
          db.ledger.map((x) => `<p class="logline">${x}</p>`).join("") +
          helpText("两张卡共用一份流水，不自动重置或结转。"),
      ];
    case "card":
      if (!card) return ["资料不可用", helpText("这项资料尚未录入。") + action("add", "手动新建")];
      return form(
        "资料 · " + issuers[card[0]],
        `<h3>${esc(card[1])}</h3>${kv("类型", card[3])}${input("tail", card[3].includes("账户") ? "会员号 / 账号尾号（选填）" : "尾号（可选）", card[2])}${input("region", "地区", card[4])}${id === "air" ? button("card:cx", "关联会籍 · 亚洲万里通 ›", "text") : ""}${id === "cx" ? button("card:air", "关联卡片 · 航空联名卡 ›", "text") : ""}` +
          helpText("编辑资料只重算资格，不复制或清空权益。") +
          button("impact:" + id, "查看换卡或停用影响", "text"),
        "cardSave",
      );
    case "impact":
      return [
        "变更前核对",
        `<h3>${esc(cardName(id))}</h3>` +
          helpText("换卡保留关联和流水。停用时，随卡特权需重新核实，不删除独立凭证、会籍、待发奖励和历史。") +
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
      return [
        "卡包管理",
        stack(
          line(
            "complete",
            "check",
            "初始持卡录入",
            db.complete ? "已完成 · 点按改为未完成" : "未完成 · 缺少卡片仅表示未知",
          ) +
            line("add", "plus", "新增卡片、账户或权益") +
            (!d.phone ? line("import", "upload", "从银行截图导入", "核对后再录入") : ""),
        ) + helpText("持卡信息在卡包中维护。无权益的卡也参与资格判断。"),
      ];
    case "add":
      return [
        "新建",
        stack(
          navAdd
            .map((n, j) => line("draft:" + j, ["discover", "track", "wallet", "cards", "person"][j], n))
            .join(""),
        ) +
          helpText(d.phone ? "可离线保存。照片仅作个人凭证，同步后不触发 AI。" : "手动填写不触发材料识别。"),
      ];
    case "draft":
      return form(
        "新建" + navAdd[+id],
        input("title", "名称", "", "请输入示例名称") +
          (+id > 2
            ? `<label class="input">机构<select id="issuer">${Object.entries(issuers)
                .filter(([k]) => k !== "other" && k !== "manual")
                .map(([k, v]) => `<option value="${k}">${v}</option>`)
                .join("")}</select></label>` +
              input("tail", +id === 4 ? "会员号 / 账号尾号（选填）" : "尾号（选填）")
            : input("desc", "说明（选填）", "", "条件、期限或笔记")) +
          (d.phone && +id < 3
            ? `<div class="inlineactions">${action("camera", icon("camera") + " 拍照")}${action("camera", "选取照片")}</div><p id="attached" class="fine">仅模拟附图，不读取相册。</p>`
            : "") +
          helpText("不要输入真实个人信息。只在当前页面内保留。"),
        "create",
        "保存示例",
      );
    case "settings":
      return ["设置", settings(d)];
    case "health":
      return ["运行状态", health(d)];
    case "sync":
      return [
        "同步与本地缓存",
        stack(
          line(
            "toggleSync",
            "cloud",
            "CloudKit 私人数据库",
            db.sync ? "已开启 · 点按关闭" : "已关闭 · 点按开启",
          ),
        ) +
          kv("最近同步", "今天 09:40") +
          kv("待上传", pendingEdits(d) + " 项") +
          (d.phone && d.offline ? action("reconnect", "模拟恢复联网") : "") +
          (d.phone ? action("cache", "清理本机缓存") : "") +
          helpText("不会删除未上传的凭证、Mac 原件或云端资料。"),
      ];
    case "notification":
      return [
        "提醒与免打扰",
        heading("主要提醒设备") +
          selectMenu("primary", ["自动 · 配对后优先 iPhone", "iPhone", "Mac", "两端"], db.primary) +
          stack(line("quiet", "moon", "免打扰", db.quiet ? "23:00–08:00 · 已开启" : "已关闭")) +
          helpText(
            "卡包到期提前 7 天和 1 天。定级里程与航段按同账户同日合并，提前 7 天、1 天提醒；兑换到期单独安排。跟踪默认不通知；开启后，截止提前 1 天、1 小时，开抢提前 10 分钟。纯日期不安排小时提醒。只有已过官方最晚期限的未发奖励才在次日及首次复查 7 天后复查，确认后取消。",
          ),
      ];
    case "sources":
      return [
        "来源与本机识别",
        stack(
          line("health", "note", "短信与 iMessage", "授权后覆盖所有可读取的来信") +
            line("health", "globe", "wx-db", "未接入 · 不直接读取微信") +
            line("health", "layers", "oMLX · Qwen3.5-4B-8bit", "实时分析仅在 Mac 本地运行"),
        ) + helpText("外部快速 API 只可用于初次全量扫描。没有授权不会发送资料。"),
      ];
    case "import":
      return [
        "导入材料",
        `<div class="dropzone">${icon("upload", 32)}<h3>粘贴或拖入材料</h3><p>文本、链接、图片或 PDF</p></div>` +
          helpText("演示不读取文件或剪贴板。选择虚构的活动材料或银行截图体验核对流程。") +
          stack(
            line("importOffer", "note", "试用活动海报示例") +
              line("importCards", "cards", "试用银行截图示例"),
          ),
      ];
    case "importOffer":
      return form(
        "核对导入",
        `<h3>周末观影礼</h3><p>${offers.cinema.value}</p>` +
          kv("来源", "活动海报 · 示例") +
          kv("结果", db.order.includes("cinema") ? "已存在 · 不重复添加" : "新增 1 条活动") +
          helpText("原始海报将保留。未确认前不写入。"),
        "commitImport",
        "确认导入",
      );
    case "importCards":
      return form(
        "核对卡片",
        (db.cards.classic
          ? stack(line("card:classic", "cards", esc(cardName("classic")), "已有记录 · 不重复新增"))
          : kv("新增卡片", "经典白金卡 · 6031")) + helpText("确认机构、卡种与主副卡信息；不能仅凭尾号合并。"),
        db.cards.classic ? "close" : "importClassic",
        db.cards.classic ? "完成核对" : "确认录入",
      );
    case "reprocess":
      return form(
        "重新分析",
        helpText("按活动或日期范围重算。先核对变化，保留手动锁定内容。") +
          input("startDate", "开始日期", "2026-12-12", "", "date") +
          input("endDate", "结束日期", "2026-12-18", "", "date") +
          (x ? button("diffOne", "仅分析当前活动", "text") : ""),
        "diff",
        "预览差异",
      );
    case "diffOne":
    case "diff":
      return [
        "核对示例差异",
        kv("截止日期", "12/18 → 12/31") +
          kv("个人笔记", "已锁定 · 不覆盖") +
          kv("重复证据", "合并来源，不新增活动") +
          helpText("示例只展示确认前的差异；未调用模型或改写原始资料。") +
          action("close", "结束预览"),
      ];
    case "setup":
      return [
        d.phone ? "连接已有资料" : "欢迎使用 Rewards Filter",
        d.phone
          ? helpText("使用同一 iCloud 账户。离线可浏览已有记录，添加照片不触发识别。") +
            primary("finishSetup", "体验已同步资料")
          : stack(
              line("setupNext", "plus", "新建本地资料库") +
                line("finishSetup", "cloud", "接入已有 iCloud 资料库"),
            ) + helpText("也可以先手动使用，稍后再配置来源和通知。"),
      ];
    case "setupNext":
      return [
        "选择来源",
        stack(
          line("sources", "note", "信息 · 需要完全磁盘访问权限") +
            line("sources", "layers", "本机 oMLX", "实时分析只在本机运行"),
        ) +
          helpText("初次全扫可选快速远端 API，启用会向配置的服务发送选定材料；此预览不启用或收集任何配置。") +
          primary("startScan", "模拟开始扫描"),
      ];
    default:
      return ["操作说明", helpText("此处演示界面，不执行外部操作。")];
  }
}
function showSheet(d) {
  const root = d.phone ? $("#phone") : $("#mac");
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
  const pop = ["pending", "menubar", "more", "add", "offerMenu", "trackMenu"].includes(d.sheet);
  root.insertAdjacentHTML(
    "beforeend",
    `<div class="overlay ${pop ? "popover" : ""}"><section role="dialog" aria-label="${esc(title)}" class="sheet ${d.sheet} ${d.tall ? "tall" : ""}">${d.phone ? button("tall", "<span></span>", "grab", "展开或收起面板") : ""}<div class="sheethead">${d.panels.length ? tool("left", "panelBack", "返回上一级", 16) : ""}<h2 class="grow">${title}</h2>${tool("close", "close", "关闭", 16)}</div><div class="scroll sheetbody">${body}</div></section></div>`,
  );
  $(".overlay", root).dataset.target = d.target;
  reviewForm(d);
  focusPanel(d, retained);
  if (d.sheet === "use") previewDebit(d);
}
