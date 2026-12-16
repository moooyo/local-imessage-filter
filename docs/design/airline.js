// Airline membership account prototype module (Option D).
// Local fixtures only: no real network calls, logins, or notification scheduling.

const AIR_TODAY = "2026-12-18";
const AIR_UNITS = ["可兑换里程", "定级里程", "定级航段"];
const AIR_ORGS = ["airchina", "cathaypacific"];
const airRoot = () => $("#mac");

function airParseUTC(iso) {
  const [y, m, day] = iso.split("-").map(Number);
  return Date.UTC(y, m - 1, day);
}

const airDaysUntil = (iso) => Math.round((airParseUTC(iso) - airParseUTC(AIR_TODAY)) / 86400000);

function airShiftDate(iso, delta) {
  const dt = new Date(airParseUTC(iso) + delta * 86400000);
  return [
    dt.getUTCFullYear(),
    String(dt.getUTCMonth() + 1).padStart(2, "0"),
    String(dt.getUTCDate()).padStart(2, "0"),
  ].join("-");
}

const airDateLabel = (iso) => `${Number(iso.slice(5, 7))} 月 ${Number(iso.slice(8))} 日`;
const airShortDate = (iso) =>
  `${iso.slice(0, 4) !== "2026" ? "明年 " : ""}${Number(iso.slice(5, 7))}/${Number(iso.slice(8))}`;
const airQty = (i, n) => `${number(n)}${i === 2 ? " 航段" : " 里"}`;
// Date-only fixtures use the account's civil calendar, not a made-up expiry instant.
const airLeads = (iso) => [7, 1].map((days) => airShiftDate(iso, -days));
const airPlanDates = (iso) =>
  airLeads(iso)
    .map((date) => airShortDate(date) + (airDaysUntil(date) < 0 ? "（已过）" : ""))
    .join("、");

function airNearLabel(iso) {
  const diff = airDaysUntil(iso);
  if (diff < 0 || diff > 7) return "";
  return diff === 0 ? "今天" : diff === 1 ? "明天" : `${diff} 天后`;
}

function isAirline(d) {
  return Boolean(d && AIR_ORGS.includes(d.org));
}

function accountButton(d) {
  if (!isAirline(d)) return "";
  const available = airAccountsForBank(d.org);
  const key = available.find((acc) => acc.key === d.airKey)?.key || available[0]?.key;
  if (!key) return button("draft:4", icon("plus", 15) + "添加会籍", "memberLink");
  return button("memberPeek:" + key, icon("person", 15) + "会员账户" + icon("down", 11), "memberLink");
}

const airMode = () => db.airMode || "rolling";
const airMuted = (benefitId) => Array.isArray(db.mute) && db.mute.includes(benefitId);

function airCaRows(mode) {
  if (mode === "collision") {
    return [
      ["2026-12-23", 0, 1200],
      ["2026-12-23", 1, null],
      ["2026-12-23", 2, null],
      ["2027-03-31", 0, 2600],
    ];
  }
  const rows = [
    ["2026-12-31", 0, 1200],
    ["2027-03-31", 0, 2600],
  ];
  if (mode === "cycle") rows.push(["2027-02-28", 1, null], ["2027-02-28", 2, null]);
  else if (mode === "quiet") rows.push(["2027-01-15", 2, 1], ["2027-02-01", 1, 1400]);
  else if (mode !== "partial") {
    rows.push(["2026-12-23", 1, 800], ["2026-12-23", 2, 1.5], ["2027-01-15", 2, 1], ["2027-02-01", 1, 1400]);
  }
  return rows.sort((a, b) => a[0].localeCompare(b[0]) || a[1] - b[1]);
}

