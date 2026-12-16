// Local fixtures only. The prototype never reads a real account or sends a notification.
const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
const esc = (value) =>
  String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
const icon = (key, size = 18, filled = false) =>
  `<svg width="${size}" height="${size}" viewBox="0 0 24 24" aria-hidden="true" fill="${filled ? "currentColor" : "none"}" stroke="currentColor" stroke-width="${key === "dots" ? 3.5 : 1.8}" stroke-linecap="round" stroke-linejoin="round"><path d="${symbols[key]}"/></svg>`;
const button = (a, text, cls = "", label = "") =>
  `<button data-action="${a}" class="${cls}" ${label ? `aria-label="${label}" title="${label}"` : ""}>${text}</button>`;
const tool = (key, a, label, size = 19, on = false) =>
  button(a, icon(key, size, on), "icon" + (on ? " on" : ""), label);
const segment = (a, names, active) =>
  `<div class="segment">${names.map((x, i) => `<button data-action="${a}:${i}" aria-pressed="${i === active}" class="${i === active ? "on" : ""}">${x}</button>`).join("")}</div>`;
const tag = (t, c = "") => `<span class="tag ${c}">${t}</span>`;
const kv = (key, value) => `<div class="kv"><span>${key}</span><span>${value}</span></div>`;
const heading = (title, side = "") => `<div class="heading"><b>${title}</b>${side}</div>`;
const stack = (html) => `<div class="stack">${html}</div>`;
const action = (a, t, cls = "secondary") => button(a, t, cls);
const number = (value) => Number(value).toLocaleString("en-US", { maximumFractionDigits: 2 });
const time = "12 月 18 日 · 星期五";
const spaces = ["发现", "跟踪", "卡包"];
const spaceIcons = ["discover", "track", "wallet"];
const issuers = {
  bob: "北京银行",
  cmb: "招商银行",
  ccb: "建设银行",
  bankcomm: "交通银行",
  icbc: "工商银行",
  wechatpay: "微信支付",
  alipay: "支付宝",
  cloudquickpass: "云闪付",
  applepay: "Apple Pay",
  alipayhk: "AlipayHK",
  jdpay: "京东支付",
  cathaypacific: "国泰航空",
  airchina: "中国国航",
};
const groups = [
  ["我的银行", "cmb", "ccb", "bankcomm", "icbc"],
  ["支付平台", "wechatpay", "alipay", "cloudquickpass", "applepay", "alipayhk", "jdpay"],
  ["我的航司", "cathaypacific", "airchina"],
];
const images = Object.fromEntries(
  Object.keys(issuers)
    .filter((k) => k !== "alipayhk")
    .map((k) => [k, `../../Sources/DealRadarCore/Resources/IssuerLogos/${k}.png`]),
);
const poster = "../../EvalFixtures/ai_pipeline/posters/p1_vis_single_offer_enroll_qr_01.png";
const qr = "sample-code.png";
const logo = (k) =>
  images[k]
    ? `<img alt="" class="logo" src="${images[k]}">`
    : `<span class="fallback">${icon(k === "alipayhk" ? "globe" : "note", 20)}</span>`;
const aliases = {
  cmb: "招行 zhaohang 招商",
  ccb: "建行 jianhang",
  bankcomm: "交行 jiaohang",
  icbc: "工行 gonghang",
  cathaypacific: "国泰 國泰 guotai 亚万",
  airchina: "国航 guohang 知音",
  wechatpay: "weixin",
  alipay: "zhifubao",
};
const fitNames = ["适用", "待定", "不适用"];
const fitPill = (n) =>
  tag(n === 0 ? icon("tick", 12) + " 适用" : fitNames[n], ["positive", "warm", "muted"][n]);
