// Tracking phases, multi-month calendar, tracking views, and reminder sheet.
const DEMO_YEAR = 2026;
const DEMO_MONTH = 12;
const DEMO_DAY = 18;
const DEMO_NOW_LABEL = "2026-12-18 10:05";
const DEMO_MIN_PERSONAL = "2026-12-18T10:06";

const phases = ["待报名", "进行中", "待领取", "待发放", "历史"];
const CAL_WEEKDAYS = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"];

const isStopped = (id) => (db.stopped || []).includes(id);

const allTrackedIds = () => [...db.tracked, ...(db.stopped || []).filter((id) => !db.tracked.includes(id))];

function tripPastPhase() {
  if (!db.paid) return 3;
  const status = db.transfer || 0;
  if (status === 0) return 2;
  if (status === 1) return 3;
  return 4;
}

function hasUnsettled(id) {
  if (id === "trip") return tripPastPhase() !== 4;
  if (id === "coffee") return db.claim < 2;
  return false;
}

function calendarMonth(offset = 0) {
  const date = new Date(DEMO_YEAR, DEMO_MONTH - 1 + (Number(offset) || 0), 1);
  const year = date.getFullYear();
  const month = date.getMonth() + 1;
  const days = new Date(year, month, 0).getDate();
  // Monday-first grid offset: Mon=0 ... Sun=6.
  const lead = (date.getDay() + 6) % 7;
  return { year, month, days, lead, isCurrent: year === DEMO_YEAR && month === DEMO_MONTH };
}

function parseOfferDate(whenText) {
  if (!whenText) return null;
  const m = whenText.match(/^(?:(\d{4})[/-])?(\d{1,2})\/(\d{1,2})/);
  if (!m) return null;
  const month = +m[2];
  const day = +m[3];
  const year = m[1] ? +m[1] : month < 11 ? DEMO_YEAR + 1 : DEMO_YEAR;
  return { year, month, day };
}

function parsePersonalDate(raw) {
  if (!raw) return null;
  const m = raw.match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/);
  if (!m) return null;
  return { year: +m[1], month: +m[2], day: +m[3] };
}

function phase(id) {
  const stopped = isStopped(id);
  const fit = fitOf(id);
  if (id === "trip") {
    const past = tripPastPhase();
    if (stopped) return past === 4 ? [4] : [past, 4];
    return [1, past];
  }
  if (id === "coffee") {
    const current = [2, 3, 4][db.claim] ?? 4;
    if (stopped) return current === 4 ? [4] : [current, 4];
    return [current];
  }
  if (stopped) return [4];
  if (id === "market") {
    const joined = db.confirmed.includes(id);
    if (fit === 2) return joined ? [1] : [4];
    const nowOpen = !joined && !db.skipped.includes("now");
    const nextOpen = !db.skipped.includes("next");
    const active = nowOpen || nextOpen;
    return [...(active ? [0] : []), ...(joined ? [1] : []), ...(!active && !joined ? [4] : [])];
  }
  if (db.skipped.includes(id)) return [4];
  const joined = db.confirmed.includes(id);
  if (fit === 2 && !joined) return [4];
  return offers[id].manual && !joined ? [0] : [1];
}

function trackList(d) {
  const query = d?.query || "";
  const org = d?.org || "";
  const filter = d?.filter || [];
  return allTrackedIds().filter((id) => {
    const x = offers[id];
    if (!x || !live(id)) return false;
    if (!hasOrg(x, org)) return false;
    if (!matches(matchText(x), query)) return false;
    if (filter.length) return filter.some((f) => phase(id).includes(f));
    if (isStopped(id) && !hasUnsettled(id) && !query.trim()) return false;
    return true;
  });
}