// Build airline accounts from fixtures and any user-created airline cards in db.cards.
function airAllAccounts() {
  const mode = airMode();
  const stale = mode === "expired";
  const manualCx = Boolean(db.calibrated);
  const manualCa = Boolean(db.airCalibrated?.ca);
  const caRows = airCaRows(mode).filter((r) => !(manualCa && r[1] === 0));
  const cxRows = [
    ...(manualCx
      ? []
      : [
          ["2026-12-31", 0, 1200],
          ["2027-03-31", 0, 2600],
        ]),
    ["2027-01-20", 1, 1600],
    ["2027-01-20", 2, 2],
    ["2027-03-15", 1, 2400],
  ].sort((a, b) => a[0].localeCompare(b[0]) || a[1] - b[1]);

  const accounts = {
    ca: {
      key: "ca",
      bank: "airchina",
      benefitId: "session",
      name: db.cards?.ca ? cardName("ca") : "凤凰知音 · 3182",
      shortName: "凤凰知音",
      pickLabel: db.cards?.ca ? cardName("ca") : "凤凰知音 · 3182",
      tier: "普卡会员",
      tierExpiresAt: "2027/06/30",
      mode,
      stale,
      manual: manualCa,
      uninitialized: false,
      officialAt: stale ? "12/10 08:15" : "今天 08:40",
      calibratedAt: manualCa ? "今天 10:05" : "",
      balances: [number(db.airBalances?.ca ?? 12380), "8,600", "9.5"],
      rows: caRows,
    },
    cx: {
      key: "cx",
      bank: "cathaypacific",
      benefitId: "miles",
      name: db.cards?.cx ? cardName("cx") : "亚洲万里通 · 8816",
      shortName: "亚洲万里通",
      pickLabel: db.cards?.cx ? cardName("cx") : "亚洲万里通 · 8816",
      tier: "银卡会员",
      tierExpiresAt: "2027/08/31",
      mode: "rolling",
      stale: false,
      manual: manualCx,
      uninitialized: false,
      officialAt: "今天 08:40",
      calibratedAt: manualCx ? "今天 10:05" : "",
      balances: [number(db.miles), "18,400", "12.5"],
      rows: cxRows,
    },
  };

  for (const [k, card] of Object.entries(db.cards || {})) {
    if (k === "ca" || k === "cx" || !AIR_ORGS.includes(card[0])) continue;
    const hasManual = db.airBalances?.[k] !== undefined;
    accounts[k] = {
      key: k,
      bank: card[0],
      benefitId: k,
      name: cardName(k),
      shortName: card[1],
      pickLabel: cardName(k),
      tier: card[3] || "常旅客账户",
      tierExpiresAt: "未记录",
      mode: "partial",
      stale: false,
      manual: hasManual,
      uninitialized: !hasManual,
      officialAt: "尚未刷新",
      calibratedAt: hasManual ? "今天 10:05" : "",
      balances: [hasManual ? number(db.airBalances[k]) : null, null, null],
      rows: [],
    };
  }
  for (const key of Object.keys(accounts)) if (!db.cards[key]) delete accounts[key];
  return accounts;
}

const airAccountsForBank = (bank) => Object.values(airAllAccounts()).filter((acc) => acc.bank === bank);

// Group rows by date; only merge same-date qualifying cycle cutoffs (n === null), never redeemable rows.
function airGroupRows(rows, filter = 0) {
  const dates = new Map();
  for (const [date, i, n] of rows) {
    if (filter && i !== filter - 1) continue;
    if (!dates.has(date)) dates.set(date, []);
    const group = dates.get(date);
    if (i > 0 && n === null) {
      const cycle = group.find((ev) => ev.kind === "qualifying-cycle");
      if (cycle) {
        if (!cycle.metrics.includes(i)) {
          cycle.metrics.push(i);
          cycle.title = "定级里程、航段";
        }
        continue;
      }
      group.push({
        kind: "qualifying-cycle",
        metrics: [i],
        i,
        n: null,
        title: AIR_UNITS[i],
        sub: "本期考核截止",
      });
    } else {
      group.push({
        kind: i === 0 ? "redeemable" : "qualifying-batch",
        metrics: [i],
        i,
        n,
        title: AIR_UNITS[i],
        sub: i === 0 ? "到期" : "自该日起不再计入",
      });
    }
  }
  return dates;
}

const airEventKind = (ev) => (ev.kind === "redeemable" ? "redeem" : "qualification");

function airEventNote(datesMap) {
  const kinds = new Set();
  for (const list of datesMap.values()) for (const ev of list) kinds.add(ev.kind);
  if (!kinds.size) return "";
  const r = kinds.has("redeemable"),
    qb = kinds.has("qualifying-batch"),
    qc = kinds.has("qualifying-cycle");
  if (r && !qb && !qc) return "仅列已知兑换批次，不代表全部余额到期。";
  if (!r && !qb && qc) return "考核截止不代表全部清零，也不是会员等级失效日。";
  if (!r && qb && !qc) return "仅列已知定级批次。定级变化不扣兑换里程。";
  if (qc) return `${r ? "仅列已知批次。" : ""}考核截止不代表清零，定级变化不扣兑换里程。`;
  return "仅列已知批次。定级变化不扣兑换里程。";
}