const offers = {
  market: {
    bank: "bankcomm",
    name: "最红星期五 · 超市返现",
    value: "满 ¥200 返 10%，最高 ¥30",
    type: "定时抢购",
    date: "12/18",
    at: "09:20",
    cond: "指定超市 · 白金主卡",
    shortCondition: "指定超市",
    nearDeadline: true,
    fit: 0,
    match: "标准白金卡",
    why: "你的标准白金主卡符合卡种要求。每周五需单独报名，名额以官方页面为准。",
    when: "今天 12:00 报名截止",
    pace: "每周 1 次",
    period: "12/18 周五场",
    rule: "先在官方页面报名，当天在指定超市完成单笔满 ¥200 的消费。只计首笔符合条件的交易。",
    limit: "每位客户每周 1 次，每月最多 4 次。礼品卡、储值和线上订单不参加。",
    reward: "返现按实付金额的 10% 计算，单次最高 ¥30，次月发放。",
    term: "每周五 10:00–12:00，至 12/31",
    entry: "打开报名页",
    source: "官方活动页",
    passages: [
      "限指定超市，持白金主卡参与。",
      "活动至 12 月 31 日，每周五 10:00 至 12:00 报名。",
      "每周五须先报名，当日首笔线下消费满 200 元。",
      "每周一次，每月最多四次，不含礼品卡、储值和线上订单。",
      "次月返实付金额的 10%，每次最高 30 元。",
    ],
    community: "有会员反馈部分门店名额已满。不能据此判断你的报名结果。",
    manual: true,
  },
  dining: {
    bank: "cmb",
    name: "周末餐饮礼遇",
    value: "餐饮满 ¥100 减 ¥20",
    type: "直接满减",
    date: "12/18",
    at: "08:46",
    cond: "上海指定门店 · 经典白金主卡",
    shortCondition: "周末 · 上海指定门店",
    fit: 0,
    match: "经典白金卡",
    why: "你的经典白金卡是符合条件的主卡。优惠限上海指定门店，实际名额以门店为准。",
    when: "12/31 截止",
    pace: "每周末 1 次",
    period: "12 月期",
    rule: "周六、周日到指定门店，单笔实付满 ¥100 即可享受立减，无需报名。",
    limit: "每位客户每周末 1 次。外卖、礼品卡和储值不参加。",
    reward: "交易时直接抵扣 ¥20，不产生独立券。",
    term: "12/19 至 12/31 的周末",
    entry: "查看门店",
    source: "官方短信",
    quote: "本月周末，上海指定餐饮商户单笔满 100 元立减 20 元，每周末限一次。",
    community: "部分门店仅限堂食，请以官方清单为准。",
  },
  fly: {
    bank: "cathaypacific",
    name: "冬季飞行加赠",
    value: "往返最高加赠 3,000 里程",
    type: "积分里程",
    date: "12/17",
    at: "19:35",
    cond: "指定航线 · 仅限受邀会员",
    fit: 1,
    match: "未确认受邀",
    why: "已关联银卡会籍，但没有个人邀请的依据。公开活动页不能证明你已受邀。",
    when: "12/22 登记截止",
    pace: "每人 1 次",
    period: "冬季活动",
    rule: "收到定向邀请后，先在官方渠道登记，再完成指定航段。",
    limit: "仅限符合条件的舱位，不含兑换机票。",
    reward: "每程加赠 500 至 1,500 里程，往返最高 3,000 里程。",
    term: "12/22 前登记，次年 1 月底前飞行",
    entry: "打开登记页",
    source: "官方活动页",
    quote: "仅适用于收到本次邀请并成功登记的会员，每程最多可加赠 1,500 里程。",
    manual: true,
  },
  trip: {
    bank: "cmb",
    name: "月度出行达标礼",
    value: "满 5 笔领 2 次接送机资格",
    type: "达标挑战",
    date: "12/17",
    at: "11:08",
    cond: "每笔满 ¥500 · 两卡共享上限",
    fit: 0,
    match: "经典白金卡等 2 张",
    why: "经典白金卡与航空联名卡均适用。按客户合并统计，两张卡不是两份奖励。",
    when: "12/31 达标截止",
    pace: "每月 1 份",
    period: "12 月期",
    rule: "报名后累计完成 5 笔符合条件的消费，每笔满 ¥500。",
    limit: "每位客户本月最多 2 次服务资格，不含退款和储值。",
    reward: "达标后需自行领取，实际到账才计入可用服务。",
    term: "12 月期，次年 1/10 前领取",
    entry: "查看活动页",
    source: "官方活动细则",
    quote: "按客户统计，名下多张卡不重复计算奖励。完成 5 笔达标消费后可领取 2 次接送机资格。",
    manual: true,
  },
  ride: {
    bank: "wechatpay",
    name: "周三出行优惠",
    value: "打车满 ¥30 减 ¥10",
    type: "直接满减",
    date: "12/16",
    at: "15:20",
    cond: "指定小程序 · 限北京地区",
    fit: 1,
    match: "账户地区待核实",
    why: "活动要求支付账户归属北京。尚未记录这一信息。",
    when: "12/30 截止",
    pace: "每周 1 次",
    period: "12 月期",
    rule: "每周三乘车，指定渠道使用微信支付。",
    limit: "每位用户每周限一次。",
    reward: "支付时抵扣，不另发券。",
    term: "12/16–12/30",
    entry: "查看规则",
    source: "官方小程序",
    quote: "本活动限北京地区指定用户，每周三仅享一次。",
  },
  coffee: {
    bank: "ccb",
    name: "冬日咖啡礼",
    value: "达标可领 ¥25 咖啡券",
    type: "达标挑战",
    date: "12/15",
    at: "10:10",
    cond: "龙卡持卡人 · 须自行领取",
    shortCondition: "龙卡持卡人",
    nearDeadline: true,
    fit: 0,
    match: "龙卡白金卡",
    why: "你已收到本期个人领取资格通知。",
    when: "12/19 18:00 领取截止",
    pace: "每人 1 张",
    period: "12 月期",
    rule: "在权益中心领取当期咖啡券。",
    limit: "每人一张，券面有效期另计。",
    reward: "实际到账后可在卡包查看。",
    term: "12/17–12/19 18:00",
    entry: "打开领取页",
    source: "官方短信",
    quote: "您已获得本期咖啡礼领取资格，请于 12 月 19 日 18 时前领取。",
  },
  metro: {
    bank: "ccb",
    other: "cloudquickpass",
    name: "地铁出行礼",
    value: "地铁满 ¥3 减 ¥2",
    type: "直接满减",
    date: "12/12",
    at: "08:20",
    cond: "龙卡银联卡 · 云闪付乘车码",
    shortCondition: "云闪付乘车码",
    fit: 0,
    match: "龙卡白金卡",
    why: "卡组织符合条件。实际绑卡情况尚未核实。",
    when: "12/31 截止",
    pace: "每天 1 次",
    period: "12 月期",
    rule: "在上海地铁使用云闪付乘车码支付，满 ¥3 自动立减。",
    limit: "每人每天限 1 次，名额有限。",
    reward: "当次车费直接减免。",
    term: "12/12–12/31",
    entry: "查看参与方式",
    source: "官方延期公告",
    quote: "原定 12 月 18 日结束的活动延至 12 月 31 日，其他条款不变。",
    change: "12/16 延期 · 12/18 → 12/31",
  },
  apply: {
    bank: "icbc",
    name: "新户首刷礼",
    value: "首刷满 ¥99 可领 ¥80 话费券",
    type: "办卡礼",
    date: "12/11",
    at: "14:25",
    cond: "仅限新户 · 核卡后 30 天内",
    fit: 2,
    match: "已持有该行信用卡",
    why: "本活动明确排除目前持有工行信用卡的客户。",
    when: "12/31 申请截止",
    pace: "每人 1 次",
    period: "本期",
    rule: "首次申请指定产品并按时完成首刷。",
    limit: "已持有该行信用卡的客户不适用。",
    reward: "满足活动条件后自行领取。",
    term: "12 月内申请",
    entry: "查看条件",
    source: "官方活动页",
    quote: "活动仅限本行信用卡新客户参加。",
  },
  cinema: {
    bank: "alipay",
    name: "周末观影礼",
    value: "双人电影票减 ¥25",
    type: "直接满减",
    date: "12/18",
    at: "10:05",
    cond: "指定影院 · 两张起购",
    fit: 0,
    match: "不限新老户",
    why: "面向所有符合购票条件的用户。",
    when: "12/27 截止",
    pace: "限 1 次",
    period: "本期",
    rule: "在指定影院一次购买两张电影票。",
    limit: "特价场不参加。",
    reward: "单笔立减 ¥25。",
    term: "12/18–12/27",
    entry: "查看影院",
    source: "官方活动页",
    quote: "周末购买指定场次两张电影票减 25 元。",
  },
  fuel: {
    bank: "bob",
    name: "12 月车主加油礼",
    value: "加油满 ¥200 返 ¥20，月上限 ¥60",
    type: "达标活动",
    date: "12/13",
    at: "11:20",
    cond: "北京银行信用卡 · 指定中石化加油站",
    fit: 1,
    match: "卡片资料待确认",
    why: "需本人持有对应信用卡。海报中的二维码是报名入口，不证明个人已报名。",
    when: "12/31 截止",
    pace: "每周五",
    period: "12 月期",
    rule: "消费前扫码进入官方活动页报名。",
    limit: "指定中石化加油站单笔满 ¥200，每月最多返 ¥60。",
    reward: "每笔合资格交易返 ¥20 刷卡金。",
    term: "12/01–12/31",
    entry: "查看活动海报",
    source: "活动海报 · 合成示例",
    quote: "每周五中石化加油满200返20元，每月最高返60元。",
    manual: true,
  },
  remote: {
    bank: "other",
    name: "城市艺术周",
    value: "博物馆门票第二张半价",
    type: "文娱",
    date: "12/16",
    at: "08:40",
    cond: "限指定展馆",
    fit: 1,
    match: "尚未关联",
    why: "未找到与当前卡片或机构的明确关联。",
    when: "12/31 截止",
    pace: "每人 1 次",
    period: "本期",
    rule: "两人同行并在同一订单购买。",
    limit: "仅限名单内展馆。",
    reward: "第二张半价。",
    term: "12/16–12/31",
    entry: "查看说明",
    source: "公开公告",
    quote: "活动期内指定展馆门票第二张半价。",
    unrelated: true,
  },
};
// The receipt names the campaign family but not the specific challenge.
const receiptCandidates = ["winterDining", "winterTravel"];
for (const [i, id] of receiptCandidates.entries()) {
  const category = ["餐饮", "出行"][i];
  offers[id] = {
    bank: "cmb",
    name: `冬日加赠 · ${category}挑战`,
    value: `${category}满 3 笔加赠 500 积分`,
    type: "达标挑战",
    date: "12/11",
    at: i ? "09:10" : "09:30",
    cond: "经典白金卡 · 每笔满 ¥100",
    shortCondition: "需报名 · 每笔满 ¥100",
    fit: 0,
    match: "经典白金卡",
    why: "你的经典白金卡符合要求。餐饮和出行挑战需分别报名。",
    when: "12/31 截止",
    pace: "每项限 1 次",
    period: "12 月期",
    rule: `报名后完成 3 笔指定${category}消费，每笔满 ¥100。`,
    limit: "两项挑战分别统计，不合并笔数。",
    reward: "达标后次月赠送 500 积分。",
    term: "12/11–12/31",
    entry: "打开报名页",
    source: "官方活动页",
    quote: `冬日加赠：12 月 11 日至 31 日，经典白金卡客户单独报名${category}挑战后，指定${category}消费满 100 元累计 3 笔，次月加赠 500 积分，限一次。`,
    manual: true,
  };
}
issuers.other = "城市文化中心";
// Keep the original wording separate from personal edits in search results.
offers.winterFlight = {
  bank: "airchina",
  name: "冬季出行加赠",
  value: "指定航线加赠 50% 里程，最高 3,000 里",
  type: "积分里程",
  date: "12/17",
  at: "10:00",
  cond: "北京出发 · 需提前登记",
  fit: 0,
  match: "凤凰知音会员",
  why: "已关联凤凰知音账户，请核实航线与舱位。",
  when: "12/28 登记截止",
  pace: "每人 1 次",
  period: "冬季活动",
  rule: "12 月登记，次年 1 月搭乘指定航班。",
  limit: "限北京出发的指定航班，不含奖励机票。",
  reward: "按实际飞行里程加赠 50%，每人最高 3,000 里。",
  term: "12/18–12/28 登记",
  entry: "打开登记页",
  source: "官方活动页 · 示例",
  quote: "12 月 18 日至 28 日登记后，次年 1 月搭乘北京出发的指定航班，按飞行里程加赠 50%，最高 3,000 里。",
  manual: true,
};
for (const [id, offer] of Object.entries(offers)) {
  offer.id = id;
  if (offer.passages) offer.quote = offer.passages.join("");
}
const initialOrder = [
  "market",
  "dining",
  "fly",
  "trip",
  "winterFlight",
  "ride",
  "coffee",
  "fuel",
  "metro",
  "apply",
  ...receiptCandidates,
  "remote",
];
const baseCards = {
  classic: ["cmb", "经典白金卡", "6031", "银联 · 主卡", "上海"],
  air: ["cmb", "航空联名卡", "1859", "Visa · 主卡", "广东"],
  plain: ["icbc", "工银金卡", "5392", "银联 · 主卡", "未填写"],
  dragon: ["ccb", "龙卡白金卡", "7286", "银联 · 主卡", "北京"],
  comm: ["bankcomm", "标准白金卡", "5208", "银联 · 主卡", "上海"],
  cx: ["cathaypacific", "亚洲万里通", "8816", "常旅客账户", "中国香港"],
  ca: ["airchina", "凤凰知音", "3182", "常旅客账户", "北京"],
};
const initial = () => ({
  order: [...initialOrder],
  favorites: ["dining", "fly"],
  hidden: [],
  trash: [],
  notes: { market: "核对门店名单，注意报名时段。" },
  fit: {},
  edits: {},
  cards: structuredClone(baseCards),
  stopped: [],
  transfer: 0,
  airMode: "rolling",
  tracked: ["coffee", "trip", "market"],
  confirmed: ["trip"],
  skipped: [],
  rem: { market: "必抢" },
  personal: {},
  quant: 2,
  cutoff: 17,
  progressLog: ["12/17 · 手动记录 2 笔", "12/12 · 官方通知 1 笔"],
  paid: false,
  claim: 0,
  used: [],
  mute: [],
  pool: 3.5,
  ledger: ["12/14 · 手动使用　−0.5 点", "12/08 · 手动使用　−2 点", "12/01 · 官方余额　6 点"],
  miles: 28640,
  calibrated: false,
  custom: [],
  complete: true,
  receipts: true,
  paused: false,
  sync: true,
  primary: 0,
  quiet: true,
  newCount: true,
  unlocked: false,
  changed: false,
});
const session = (phone) => ({
  phone,
  space: 0,
  org: "",
  scope: 0,
  byOrg: 0,
  fit: 0,
  bank: "",
  facets: {},
  filter: [],
  mode: 0,
  month: 0,
  day: 18,
  metric: 0,
  airKey: "",
  airDate: "",
  airKind: "",
  formBase: null,
  panels: [],
  term: "",
  articleScroll: 0,
  tall: false,
  deferArrival: false,
  wallet: 0,
  status: 0,
  selected: "market",
  source: "",
  detail: false,
  part: "",
  fold: [],
  sheet: "",
  target: "",
  query: "",
  global: false,
  expanded: false,
  offline: false,
  warning: true,
  scroll: 0,
  showSide: true,
  collapsed: [],
  last: null,
});
let db = initial(),
  mac = session(false),
  phone = session(true),
  scenario = "normal",
  layout = innerWidth < 810 ? 2 : 0,
  night = false,
  contrast = false,
  larger = false,
  current = mac,
  detached,
  seq = 0;