function calendarEvents(d) {
  const scope = d || { month: 0, org: "", query: "", filter: [] };
  const { year, month } = calendarMonth(scope.month || 0);
  const filter = scope.filter || [];
  const raw = [];
  const pushEvent = (y, m, day, id, label, part, eventPhase) => {
    if (y !== year || m !== month) return;
    raw.push({ day, id, label, part, eventPhase });
  };

  if (isTrack("market")) {
    const fit = fitOf("market");
    const joined = db.confirmed.includes("market");
    if (!db.skipped.includes("now")) {
      if (joined) pushEvent(2026, 12, 18, "market", "已报名", "now", 1);
      else if (fit !== 2) pushEvent(2026, 12, 18, "market", fit === 1 ? "核对报名" : "本场报名", "now", 0);
    }
    if (!db.skipped.includes("next") && fit !== 2) {
      pushEvent(2026, 12, 25, "market", "下场开抢", "next", 0);
    }
  }

  if ((isTrack("coffee") || isStopped("coffee")) && db.claim === 0) {
    pushEvent(2026, 12, 19, "coffee", "领取截止", "claim", 2);
  }

  if (isTrack("trip") || isStopped("trip")) {
    const past = tripPastPhase();
    pushEvent(2026, 11, 30, "trip", "11 月达标", "old", past);
    if (!db.paid) pushEvent(2026, 12, 20, "trip", "预计发放", "old", 3);
    if (isTrack("trip")) {
      pushEvent(2026, 12, 31, "trip", "达标截止", "current", 1);
      pushEvent(2027, 1, 10, "trip", "领取截止", "current", 1);
    }
  }

  for (const id of db.tracked) {
    if (["market", "trip", "coffee"].includes(id)) continue;
    const x = offers[id];
    if (!x || db.skipped.includes(id)) continue;
    const fit = fitOf(id);
    const joined = db.confirmed.includes(id);
    if (fit === 2 && !joined) continue;

    if (id === "fly") {
      if (!joined) {
        pushEvent(2026, 12, 22, id, fit === 1 ? "核对登记" : "登记截止", "current", 0);
      }
      pushEvent(2027, 1, 31, id, "飞行截止", "current", joined ? 1 : 0);
    } else {
      const parsed = parseOfferDate(x.when);
      if (parsed) {
        const evPhase = x.manual && !joined ? 0 : 1;
        const label = x.manual && !joined ? (fit === 1 ? "核对截止" : "报名截止") : "截止";
        pushEvent(parsed.year, parsed.month, parsed.day, id, label, "current", evPhase);
      }
    }
  }

  // Project active personal reminders for ALL tracked offers (including market, trip, coffee).
  for (const id of db.tracked) {
    if (!hasActivePersonal(id)) continue;
    const pDate = parsePersonalDate(db.personal[id].time);
    if (!pDate || pDate.year !== year || pDate.month !== month) continue;
    const part = id === "market" ? "now" : id === "coffee" ? "claim" : "current";
    pushEvent(pDate.year, pDate.month, pDate.day, id, "个人提醒", part, phase(id)[0]);
  }

  return raw
    .filter((e) => {
      const x = offers[e.id];
      if (!x || !live(e.id)) return false;
      if (!hasOrg(x, scope.org)) return false;
      if (!matches(matchText(x), scope.query || "")) return false;
      if (filter.length && !filter.includes(e.eventPhase)) return false;
      return true;
    })
    .sort((a, b) => a.day - b.day)
    .map((e) => [e.day, e.id, e.label, e.part]);
}

function primaryPhase(d, id) {
  const ps = phase(id);
  if (d.filter?.length) {
    const matched = ps.find((p) => d.filter.includes(p));
    if (matched !== undefined) return matched;
  }
  if (id === "market" && db.confirmed.includes(id) && !isStopped(id)) return 1;
  return ps[0];
}

function phaseTone(p, joined = false) {
  if (p === 0 || p === 2) return "warm";
  if (p === 4) return "muted";
  if (p === 1 && joined) return "positive";
  return "blue";
}

function tripPastSummary() {
  if (!db.paid) return "待发放";
  return ["待领取", "已领取，待发放", "已到账"][db.transfer || 0] || "已到账";
}