function airMissingMessage(acc, filter = 0) {
  if (acc.uninitialized) return "尚未刷新该账户的官方余额与有效期，不猜测到期或考核日期。";
  const parts = [];
  if (acc.manual && filter <= 1) parts.push("余额已手动校准，兑换里程批次待核实。");
  if (acc.mode === "partial" && filter !== 1)
    parts.push("仅有定级累计值，航司未提供有效期，不猜测考核归零日。");
  return parts.join(" ");
}

function airTimeCaption(acc) {
  if (acc.uninitialized) return "尚未刷新";
  if (acc.stale) return `上次确认 ${acc.officialAt}`;
  if (acc.manual) return `手动校准 ${acc.calibratedAt} · 官方 ${acc.officialAt}`;
  return `官方刷新 · ${acc.officialAt}`;
}

function airRenderTimeline(acc, filter = 0, focusDate = "", focusKind = "") {
  const dates = airGroupRows(acc.rows, filter);
  let year = "",
    body = "";
  for (const [date, events] of dates) {
    if (date.slice(0, 4) !== year) {
      year = date.slice(0, 4);
      body += `<div class="vYear">${year} 年</div>`;
    }
    const near = acc.stale ? "" : airNearLabel(date);
    body += `<div class="vDateGroup${focusDate === date ? " focus" : ""}" data-air-date="${date}"><div class="vDay">${airDateLabel(date)}${near ? `<small class="airNear">${near}</small>` : ""}</div><div class="vEvents">${events
      .map((ev) => {
        const kind = airEventKind(ev);
        const focused = focusDate === date && (!focusKind || kind === focusKind);
        const sr = focused ? '<span class="airSrOnly">当前定位待办 · </span>' : "";
        return `<div class="vEvent${focused ? " focus" : ""}" data-air-kind="${kind}"${focused ? ' aria-current="true"' : ""}><div>${sr}${ev.title}<small>${ev.sub}</small></div>${ev.n === null ? "" : `<b>${airQty(ev.i, ev.n)}</b>`}</div>`;
      })
      .join("")}</div></div>`;
  }
  return { body, missing: airMissingMessage(acc, filter), note: airEventNote(dates), dates };
}

function airReminderSummary(acc, focusDate = "") {
  if (acc.stale || acc.uninitialized) return "";
  const dates = airGroupRows(acc.rows, 0);
  if (!dates.size) return "";
  const date = focusDate && dates.has(focusDate) ? focusDate : [...dates.keys()][0];
  const events = dates.get(date);
  const hasRedeem = events.some((e) => e.kind === "redeemable");
  const hasQual = events.some((e) => e.kind !== "redeemable");
  const plan = airPlanDates(date);
  const day = airShortDate(date);
  const scope =
    hasRedeem && hasQual ? "兑换与定级分别提醒" : hasQual ? "同日定级合并 1 条" : "兑换批次独立提醒";
  const text = airMuted(acc.benefitId)
    ? `<strong>提醒已静音</strong>（原计划 ${day} 提前 7 天、1 天：${plan}）· 7 天内待办仍保留`
    : `<strong>${day} · ${scope}</strong><br>提前 7 天、1 天提醒（${plan}）`;
  return `<div class="vPlan">${icon("bell", 15)}<div>${text}</div></div>`;
}

