// Single-Mac workspace state, field-scoped undo, and modal panel management.
let noticeTimer = null;
let undoEntry = null;
let focusOrigin = "";
let lastInputWasKeyboard = false;
const isAccountPanel = (key) => ["memberPeek", "validity"].includes(key);
const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);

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
  "ignoredSeries",
  "trash",
  "trashBenefits",
  "purgedOffers",
  "purgedBenefits",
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

function dismissNotice() {
  clearTimeout(noticeTimer);
  noticeTimer = null;
  $(".toast", rootFor())?.remove();
  undoEntry = null;
}

function notify(d, text, a = "", caption = "撤销") {
  const root = rootFor();
  clearTimeout(noticeTimer);
  $(".toast", root)?.remove();
  root.insertAdjacentHTML(
    "beforeend",
    `<div class="toast glass" role="status">${icon("check", 16)}${esc(text)}${a ? button(a, caption, "text") : ""}</div>`,
  );
  noticeTimer = setTimeout(() => {
    $(".toast", root)?.remove();
    undoEntry = null;
  }, 6500);
}

function change(d, fn, msg, after, stayOpen = false) {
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
  if (!stayOpen) {
    const returnToParent =
      (d.panels.some((panel) => isAccountPanel(panel.sheet)) && ["card", "calibrate"].includes(d.sheet)) ||
      (d.panels.at(-1)?.sheet === "trash" && d.sheet === "purgeConfirm");
    close(d, !returnToParent);
  }
  if (after) after();
  const newlyTracked = db.tracked.filter((id) => !before.tracked.includes(id) && !db.confirmed.includes(id));
  undoEntry = { edits, view, newlyTracked };
  render();
  notify(d, msg, edits.length ? "undo" : "");
}

function undo(d) {
  const op = undoEntry;
  if (!op) return;
  undoEntry = null;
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
  const l = $(".listing", rootFor());
  if (l) (mac.search || mac).scroll = l.scrollTop;
}

// Re-validate open panels before committing or restoring a stacked sheet.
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
    case "walletItemMenu":
    case "deleteBenefit":
      return !!benefit(id);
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
    case "bindDebit":
      return db.debitReceipt;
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
  const root = rootFor(),
    overlay = $(".overlay", root);
  if (!overlay) return;
  if (retained) overlay.classList.add("retained");
  // When opened via pointer click, focus the dialog container itself so Tab trap and Esc work
  // without flashing a blue focus ring on the close button or highlighting datetime-local segments.
  if (!lastInputWasKeyboard) {
    const dialog = $(".sheet", overlay);
    dialog?.focus({ preventScroll: true });
    return;
  }
  const inputEl = $("input:not([type=datetime-local]):not([type=file]),textarea", overlay);
  const first = inputEl || $("button:not([disabled]),select,input", overlay);
  first?.focus({ preventScroll: true });
}

function triggerFor() {
  return document.activeElement?.closest("[data-action]")?.dataset.action || "";
}

function restoreFocus(action) {
  const root = rootFor();
  const target =
    (action && $(`[data-action="${CSS.escape(action)}"]`, root)) ||
    $(".item.selected", root) ||
    $(".article button,.listing .item,.icon", root);
  target?.focus({ preventScroll: true });
}

function panelState(d) {
  return {
    sheet: d.sheet,
    target: d.target,
    metric: d.metric,
    airKey: d.airKey,
    airDate: d.airDate,
    airKind: d.airKind,
    airFromPeek: d.airFromPeek,
    settingsTab: d.settingsTab,
    popoverAnchor: d.popoverAnchor || null,
  };
}

function sheet(d, key, target = "") {
  const isAnchoredPopover = isToolbarPopover(key) || ["offerMenu", "trackMenu", "walletItemMenu", "entryQr"].includes(key);
  // Prevent circular panel stacks (e.g. health <-> sources).
  const existingIdx = d.panels.findIndex((p) => p.sheet === key && (p.target || "") === (target || ""));
  if (existingIdx !== -1) {
    const prior = d.panels[existingIdx];
    d.panels = d.panels.slice(0, existingIdx);
    Object.assign(d, prior);
    showSheet(d);
    return;
  }
  if (isToolbarPopover(key) && isToolbarPopover(d.sheet)) {
    // Switching toolbar popovers replaces the current one instead of stacking it.
    if (key === d.sheet) return close(d, true);
    if (!d.panels.length) focusOrigin = triggerFor();
  } else if (d.sheet && d.sheet !== key) {
    d.panels.push({ ...panelState(d), trigger: triggerFor() });
  } else if (!d.sheet) focusOrigin = triggerFor();
  if (!isAnchoredPopover) d.popoverAnchor = null;
  Object.assign(d, { sheet: key, target });
  if (key === "progress") d.qty = db.quant;
  if (key === "trash") d.trashPicked = [];
  if (key === "aiRecognize" && !d.aiDraft) d.aiDraft = emptyAiDraft();
  showSheet(d);
}

function close(d, all = false) {
  if (!all && d.panels.length) {
    const { trigger, ...previous } = d.panels.pop();
    Object.assign(d, previous);
    if (!validPanel(d)) return close(d, true);
    showSheet(d);
    if (trigger && lastInputWasKeyboard) restoreFocus(trigger);
    return;
  }
  const wasOpen = !!d.sheet;
  d.panels = [];
  d.sheet = "";
  d.target = "";
  d.consumedEdit = "";
  d.trashPicked = [];
  d.airFromPeek = false;
  d.popoverAnchor = null;
  showSheet(d);
  if (wasOpen) restoreFocus(focusOrigin);
}

const draftPanels = new Set(["draft", "note", "edit", "card", "reprocess", "progress", "use", "calibrate"]);

function renderDevice(d) {
  const root = rootFor(),
    prior = $(".overlay", root),
    toast = $(".toast", root);
  const stale = d.sheet && !validPanel(d);
  const retainDraft =
    prior && draftPanels.has(d.sheet) && $(`.sheet.${d.sheet}`, prior) && prior.dataset.target === d.target;
  const reminderDraft = d.sheet === "reminder" ? $("#personal", root)?.value : undefined;
  const active = document.activeElement,
    focused = root.contains(active),
    inlineFocused = active?.id === "inlineSearch",
    inlinePos = inlineFocused ? [active.selectionStart, active.selectionEnd] : null,
    trigger = focused ? triggerFor() : "";
  if (stale) close(d, true);
  drawDevice(d);
  if (d.sheet) {
    if (retainDraft) {
      prior.classList.add("retained");
      root.append(prior);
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
  if (inlineFocused && d.search) {
    const inp = $("#inlineSearch", root);
    if (inp) {
      inp.focus({ preventScroll: true });
      if (inlinePos) inp.setSelectionRange(inlinePos[0], inlinePos[1]);
    }
  } else if (focused && active.isConnected) active.focus({ preventScroll: true });
  else if (focused && !d.sheet) restoreFocus(trigger);
}

function render() {
  studio();
  // Scale before positioning anchored popovers, even on the first render.
  fit();
  renderDevice(mac);
}