function trackRow(d, id) {
  const x = offers[id];
  const stopped = isStopped(id);
  const fit = fitOf(id);
  const joined = db.confirmed.includes(id);
  const p = primaryPhase(d, id);
  let info = x.period;
  let detail = x.when;
  let extra = "";
  let quick = "";
  let badges = "";

  if (id === "trip") {
    const pastPhase = tripPastPhase();
    const pastLabel = tripPastSummary();
    if (stopped) {
      info = `12 月 · 已记 ${db.quant} / 5 笔（已停止）`;
      detail =
        pastPhase !== 4 ? `11 月奖励${pastLabel} · 停止跟踪不删除未结奖励` : "11 月奖励已结清 · 已归档";
      badges =
        pastPhase !== 4
          ? `<span class="tagGroup">${tag(phases[pastPhase], phaseTone(pastPhase))}${tag("已停止", "muted")}</span>`
          : tag("已停止", "muted");
    } else {
      info = `12 月 · 已记 ${db.quant} / 5 笔`;
      detail = `截至 12/${db.cutoff} · 12/31 达标截止`;
      quick = action("progress", "记进度");
      badges = tag(phases[p], phaseTone(p, true));
    }
    if (pastPhase !== 4 || (d.filter || []).includes(4) || stopped) {
      extra = button("past", `11 月 · 2 次接送机资格${pastLabel}` + icon("right", 12), "previous");
    }
  } else if (id === "market") {
    const skipNow = db.skipped.includes("now");
    const skipNext = db.skipped.includes("next");
    if (stopped) {
      info = joined ? "12/18 已报名（已停止后续跟踪）" : skipNow ? "12/18 已跳过" : "已停止后续跟踪";
      detail = "已保留历史记录，不安排后续场次";
      badges = tag("已停止", "muted");
    } else if (fit === 2 && !joined) {
      info = "当前判为不适用";
      detail = "已停止新增报名任务";
      badges = tag("不适用", "muted");
    } else {
      info = joined
        ? "12/18 已报名"
        : skipNow
          ? "12/18 已跳过"
          : fit === 1
            ? `<span class="fitHint">资格待核对 · ${db.fit[id] === undefined ? x.match : "待确认"}</span>`
            : "今天 12:00 报名截止";
      detail = skipNext ? "12/25 场已跳过" : "下场 12/25 · 10:00 开抢";
      if (!joined && !skipNow) {
        quick = fit === 1 ? action("fit:market", "核对资格") : action("confirm:market", "我已报名");
      }
      const label = skipNow && skipNext && !joined ? "已跳过" : fit === 1 && !joined ? "待核对" : phases[p];
      badges = tag(label, skipNow && skipNext && !joined ? "muted" : phaseTone(p, joined));
    }
  } else if (id === "coffee") {
    info = ["¥25 咖啡券资格 · 待领取", "已领取，尚未到账", "已确认到账 · ¥25 咖啡券"][db.claim];
    detail =
      db.claim === 0
        ? (stopped ? "已停止后续跟踪 · " : "") + "明天 18:00 领取截止"
        : db.claim === 1
          ? "发放日期未公布 · 12 月期"
          : "01/15 使用截止 · 12 月期";
    if (stopped) {
      badges =
        db.claim < 2
          ? `<span class="tagGroup">${tag(phases[db.claim === 0 ? 2 : 3], db.claim === 0 ? "warm" : "blue")}${tag("已停止", "muted")}</span>`
          : tag("已停止", "muted");
    } else {
      badges = tag(db.claim === 2 ? "已到账" : phases[p], db.claim === 2 ? "positive" : phaseTone(p));
    }
    if (db.claim === 0) quick = action("direct:2:claim", "去领取");
  } else if (stopped) {
    info = `${x.period}${joined ? " · 已报名" : db.skipped.includes(id) ? " · 已跳过" : ""}`;
    detail = "已停止后续跟踪 · 保留历史记录";
    badges = tag("已停止", "muted");
  } else if (db.skipped.includes(id)) {
    info = `${x.period} · 已跳过`;
    detail = x.when;
    quick = action("resume:" + id, "恢复");
    badges = tag("已跳过", "muted");
  } else if (fit === 2 && !joined) {
    info = "当前判为不适用";
    detail = `不新增报名任务 · ${x.when}`;
    badges = tag("不适用", "muted");
  } else if (fit === 1 && !joined) {
    info = `<span class="fitHint">资格待核对 · ${db.fit[id] === undefined ? x.match : "待确认"}</span>`;
    detail = x.when;
    quick = action("fit:" + id, "核对资格");
    badges = tag(x.manual ? "待核对" : phases[p], "warm");
  } else if (joined) {
    info = `${x.period} · 已报名`;
    detail = x.when;
    badges = tag("进行中", "positive");
  } else {
    info = x.period;
    detail = x.when;
    if (x.manual) quick = action("confirm:" + id, "我已报名");
    badges = tag(phases[p], phaseTone(p));
  }

  return `<div class="item trackrow ${stopped ? "stopped " : ""}${!narrow() && d.selected === id ? "selected" : ""}" data-action="select:${id}" data-track="${id}" tabindex="0">${logo(x.bank)}<div class="grow"><div class="meta">${issuers[x.bank]}<div class="grow"></div>${badges}</div><div class="benefit">${esc(x.name)}</div><div class="between"><span>${info}</span>${quick}</div><div class="desc">${detail}</div>${extra}</div></div>`;
}