// A redemption batch is never folded into a qualification event, even on the same day.
// The wallet, detail and pending list consume this same event projection.
function airEvents(acc) {
  if (acc.stale || acc.uninitialized) return [];
  const result = [];
  for (const [date, rows] of airGroupRows(acc.rows)) {
    if (airDaysUntil(date) < 0) continue;
    const qualifying = rows.filter((row) => row.kind !== "redeemable");
    for (const row of rows.filter((row) => row.kind === "redeemable")) {
      result.push({
        date,
        kind: "redeem",
        title: "兑换到期",
        value: airQty(0, row.n),
        detail: `${airQty(0, row.n)}可兑换里程到期`,
      });
    }
    if (!qualifying.length) continue;
    const cycle = qualifying.some((row) => row.kind === "qualifying-cycle");
    const batches = qualifying.filter((row) => row.n !== null);
    const value = batches.map((row) => airQty(row.i, row.n)).join("、");
    const title = cycle ? "本期考核截止" : "定级变化";
    const detail = [cycle ? "本期考核截止" : "", value ? `定级 ${value} 不再计入` : ""]
      .filter(Boolean)
      .join(" · ");
    result.push({
      date,
      kind: "qualification",
      title,
      value: value || title,
      detail,
      count: batches.length,
    });
  }
  return result;
}

function airlineBenefits() {
  return Object.values(airAllAccounts())
    .filter((acc) => !acc.uninitialized)
    .map((acc) => {
      const [next] = airEvents(acc);
      const first = next && `${airShortDate(next.date)} ${next.detail}`;
      const label = acc.stale
        ? `上次确认 ${acc.officialAt} · 非当前余额`
        : acc.manual
          ? "手动校准 · 兑换批次待核实"
          : `${acc.tier} · 官方余额`;
      const when = acc.stale ? "登录失效 · 快照批次待核实" : first || "暂无已核实日期";
      return {
        id: acc.benefitId,
        airKey: acc.key,
        bank: acc.bank,
        owners: [acc.key],
        name: acc.shortName,
        type: "航司账户",
        value: `${acc.balances[0]} 里`,
        status: acc.stale ? 6 : 1,
        rank: next ? airDaysUntil(next.date) : 650,
        desc: label,
        when,
      };
    });
}

// One Wallet By-Expiry row per verified (account, date, kind) validity event.
// Stale / expired-login and uninitialized accounts are excluded from By Expiry.
function airlineExpiryItems() {
  const result = [];
  for (const acc of Object.values(airAllAccounts())) {
    if (acc.stale || acc.uninitialized) continue;
    if (db.trashBenefits.includes(acc.benefitId) || db.purgedBenefits.includes(acc.benefitId)) continue;
    for (const e of airEvents(acc)) {
      const expiryValue =
        e.kind === "redeem"
          ? `${e.value}到期`
          : e.count > 1
            ? `定级 ${e.count} 项`
            : e.count === 1
              ? `定级 ${e.value}`
              : "本期考核截止";
      const expiryDesc =
        e.kind === "redeem"
          ? `可兑换里程批次 · 余额 ${acc.balances[0]} 里`
          : `${e.detail} · 可兑换余额 ${acc.balances[0]} 里`;
      result.push({
        id: acc.benefitId,
        airKey: acc.key,
        eventKey: `${acc.key}|${e.date}|${e.kind}`,
        bank: acc.bank,
        owners: [acc.key],
        name: acc.shortName,
        type: "航司账户",
        value: `${acc.balances[0]} 里`,
        status: 1,
        rank: airDaysUntil(e.date),
        desc: expiryDesc,
        when: `${airShortDate(e.date)} ${e.title}`,
        expiryValue,
        expiryDesc,
        expiryWhen: `${airShortDate(e.date)} ${e.title}`,
      });
    }
  }
  return result;
}

// One badge for each plan, independent of muted state or elapsed reminder leads.
function airlinePending() {
  const result = [];
  for (const acc of Object.values(airAllAccounts())) {
    for (const e of airEvents(acc)) {
      if (airDaysUntil(e.date) > 7) continue;
      const label = e.kind === "redeem" ? `${e.value}到期` : e.title;
      const detail = e.kind === "redeem" ? "可兑换里程" : e.detail === e.title ? "定级里程与航段" : e.detail;
      const muted = airMuted(acc.benefitId);
      const nextLead = airLeads(e.date).find((date) => airDaysUntil(date) >= 0);
      const reminder = muted ? "已静音" : nextLead ? `${airShortDate(nextLead)} 提醒` : "提醒时点已过";
      result.push([
        1,
        acc.bank,
        `${acc.shortName} · ${label}`,
        `${airShortDate(e.date)} · ${detail} · ${reminder}`,
        `validity:${acc.key}:${e.date}:${e.kind}`,
        "查看",
      ]);
    }
  }
  return result;
}