const orgName = (x) => issuers[x.bank] + (x.other ? " × " + issuers[x.other] : "");
const fitOf = (id) => db.fit[id] ?? offers[id].fit;
const cardName = (id) =>
  db.cards[id] ? `${db.cards[id][1]}${db.cards[id][2] ? " · " + db.cards[id][2] : ""}` : "独立权益";
const hasOrg = (o, k) => !k || o.bank === k || o.other === k;
const live = (id) => !db.trash.includes(id);
const hidden = (id) => !live(id) || db.hidden.includes(id);
const isTrack = (id) => db.tracked.includes(id);
// Skipping a slot changes its plan, not the preference shared with other slots.
function reminderLevel(id) {
  const level = db.rem[id] || "关";
  if (!isTrack(id) || !live(id) || fitOf(id) === 2 || db.skipped.includes(id)) return "关";
  if (id !== "market" || !db.skipped.includes("next")) return level;
  if (db.skipped.includes("now") || db.confirmed.includes(id)) return "关";
  return level === "必抢" ? "开" : level;
}
const matchText = (x) =>
  [
    x.name,
    db.edits[x.id] || x.value,
    x.cond,
    x.type,
    x.bank,
    x.other,
    orgName(x),
    aliases[x.bank],
    x.match,
    x.alias,
  ]
    .join(" ")
    .toLowerCase();