function calendarEventSub(e) {
  const [, id, label, part] = e;
  const x = offers[id];
  if (label === "个人提醒" && db.personal[id]?.time) {
    return `个人提醒 · ${db.personal[id].time.replace("T", " ").slice(5)}`;
  }
  if (id === "trip" && part === "old") {
    return !db.paid ? `${label} · 11 月期 · 仅供参考` : `${label} · 11 月期`;
  }
  if (id === "market") {
    return `${label} · ${part === "next" ? "12/25" : "12/18"} 周五场`;
  }
  if (id === "trip" && part === "current") {
    return `${label} · 12 月期`;
  }
  if (fitOf(id) === 1 && !db.confirmed.includes(id)) {
    return `${label} · 资格待核对`;
  }
  return `${label} · ${x.period}`;
}

function calendarDayAriaLabel(year, month, day, isToday, dayEvents) {
  const weekday = CAL_WEEKDAYS[new Date(year, month - 1, day).getDay()];
  const parts = [`${year} 年 ${month} 月 ${day} 日`, weekday];
  if (isToday) parts.push("今天");
  if (!dayEvents.length) {
    parts.push("无安排");
  } else {
    const summary = dayEvents
      .map(([, id, label]) => `${offers[id].name} ${label}${label === "预计发放" ? "（仅供参考）" : ""}`)
      .join("；");
    parts.push(`${dayEvents.length} 项安排：${summary}`);
  }
  return parts.join("，");
}

function calendar(d) {
  const { year, month, days, lead, isCurrent } = calendarMonth(d.month || 0);
  const activeDay = Math.min(Math.max(1, d.day || 1), days);
  const events = calendarEvents(d);
  const selected = events.filter((e) => e[0] === activeDay);
  const filterNote = d.filter?.length
    ? `<div class="calFilterBar"><span>已按「${d.filter.map((f) => phases[f]).join("、")}」筛选 · 本月 ${events.length} 项</span>${button("filter:0", "显示全部", "text")}</div>`
    : "";

  const cells = Array.from({ length: days }, (_, j) => {
    const n = j + 1;
    const isToday = isCurrent && n === DEMO_DAY;
    const isActive = n === activeDay;
    const dayEvents = events.filter((t) => t[0] === n);
    const first = dayEvents[0];
    let badge = "";
    if (first) {
      const isInfo = dayEvents.every((ev) => ev[2] === "预计发放");
      const text = dayEvents.length > 1 ? `${first[2]} +${dayEvents.length - 1}` : first[2];
      badge = `<span class="${isInfo ? "infoDay" : ""}">${esc(text)}</span>`;
    }
    const cls = `${isActive ? "chosen " : ""}${isToday ? "today" : ""}`;
    const aria = esc(calendarDayAriaLabel(year, month, n, isToday, dayEvents));
    return `<button data-action="day:${n}" class="${cls}" aria-label="${aria}" title="${aria}" aria-pressed="${isActive}"${isToday ? ' aria-current="date"' : ""}><b>${n}</b>${badge}</button>`;
  }).join("");

  const agenda =
    selected
      .map((e) => {
        const x = offers[e[1]];
        const sub = calendarEventSub(e);
        const aria = `${month} 月 ${activeDay} 日，${orgName(x)}，${x.name}，${sub}`;
        return button(
          "event:" + e[1] + ":" + e[3],
          `<span class="leading">${logo(x.bank)}</span><span class="grow"><b>${esc(x.name)}</b><small>${sub}</small></span>${icon("right", 14)}`,
          "menurow",
          esc(aria),
        );
      })
      .join("") ||
    `<p class="dim">${d.filter?.length ? "当前状态筛选下，这天没有安排。" : "这天没有安排。"}</p>`;

  return `<div class="calendar"><div class="between calHead"><div class="calNavGroup">${button("month:-1", icon("left", 15), "calNav", "上个月")}<b class="calMonthLabel">${year} 年 ${month} 月</b>${button("month:1", icon("right", 15), "calNav", "下个月")}</div>${button("today", "今天", "text")}</div>${filterNote}<div class="month" role="group" aria-label="${year} 年 ${month} 月日历">${[..."一二三四五六日"].map((w) => `<small aria-hidden="true">${w}</small>`).join("")}${"<span></span>".repeat(lead)}${cells}</div>${heading(`${month} 月 ${activeDay} 日${isCurrent && activeDay === DEMO_DAY ? " · 今天" : ""}`)}${agenda}</div>`;
}