function airlineDetail(d, id) {
  const acc = Object.values(airAllAccounts()).find((a) => a.benefitId === id);
  const x = airlineBenefits().find((item) => item.id === id);
  if (!acc || !x) return blank("账户不可用", "该航司账户已变更或未录入。");
  const muted = airMuted(id);
  const bankAccounts = airAccountsForBank(acc.bank);
  const { body: timelineBody, missing, note } = airRenderTimeline(acc, 0, "");

  const balanceUnit = acc.stale
    ? `上次确认余额 · ${acc.officialAt}`
    : acc.manual
      ? "手动校准余额"
      : "可兑换里程";

  const plans = airEvents(acc);
  const next = plans[0];
  const nextText = next
    ? `${airShortDate(next.date)} · ${next.detail}${next.kind === "qualification" ? "，不影响可兑换余额。" : ""}`
    : "暂无已核实日期";
  const callout = acc.stale
    ? `<div class="airStaleBanner">${icon("info", 16)}<span>登录已失效。保留 ${acc.officialAt} 的余额与批次，尚未重新核实。</span></div>`
    : `<div class="callout">${acc.manual ? "已手动校准，兑换批次待核实。" : nextText}</div>`;

  const staleTag = acc.stale ? "（上次确认）" : "";
  const timeRows = acc.manual
    ? kv("手动校准", acc.calibratedAt) + kv("最后官方数据", acc.officialAt)
    : kv(acc.stale ? "上次确认" : "官方刷新", acc.officialAt);

  const planHtml = acc.stale
    ? '<div class="airPlanCard">登录失效，核实前不新增提醒。</div>'
    : `<div class="airPlanCard"><b>${muted ? "已静音 · 待办仍保留" : "提前 7 天、1 天 · 白天提醒"}</b>${plans.map((e) => `<p>${airShortDate(e.date)} ${e.title} · ${airPlanDates(e.date)}</p>`).join("") || "<p>暂无已核实到期计划。</p>"}</div>`;

  const qualMiles = acc.balances[1] === null ? "未刷新" : `${acc.balances[1]} 里${staleTag}`;
  const qualSegs = acc.balances[2] === null ? "未刷新" : `${acc.balances[2]} 航段${staleTag}`;
  const calibrateAction = acc.key === "cx" ? "calibrate:miles" : `calibrate:air:${acc.key}`;

  const info =
    callout +
    kv("会员等级", acc.tier) +
    kv("会员等级有效期", acc.tierExpiresAt + "（独立于定级考核截止日）") +
    kv("定级里程", qualMiles) +
    kv("定级航段", qualSegs) +
    timeRows +
    heading("到期与定级日程", button("validity:" + acc.key, "按类别筛选 " + icon("right", 13), "text")) +
    `<div class="airDetailCard">${acc.stale ? `<div class="airSnapshotNote">以下为 ${acc.officialAt} 快照记录，续签后核实</div>` : ""}${timelineBody}${missing ? `<div class="vMissing">${icon("info", 15)}${missing}</div>` : ""}${note ? `<div class="vFine">${note}</div>` : ""}</div>` +
    disclosure("提醒计划", planHtml, "airPlans") +
    (acc.stale
      ? ""
      : button(
          "mute:" + id,
          icon("bell", 15) + (muted ? "恢复此项提醒" : "静音此项提醒"),
          "text bottomlink",
        )) +
    heading(
      "归属与账户",
      button(
        "memberPeek:" + acc.key,
        (bankAccounts.length > 1 ? `账户速览（${bankAccounts.length} 个）` : "账户速览 ") + icon("right", 13),
        "text",
      ),
    ) +
    (db.cards?.[acc.key]
      ? menu("card:" + acc.key, logo(acc.bank), esc(cardName(acc.key)), db.cards[acc.key][3])
      : "");

  const actions =
    action(calibrateAction, "校准里程") +
    actButton("air", acc.stale ? "续签账户" : acc.key === "cx" ? "刷新里程" : "刷新账户");

  return sectionBody(
    d,
    recHeader(x, tag(states[x.status], statusTone(x.status))) +
      `<h1>${esc(acc.name)}</h1><div class="balance">${esc(acc.balances[0])} 里 <small>${balanceUnit}</small></div>${info}`,
    actions,
  );
}

