// The two devices share fixtures while connected. Keep offline edits in a
// separate copy and apply only non-conflicting fields on simulated reconnect.
let library = db;
const notices = new WeakMap();
const undoEntries = new WeakMap();
const focusOrigins = new WeakMap();
const isAccountPanel = (key) => ["memberPeek", "validity"].includes(key);
const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);
function onDevice(d, fn) {
  const previous = db;
  db = d.phone && detached ? detached.local : library;
  try {
    return fn();
  } finally {
    db = previous === library || previous === detached?.local ? previous : library;
  }
}
function changes(before, after, path = []) {
  if (equal(before, after)) return [];
  // A card tuple has fixed fields. Editing the region must not also patch its suffix.
  if (path[0] === "cards" && path.length === 2 && before && after) {
    return before.flatMap((value, index) => changes(value, after[index], [...path, index]));
  }
  if (
    before &&
    after &&
    typeof before === "object" &&
    typeof after === "object" &&
    !Array.isArray(before) &&
    !Array.isArray(after)
  ) {
    return [...new Set([...Object.keys(before), ...Object.keys(after)])].flatMap((k) =>
      changes(before[k], after[k], [...path, k]),
    );
  }
  return [{ path, before: structuredClone(before), after: structuredClone(after) }];
}
// These lists represent membership, unlike the balance and progress ledgers.
const recordLists = new Set([
  "used",
  "skipped",
  "confirmed",
  "order",
  "tracked",
  "stopped",
  "favorites",
  "mute",
  "hidden",
  "trash",
  "custom",
]);
function mergeMembership(current, from, to) {
  const id = (item) => item.id ?? item;
  const index = (items) => new Map(items.map((item) => [id(item), item]));
  const old = index(from),
    desired = index(to),
    live = index(current);
  for (const [key, item] of old) {
    if (desired.has(key)) continue;
    if (live.has(key) && !equal(live.get(key), item)) return null;
    live.delete(key);
  }
  // Insert adjacent to the original successor; never replace unrelated peer rows.
  const result = [...live.values()];
  for (let i = to.length - 1; i >= 0; i--) {
    const key = id(to[i]);
    if (old.has(key)) continue;
    if (live.has(key)) {
      if (!equal(live.get(key), to[i])) return null;
      continue;
    }
    const next = to.slice(i + 1).find((item) => live.has(id(item)));
    const at = next === undefined ? result.length : result.findIndex((item) => id(item) === id(next));
    result.splice(at, 0, to[i]);
    live.set(key, to[i]);
  }
  return result;
}
function applyChanges(target, edits, reverse = false) {
  const patches = [];
  for (const { path, before, after } of edits) {
    const parent = path.slice(0, -1).reduce((obj, k) => obj?.[k], target),
      key = path.at(-1);
    if (!parent) return false;
    const from = reverse ? after : before;
    let to = reverse ? before : after;
    if (equal(parent[key], to)) continue;
    if (!equal(parent[key], from)) {
      if (path.length !== 1 || !recordLists.has(key)) return false;
      to = mergeMembership(parent[key], from, to);
      if (!to) return false;
    }
    patches.push({ parent, key, to });
  }
  for (const { parent, key, to } of patches) {
    if (to === undefined) delete parent[key];
    else parent[key] = structuredClone(to);
  }
  return true;
}
function disconnect() {
  if (!detached) detached = { base: structuredClone(library), local: structuredClone(library) };
}
function pendingEdits(d) {
  return d.phone && detached
    ? changes(detached.base, detached.local).filter((edit) => edit.path[0] !== "sync").length
    : 0;
}
function reconnect(d) {
  if (detached) {
    const edits = changes(detached.base, detached.local).filter((edit) => edit.path[0] !== "sync");
    const merged = structuredClone(library);
    if (
      !applyChanges(merged, edits) ||
      merged.tracked.some((id) => merged.stopped.includes(id)) ||
      merged.confirmed.some((id) => merged.skipped.includes(id === "market" ? "now" : id))
    )
      return notify(d, "两端有冲突，保留本机记录，暂不合并");
    library = merged;
  }
  detached = null;
  db = library;
  library.sync = true;
  phone.offline = false;
  if (scenario === "offline") scenario = "normal";
  render();
  notify(d, "已恢复模拟同步");
}
function dismissNotice(d) {
  clearTimeout(notices.get(d));
  $(".toast", rootFor(d))?.remove();
  undoEntries.delete(d);
}
function notify(d, text, a = "", caption = "撤销") {
  const root = rootFor(d);
  clearTimeout(notices.get(d));
  $(".toast", root)?.remove();
  root.insertAdjacentHTML(
    "beforeend",
    `<div class="toast glass" role="status">${icon("check", 16)}${esc(text)}${a ? button(a, caption, "text") : ""}</div>`,
  );
  notices.set(
    d,
    setTimeout(() => {
      $(".toast", root)?.remove();
      undoEntries.delete(d);
    }, 6500),
  );
}
function change(d, fn, msg, after) {
  const before = structuredClone(db);
  const view = {
    status: d.status,
    selected: d.selected,
    detail: d.detail,
    source: d.source,
    space: d.space,
    part: d.part,
  };
  fn();
  const edits = changes(before, db);
  const returnToAccount =
    d.panels.some((panel) => isAccountPanel(panel.sheet)) && ["card", "calibrate"].includes(d.sheet);
  close(d, !returnToAccount);
  if (after) after();
  const newlyTracked = db.tracked.filter((id) => !before.tracked.includes(id) && !db.confirmed.includes(id));
  undoEntries.set(d, { edits, view, newlyTracked });
  render();
  notify(d, msg, edits.length ? "undo" : "");
}
function undo(d) {
  const op = undoEntries.get(d);
  if (!op) return;
  undoEntries.delete(d);
  if (op.newlyTracked.some((id) => db.confirmed.includes(id)))
    return notify(d, "已确认报名，保留跟踪。可在跟踪中停止后续安排。");
  // An award that has since been claimed or consumed must not be withdrawn by an old toast.
  const advanced = op.edits.some(
    ({ path }) =>
      (path[0] === "paid" && db.transfer > 0) || (path[0] === "claim" && db.used.includes("claim")),
  );
  if (advanced || !applyChanges(db, op.edits, true)) return notify(d, "记录已变化，未覆盖新内容");
  if (op.view.space === d.space) Object.assign(d, op.view);
  render();
  notify(d, "已撤销");
}
function remember() {
  for (const d of [mac, phone]) {
    const l = $(".listing", rootFor(d));
    if (l) d.scroll = l.scrollTop;
  }
}
// A still-open confirmation is not permission to overwrite newer facts.
function validPanel(d) {
  const id = d.target;
  switch (d.sheet) {
    case "memberPeek":
    case "validity":
      return !!db.cards[d.airKey || id];
    case "progress":
      return live("trip") && isTrack("trip");
    case "paid":
      return live("trip") && !db.paid;
    case "trackMenu":
      return live(id) && (isTrack(id) || db.stopped.includes(id));
    case "markUsed":
    case "credential":
      return benefit(id)?.status === 1 && !!benefit(id).code;
    case "confirm":
      return canEnroll(id);
    case "claim":
      return db.claim === 0;
    case "grant":
      return db.claim === 1;
    case "transferClaim":
      return db.paid && db.transfer === 0;
    case "transferGrant":
      return db.paid && db.transfer === 1;
    case "bind":
      return db.receipts;
    case "stop":
    case "reminder":
      return isTrack(id) && live(id);
    case "use":
      return db.pool > 0;
    case "card":
      return !!db.cards[id];
    default:
      return true;
  }
}
function canEnroll(id) {
  return (
    !!offers[id]?.manual &&
    live(id) &&
    isTrack(id) &&
    fitOf(id) === 0 &&
    !db.confirmed.includes(id) &&
    !db.skipped.includes(id === "market" ? "now" : id)
  );
}
function focusPanel(d, retained = false) {
  const root = rootFor(d),
    overlay = $(".overlay", root);
  if (!overlay) return;
  if (retained) overlay.classList.add("retained");
  if (root.hidden || root.closest("[hidden]") || (current !== d && !root.contains(document.activeElement)))
    return;
  const input = $("input,textarea", overlay);
  const first = input || $("button:not(.grab):not([disabled]),select", overlay);
  first?.focus({ preventScroll: true });
  if (input?.id === "q") input.setSelectionRange(input.value.length, input.value.length);
}
function triggerFor(d) {
  return document.activeElement.closest("[data-action]")?.dataset.action || "";
}
function restoreFocus(d, action) {
  const root = rootFor(d);
  const target =
    (action && $(`[data-action="${CSS.escape(action)}"]`, root)) ||
    $(".item.selected", root) ||
    $(".article button,.listing .item,.icon", root);
  if (current === d) target?.focus({ preventScroll: true });
}
// Keep the record seen on entry separate from the values in a live editor.
function formSnapshot(key, id) {
  if (key === "card") return { tail: db.cards[id]?.[2], region: db.cards[id]?.[4] };
  if (key === "calibrate")
    return { balance: db[id], entries: id === "pool" ? db.ledger.length : db.calibrated };
  if (key === "progress") return { qty: db.quant, cut: db.cutoff };
  return null;
}
function reviewForm(d) {
  const { sheet: key, target: id, formBase: base } = d;
  if (!base || !validPanel(d)) return false;
  const root = rootFor(d),
    body = $(".sheetbody", root);
  if (!body) return false;
  const latest = formSnapshot(key, id);
  let warning = "";
  if (key === "card") {
    for (const [k, label] of [
      ["tail", "尾号"],
      ["region", "地区"],
    ]) {
      const input = $("#" + k, body);
      if (latest[k] === base[k]) continue;
      if (field(d, k) === base[k] || field(d, k) === latest[k]) {
        input.value = latest[k];
        base[k] = latest[k];
      } else warning += `${label}已更新为「${latest[k] || "未填写"}」。`;
    }
  } else if (!equal(base, latest)) {
    if (key === "calibrate")
      warning = `余额已更新为 ${number(latest.balance)} ${id === "pool" ? "点" : "里"}。`;
    if (key === "progress") warning = `最新记录为 12/${latest.cut} 的 ${latest.qty} 笔。`;
  }
  const old = $(".revisionNotice", body);
  if (!warning) {
    old?.remove();
    return false;
  }
  if (old?.dataset.message === warning) return true;
  old?.remove();
  const bar = $(".savebar", body);
  const notice = document.createElement("div");
  notice.className = "revisionNotice callout";
  notice.setAttribute("role", "alert");
  notice.dataset.message = warning;
  notice.innerHTML = `${esc(warning)}草稿尚未保存。<div class="inlineactions">${button("reloadForm", "使用最新值", "text")}${button("keepForm", "保留草稿并核对", "text")}</div>`;
  bar.before(notice);
  return true;
}
function panelState(d) {
  return {
    sheet: d.sheet,
    target: d.target,
    tall: d.tall,
    metric: d.metric,
    airKey: d.airKey,
    airDate: d.airDate,
    airKind: d.airKind,
    formBase: d.formBase,
    term: d.term,
    global: d.global,
  };
}
function sheet(d, key, target = "") {
  if (d.sheet && d.sheet !== key) {
    d.panels.push({ ...panelState(d), trigger: triggerFor(d) });
  } else if (!d.sheet) focusOrigins.set(d, triggerFor(d));
  Object.assign(d, { sheet: key, target, tall: false, formBase: formSnapshot(key, target) });
  if (key === "progress") d.qty = db.quant;
  if (key === "search") {
    d.term = d.query;
    d.global = target === "global";
  }
  showSheet(d);
}
function close(d, all = false) {
  if (!all && d.panels.length) {
    const { trigger, ...previous } = d.panels.pop();
    Object.assign(d, previous);
    if (!validPanel(d)) return close(d, true);
    showSheet(d);
    if (trigger) restoreFocus(d, trigger);
    return;
  }
  const wasOpen = !!d.sheet;
  d.panels = [];
  d.sheet = "";
  d.formBase = null;
  d.target = "";
  d.tall = false;
  $(".overlay", rootFor(d))?.remove();
  if (wasOpen) restoreFocus(d, focusOrigins.get(d));
}
const draftPanels = new Set(["draft", "note", "edit", "card", "reprocess", "progress", "use", "calibrate"]);
function renderDevice(d) {
  const root = rootFor(d),
    prior = $(".overlay", root),
    toast = $(".toast", root);
  const stale = d.sheet && !validPanel(d);
  const retainDraft =
    prior && draftPanels.has(d.sheet) && $(`.sheet.${d.sheet}`, prior) && prior.dataset.target === d.target;
  const reminderDraft = d.sheet === "reminder" ? $("#personal", root)?.value : undefined;
  const active = document.activeElement,
    focused = root.contains(active),
    trigger = focused ? triggerFor(d) : "";
  if (stale) close(d, true);
  drawDevice(d);
  if (d.sheet) {
    if (retainDraft) {
      prior.classList.add("retained");
      root.append(prior);
      reviewForm(d);
      if (d.sheet === "use") {
        $(".sheetbody h3", root).textContent = `贵宾厅 · 两卡共享 ${number(db.pool)} 点`;
        previewDebit(d);
      }
    } else {
      showSheet(d);
      if (reminderDraft !== undefined && $("#personal", root)) $("#personal", root).value = reminderDraft;
      if (prior) $(".overlay", root)?.classList.add("retained");
    }
  }
  if (toast && !stale) root.insertBefore(toast, $(".overlay", root));
  if (stale) notify(d, "记录已更新，原操作已失效");
  if (focused && active.isConnected) active.focus({ preventScroll: true });
  else if (focused && !d.sheet) restoreFocus(d, trigger);
}
function render() {
  studio();
  // Scale before positioning anchored popovers, even on the first render.
  fit();
  for (const d of [mac, phone]) onDevice(d, () => renderDevice(d));
}