function periodBlock(d, key, t, state, html) {
  return `<section class="period ${d.part === key ? "focus" : ""}" data-part="${key}"><div class="between"><b>${t}</b>${state}</div>${html}</section>`;
}

function trackDetail(d, id) {
  const x = offers[id];
  const stopped = isStopped(id);
  const fit = fitOf(id);
  const joined = db.confirmed.includes(id);
  let content = "";

  if (id === "market") {
    content = ["now", "next"]
      .map((k, j) => {
        const dayText = j ? "12/25" : "12/18";
        const skip = db.skipped.includes(k);
        const done = !j && joined;
        let state;
        let body;
        if (stopped) {
          state = tag(done ? "已报名" : skip ? "已跳过" : "已停止", done ? "positive" : "muted");
          body = `<p>${done ? "已保留 12/18 场报名记录，后续场次已停止跟踪。" : skip ? `${dayText} 场已跳过。` : `已停止后续跟踪，不再安排 ${dayText} 场。`}</p>`;
        } else if (skip) {
          state = tag("已跳过", "muted");
          body = `<p>10:00 开抢 · 12:00 报名截止</p><div class="inlineactions">${action("resume:" + k, `恢复 ${dayText} 场`)}</div>`;
        } else if (done) {
          state = tag("已报名", "positive");
          body = `<p>10:00 开抢 · 12:00 报名截止</p><p>仅确认 12/18 场报名，尚未确认达标。</p>`;
        } else if (fit === 2) {
          state = tag("不适用", "muted");
          body = `<p>当前判为不适用，已停止新增 ${dayText} 场报名任务。</p><div class="inlineactions">${action("fit:market", "调整资格")}</div>`;
        } else if (fit === 1 && !j) {
          state = tag("待核对", "warm");
          body = `<p>资格待核对 · 请先确认条件再报名 12/18 场。</p><div class="inlineactions">${action("evidence:market", "核对条件")}${action("fit:market", "调整资格")}${button("skip:now", "跳过 12/18 场", "text")}</div>`;
        } else {
          state = tag(j ? "尚未开放" : "报名中", "warm");
          body = `<p>10:00 开抢 · 12:00 报名截止</p><div class="inlineactions">${j ? "" : actButton("open:" + id, "打开报名页", true) + action("confirm:" + id, "我已报名 12/18 场")}${button("skip:" + k, `跳过 ${dayText} 场`, "text")}</div>`;
        }
        return periodBlock(d, k, `${dayText} 周五场`, state, body);
      })
      .join("");
  } else if (id === "trip") {
    const pastPhase = tripPastPhase();
    const pastState = !db.paid
      ? tag("待发放", "blue")
      : [tag("待领取", "warm"), tag("待发放", "blue"), tag("已到账", "positive")][db.transfer || 0];
    const pastBody = !db.paid
      ? `<h3>2 次接送机资格</h3><p>预计 12/20 发放 · 正常等待，不是最晚承诺日。</p>${action("paid", "确认已到账")}`
      : (db.transfer || 0) === 0
        ? `<h3>2 次接送机资格</h3><p>已获得领取资格，尚未领取，可在卡包前往处理。</p>${action("direct:2:transfer", "查看权益")}`
        : db.transfer === 1
          ? `<h3>2 次接送机资格</h3><p>已领取，等待服务实际到账，可在卡包查看。</p>${action("direct:2:transfer", "查看权益")}`
          : `<h3>2 次接送机资格</h3><p>已确认到账，可在卡包查看可用服务。</p>${action("direct:2:transfer", "查看权益")}`;
    const oldBlock = periodBlock(d, "old", "11 月期 · 已达标", pastState, pastBody);
    const currentBlock = stopped
      ? periodBlock(
          d,
          "current",
          "12 月期 · 已停止后续跟踪",
          tag("已停止", "muted"),
          `<p>已记 ${db.quant} / 5 笔（截至 12/${db.cutoff}）· 停止跟踪不撤销已完成报名，不删除历史记录。</p>`,
        )
      : periodBlock(
          d,
          "current",
          "12 月期 · 已报名",
          tag("进行中", "positive"),
          `<h2>${db.quant} / 5 笔</h2><p>截至 12/${db.cutoff} · 每笔满 ¥500 · 12/31 达标截止，次年 1/10 前领取</p>${db.quant >= 5 ? "<p>个人记录达到目标，等待官方确认。</p>" : ""}${action("progress", "记录进度")}`,
        );
    content =
      (stopped && pastPhase !== 4 ? oldBlock + currentBlock : currentBlock + oldBlock) +
      disclosure("12 月进度记录", db.progressLog.map((s) => `<p>${s}</p>`).join(""), "logs");
  } else if (id === "coffee") {
    const stateTag = [tag("待领取", "warm"), tag("待发放", "blue"), tag("已到账", "positive")][db.claim];
    const body =
      db.claim === 0
        ? `<p>仅有资格，尚未领取 · 领取期限 12/19 18:00。</p><div class="inlineactions">${actButton("open:coffee", "打开领取页", true)}${action("claim", "我已领取")}${action("direct:2:claim", "查看卡包记录")}</div>`
        : db.claim === 1
          ? `<p>已领取，尚未确认到账 · 发放日期未公布（原领取期限 12/19 18:00）。</p><div class="inlineactions">${actButton("grant", "确认已到账")}${action("direct:2:claim", "查看卡包记录")}</div>`
          : `<p>已确认到账 · 冬日咖啡券 ¥25，尾号 6201，01/15 使用截止（原领取期限 12/19 18:00）。</p><div class="inlineactions">${actButton("direct:2:claim", "查看权益")}</div>`;
    content = periodBlock(d, "claim", "12 月期", stateTag, body);
  } else {
    const skipped = db.skipped.includes(id);
    let state;
    let body;
    if (stopped) {
      state = tag(joined ? "已报名 · 已停止" : skipped ? "已跳过 · 已停止" : "已停止", "muted");
      body = `<p>${x.rule}</p><p>${joined ? "已保留本期报名记录。" : ""}已停止后续跟踪，不安排新提醒。</p>`;
    } else if (skipped) {
      state = tag("已跳过", "muted");
      body = `<p>${x.rule}</p><p>${x.when}</p><div class="inlineactions">${action("resume:" + id, `恢复${x.period}`)}</div>`;
    } else if (fit === 2 && !joined) {
      state = tag("不适用", "muted");
      body = `<p>当前判为不适用，已停止新增报名任务。</p><p>${x.when}</p><div class="inlineactions">${action("fit:" + id, "调整资格")}</div>`;
    } else if (fit === 1 && !joined) {
      state = tag("资格待核对", "warm");
      body = `<div class="callout">资格待核对 · ${db.fit[id] === undefined ? x.match : "待确认"}<br>${x.why}</div><p>${x.rule}</p><p>${x.when}</p><div class="inlineactions">${action("evidence:" + id, "核对条件")}${action("fit:" + id, "调整资格")}${x.manual ? button("skip:" + id, `跳过${x.period}`, "text") : ""}</div>`;
    } else if (joined) {
      state = tag("已报名", "positive");
      body = `<p>${x.rule}</p><p>已完成本期报名，尚未确认达标 · ${x.term}</p><div class="inlineactions">${action("open:" + id, "查看活动页")}</div>`;
    } else if (x.manual) {
      state = tag("待报名", "warm");
      body = `<p>${x.rule}</p><p>${x.when}</p><div class="inlineactions">${actButton("open:" + id, x.entry, true)}${action("confirm:" + id, "我已报名")}${button("skip:" + id, `跳过${x.period}`, "text")}</div>`;
    } else {
      state = tag("进行中", "blue");
      body = `<p>${x.rule}</p><p>${x.when}</p><div class="inlineactions">${action("open:" + id, x.entry)}</div>`;
    }
    content = periodBlock(d, "current", x.period, state, body);
  }

  const subtitle =
    x.bank === "manual" && !db.edits[id] && x.value === x.name
      ? `手动记录 · ${x.pace}`
      : `${esc(db.edits[id] || x.value)} · ${x.pace}`;
  const stoppedBanner = stopped
    ? `<div class="callout stoppedNote">已停止后续跟踪 · 不撤销已完成报名，保留历史记录和未结奖励。如需继续未来场次，可手动恢复跟踪。</div>`
    : "";
  const headerAction = stopped ? tag("已停止", "muted") : tool("dots", "trackMenu:" + id, "跟踪操作");
  const remActive = reminderLevel(id) !== "关" || hasActivePersonal(id);
  const bottomActions = stopped
    ? action("direct:0:" + id, "查看原活动") + action("track:" + id, "恢复跟踪", "primary")
    : action("direct:0:" + id, "查看原活动") +
      (id === "coffee"
        ? action("direct:2:claim", "查看权益")
        : action(
            "reminder:" + id,
            icon("bell", 17) + "提醒 · " + reminderSummaryLabel(id),
            remActive ? "primary" : "neutral",
          ));

  return sectionBody(
    d,
    recHeader(x, headerAction) +
      `<h1>${esc(x.name)}</h1><p>${subtitle}</p>${stoppedBanner}${content}<p class="fine">${x.limit}</p>`,
    bottomActions,
  );
}