function airResolveKey(d) {
  const accounts = airAllAccounts();
  const target = d.target;
  if (d.airDate && target && accounts[target]) return (d.airKey = target);
  if (
    d.airKey &&
    accounts[d.airKey] &&
    d.sheet === "memberPeek" &&
    d.org &&
    accounts[d.airKey].bank === d.org
  ) {
    return d.airKey;
  }
  if (target && accounts[target]) return (d.airKey = target);
  if (d.airKey && accounts[d.airKey]) return d.airKey;
  return (d.airKey = d.org === "cathaypacific" ? "cx" : "ca");
}

function airSummaryHtml(acc) {
  const rowsHtml = AIR_UNITS.map((unitName, i) => {
    const next = acc.rows.find((r) => r[1] === i);
    let sub = acc.uninitialized ? "尚未刷新官方余额与批次" : i ? "有效期未知" : "批次待核实";
    if (next) {
      const [date, , amount] = next;
      const near = acc.stale ? "" : airNearLabel(date);
      const detail = amount === null ? "本期考核截止" : `${airQty(i, amount)}${i ? " 不再计入" : " 到期"}`;
      sub = `${near ? `<span class="airNear">${near}</span> · ` : ""}${date.startsWith("2027") ? "明年 " : ""}${airDateLabel(date)} · ${detail}`;
    }
    const right = acc.balances[i] === null ? "未刷新" : `${acc.balances[i]} ${i === 2 ? "航段" : "里"}`;
    return button(
      "openMetric:" + (i + 1),
      `<div><b>${unitName}</b><small>${sub}</small></div><strong>${right}</strong>${icon("right", 13)}`,
      "vSummaryRow",
    );
  }).join("");
  return `<div class="vSummary">${rowsHtml}</div>${button("openMetric:0", "查看全部到期明细" + icon("right", 13), "vFull")}`;
}

function airValidityHtml(d, acc) {
  const filter = Number(d.metric) || 0;
  const { body, missing, note } = airRenderTimeline(acc, filter, d.airDate || "", d.airKind || "");
  const plan = filter === 0 ? airReminderSummary(acc, d.airDate || "") : "";
  return (
    `<div class="vTypes">${segment("metric", ["全部", ...AIR_UNITS], filter)}</div>` +
    `<div class="vList">${body}${missing ? `<div class="vMissing">${icon("info", 15)}${missing}</div>` : ""}</div>` +
    plan +
    (note ? `<div class="vFine">${note}</div>` : "")
  );
}

function airPositionMacPanel(d, root, acc, overlay, panel) {
  const anchor = d.org === acc.bank ? $(".memberLink", root) : null;
  if (!anchor) {
    overlay.classList.add("centered");
    overlay.style.removeProperty("--air-side");
    panel.style.removeProperty("left");
    panel.style.removeProperty("top");
    panel.style.removeProperty("--arrow");
    return;
  }
  overlay.classList.remove("centered");
  const sideWidth = $("aside.sidebar", root)?.offsetWidth || 0;
  overlay.style.setProperty("--air-side", `${sideWidth}px`);

  const box = root.getBoundingClientRect();
  const scale = box.width / root.offsetWidth || 1;
  const rect = anchor.getBoundingClientRect();
  const center = (rect.left + rect.width / 2 - box.left) / scale;
  const minLeft = sideWidth + 14;
  const maxLeft = Math.max(minLeft, root.offsetWidth - panel.offsetWidth - 14);
  const left = Math.min(Math.max(center - panel.offsetWidth / 2, minLeft), maxLeft);
  const top = (rect.bottom - box.top) / scale + 10;

  panel.style.left = `${left}px`;
  panel.style.top = `${top}px`;
  panel.style.setProperty("--arrow", `${Math.min(Math.max(center - left, 24), panel.offsetWidth - 24)}px`);
}