const matches = (s, q) =>
  q
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .every((t) => s.toLowerCase().includes(t));
const dimensions = {
  banks: [
    "机构",
    [
      "cmb",
      "ccb",
      "bankcomm",
      "icbc",
      "cathaypacific",
      "airchina",
      "wechatpay",
      "cloudquickpass",
      "alipay",
      "bob",
    ],
  ],
  types: ["类别", ["直接满减", "定时抢购", "达标挑战", "积分里程", "办卡礼"]],
  cards: ["匹配卡片", ["经典白金卡", "航空联名卡", "标准白金卡", "龙卡白金卡"]],
  regions: ["活动地区", ["上海", "北京"]],
  dates: ["发布时间", ["12/18", "12/17", "12/16", "12/15", "12/13", "12/12", "12/11"]],
};
function facetMatch(x, id, facets) {
  const values = {
    banks: [x.bank, x.other],
    types: [x.type],
    cards: id === "trip" ? ["经典白金卡", "航空联名卡"] : [x.match],
    regions: { dining: ["上海"], ride: ["北京"], metro: ["上海"] }[id] || [],
    dates: [x.date],
  };
  return Object.entries(facets).every(([k, v]) => v.some((t) => values[k].includes(t)));
}
function discoverList(d, expanded = false) {
  const result = db.order.filter((id) => {
    const x = offers[id];
    return (
      !(d.deferArrival && id === "cinema") &&
      !hidden(id) &&
      !x.unrelated &&
      facetMatch(x, id, d.facets) &&
      hasOrg(x, d.org) &&
      hasOrg(x, d.bank) &&
      (!d.scope || expanded || db.favorites.includes(id)) &&
      (d.fit === 0 ? fitOf(id) !== 2 : d.fit === 4 || fitOf(id) === d.fit - 1) &&
      matches(matchText(x), d.query)
    );
  });
  return d.byOrg
    ? result.sort((a, b) => issuers[offers[a].bank].localeCompare(issuers[offers[b].bank], "zh"))
    : result;
}
const states = ["当前", "可用", "待领取", "待发放", "已使用", "已过期"];
function benefits() {
  if (db.empty) return db.custom;
  return [
    {
      id: "pool",
      bank: "cmb",
      owners: ["classic", "air"],
      type: "共享额度",
      name: "机场贵宾厅服务",
      value: number(db.pool) + " 点",
      when: "12/23 18:00 到期",
      rank: 5,
      status: db.pool ? 1 : 4,
      desc: "2 张卡共享 · 按实际服务扣减",
    },
    ...["A", "B"].map((k, i) => ({
      id: "coupon" + k,
      bank: "cmb",
      owners: ["classic"],
      type: "独立券",
      name: "餐饮抵用券 · " + k,
      value: "¥25",
      when: i ? "01/10 使用截止" : "12/21 使用截止",
      rank: i ? 23 : 3,
      status: db.used.includes("coupon" + k) ? 4 : 1,
      desc: "同批独立券 · 凭证尾号 " + (i ? "3028" : "9514"),
      code: i ? "RF-DEMO-3028" : "RF-DEMO-6802-9514",
    })),
    {
      id: "access",
      bank: "cmb",
      owners: ["air"],
      type: "常驻特权",
      name: "机场优先值机",
      value: "持卡享有",
      when: "随卡有效",
      rank: 500,
      status: 1,
      desc: "指定航线 · 出示有效联名卡",
    },
    {
      id: "claim",
      bank: "ccb",
      owners: ["dragon"],
      type: db.claim === 2 ? "独立券" : "领取资格",
      name: db.claim === 2 ? "冬日咖啡券" : "冬日咖啡礼领取资格",
      value: "¥25",
      when: ["明天 18:00 领取截止", "发放日期未公布", "01/15 使用截止"][db.claim],
      rank: [1, 600, 28][db.claim],
      status: db.used.includes("claim") ? 4 : [2, 3, 1][db.claim],
      desc: ["仅有资格，尚未领取", "已领取，尚未确认到账", "已到账 · 尾号 6201"][db.claim],
      code: db.claim === 2 ? "RF-DEMO-6201" : "",
    },
    ...airlineBenefits(),
    ...(db.paid
      ? [
          {
            id: "transfer",
            bank: "cmb",
            owners: ["classic", "air"],
            name: "11 月接送机服务",
            type: db.transfer === 2 ? "服务权益" : "领取资格",
            desc: ["上期奖励 · 两卡共享", "已领取 · 等待发放", "两卡共享 · 已到账"][db.transfer],
            value: "2 次",
            status: [2, 3, 1][db.transfer],
            when: ["领取日期待核实", "发放日期未公布", "有效期待核实"][db.transfer],
            rank: db.transfer === 1 ? 600 : 620,
          },
        ]
      : []),
    {
      id: "member",
      bank: "bankcomm",
      owners: ["comm"],
      name: "视频会员",
      type: "会籍",
      value: "已激活",
      when: "01/31 到期",
      rank: 44,
      status: 1,
      desc: "白金卡附赠 · 会员账户 2031",
    },
    {
      id: "past",
      bank: "bankcomm",
      owners: ["comm"],
      name: "出行券",
      type: "独立券",
      value: "¥10",
      when: "12/05 已过期",
      rank: 700,
      status: 5,
      desc: "冬季出行礼",
    },
    ...db.custom,
  ];
}
const benefit = (id) => benefits().find((x) => x.id === id);
function walletList(d) {
  return benefits()
    .filter(
      (x) =>
        (!d.org || x.bank === d.org) &&
        (d.status === 0 ? ![4, 5].includes(x.status) : x.status === d.status) &&
        matches(
          [
            x.name,
            x.type,
            x.value,
            issuers[x.bank],
            aliases[x.bank],
            x.owners.map(cardName).join(" "),
            x.id === "pool" ? "龙腾 lounge 休息室" : "",
          ].join(" "),
          d.query,
        ),
    )
    .sort((a, b) => a.rank - b.rank);
}
function pending(d) {
  if (db.empty) return [];
  const result = [];
  if (!d.phone && db.receipts)
    result.push([0, "cmb", "报名回执归属待确认", "2 个候选 · 12 月期", "bind", "核对"]);
  if (!db.claim)
    result.push([1, "ccb", "¥25 咖啡礼领取资格", "明天 18:00 领取截止", "direct:2:claim", "查看"]);
  if (!db.used.includes("couponA"))
    result.push([1, "cmb", "餐饮抵用券 · A", "12/21 使用截止", "direct:2:couponA", "查看"]);
  if (db.pool > 0)
    result.push([
      1,
      "cmb",
      "贵宾厅 · " + number(db.pool) + " 点",
      "12/23 到期 · 2 张卡共享",
      "direct:2:pool",
      "查看",
    ]);
  result.push(...airlinePending(d));
  if (
    isTrack("market") &&
    fitOf("market") === 0 &&
    !db.confirmed.includes("market") &&
    !db.skipped.includes("now") &&
    live("market")
  )
    result.push([2, "bankcomm", "周五超市返现", "今天 12:00 报名截止", "direct:1:market:now", "本场"]);
  if (isTrack("market") && fitOf("market") === 0 && !db.skipped.includes("next") && live("market"))
    result.push([2, "bankcomm", "周五超市返现", "12/25 10:00 开抢", "direct:1:market:next", "下场"]);
  if (
    isTrack("fly") &&
    !db.skipped.includes("fly") &&
    fitOf("fly") === 0 &&
    !db.confirmed.includes("fly") &&
    live("fly")
  )
    result.push([2, "cathaypacific", "冬季飞行加赠", "12/22 登记截止", "direct:1:fly", "查看"]);
  if (
    isTrack("fly") &&
    !db.skipped.includes("fly") &&
    fitOf("fly") === 1 &&
    !db.confirmed.includes("fly") &&
    live("fly")
  )
    result.push([3, "cathaypacific", "冬季飞行加赠", "需核对邀请 · 尚无报名任务", "direct:0:fly", "核对"]);
  if (isTrack("trip") && live("trip"))
    result.push([
      3,
      "cmb",
      "12 月出行达标礼",
      `截至 12/${db.cutoff} · ${db.quant} / 5 笔`,
      "direct:1:trip:current",
      "进度",
    ]);
  const timeOrder = ["now", "fly", "next"];
  return result.sort(
    (a, b) =>
      a[0] - b[0] ||
      (a[0] === 2
        ? timeOrder.findIndex((key) => a[4].endsWith(key)) - timeOrder.findIndex((key) => b[4].endsWith(key))
        : 0),
  );
}