function reminderSheet(d, id) {
  const x = offers[id];
  const stopped = isStopped(id);
  const fit = fitOf(id);
  const joined = db.confirmed.includes(id);
  const level = reminderLevel(id);
  const levels = id === "market" && !db.skipped.includes("next") && fit !== 1 ? ["关", "开", "必抢"] : ["关", "开"];
  const p = db.personal[id];

  if (stopped) {
    return (
      `<h3>${esc(x.name)}</h3>` +
      helpText(`${x.period} · ${x.when}`) +
      `<div class="callout">已停止后续跟踪，未执行的官方与个人提醒计划已清理。</div>` +
      primary("track:" + id, "恢复跟踪")
    );
  }

  if (fit === 2 && !joined && id !== "coffee" && id !== "trip") {
    return (
      `<h3>${esc(x.name)}</h3>` +
      helpText(`${x.period} · ${x.when}`) +
      `<div class="callout">当前判为不适用，已停止新增报名提醒。</div>` +
      `<div class="inlineactions">${action("fit:" + id, "调整资格")}</div>` +
      helpText("调整为适用后，可重新安排该活动的官方提醒。")
    );
  }

  let available = true;
  let unavailableReason = "";
  let autoPlan = "";
  const hasOfficialPlan = x.bank !== "manual";

  if (id === "market") {
    const nowOpen = !db.skipped.includes("now") && !joined && fit !== 2;
    const nextOpen = !db.skipped.includes("next") && fit !== 2;
    available = nowOpen || nextOpen;
    if (!available) {
      unavailableReason = fit === 2 ? "当前判为不适用，不安排后续场次报名提醒。" : "本期没有剩余可提醒场次。";
    } else if (nowOpen && nextOpen) {
      autoPlan = "今天 11:00 · 12/18 场报名截止前 1 小时<br>12/25 09:50 · 12/25 场开抢前 10 分钟";
    } else if (nowOpen) {
      autoPlan = "今天 11:00 · 12/18 场报名截止前 1 小时（12/25 场已跳过，无未来开抢提醒）";
    } else {
      autoPlan = "12/25 09:50 · 12/25 场开抢前 10 分钟";
    }
  } else if (id === "coffee") {
    return (
      `<h3>${esc(x.name)}</h3>` +
      helpText("冬日咖啡礼的领取资格在卡包独立提醒与静音，不在跟踪页重复设置。") +
      primary("direct:2:claim", "前往卡包管理提醒")
    );
  } else if (id === "trip") {
    autoPlan = "12/30 白天 · 12 月期达标截止前 1 个自然日（11 月预计发放不发催促提醒）";
  } else if (db.skipped.includes(id)) {
    available = false;
    unavailableReason = "本期已跳过，不安排自动提醒。";
  } else if (!hasOfficialPlan) {
    autoPlan = "";
  } else if (joined) {
    autoPlan =
      id === "fly"
        ? "已完成登记 · 2027/01/30 白天（飞行截止前 1 个自然日）"
        : "已完成本期报名 · 截止前 1 个自然日白天提醒";
  } else if (x.when.includes(":")) {
    autoPlan = "截止前 1 天、1 小时";
  } else {
    autoPlan = "仅日期 · 提前 1 个自然日，白天提醒";
  }

  const fitNotice =
    fit === 1 && !joined && hasOfficialPlan
      ? `<div class="callout">资格待核对 · 请先确认条件，已按防漏策略安排提醒</div><div class="inlineactions">${action("evidence:" + id, "核对条件")}${action("fit:" + id, "调整资格")}</div>`
      : "";

  const deviceLine =
    level === "必抢" ? "Mac 时效提醒 · 免打扰期间按时提醒" : "Mac 本地通知 · 遵守免打扰时段";

  const officialSection = hasOfficialPlan
    ? heading("官方规则提醒") +
      (available ? segment("level", levels, Math.max(0, levels.indexOf(level))) : helpText(unavailableReason)) +
      (available && level !== "关" ? `<div class="callout">${autoPlan}<br>${deviceLine}</div>` : "")
    : helpText("手动跟踪暂无官方规则时间，可直接设置个人提醒时间。");

  // Additive personal reminder block: independent of db.rem[id], preserved when official is Off.
  const personalStatus = p?.time
    ? `<div class="callout personalStatus"><b>个人提醒 · ${esc(p.time.replace("T", " "))}</b>${tag(p.enabled ? "已开启" : "已暂停", p.enabled ? "positive" : "muted")}<div class="inlineactions">${action("togglePersonal:" + id, p.enabled ? "暂停个人时间" : "开启个人时间", "secondary")}${button("clearPersonal:" + id, "清除个人时间", "text dangerText")}</div></div>`
    : "";

  const personalForm =
    personalStatus +
    `<label class="input">我的个人提醒时间（与官方规则叠加，互不覆盖）<input id="personal" type="datetime-local" min="${DEMO_MIN_PERSONAL}" value="${esc(p?.time || "")}" autocomplete="off"></label>` +
    helpText(`示例当前时间 ${DEMO_NOW_LABEL}（北京时间），需晚于当前时间。关闭官方提醒不会删除个人时间。`) +
    primary("personal:" + id, p?.time ? "更新个人时间" : "保存并开启个人时间");

  const personalSection = available
    ? hasOfficialPlan
      ? `<details class="sheetDetails" data-section="personalEdit"${p?.time ? " open" : ""}><summary>自定义个人时间 ${p?.time ? tag(p.enabled ? "已开启" : "已保存", p.enabled ? "blue" : "muted") : ""}${icon("right", 14)}</summary><div class="disclosed">${personalForm}</div></details>`
      : heading("自定义个人时间") + personalForm
    : "";

  return (
    `<h3>${esc(x.name)}</h3>` +
    helpText(`${x.period} · ${x.when}`) +
    fitNotice +
    officialSection +
    personalSection +
    helpText("示例仅预览安排。官方与个人提醒相互独立；仅在停止跟踪时清理未执行的个人提醒。")
  );
}