// Create or refresh in place .overlay > .sheet[role=dialog] for memberPeek / validity.
function showAirPanel(d) {
  if (d.sheet !== "memberPeek" && d.sheet !== "validity") return;
  const root = airRoot();
  if (!root) return;

  const key = airResolveKey(d);
  const acc = airAllAccounts()[key];
  const detail = d.sheet === "validity";
  if (detail && d.airDate) {
    const events = airGroupRows(acc.rows, Number(d.metric) || 0).get(d.airDate);
    if (!events || (d.airKind && !events.some((ev) => airEventKind(ev) === d.airKind))) d.metric = 0;
  }

  const bankAccounts = airAccountsForBank(acc.bank);
  const label = detail ? "到期明细" : "会员账户";
  const backBtn = detail
    ? d.panels.length
      ? tool("left", "panelBack", "返回上一级", 17)
      : tool("left", "backToAccount", "账户速览", 17)
    : logo(acc.bank);
  const headHtml =
    `<div class="vHead">${backBtn}<div class="grow"><b>${detail ? "到期明细" : esc(acc.name)}</b><small>${detail ? esc(acc.name) : `${acc.tier} · 有效期 ${acc.tierExpiresAt}`} · ${airTimeCaption(acc)}</small></div>${tool("close", "close", "关闭", 15)}</div>` +
    (bankAccounts.length > 1
      ? `<div class="airAccounts" role="tablist" aria-label="切换账户">${bankAccounts
          .map(
            (item) =>
              `<button data-action="airPick:${item.key}" role="tab" aria-selected="${item.key === acc.key}" class="${item.key === acc.key ? "on" : ""}">${esc(item.pickLabel)}</button>`,
          )
          .join("")}</div>`
      : "");

  const lostHtml = acc.stale
    ? `<div class="lostLogin">${icon("info", 16)}<span>登录失效，仅显示 ${acc.officialAt} 记录。</span>${button("air", "重新登录", "inlineLogin")}</div>`
    : "";

  const calibrateAction = acc.key === "cx" ? "calibrate:miles" : `calibrate:air:${acc.key}`;
  const footerHtml = detail
    ? ""
    : `<div class="vFooter">${db.cards?.[acc.key] ? button("card:" + acc.key, "账户资料", "text") : ""}${button(calibrateAction, "校准里程", "text")}${acc.stale ? "" : button("air", icon("reset", 14) + "刷新", "text")}</div>`;

  const bodyHtml = `${lostHtml}${detail ? airValidityHtml(d, acc) : airSummaryHtml(acc)}${footerHtml}`;

  let overlay = $(".overlay.peekOverlay", root);
  let panel = overlay ? $(".sheet.memberPanel", overlay) : null;

  if (!panel) {
    $(".overlay", root)?.remove();
    root.insertAdjacentHTML(
      "beforeend",
      `<div class="overlay peekOverlay"><section role="dialog" tabindex="-1" aria-label="${label}" class="sheet memberPanel${detail ? " validityBox" : ""}"><div class="peekClip"><div class="peekTop">${headHtml}</div><div class="peekBody scroll">${bodyHtml}</div></div></section></div>`,
    );
    overlay = $(".overlay.peekOverlay", root);
    panel = $(".sheet.memberPanel", overlay);
  } else {
    panel.setAttribute("aria-label", label);
    panel.classList.toggle("validityBox", detail);
    $(".peekTop", panel).innerHTML = headHtml;
    const bodyEl = $(".peekBody", panel);
    bodyEl.innerHTML = bodyHtml;
    bodyEl.scrollTop = 0;
  }

  airPositionMacPanel(d, root, acc, overlay, panel);

  if (detail && d.airDate) {
    const row = $(`[data-air-date="${d.airDate}"]`, panel);
    const bodyEl = $(".peekBody", panel);
    if (row && bodyEl) {
      const top = row.offsetTop - bodyEl.offsetTop - 16;
      if (top > 0) bodyEl.scrollTop = top;
    }
  }
}

function airlineAction(d, a, v) {
  switch (a) {
    case "openMetric":
      d.metric = Number(v) || 0;
      d.airDate = "";
      d.airKind = "";
      d.airFromPeek = true;
      d.sheet = "validity";
      showAirPanel(d);
      return true;
    case "metric":
      d.metric = Number(v) || 0;
      d.airDate = "";
      d.airKind = "";
      showAirPanel(d);
      return true;
    case "backToAccount":
      d.sheet = "memberPeek";
      d.airDate = "";
      d.airKind = "";
      d.airFromPeek = false;
      showAirPanel(d);
      return true;
    case "airPick":
      if (v && airAllAccounts()[v]) {
        d.airKey = v;
        d.target = v;
        d.airDate = "";
        d.airKind = "";
        showAirPanel(d);
      }
      return true;
    default:
      return false;
  }
}
