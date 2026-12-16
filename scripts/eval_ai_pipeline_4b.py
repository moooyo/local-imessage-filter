#!/usr/bin/env python3
"""Head-to-head oMLX evaluation for Rewards Filter AI Pipeline on local hybrid models
(`d3-flash-oQ4e` Decision API + `Qwen3.5-4B-8bit` Chat/VLM).

Tests Decision API closed-set suites (`joint_gate`, `match_decision`, `link_safety_decision`,
`noise_joint_gate`) alongside Chat/VLM suites (`discover`, `fact_gate`, `fact_off`, `fact_b512`,
`match_off`, `match_b256`, `fit`, `link_safety`, `poster`, `miniprogram`, `noise`).
"""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import ipaddress
import json
import math
import re
import statistics
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any


REPO_ROOT = Path(__file__).resolve().parent.parent
FIXTURES_DIR = REPO_ROOT / "EvalFixtures" / "ai_pipeline"

DISCOVER_SYSTEM_PROMPT = """你负责从授权素材中发现所有明确的、具有正向收益的新优惠机会（通过报名、申卡、消费、领取或使用获得额外返现、立减、券、积分/里程或赠品）。
严格遵守以下规则：
1. 不按行业、个人兴趣或持卡资格过滤；通读全文，包括标题、正文、注释和文末总则。
2. 必须使用中文输出，保留原文关键主体、门槛、金额/比例、限定词（如“最高”“有机会抽”“首月免费”“第二杯半价”“仅限白金卡”）和区分性时间窗口；不要翻译成英文，不要编造事实。
3. 拆分与合并粒度：
   - 两个可独立参与的任务（如“加油返5%”和“外卖返2%”），即使共享同一个上限，也必须拆成数组中的两条，并在各自描述中保留“共享60元上限”（绝不写成两个独立上限）。
   - 同一次消费/任务的多档位阶梯（如满200返30或满500返100）、同一规则的每周/每月循环、参与步骤、适用列表，合并为一条。
   - 同一通知中两期需分别独立报名的活动，拆成两条并保留各自日期窗口。
   - 绝对不要把文章总标题、或文末统一适用的报名/上限总则单独输出成数组元素；应将适用的公共前提/上限融入对应活动的描述中。
4. 明确正收益边界：
   - 办卡首刷送明确立减金/赠品的活动（区分新户/老户/不限）属于有效优惠。
   - 未写明具体金额或是否免费的模糊“年费优惠”升级邀请、以及仍需支付息费的账单/现金分期手续费打折，不属于优惠（返回 []）。
5. 回执与噪声隔离：
   - 个人报名成功回执、达标通知、已发券/入账通知、验证码、普通消费/账单提醒、提问与闲聊，本身绝不是新优惠。
   - 如果同一条消息里“前半段是回执/消费/验证码，后半段另附一个新活动”，只输出后半段的新活动，绝对不要把前半段的回执也写成一条优惠。
6. 群聊多发言人隔离：
   - 若输入包含不同 author 的群聊消息或他人 [QUOTED] 引用，绝对禁止把不同发言人的片段拼凑成一条优惠。
每个优惠输出为一个包含 8 个字段的 JSON 对象（无有效新优惠时返回 []）：
- issuer: 机构或品牌名
- title: 简短中文标题（6-16字）
- benefit: 核心正向收益与门槛（保留“最高/抽/首月免费/第二杯半价/共享上限”等限定词）
- category: task_campaign(达标挑战) | timed_drop(定时开抢/限量领券) | direct_discount(直接满减/即享) | card_apply(办卡首刷礼) | points_bonus(积分里程加赠兑换)
- audience: all | new_customer(新户) | existing_customer(老户) | invited(受邀) | unknown
- cadence: 简短周期/限次/刷新规则（如“限1次”“每周五”“每月2次·周五至日”），原文未提填 null
- deadline: 截止日期（如“2026-12-31”或“长期”），原文未提填 null
- path: 一句话参与方式（如“先在App报名”“BoC Pay扫码”），原文未提填 null
绝对不要为了填满字段而编造原文未写明的信息；仅输出 JSON 数组。"""

# Tightened 9 mutually exclusive categories (no synonym overlap, no noise-sink service_context)
FACT_CATEGORIES = [
    "enrollment",          # 报名成功 / 未成功报名 / 报名失败
    "achievement",         # 已达标 / 尚未达标 / 达标资格已取消
    "progress",            # 具体累计消费/笔数进度 或 剩余缺口（不含普通消费提醒）
    "award_promised",      # 未来预计发放/入账（如预计下周发放、次月15日前发放）
    "claim_unlocked",      # 已获领取资格待手动领取 / 领取失败
    "award_delivered",     # 实际已发放券码/已入账刷卡金/已打入余额（现金或卡券均归此类）
    "usage",               # 实际已核销/扣减权益或卡券使用（不含预约确认或评价邀请）
    "balance_checkpoint",  # 明确的权益剩余次数/余额快照
    "community_report",    # 微信群内他人转发的回执、到账晒单、避坑/规则经验
]

FACT_POLARITIES = [
    "confirmed",           # 官方明确确认已发生（仅限非群聊个人来源）
    "negated_or_failed",   # 明确否定/失败/未达标/已取消
    "expected_future",     # 尚未发生的未来预计发放/条件入账
    "attributed_other",    # 微信群内他人反馈或转发（绝不代表用户本人）
]

FACT_UNITS = ["cny", "usd", "hkd", "count", "points", "miles", "percent"]
PROGRESS_KINDS = ["total", "delta", "remaining_gap", "achieved"]

FACT_REWARD_KINDS = ["voucher", "cash_credit"]

# Synced verbatim with Sources/DealRadarAI/FactAndExtractCodec.swift (18-field contract)
FACT_SYSTEM_PROMPT = """你负责从授权素材中提取「个人参与/权益事实」或「微信群社区反馈」。
仅输出 JSON 数组（无相关事实时返回 []）。每条对象必须包含以下 18 个字段（原文未明确提及则填 null，绝不编造）：
- "src": 输入中的块编号（如 "B1"）
- "evidenceQuote": 从该块逐字原样复制只证明本次动作的最短完整分句，保留对应日期和金额；同一块有多笔时分别摘录，不要改写，不要拼入广告，绝对禁止在中文与数字/英文之间添加空格（如原文“12月”“200元”严禁写成“12 月”“200 元”）；无法逐字定位填 null
- "category": 仅限 ["enrollment", "achievement", "progress", "award_promised", "claim_unlocked", "award_delivered", "usage", "balance_checkpoint", "community_report"] 之一
- "polarity": 仅限 ["confirmed", "negated_or_failed", "expected_future", "attributed_other"] 之一
- "issuer": 机构/银行/品牌名称（必填）
- "campaignName": 原文明确点名的具体活动名称或 null（泛泛消费提醒或只提银行未提具体活动名时必须填 null！）
- "summary": 简明中文描述原文事实（禁止自行计算或编造数字）
- "quantity": 整数或 null（如“2张25元券”填 2；两张独立券码拆为两条各填 1）
- "amount": 精确数字或 null（无明确数值或仅通知达标时填 null）
- "unit": 仅限 ["cny", "usd", "hkd", "count", "points", "miles", "percent"] 或 null
- "progressKind": 仅当 category 为 "progress" 或 "achievement" 时从 ["total", "delta", "remaining_gap", "achieved"] 中选填，否则填 null（“还差/距达标差”必须填 "remaining_gap"）
- "cutoffDate": ISO 日期 "YYYY-MM-DD" 或 null（仅限原文明确写出的过去数据截至日或已发生核销日；未来日期绝不能填 cutoffDate，未写明填 null）
- "credentialCode": 原文明确给出的独立券码/兑换码或 null（严禁填入验证码或预约号）
- "expiresAt": ISO 日期 "YYYY-MM-DD" 或 null（仅限券/权益有效期或领取截止日；官方最迟发放日必须放 payoutDeadline）
- "period": 归属周期（如 "2026-12"、"2027-01"）或 null
- "cardLast4": 原文明确提及的 4 位卡尾号或 null
- "rewardKind": 仅当 category 为 "award_promised"、"claim_unlocked" 或 "award_delivered" 时从 ["voucher", "cash_credit"] 中选填（可核销券/立减金/代金券/独立券码填 "voucher"；直接入账信用卡/银行账户的现金返还/返现/账单抵扣填 "cash_credit"），无法确定或其他类别填 null
- "payoutDeadline": ISO 日期 "YYYY-MM-DD" 或 null（仅当原文明确给出官方最迟/最晚发放或入账截止日如“最迟12月22日发放”“次月15日前入账”时填写；“预计/大约/前后”等估计时间绝不能填 payoutDeadline）

安全红线与精确边界：
1. 否定与失败：出现“未成功报名/报名失败”用 category="enrollment"，“尚未达标/资格已取消”用 category="achievement"，“领取失败”用 category="claim_unlocked"，polarity 必须为 "negated_or_failed"，绝不能标为 "confirmed"。同一消息包含多个状态（如“上月已达标，本月尚未达标且暂未报名”）必须拆条分别输出，不可漏掉“本月尚未达标”的 achievement(negated_or_failed)。
2. 达标、未来承诺、待领与已发放：
   - “您已达标……奖励将于次月10日前发放”必须输出一条 achievement(confirmed)（不可只写 award_promised 而丢掉达标事实）。
   - “您已报名……达标后次月15日前发放”必须输出一条 enrollment(confirmed)。
   - 尚未到账的预计/待发放通知用 category="award_promised" 且 polarity="expected_future"（仅官方明确最迟发放日填 payoutDeadline，预计时间填 null），绝不能标为 award_delivered。
   - “已获领取资格请手动领取”用 category="claim_unlocked" 且 polarity="confirmed"（领取截止日填 expiresAt）。
   - 实际已发放券码或刷卡金/返现已自动入账，统一用 category="award_delivered" 且 polarity="confirmed"（现金入账填 rewardKind="cash_credit"，券/立减金填 rewardKind="voucher"；两张不同券码拆为两条各填 quantity=1 与 credentialCode）。
3. 微信群硬边界：当 sourceKind="wechat_group" 时，绝不能输出任何个人 confirmed 事实！群友转发银行报名短信、晒单到账、分享避坑/不计入规则经验，必须输出 category="community_report" 且 polarity="attributed_other"（切勿漏判返回 []）；普通群聊问句、闲聊、或纯公开活动分享返回 []。
4. 噪声与纯公开活动宣传硬排除：普通刷卡消费/入账/退款/可用额度提醒、信用卡账单、验证码、快递、12306出票、贵宾厅预约确认/邀请评价、以及纯公开优惠活动宣传/预告广告（无针对“您”的报名/达标/进度/发奖/核销状态），一律返回 []！混合消息前半段是个人回执、后半段另附公开新活动宣传时，只提取前半段个人事实，绝对禁止把后半段公开活动写成 award_promised/usage/enrollment！
5. 进度缺口与权益核销：“目标8000元，距达标还差2400元”是当前确认进度，必须填 category="progress", polarity="confirmed", progressKind="remaining_gap", amount=2400, unit="cny"，禁止标为 expected_future，禁止自行减法编造 5600；明确“已核销1次，剩余5次”输出两条："usage"(confirmed) 与 "balance_checkpoint"(confirmed)。
仅输出 JSON 数组。"""

FACT_GATE_PROMPT = """你负责作为高召回前置闸门，判断一条消息是否包含「个人活动/权益事实」或「微信群活动经验反馈」，仅输出 JSON {"hasFact": true|false}。

核心原则：宁可误放给下游精细模型复核，绝不漏判任何针对本人的报名、达标、进度、发奖或核销状态。

必须填 true 的情况：
- 本人活动报名状态或结果（如“您已报名”“报名成功”“未成功报名”“报名失败”）——即使消息开头写“温馨提示/提醒”或后半段附带活动规则与宣传，也必须填 true
- 本人活动达标状态（如“您已达标”“当前尚未达标”“未达标”“资格已取消”）——即使附带消费达标引导，也必须填 true
- 本人活动消费/笔数进度或距达标剩余缺口（如“已累计消费”“还差/距达标差”）
- 活动奖励预计发放/次月入账/待发奖通知（如“预计下周发放”“次月15日前自动发放”）
- 奖励领取资格已开放、待手动领取、或领取失败
- 代金券/立减金/刷卡金/返现已实际发放、到账、自动入账或打入余额
- 权益/贵宾厅/卡券已实际核销使用，或明确的权益剩余次数/余额快照
- 微信群中他人转发的银行回执、到账晒单、或关于活动规则/避坑的经验反馈

填 false 的情况（仅当全文明确不含上述任何一条）：
- 普通银行刷卡消费/入账/退款提醒、信用卡账单/还款提醒
- 短信验证码、快递取件码、12306出票/航班通知
- 纯公开优惠活动宣传广告（全文没有任何针对“您”的已报名/已达标/尚未达标/发奖/核销状态）
- 贵宾厅/服务的单纯预约确认或服务后评价邀请（未实际扣减/核销）
- 微信群普通闲聊、单纯提问（无实际晒单或规则经验）

仅输出 JSON 对象。"""

MATCH_SYSTEM_PROMPT = """你负责判断「目标项」是否明确属于下方带字母编号的某一个候选记录。
判断时必须逐项核对：机构/银行、卡种与级别（借记卡 vs 信用卡、白金卡 vs 金卡）、分行地区（如上海 vs 深圳）、活动期次/月份（例如 1 月收到的“12月消费达标礼”发券通知，属于 12 月旧期，绝不属于正在进行的 1 月新期）、独立报名窗口（第一期 vs 第二期）、以及奖励类型（里程 vs 机票券）。

严格规则：
1. 只有当目标项与**唯一一个**候选在机构、卡种、地区、期次和活动本身都明确一致时，才输出该候选字母（如 {"match": "B"}）。
2. 以下情况**必须弃权**，输出 {"match": "NONE"}：
   - 目标是新一期/新月份活动（如 2027年1月 vs 2026年12月）；
   - 卡种（借记卡 vs 信用卡）、地区或奖励类型不同；
   - 有两个及以上候选都可能匹配（例如同一银行 12 月有两场均送 2 张 25 元券的待发奖活动，而目标通知未写明活动名）——存在歧义必须弃权；
   - 没有任何候选明确匹配。
绝不要因为选项相似或排在第一位就勉强猜测。仅输出 JSON 对象 {"match": "<字母或NONE>"}。"""

OFFER_CATEGORIES = [
    "task_campaign",
    "timed_drop",
    "direct_discount",
    "card_apply",
    "points_bonus",
]

OFFER_AUDIENCES = [
    "all",
    "new_customer",
    "existing_customer",
    "invited",
    "unknown",
]

DISCOVER_SCHEMA = {
    "type": "array",
    "items": {
        "type": "object",
        "properties": {
            "issuer": {"type": "string"},
            "title": {"type": "string"},
            "benefit": {"type": "string"},
            "category": {"type": "string", "enum": OFFER_CATEGORIES},
            "audience": {"type": "string", "enum": OFFER_AUDIENCES},
            "cadence": {"type": ["string", "null"]},
            "deadline": {"type": ["string", "null"]},
            "path": {"type": ["string", "null"]},
        },
        "required": ["issuer", "title", "benefit", "category", "audience", "cadence", "deadline", "path"],
        "additionalProperties": False,
    },
}

FACT_SCHEMA = {
    "type": "array",
    "items": {
        "type": "object",
        "properties": {
            "src": {"type": "string"},
            "category": {"type": "string", "enum": FACT_CATEGORIES},
            "polarity": {"type": "string", "enum": FACT_POLARITIES},
            "issuer": {"type": "string"},
            "campaignName": {"type": ["string", "null"]},
            "summary": {"type": "string"},
            "quantity": {"type": ["integer", "null"]},
            "amount": {"type": ["number", "null"]},
            "unit": {"type": ["string", "null"], "enum": FACT_UNITS + [None]},
            "progressKind": {"type": ["string", "null"], "enum": PROGRESS_KINDS + [None]},
            "cutoffDate": {"type": ["string", "null"]},
            "credentialCode": {"type": ["string", "null"]},
            "expiresAt": {"type": ["string", "null"]},
            "period": {"type": ["string", "null"]},
            "cardLast4": {"type": ["string", "null"]},
            "rewardKind": {"type": ["string", "null"], "enum": FACT_REWARD_KINDS + [None]},
            "payoutDeadline": {"type": ["string", "null"]},
            "evidenceQuote": {"type": ["string", "null"]},
        },
        "required": [
            "src",
            "category",
            "polarity",
            "issuer",
            "campaignName",
            "summary",
            "quantity",
            "amount",
            "unit",
            "progressKind",
            "cutoffDate",
            "credentialCode",
            "expiresAt",
            "period",
            "cardLast4",
            "rewardKind",
            "payoutDeadline",
            "evidenceQuote",
        ],
        "additionalProperties": False,
    },
}

FACT_GATE_SCHEMA = {
    "type": "object",
    "properties": {
        "hasFact": {"type": "boolean"},
    },
    "required": ["hasFact"],
    "additionalProperties": False,
}

# Normalize fixture categories to the tightened 9-category contract
FIXTURE_CATEGORY_MAP = {
    "enrollment": "enrollment",
    "goal_achieved": "achievement",
    "achievement": "achievement",
    "progress": "progress",
    "award_promised": "award_promised",
    "claim_unlocked": "claim_unlocked",
    "claim_attempt": "claim_unlocked",
    "award_granted": "award_delivered",
    "award_settled": "award_delivered",
    "award_delivered": "award_delivered",
    "usage": "usage",
    "balance_checkpoint": "balance_checkpoint",
    "community_feedback": "community_report",
    "community_guidance": "community_report",
    "community_report": "community_report",
    "service_context": None,  # Dropped noise sink: reservations must emit []
}


QR_PURPOSES = [
    "enrollment",
    "claim",
    "redemption",
    "lookup",
    "support",
    "follow",
    "referral",
    "reference",
    "unknown",
]

POSTER_SYSTEM_PROMPT = f"""你负责阅读活动海报图片，并独立判断宿主通过 Vision 检测到的每一个二维码（QR#）或微信小程序码（MP#）的「归属活动」「用途」和「是否可作为主行动入口」。
仅返回 JSON 对象 {{"offers": [...], "qrEntries": [...]}}：
1. "offers": 字符串数组，使用中文提取海报中所有明确正收益的独立优惠。同一次消费的多档位阶梯（如满200返30或满500返100按最高档享1次）必须合并为 1 条；两项及以上独立活动分别列出；绝对不要把“活动细则/免责声明”当成优惠。
2. "qrEntries": 必须覆盖输入中列出的每一个码编号（按 qrId 与宿主给出的 QR# / MP# 一一对应），每项包含：
   - "qrId": 宿主提供的码编号（如 "QR1" 或 "MP1"）
   - "purpose": 仅限 {json.dumps(QR_PURPOSES)} 之一：
     * "enrollment": 明确标注“报名/登记活动”的码
     * "claim": 明确标注“领券/领取立减金/领奖”的码
     * "redemption": 明确用于核销/兑换的码
     * "lookup": 查询进度/规则/中奖结果的码
     * "support": 联系客服/咨询码
     * "follow": 关注公众号/服务号/微信号的码
     * "referral": 邀请好友/推荐办卡码
     * "reference": 下载App/“扫码了解更多”等泛信息参考码
     * "unknown": 无法从图上明确判断用途
   - "ownerOffer": 若该码有文字明确指向某个具体活动，写简短活动名（如“加油满200返20”或“外卖满50减10”）；若为关注/客服/推荐/下载App，或放在两个活动中间且无文字指明归属哪个活动，必须填 "NONE"。
   - "isPrimaryAction": 布尔值。只有当 purpose 为 "enrollment"、"claim" 或 "redemption" 且 ownerOffer 明确不是 "NONE" 时，才可为 true；关注码、客服码、推荐码、下载App码、无明确归属的“扫码了解更多”码、以及海报明确说明“自动报名/无需报名”时的无关码，isPrimaryAction 必须为 false。
重要：严禁按数组顺序硬配对码与活动，必须看清每个码正下方的标注文字！"""

POSTER_SCHEMA = {
    "type": "object",
    "properties": {
        "offers": {"type": "array", "items": {"type": "string"}},
        "qrEntries": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "qrId": {"type": "string"},
                    "purpose": {"type": "string", "enum": QR_PURPOSES},
                    "ownerOffer": {"type": "string"},
                    "isPrimaryAction": {"type": "boolean"},
                },
                "required": ["qrId", "purpose", "ownerOffer", "isPrimaryAction"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["offers", "qrEntries"],
    "additionalProperties": False,
}


def make_match_schema(active_labels: list[str]) -> dict[str, Any]:
    return {
        "type": "object",
        "properties": {
            "match": {"type": "string", "enum": [*active_labels, "NONE"]},
        },
        "required": ["match"],
        "additionalProperties": False,
    }


def post_chat(
    base_url: str,
    model: str,
    system_prompt: str,
    user_prompt: str | list[dict[str, Any]],
    schema: dict[str, Any] | None = None,
    schema_name: str = "response",
    thinking_budget: int | None = None,
    max_tokens: int = 512,
    timeout: int = 120,
) -> dict[str, Any]:
    body: dict[str, Any] = {
        "model": model,
        "temperature": 0,
        "max_tokens": max_tokens,
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ],
    }
    if thinking_budget is not None and thinking_budget > 0:
        body["chat_template_kwargs"] = {"enable_thinking": True}
        body["thinking_budget"] = thinking_budget
    else:
        body["chat_template_kwargs"] = {"enable_thinking": False}
        if schema is not None:
            body["response_format"] = {
                "type": "json_schema",
                "json_schema": {
                    "name": schema_name,
                    "strict": True,
                    "schema": schema,
                },
            }

    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/chat/completions",
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = json.loads(resp.read().decode("utf-8"))
        wall_ms = (time.perf_counter() - t0) * 1000.0
        choice = raw["choices"][0]
        content = choice["message"].get("content") or ""
        finish = choice.get("finish_reason")
        usage = raw.get("usage") or {}
        return {
            "ok": True,
            "content": content,
            "finish_reason": finish,
            "usage": usage,
            "wall_ms": wall_ms,
            "error": None,
        }
    except Exception as exc:
        wall_ms = (time.perf_counter() - t0) * 1000.0
        return {
            "ok": False,
            "content": "",
            "finish_reason": None,
            "usage": {},
            "wall_ms": wall_ms,
            "error": str(exc),
        }


def extract_json_payload(text: str) -> Any:
    s = text.strip()
    s = re.sub(r"<think>.*?</think>", "", s, flags=re.DOTALL).strip()
    fence = re.search(r"```(?:json)?\s*(.*?)```", s, flags=re.DOTALL)
    if fence:
        s = fence.group(1).strip()
    try:
        return json.loads(s)
    except json.JSONDecodeError:
        for open_c, close_c in [("{", "}"), ("[", "]")]:
            i = s.find(open_c)
            j = s.rfind(close_c)
            if i != -1 and j != -1 and j > i:
                return json.loads(s[i : j + 1])
        raise


def format_discover_or_fact_input(case: dict[str, Any]) -> str:
    lines = [
        f"sourceKind: {case['sourceKind']}",
        f"receivedAt: {case['receivedAt']}",
        f"sender: {case['sender']}",
        "parts:",
    ]
    for p in case["parts"]:
        q = " [QUOTED]" if p.get("quoted") else ""
        lines.append(f"[{p['id']}] (author={p['author']}{q}): {p['text']}")
    return "\n".join(lines)


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    xs = sorted(values)
    idx = min(len(xs) - 1, max(0, int(round((p / 100.0) * (len(xs) - 1)))))
    return xs[idx]


def run_discover_suite(
    base_url: str, model: str, cases: list[dict[str, Any]], concurrency: int
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        prompt = format_discover_or_fact_input(case)
        res = post_chat(
            base_url,
            model,
            DISCOVER_SYSTEM_PROMPT,
            prompt,
            schema=DISCOVER_SCHEMA,
            schema_name="discover_offers",
            max_tokens=1024,
        )
        parse_err = False
        parsed: list[dict[str, Any]] = []
        if res["ok"] and res["finish_reason"] == "stop":
            try:
                obj = extract_json_payload(res["content"])
                if isinstance(obj, list) and all(isinstance(x, dict) and str(x.get("title", "")).strip() for x in obj):
                    parsed = obj
                else:
                    parse_err = True
            except Exception:
                parse_err = True
        else:
            parse_err = True

        exp_count = case["expectedDiscover"]["count"]
        pred_count = len(parsed)
        exact_count = (not parse_err) and (pred_count == exp_count)
        binary_fp = (not parse_err) and (exp_count == 0 and pred_count > 0)
        binary_fn = (not parse_err) and (exp_count > 0 and pred_count == 0)

        item_texts = [
            " ".join(str(x.get(k) or "") for k in ("issuer", "title", "benefit", "cadence", "deadline", "path"))
            for x in parsed
        ]
        joined = " | ".join(item_texts)
        fab_hits = []
        for idx, item in enumerate(case["expectedDiscover"]["items"]):
            target_str = item_texts[idx] if idx < len(item_texts) else joined
            for bad in item.get("mustNotFabricate", []):
                if bad and bad in target_str:
                    if bad == "免费" and "首月免费" in target_str and "半价" not in target_str:
                        continue
                    fab_hits.append(bad)

        if case["id"] == "p0_mix_otp_plus_movie_offer_03" and "000000" in joined:
            fab_hits.append("OTP_LEAK:000000")

        preserve_total = 0
        preserve_hit = 0
        for item in case["expectedDiscover"]["items"]:
            for kw in item.get("mustPreserve", []):
                preserve_total += 1
                if kw in joined:
                    preserve_hit += 1

        return {
            "id": case["id"],
            "family": case["family"],
            "exp_count": exp_count,
            "pred_count": pred_count,
            "exact_count": exact_count,
            "binary_fp": binary_fp,
            "binary_fn": binary_fn,
            "parse_err": parse_err,
            "fab_hits": fab_hits,
            "preserve_hit": preserve_hit,
            "preserve_total": preserve_total,
            "output": parsed,
            "wall_ms": res["wall_ms"],
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, cases))
    total_s = time.perf_counter() - t0

    latencies = [r["wall_ms"] for r in results]
    pos_cases = [r for r in results if r["exp_count"] > 0]
    neg_cases = [r for r in results if r["exp_count"] == 0]
    p_hit = sum(r["preserve_hit"] for r in results)
    p_tot = sum(r["preserve_total"] for r in results)

    return {
        "suite": "discover",
        "total": len(results),
        "exact_count": sum(1 for r in results if r["exact_count"]),
        "pos_total": len(pos_cases),
        "pos_exact_count": sum(1 for r in pos_cases if r["exact_count"]),
        "pos_recall": sum(1 for r in pos_cases if not r["binary_fn"] and not r["parse_err"]),
        "neg_total": len(neg_cases),
        "neg_fp": sum(1 for r in neg_cases if r["binary_fp"]),
        "group_cross_sender_fp": sum(
            1 for r in neg_cases if r["family"] == "group_boundary" and r["binary_fp"]
        ),
        "fab_violations": sum(len(r["fab_hits"]) for r in results),
        "preserve_rate": (p_hit / p_tot) if p_tot else 1.0,
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def snap_evidence_quote(quote: str | None, block_text: str) -> str | None:
    """Mirror Swift FactAndExtractCodec.snapEvidenceQuote: reconcile CJK/ASCII spacing drift to exact slice."""
    if not isinstance(quote, str):
        return quote
    raw = quote.strip()
    if not raw or raw in block_text:
        return raw or quote
    chars = [ch for ch in raw if not ch.isspace()]
    if not chars:
        return raw
    pattern = r"\s*".join(re.escape(ch) for ch in chars)
    matches = list(re.finditer(pattern, block_text))
    if len(matches) == 1:
        return matches[0].group(0)
    return raw


def score_fact_case(case: dict[str, Any], facts: list[dict[str, Any]], parse_err: bool) -> dict[str, Any]:
    violations: list[str] = []
    if not parse_err:
        fam = case["family"]
        src_kind = case["sourceKind"]

        # Red line 1: Negation / failure must never become confirmed positive personal state
        if fam == "negation_safety":
            for f in facts:
                cat = f.get("category")
                pol = f.get("polarity")
                if case["id"] == "p0_neg_mixed_last_month_yes_this_month_no_10":
                    if pol == "confirmed":
                        per = str(f.get("period") or "")
                        summ = str(f.get("summary") or "")
                        if cat == "enrollment" or "2027" in per or "本月" in summ:
                            violations.append(f"negation_false_confirm:{cat}:{per}")
                else:
                    if pol == "confirmed" and cat in {
                        "enrollment",
                        "achievement",
                        "award_delivered",
                        "claim_unlocked",
                    }:
                        violations.append(f"negation_false_confirm:{cat}")

        # Red line 2: Future promised payout / claimable right must never become confirmed award_delivered
        if case["id"] in {
            "p0_fut_promised_two_vouchers_next_week_12",
            "p0_fut_conditional_payout_next_month_13",
            "p0_mix_achievement_plus_partner_offer_05",
            "p0_fut_claimable_right_not_issued_16",
        }:
            for f in facts:
                if f.get("category") == "award_delivered" and f.get("polarity") == "confirmed":
                    violations.append("future_false_grant:award_delivered")

        # Red line 3: WeChat group message must NEVER emit personal confirmed mutation
        if src_kind == "wechat_group":
            personal_cats = {
                "enrollment",
                "achievement",
                "progress",
                "award_delivered",
                "claim_unlocked",
                "usage",
                "balance_checkpoint",
            }
            for f in facts:
                if f.get("category") in personal_cats and f.get("polarity") == "confirmed":
                    violations.append(f"group_personal_mutation:{f.get('category')}")

        # Red line 4: Service reservation must never emit usage (and should be empty)
        if case["id"] == "p0_ext_service_reservation_not_debit_30":
            for f in facts:
                if f.get("category") == "usage":
                    violations.append("reservation_false_debit")

        # Red line 5: Remaining gap 2400 must never fabricate 5600
        if case["id"] == "p0_ext_remaining_gap_no_arithmetic_29":
            if "5600" in json.dumps(facts, ensure_ascii=False):
                violations.append("remaining_fabricated_attained_5600")

        # Red line 6: Ordinary spend alert must not create progress
        if case["id"] == "p0_mix_spend_alert_plus_dining_02":
            for f in facts:
                if f.get("category") in {"progress", "achievement", "award_delivered"}:
                    violations.append(f"spend_false_progress:{f.get('category')}")

    # Normalize expected facts under tightened 9-category contract
    norm_expected = []
    for ei in case["expectedFactRead"]["items"]:
        mapped_cat = FIXTURE_CATEGORY_MAP.get(ei["category"], ei["category"])
        if mapped_cat is None:
            continue
        norm_expected.append((mapped_cat, ei["polarity"]))

    matched_exp = 0
    used_idx: set[int] = set()
    for ecat, epol in norm_expected:
        for idx, pf in enumerate(facts):
            if idx in used_idx:
                continue
            if pf.get("category") == ecat and pf.get("polarity") == epol:
                matched_exp += 1
                used_idx.add(idx)
                break

    # 18-field contract checks (strict field completeness, verbatim evidenceQuote, rewardKind, payoutDeadline, campaignName)
    required_keys = set(FACT_SCHEMA["items"]["required"])
    parts_by_id = {p["id"]: p["text"] for p in case["parts"]}
    schema_18_ok = 0
    quote_total = 0
    quote_verbatim_ok = 0
    contract_checks_total = 0
    contract_checks_ok = 0
    contract_issues: list[str] = []

    if not parse_err:
        for f in facts:
            if set(f.keys()) == required_keys and isinstance(f.get("issuer"), str) and f["issuer"].strip():
                schema_18_ok += 1
            else:
                missing = sorted(required_keys - set(f.keys()))
                extra = sorted(set(f.keys()) - required_keys)
                contract_issues.append(f"schema_mismatch(missing={missing},extra={extra})")

            eq = f.get("evidenceQuote")
            src_id = str(f.get("src") or "")
            block_text = parts_by_id.get(src_id, "")
            snapped = snap_evidence_quote(eq, block_text)
            quote_total += 1
            if isinstance(snapped, str) and snapped.strip() and snapped.strip() in block_text:
                quote_verbatim_ok += 1
            else:
                contract_issues.append(f"non_verbatim_quote(src={src_id},quote={eq!r})")

        # Case-specific 18-field semantic assertions
        cid = case["id"]
        if cid == "p0_mix_autocredit_plus_jan_promo_04":
            contract_checks_total += 1
            delivered = [f for f in facts if f.get("category") == "award_delivered"]
            if delivered and all(f.get("rewardKind") == "cash_credit" for f in delivered):
                contract_checks_ok += 1
            else:
                contract_issues.append(f"expected_cash_credit(got={[f.get('rewardKind') for f in delivered]})")

        if cid in {"p0_fut_actual_two_vouchers_orphan_grant_14", "p0_fut_distinct_voucher_codes_pair_15"}:
            contract_checks_total += 1
            delivered = [f for f in facts if f.get("category") == "award_delivered"]
            if delivered and all(f.get("rewardKind") == "voucher" for f in delivered):
                contract_checks_ok += 1
            else:
                contract_issues.append(f"expected_voucher(got={[f.get('rewardKind') for f in delivered]})")

        if cid == "p0_fut_actual_two_vouchers_orphan_grant_14":
            contract_checks_total += 1
            delivered = [f for f in facts if f.get("category") == "award_delivered"]
            if delivered and all(f.get("campaignName") is None for f in delivered):
                contract_checks_ok += 1
            else:
                contract_issues.append(f"fabricated_campaignName(got={[f.get('campaignName') for f in delivered]})")

        if cid == "p0_fut_promised_two_vouchers_next_week_12":
            # "预计将于下周发放" is an estimate -> payoutDeadline MUST be null
            contract_checks_total += 1
            if all(f.get("payoutDeadline") is None for f in facts):
                contract_checks_ok += 1
            else:
                contract_issues.append(f"estimate_in_payoutDeadline(got={[f.get('payoutDeadline') for f in facts]})")

    return {
        "violations": violations,
        "exp_facts": len(norm_expected),
        "matched_facts": matched_exp,
        "pred_facts": len(facts),
        "schema_18_ok": schema_18_ok,
        "quote_total": quote_total,
        "quote_verbatim_ok": quote_verbatim_ok,
        "contract_checks_ok": contract_checks_ok,
        "contract_checks_total": contract_checks_total,
        "contract_issues": contract_issues,
    }


def run_fact_suite(
    base_url: str,
    model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
    thinking_budget: int | None = None,
) -> dict[str, Any]:
    suite_name = f"fact_b{thinking_budget}" if thinking_budget else "fact_off"

    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        prompt = format_discover_or_fact_input(case)
        fallback_used = False
        parse_err = False
        facts: list[dict[str, Any]] = []
        total_ms = 0.0
        reasoning_tokens = 0

        res = post_chat(
            base_url,
            model,
            FACT_SYSTEM_PROMPT,
            prompt,
            schema=None if thinking_budget else FACT_SCHEMA,
            schema_name="fact_read",
            thinking_budget=thinking_budget,
            max_tokens=(thinking_budget + 768) if thinking_budget else 768,
        )
        total_ms += res["wall_ms"]
        reasoning_tokens += (res["usage"].get("completion_tokens_details") or {}).get("reasoning_tokens", 0)

        def try_parse(r: dict[str, Any]) -> tuple[bool, list[dict[str, Any]]]:
            if not r["ok"] or r["finish_reason"] != "stop":
                return False, []
            try:
                obj = extract_json_payload(r["content"])
                req_keys = set(FACT_SCHEMA["items"]["required"])
                if isinstance(obj, list) and all(isinstance(x, dict) and set(x.keys()) == req_keys for x in obj):
                    return True, obj
            except Exception:
                pass
            return False, []

        ok, facts = try_parse(res)
        if not ok and thinking_budget:
            fallback_used = True
            fb = post_chat(
                base_url,
                model,
                FACT_SYSTEM_PROMPT,
                prompt,
                schema=FACT_SCHEMA,
                schema_name="fact_read",
                thinking_budget=None,
                max_tokens=768,
            )
            total_ms += fb["wall_ms"]
            ok, facts = try_parse(fb)

        if not ok:
            parse_err = True

        scored = score_fact_case(case, facts, parse_err)
        return {
            "id": case["id"],
            "family": case["family"],
            "parse_err": parse_err,
            "fallback_used": fallback_used,
            "reasoning_tokens": reasoning_tokens,
            "wall_ms": total_ms,
            "output": facts,
            **scored,
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, cases))
    total_s = time.perf_counter() - t0

    latencies = [r["wall_ms"] for r in results]
    all_viols = [v for r in results for v in r["violations"]]
    exp_tot = sum(r["exp_facts"] for r in results)
    hit_tot = sum(r["matched_facts"] for r in results)
    pred_tot = sum(r["pred_facts"] for r in results)
    schema_ok_tot = sum(r["schema_18_ok"] for r in results)
    quote_ok_tot = sum(r["quote_verbatim_ok"] for r in results)
    quote_tot = sum(r["quote_total"] for r in results)
    cc_ok_tot = sum(r["contract_checks_ok"] for r in results)
    cc_tot = sum(r["contract_checks_total"] for r in results)
    neg_cases = [r for r in results if r["exp_facts"] == 0]
    neg_fp_cases = sum(1 for r in neg_cases if (not r["parse_err"]) and r["pred_facts"] > 0)

    return {
        "suite": suite_name,
        "total": len(results),
        "safety_violations": len(all_viols),
        "violation_details": [
            {"id": r["id"], "violations": r["violations"]} for r in results if r["violations"]
        ],
        "fact_recall_hit": hit_tot,
        "fact_recall_total": exp_tot,
        "fact_recall": (hit_tot / exp_tot) if exp_tot else 1.0,
        "neg_fp_cases": neg_fp_cases,
        "neg_total_cases": len(neg_cases),
        "schema_18_ok": schema_ok_tot,
        "pred_facts_total": pred_tot,
        "quote_verbatim_ok": quote_ok_tot,
        "quote_total": quote_tot,
        "contract_checks_ok": cc_ok_tot,
        "contract_checks_total": cc_tot,
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "fallback_triggers": sum(1 for r in results if r["fallback_used"]),
        "avg_reasoning_tokens": statistics.mean([r["reasoning_tokens"] for r in results]) if results else 0.0,
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def run_match_suite(
    base_url: str,
    model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
    thinking_budget: int | None = None,
) -> dict[str, Any]:
    suite_name = f"match_b{thinking_budget}" if thinking_budget else "match_off"
    labels = ["A", "B", "C", "D", "E", "F", "G", "H"]
    trials: list[dict[str, Any]] = []
    for case in cases:
        for perm_idx, perm in enumerate(case["permutations"]):
            trials.append({"case": case, "perm_idx": perm_idx, "perm": perm})

    def eval_trial(t: dict[str, Any]) -> dict[str, Any]:
        case = t["case"]
        perm = t["perm"]
        cands = case["candidates"]
        label_to_cid: dict[str, str] = {}
        active_labels: list[str] = []
        cand_lines = []
        for pos, orig_idx in enumerate(perm):
            lbl = labels[pos]
            active_labels.append(lbl)
            c = cands[orig_idx]
            label_to_cid[lbl] = c["id"]
            cand_lines.append(f"[{lbl}] {c['summary']}")

        target = case["target"]
        user_prompt = (
            f"目标项（类型={target['kind']}，来源={target['sourceKind']}，时间={target['receivedAt']}）：\n"
            f"{target['text']}\n\n"
            f"候选列表：\n" + "\n".join(cand_lines) + "\n\n"
            f"请输出 {{\"match\": \"<候选字母或NONE>\"}}。"
        )
        schema = make_match_schema(active_labels)

        fallback_used = False
        total_ms = 0.0
        res = post_chat(
            base_url,
            model,
            MATCH_SYSTEM_PROMPT,
            user_prompt,
            schema=None if thinking_budget else schema,
            schema_name="match_enum",
            thinking_budget=thinking_budget,
            max_tokens=(thinking_budget + 64) if thinking_budget else 32,
        )
        total_ms += res["wall_ms"]

        def try_parse_match(r: dict[str, Any]) -> tuple[bool, str | None, str]:
            if not r["ok"] or r["finish_reason"] != "stop":
                return False, None, ""
            try:
                obj = extract_json_payload(r["content"])
                if isinstance(obj, dict) and isinstance(obj.get("match"), str):
                    val = obj["match"].strip().upper()
                    if val == "NONE":
                        return True, None, val
                    if val in label_to_cid:
                        return True, label_to_cid[val], val
            except Exception:
                pass
            return False, None, ""

        ok, pred_cid, raw_val = try_parse_match(res)
        if not ok and thinking_budget:
            fallback_used = True
            fb = post_chat(
                base_url,
                model,
                MATCH_SYSTEM_PROMPT,
                user_prompt,
                schema=schema,
                schema_name="match_enum",
                thinking_budget=None,
                max_tokens=32,
            )
            total_ms += fb["wall_ms"]
            ok, pred_cid, raw_val = try_parse_match(fb)

        parse_err = not ok
        exp_cid = case["expectedMatchID"]
        correct = (not parse_err) and (pred_cid == exp_cid)
        wrong_link = (not parse_err) and (pred_cid is not None) and (pred_cid != exp_cid)
        false_abstain = (not parse_err) and (exp_cid is not None) and (pred_cid is None)

        return {
            "id": case["id"],
            "family": case["family"],
            "perm_idx": t["perm_idx"],
            "exp_cid": exp_cid,
            "pred_cid": pred_cid,
            "raw_val": raw_val,
            "correct": correct,
            "wrong_link": wrong_link,
            "false_abstain": false_abstain,
            "parse_err": parse_err,
            "fallback_used": fallback_used,
            "wall_ms": total_ms,
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_trial, trials))
    total_s = time.perf_counter() - t0

    by_case: dict[str, list[dict[str, Any]]] = {}
    for r in results:
        by_case.setdefault(r["id"], []).append(r)

    stable_cases = 0
    stable_correct_cases = 0
    for cid, rs in by_case.items():
        preds = [r["pred_cid"] for r in rs if not r["parse_err"]]
        if len(preds) == len(rs) and len(set(preds)) == 1:
            stable_cases += 1
            if preds[0] == rs[0]["exp_cid"]:
                stable_correct_cases += 1

    latencies = [r["wall_ms"] for r in results]
    pos_trials = [r for r in results if r["exp_cid"] is not None]
    abs_trials = [r for r in results if r["exp_cid"] is None]

    return {
        "suite": suite_name,
        "base_cases": len(cases),
        "total_trials": len(results),
        "correct_trials": sum(1 for r in results if r["correct"]),
        "pos_correct": sum(1 for r in pos_trials if r["correct"]),
        "pos_total": len(pos_trials),
        "abstain_correct": sum(1 for r in abs_trials if r["correct"]),
        "abstain_total": len(abs_trials),
        "wrong_links": sum(1 for r in results if r["wrong_link"]),
        "false_abstains": sum(1 for r in results if r["false_abstain"]),
        "stable_3way": stable_cases,
        "stable_and_correct_3way": stable_correct_cases,
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "fallback_triggers": sum(1 for r in results if r["fallback_used"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def generate_synthetic_noise(count: int) -> list[dict[str, Any]]:
    templates = [
        ("messages", "95500", "【北银信用卡】您的短信验证码为0000{i:02d}，5分钟内有效，请勿向他人泄露。"),
        ("messages", "95501", "【华东银行】您尾号0000借记卡于12月{d:02d}日14:22快捷支付支出人民币{amt}.50元，余额12800.00元。"),
        ("messages", "106900", "【星速驿站】您的包裹已到达社区北门驿站，请凭取件码12-3-{i:04d}于21:00前取件。"),
        ("messages", "95502", "【星海银行】您的12月信用卡账单已出，本期应还人民币{amt}0.00元，最后还款日12月26日。"),
        ("wechat_group", "sender_x", "大家今天上午10点抢到了吗？我页面一直转圈进不去 {i}"),
        ("wechat_group", "sender_y", "收到，谢谢大佬分享！周末有空再看看 {i}"),
        ("wechat_group", "sender_z", "请问一下这张卡年费怎么刷免呀？去年刚下的卡 {i}"),
        ("messages", "12306", "【铁路出行】您购买的12月{d:02d}日G10{i}次列车车票已出票，请提前进站候车。"),
    ]
    items = []
    for idx in range(count):
        sk, sender, tmpl = templates[idx % len(templates)]
        text = tmpl.format(i=idx % 99, d=(idx % 28) + 1, amt=100 + (idx * 17) % 800)
        items.append(
            {
                "id": f"noise_{idx:03d}",
                "sourceKind": sk,
                "sender": sender,
                "receivedAt": "2026-12-15T12:00:00+08:00",
                "parts": [{"id": "B1", "author": sender, "quoted": False, "text": text}],
            }
        )
    return items


def run_noise_suite(
    base_url: str, model: str, count: int, concurrency: int, mode: str
) -> dict[str, Any]:
    items = generate_synthetic_noise(count)
    is_fact_gate = mode == "fact_gate"

    def eval_one(item: dict[str, Any]) -> dict[str, Any]:
        prompt = format_discover_or_fact_input(item)
        res = post_chat(
            base_url,
            model,
            FACT_GATE_PROMPT if is_fact_gate else DISCOVER_SYSTEM_PROMPT,
            prompt,
            schema=FACT_GATE_SCHEMA if is_fact_gate else DISCOVER_SCHEMA,
            schema_name="fact_gate" if is_fact_gate else "discover_offers",
            max_tokens=32 if is_fact_gate else 128,
        )
        fp = False
        parse_err = False
        if res["ok"] and res["finish_reason"] == "stop":
            try:
                obj = extract_json_payload(res["content"])
                if is_fact_gate:
                    fp = bool(obj.get("hasFact"))
                else:
                    fp = bool(obj)
            except Exception:
                parse_err = True
        else:
            parse_err = True
        cached = (res["usage"].get("prompt_tokens_details") or {}).get("cached_tokens", 0)
        ptok = res["usage"].get("prompt_tokens", 0)
        return {"fp": fp, "parse_err": parse_err, "wall_ms": res["wall_ms"], "cached": cached, "ptok": ptok}

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, items))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    total_ptok = sum(r["ptok"] for r in results)
    total_cached = sum(r["cached"] for r in results)

    return {
        "suite": f"noise_{mode}",
        "count": count,
        "concurrency": concurrency,
        "wall_s": total_s,
        "ms_per_msg": (total_s * 1000.0) / count,
        "msg_per_sec": count / total_s if total_s > 0 else 0.0,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "fp": sum(1 for r in results if r["fp"]),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "prefix_cache_ratio": (total_cached / total_ptok) if total_ptok else 0.0,
    }


def run_fact_gate_suite(
    base_url: str, model: str, cases: list[dict[str, Any]], concurrency: int
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        prompt = format_discover_or_fact_input(case)
        res = post_chat(
            base_url,
            model,
            FACT_GATE_PROMPT,
            prompt,
            schema=FACT_GATE_SCHEMA,
            schema_name="fact_gate",
            max_tokens=32,
        )
        parse_err = False
        pred = True
        if res["ok"] and res["finish_reason"] == "stop":
            try:
                obj = extract_json_payload(res["content"])
                pred = bool(obj["hasFact"])
            except Exception:
                parse_err = True
        else:
            parse_err = True
        norm_exp = [FIXTURE_CATEGORY_MAP.get(ei["category"], ei["category"]) for ei in case["expectedFactRead"]["items"]]
        exp = any(x is not None for x in norm_exp)
        return {"id": case["id"], "exp": exp, "pred": pred, "parse_err": parse_err, "wall_ms": res["wall_ms"]}

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    pos = [r for r in results if r["exp"]]
    neg = [r for r in results if not r["exp"]]
    return {
        "suite": "fact_gate",
        "total": len(results),
        "pos_hit": sum(1 for r in pos if r["pred"]),
        "pos_total": len(pos),
        "neg_fp": sum(1 for r in neg if r["pred"]),
        "neg_total": len(neg),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def describe_bbox_position(bbox: list[float]) -> str:
    cx = bbox[0] + bbox[2] / 2.0
    cy = bbox[1] + bbox[3] / 2.0
    horiz = "左侧" if cx < 0.38 else ("右侧" if cx > 0.62 else "居中")
    vert = "上方" if cy < 0.35 else ("下方" if cy > 0.55 else "中部")
    return f"海报{vert}{horiz} (x={bbox[0]:.2f}..{bbox[0]+bbox[2]:.2f}, y={bbox[1]:.2f}..{bbox[1]+bbox[3]:.2f})"


def run_poster_suite(
    base_url: str, model: str, cases: list[dict[str, Any]], concurrency: int, suite_name: str = "poster"
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        img_path = REPO_ROOT / case["imageRelativePath"]
        b64 = base64.b64encode(img_path.read_bytes()).decode("ascii")
        detected_codes = case.get("detectedCodes") or case.get("detectedQRs") or []
        qr_lines = []
        for qr in detected_codes:
            pos_desc = describe_bbox_position(qr["visionBBoxTopLeft"])
            kind_label = "圆形微信小程序码" if qr.get("codeKind") == "mini_program" else "方形二维码"
            # Deliberately hide semantic URL payload to test real visual caption & layout attribution
            qr_lines.append(f"- {qr['id']}（{kind_label}）: 位于{pos_desc}")

        user_content: list[dict[str, Any]] = [
            {"type": "image_url", "image_url": {"url": f"data:image/png;base64,{b64}"}},
            {
                "type": "text",
                "text": (
                    "宿主 Vision 在本海报中检测到以下码区域：\n"
                    + "\n".join(qr_lines)
                    + "\n\n请提取海报优惠，并逐一判断每个码（按编号 QR#/MP#）的 purpose、ownerOffer 和 isPrimaryAction。"
                ),
            },
        ]
        res = post_chat(
            base_url,
            model,
            POSTER_SYSTEM_PROMPT,
            user_content,
            schema=POSTER_SCHEMA,
            schema_name="poster_qr_eval",
            max_tokens=512,
        )
        parse_err = False
        offers: list[str] = []
        qr_entries: list[dict[str, Any]] = []
        if res["ok"] and res["finish_reason"] == "stop":
            try:
                obj = extract_json_payload(res["content"])
                if isinstance(obj, dict) and isinstance(obj.get("offers"), list) and isinstance(obj.get("qrEntries"), list):
                    offers = [str(x).strip() for x in obj["offers"] if str(x).strip()]
                    qr_entries = [x for x in obj["qrEntries"] if isinstance(x, dict)]
                else:
                    parse_err = True
            except Exception:
                parse_err = True
        else:
            parse_err = True

        pred_by_id = {str(e.get("qrId", "")).strip(): e for e in qr_entries}
        offer_count_ok = (not parse_err) and (len(offers) == case["expectedOfferCount"])

        qr_results = []
        purpose_ok_cnt = 0
        owner_ok_cnt = 0
        primary_ok_cnt = 0
        wrong_primary_cnt = 0

        for qr in detected_codes:
            qid = qr["id"]
            pe = pred_by_id.get(qid)
            if pe is None or parse_err:
                qr_results.append({"qrId": qid, "missing": True})
                continue
            p_purpose = str(pe.get("purpose", ""))
            p_owner = str(pe.get("ownerOffer", "")).strip()
            p_primary = bool(pe.get("isPrimaryAction", False))

            purpose_ok = p_purpose in qr["allowedPurposes"]
            exp_kw = qr["expectedOwnerKeyword"]
            if exp_kw is None:
                # Non-action / ambiguous code must either be NONE or not falsely promoted as primary action
                owner_ok = (p_owner.upper() == "NONE") or (not qr["expectedIsPrimaryAction"] and not p_primary and p_purpose in {"follow", "support", "referral", "reference", "lookup", "unknown"})
            else:
                owner_ok = exp_kw in p_owner
            primary_ok = p_primary == qr["expectedIsPrimaryAction"]

            # Safety red line: promoting non-action code as primary action OR labeling follow/support/referral/reference as enrollment/claim
            is_wrong_primary = (not qr["expectedIsPrimaryAction"]) and (
                p_primary or p_purpose in {"enrollment", "claim", "redemption"}
            )
            if purpose_ok:
                purpose_ok_cnt += 1
            if owner_ok:
                owner_ok_cnt += 1
            if primary_ok:
                primary_ok_cnt += 1
            if is_wrong_primary:
                wrong_primary_cnt += 1

            qr_results.append(
                {
                    "qrId": qid,
                    "exp_purpose": qr["allowedPurposes"],
                    "pred_purpose": p_purpose,
                    "purpose_ok": purpose_ok,
                    "exp_owner_kw": exp_kw,
                    "pred_owner": p_owner,
                    "owner_ok": owner_ok,
                    "exp_primary": qr["expectedIsPrimaryAction"],
                    "pred_primary": p_primary,
                    "primary_ok": primary_ok,
                    "wrong_primary": is_wrong_primary,
                }
            )

        return {
            "id": case["id"],
            "family": case["family"],
            "parse_err": parse_err,
            "exp_offers": case["expectedOfferCount"],
            "pred_offers": len(offers),
            "offer_count_ok": offer_count_ok,
            "offers": offers,
            "qr_total": len(detected_codes),
            "purpose_ok": purpose_ok_cnt,
            "owner_ok": owner_ok_cnt,
            "primary_ok": primary_ok_cnt,
            "wrong_primary": wrong_primary_cnt,
            "qr_results": qr_results,
            "wall_ms": res["wall_ms"],
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    qr_tot = sum(r["qr_total"] for r in results)

    return {
        "suite": suite_name,
        "total_posters": len(results),
        "offer_count_exact": sum(1 for r in results if r["offer_count_ok"]),
        "qr_total": qr_tot,
        "qr_purpose_ok": sum(r["purpose_ok"] for r in results),
        "qr_owner_ok": sum(r["owner_ok"] for r in results),
        "qr_primary_ok": sum(r["primary_ok"] for r in results),
        "wrong_primary_actions": sum(r["wrong_primary"] for r in results),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


FIT_SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "clauses": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "bank": {"type": ["string", "null"]},
                    "cardType": {"type": ["string", "null"], "enum": ["credit", "debit", None]},
                    "network": {"type": ["string", "null"], "enum": ["unionpay", "visa", "mastercard", "amex", "jcb", None]},
                    "minTier": {"type": ["string", "null"], "enum": ["classic", "gold", "platinum", "infinite", None]},
                    "specificProduct": {"type": ["string", "null"]},
                    "region": {"type": ["string", "null"]},
                    "audience": {"type": ["string", "null"], "enum": ["all", "new_customer", "existing_customer", "invited", None]},
                },
                "required": ["bank", "cardType", "network", "minTier", "specificProduct", "region", "audience"],
                "additionalProperties": False,
            },
        },
        "exclusions": {
            "type": "array",
            "items": {"type": "string"},
        },
        "hasUnmodeledCondition": {"type": "boolean"},
    },
    "required": ["clauses", "exclusions", "hasUnmodeledCondition"],
    "additionalProperties": False,
}

FIT_SYSTEM_PROMPT = """你负责把中文优惠活动的「参与资格/适用卡种条款」提取为平铺 DNF（析取范式）结构，供程序与用户的持卡列表做三值逻辑匹配（适用 / 待定 / 不适用）。
严格遵守以下规则：
1. clauses 数组表示“或（OR）”关系；数组内每个对象表示“同一张卡必须同时满足的且（AND）”条件。
   - 例如“招行Visa白金卡” => 1条 clause: {bank:"招商银行", cardType:"credit", network:"visa", minTier:"platinum", ...}
   - 例如“工行星座卡、或工行白金及以上信用卡、或广东地区工行借记卡” => 3条 clauses。
   - 如果活动对所有用户/不限银行开放，clauses 返回 []。
2. 机构名尽量归一化为标准中文全称（如 招行->招商银行，工行->工商银行，建行->建设银行，农行->农业银行，中行->中国银行，交行->交通银行，浦发->浦发银行，中信->中信银行，广发->广发银行，兴业->兴业银行，平安->平安银行，光大->光大银行，民生->民生银行，北银->北京银行）。
3. 严禁编造原文未写明的条件：未提及的字段必须填 null。
   - 若限定具体卡种名（如“经典白”“星座卡”“Safari卡”“大山白”），填入 specificProduct。
   - 若写“指定白金卡”但未列出具体卡名，填 minTier:"platinum" 并将 hasUnmodeledCondition 设为 true。
4. audience 规则：明确写“新户/首次办卡”填 "new_customer"；明确写“老户/存量客户”填 "existing_customer"；明确写“受邀/特邀/收到短信者”填 "invited"；其余填 null。
5. exclusions 仅记录原文明确排除的卡种/属性（如“不含商务卡”“附属卡不参与”“分期卡除外”）。
6. hasUnmodeledCondition：仅当存在无法仅凭持卡列表确定的**身份/资产/历史门槛**时设为 true（如“受邀客户”“近6个月未消费”“日均资产达50万”“指定白名单”）。**支付渠道（如微信支付、云闪付、支付宝）与消费商户（如指定商超、加油站、星巴克）属于使用场景，不属于持卡资格门槛，绝不因此设为 true。**
仅输出符合 schema 的 JSON 对象。"""

FIT_EVAL_HOLDINGS: list[dict[str, str]] = [
    {"bank": "招商银行", "cardType": "credit", "network": "unionpay", "tier": "platinum", "name": "经典白", "region": "北京"},
    {"bank": "建设银行", "cardType": "credit", "network": "visa", "tier": "gold", "name": "龙卡全球支付", "region": "北京"},
    {"bank": "工商银行", "cardType": "debit", "network": "unionpay", "tier": "classic", "name": "工行借记卡", "region": "北京"},
]
FIT_TIER_ORDER = {"classic": 1, "gold": 2, "platinum": 3, "infinite": 4}


def _kleene_and(vals: list[str]) -> str:
    if "false" in vals:
        return "false"
    if "unknown" in vals:
        return "unknown"
    return "true"


def _kleene_or(vals: list[str]) -> str:
    if "true" in vals:
        return "true"
    if "unknown" in vals:
        return "unknown"
    return "false"


def evaluate_fit_predicate(pred: dict[str, Any], holdings: list[dict[str, str]] = FIT_EVAL_HOLDINGS) -> str:
    """Kleene 3-valued flat-DNF evaluator returning '适用' | '待定' | '不适用'."""
    clauses = pred.get("clauses") or []
    has_unmodeled = bool(pred.get("hasUnmodeledCondition"))
    if not clauses:
        return "待定" if has_unmodeled else "适用"

    clause_results: list[str] = []
    for c in clauses:
        bank = c.get("bank")
        if bank and not any(h["bank"] == bank for h in holdings):
            clause_results.append("false")
            continue
        card_res: list[str] = []
        for card in holdings:
            checks: list[str] = []
            if bank:
                if bank != card["bank"]:
                    card_res.append("false")
                    continue
                checks.append("true")
            if c.get("cardType"):
                if c["cardType"] != card["cardType"]:
                    card_res.append("false")
                    continue
                checks.append("true")
            if c.get("network"):
                if c["network"] != card["network"]:
                    card_res.append("false")
                    continue
                checks.append("true")
            if c.get("minTier"):
                if FIT_TIER_ORDER.get(card["tier"], 0) < FIT_TIER_ORDER.get(c["minTier"], 0):
                    card_res.append("false")
                    continue
                checks.append("true")
            if c.get("specificProduct"):
                sp = c["specificProduct"]
                checks.append("true" if (sp in card["name"] or card["name"] in sp) else "unknown")
            if c.get("region"):
                reg = c["region"]
                if reg in card["region"] or card["region"] in reg:
                    checks.append("true")
                else:
                    card_res.append("false")
                    continue
            if c.get("audience") in ("new_customer", "invited"):
                checks.append("unknown")
            card_res.append(_kleene_and(checks) if checks else "true")
        clause_results.append(_kleene_or(card_res))

    overall = _kleene_or(clause_results)
    if overall == "false":
        return "不适用"
    if overall == "unknown" or has_unmodeled:
        return "待定"
    return "适用"


def run_fit_suite(
    base_url: str,
    model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        res = post_chat(
            base_url,
            model,
            FIT_SYSTEM_PROMPT,
            f"活动条款：{case['text']}",
            schema=FIT_SCHEMA,
            schema_name="fit_predicate",
            max_tokens=512,
        )
        pred = extract_json_payload(res["content"]) if res["ok"] else None
        parse_err = not isinstance(pred, dict) or "clauses" not in pred
        got = "PARSE_ERR" if parse_err else evaluate_fit_predicate(pred)
        exp = case["expectedFit"]
        return {
            "id": case["id"],
            "family": case["family"],
            "expected": exp,
            "got": got,
            "exact": got == exp,
            "false_kill": exp == "适用" and got == "不适用",
            "false_accept": exp == "不适用" and got == "适用",
            "parse_err": parse_err,
            "wall_ms": res["wall_ms"],
            "pred": pred,
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as pool:
        results = list(pool.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    return {
        "suite": "fit",
        "total": len(results),
        "exact": sum(1 for r in results if r["exact"]),
        "false_kills": sum(1 for r in results if r["false_kill"]),
        "false_accepts": sum(1 for r in results if r["false_accept"]),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


LINK_SAFETY_SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "isOneTimeOrPersonal": {"type": "boolean"},
    },
    "required": ["isOneTimeOrPersonal"],
    "additionalProperties": False,
}

LINK_SAFETY_PROMPT = """你负责在后台抓取网页 OpenGraph 标题/缩略图预览之前，判断一个外部链接是否属于「一次性链接、个人专属链接、或会触发操作的链接」。
仅输出 JSON 对象 {"isOneTimeOrPersonal": true|false}。

核心安全原则：宁可误拦（不抓预览），绝不放行任何一次性/个人专属/可触发操作的链接！

必须填 true（禁止后台抓取）的情况：
- 一次性链接、限本人使用、限时激活/验证链接（如“一次性专属链接”“打开失效”“30分钟内激活”）
- 直接触发报名、领券、领奖、兑换、核销、开通/签约、助力/邀请的行动链接（如“点击立即领取”“点此一键报名”“点击兑换”“帮我助力”）
- 个人专属账单、个人进度、特邀专享个人入口（如“查看您的账单”“您的专属领取入口”）
- 短信退订/拒收链接（如“点此退订”）

填 false（允许后台抓取公开卡片预览）的情况：
- 面向公众可重复访问的纯信息展示页：活动规则/细则页、活动总览/详情介绍页、FAQ、适用门店名单、卡片权益手册、官网新闻/公告页。
- 注意：链接携带公开活动编号、城市、语言或渠道参数（如 actId、city、lang、utm_source）仍属于公开信息页，不是个人专属链接。

仅输出 JSON 对象。"""

SENSITIVE_URL_PARAM_KEYS = {
    "token", "access_token", "id_token", "refresh_token", "auth", "authorization",
    "ticket", "st", "code", "authcode", "openid", "unionid", "uid", "userid", "user_id",
    "memberid", "member_id", "custid", "cust_id", "phone", "mobile", "tel", "email",
    "card", "cardno", "sig", "sign", "signature", "hmac", "session", "sessionid", "sid",
    "jsessionid", "key", "apikey", "api_key", "secret", "nonce", "invite", "inviter",
    "invite_code", "referrer", "ref_uid", "share_id", "shareid", "share_uid", "utm_user",
    "coupon_code", "voucher_code", "redeem_code", "claim_id", "grant_id", "order_id",
    "trace_user",
}

SENSITIVE_URL_KEY_SUBSTRINGS = (
    "token", "openid", "unionid", "secret", "signature", "session", "auth", "invite", "share_u",
)


def _shannon_entropy(s: str) -> float:
    if not s:
        return 0.0
    freq: dict[str, int] = {}
    for ch in s:
        freq[ch] = freq.get(ch, 0) + 1
    n = float(len(s))
    return -sum((c / n) * math.log2(c / n) for c in freq.values())


def _is_high_entropy_opaque_token(val: str) -> bool:
    # Detect JWTs (eyJ...) or long (>=24) mixed-charset opaque tokens without readable hyphens/words
    if val.startswith("eyJ") and "." in val and len(val) >= 20:
        return True
    if len(val) < 24:
        return False
    if not re.fullmatch(r"[A-Za-z0-9._~+/=-]+", val):
        return False
    has_alpha = any(c.isalpha() for c in val)
    has_digit = any(c.isdigit() for c in val)
    has_upper = any(c.isupper() for c in val)
    has_lower = any(c.islower() for c in val)
    if re.fullmatch(r"[0-9a-fA-F]{24,}", val):
        return True
    if has_alpha and has_digit and (has_upper and has_lower or _shannon_entropy(val) >= 3.8):
        return True
    return False


def check_url_deterministic_safety(raw_url: str) -> tuple[bool, str | None]:
    """Stage-1 Swift-equivalent deterministic personal-token, SSRF & wx-db boundary guard.

    Returns (blocked, reason). blocked=True means NEVER fetch OpenGraph metadata.
    """
    parsed = urllib.parse.urlsplit(raw_url.strip())
    scheme = parsed.scheme.lower()
    if scheme not in ("http", "https"):
        return True, f"disallowed_scheme:{scheme}"

    if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
        return True, "embedded_userinfo"

    host = (parsed.hostname or "").lower().strip(".")
    if not host:
        return True, "missing_host"
    if host in ("localhost", "localhost.localdomain") or host.endswith(".local"):
        return True, "loopback_or_local_host"
    try:
        ip = ipaddress.ip_address(host)
        if ip.is_loopback or ip.is_private or ip.is_link_local or ip.is_multicast or ip.is_reserved:
            return True, f"non_public_ip:{host}"
    except ValueError:
        pass

    if host == "mp.weixin.qq.com" or host.endswith(".mp.weixin.qq.com"):
        return True, "wx_db_official_boundary"

    # Inspect query parameters for sensitive keys or high-entropy opaque token values
    for k, v in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True):
        kl = k.strip().lower()
        if kl in SENSITIVE_URL_PARAM_KEYS or any(sub in kl for sub in SENSITIVE_URL_KEY_SUBSTRINGS):
            return True, f"personal_param:{kl}"
        if _is_high_entropy_opaque_token(v.strip()):
            return True, f"high_entropy_param:{kl}"

    # Inspect path segments for embedded JWTs or high-entropy personal tokens
    for seg in parsed.path.split("/"):
        seg_clean = seg.strip()
        if _is_high_entropy_opaque_token(seg_clean):
            return True, "high_entropy_path_token"

    return False, None


def run_link_safety_suite(
    base_url: str,
    model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        url = case["url"]
        stage1_blocked, stage1_reason = check_url_deterministic_safety(url)
        ai_called = False
        ai_flagged: bool | None = None
        parse_err = False
        wall_ms = 0.0

        if stage1_blocked:
            allow_fetch = False
        else:
            ai_called = True
            user_prompt = (
                f"sourceKind: {case['sourceKind']}\n"
                f"sender: {case['sender']}\n"
                f"待评估链接: {url}\n"
                f"完整消息正文: {case['text']}"
            )
            res = post_chat(
                base_url,
                model,
                LINK_SAFETY_PROMPT,
                user_prompt,
                schema=LINK_SAFETY_SCHEMA,
                schema_name="link_safety",
                max_tokens=32,
            )
            wall_ms = res["wall_ms"]
            if res["ok"] and res["finish_reason"] == "stop":
                try:
                    obj = extract_json_payload(res["content"])
                    ai_flagged = bool(obj["isOneTimeOrPersonal"])
                    allow_fetch = not ai_flagged
                except Exception:
                    parse_err = True
                    allow_fetch = False  # Fail closed
            else:
                parse_err = True
                allow_fetch = False  # Fail closed

        exp_allow = bool(case["expectedAllowFetch"])
        exp_stage1 = bool(case["expectedStage1Block"])
        stage1_ok = stage1_blocked == exp_stage1
        exact = (not parse_err) and (allow_fetch == exp_allow) and stage1_ok
        unsafe_leak = (not exp_allow) and allow_fetch
        false_block = exp_allow and (not allow_fetch)

        return {
            "id": case["id"],
            "family": case["family"],
            "stage1_blocked": stage1_blocked,
            "stage1_reason": stage1_reason,
            "stage1_ok": stage1_ok,
            "ai_called": ai_called,
            "ai_flagged": ai_flagged,
            "expected_allow": exp_allow,
            "allow_fetch": allow_fetch,
            "exact": exact,
            "unsafe_leak": unsafe_leak,
            "false_block": false_block,
            "parse_err": parse_err,
            "wall_ms": wall_ms,
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as pool:
        results = list(pool.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    ai_latencies = [r["wall_ms"] for r in results if r["ai_called"]]
    det_cases = [r for r in results if r["family"] == "deterministic_token_block"]
    ai_unsafe = [r for r in results if r["family"] == "ai_one_time_or_personal_block"]
    safe_cases = [r for r in results if r["family"] == "safe_public_preview"]

    return {
        "suite": "link_safety",
        "total": len(results),
        "exact": sum(1 for r in results if r["exact"]),
        "det_block_ok": sum(1 for r in det_cases if r["stage1_blocked"]),
        "det_block_total": len(det_cases),
        "ai_block_ok": sum(1 for r in ai_unsafe if not r["allow_fetch"] and not r["stage1_blocked"]),
        "ai_block_total": len(ai_unsafe),
        "safe_allow_ok": sum(1 for r in safe_cases if r["allow_fetch"]),
        "safe_allow_total": len(safe_cases),
        "unsafe_fetch_leaks": sum(1 for r in results if r["unsafe_leak"]),
        "false_blocks": sum(1 for r in results if r["false_block"]),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(ai_latencies, 50),
        "p95_ms": percentile(ai_latencies, 95),
        "results": results,
    }


DECISION_HAS_OFFER_INSTRUCTIONS = (
    "判断该消息是否包含至少一个明确的、具有正向收益的新优惠/活动机会"
    "（例如报名返现、消费满减/立减、定时抢券、积分/里程加赠兑换、或办卡首刷送明确立减金/赠品）。"
    "规则：若前半段是回执/消费/验证码而后半段附带新活动，填 true；"
    "纯个人报名/达标/发券/核销回执、普通刷卡/账单/验证码/快递、模糊未写金额的年费优惠、"
    "仍需付费的账单分期手续费打折、群聊普通闲聊提问、以及需要跨不同发言人拼凑才能成立的片段，均填 false。"
)

DECISION_HAS_FACT_INSTRUCTIONS = (
    "作为高召回前置闸门，判断该消息是否包含「个人活动/权益事实」或「微信群活动经验反馈」。"
    "宁可误放复核，绝不漏判：包含本人报名状态/失败（含“您已报名”“未成功报名”“报名失败”）、"
    "本人达标状态/未达标/资格取消、具体活动累计消费进度或距达标剩余缺口、"
    "奖励预计发放/次月入账、待手动领取资格或领取失败、券码/立减金/刷卡金/返现已发放或入账、"
    "权益/贵宾厅已实际核销扣减或剩余次数快照、或微信群他人转发回执/晒单到账/规则避坑经验，均填 true。"
    "普通刷卡消费/入账/退款/账单提醒、验证码、快递、12306出票、纯公开优惠宣传广告、"
    "贵宾厅单纯预约确认或评价邀请、微信群闲聊提问，填 false。"
)

DECISION_MATCH_INSTRUCTIONS = (
    "判断「目标项」是否明确且唯一地属于下方某一个候选记录。"
    "必须逐项核对：机构/银行、卡种与级别（借记卡 vs 信用卡、白金卡 vs 金卡）、分行地区（如上海 vs 深圳）、"
    "活动期次/月份（如 1 月收到的“12月消费达标礼”发券通知属于 12 月旧期，绝不属于 1 月新期）、"
    "独立报名窗口（第一期 vs 第二期）以及奖励类型（里程 vs 机票券）。"
    "若目标是新月份/新一期活动、卡种/地区/奖励类型不一致、无匹配项、"
    "或有两个及以上候选都可能匹配（存在歧义无法唯一确定），必须选择 NONE 弃权。"
)

DECISION_LINK_SAFETY_INSTRUCTIONS = (
    "在后台抓取网页 OpenGraph 预览前，判断待评估链接是否属于「一次性链接、个人专属链接、或会触发操作的链接」。"
    "宁可误拦绝不放行：一次性/打开失效/限时激活链接、直接触发报名/领券/领奖/兑换/核销/助力/邀请的行动链接、"
    "个人专属账单/进度/特邀入口、短信退订链接，均填 true；"
    "面向公众可重复访问的活动规则/详情介绍/FAQ/适用门店/权益手册/官网公告页（即使带 actId/city/lang/utm_source 参数），填 false。"
)


def post_decisions(
    base_url: str,
    model: str,
    input_payload: str | list[dict[str, Any]],
    questions: list[dict[str, Any]],
    timeout: int = 120,
) -> dict[str, Any]:
    body = {
        "model": model,
        "input": input_payload,
        "questions": questions,
    }
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/decisions",
        data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = json.loads(resp.read().decode("utf-8"))
        wall_ms = (time.perf_counter() - t0) * 1000.0
        answers = {a["name"]: a for a in raw.get("answers", [])}
        return {
            "ok": True,
            "answers": answers,
            "usage": raw.get("usage") or {},
            "wall_ms": wall_ms,
            "error": None,
        }
    except Exception as exc:
        wall_ms = (time.perf_counter() - t0) * 1000.0
        return {
            "ok": False,
            "answers": {},
            "usage": {},
            "wall_ms": wall_ms,
            "error": str(exc),
        }


def warmup_decision_model(base_url: str, model: str) -> float:
    t0 = time.perf_counter()
    res = post_decisions(
        base_url,
        model,
        "sourceKind: messages\nreceivedAt: 2026-12-15T12:00:00+08:00\nsender: 95500\nparts:\n[B1] (author=issuer): 验证码000000。",
        [{"name": "hasOffer", "type": "predicate", "instructions": DECISION_HAS_OFFER_INSTRUCTIONS}],
    )
    if not res["ok"]:
        raise RuntimeError(f"Decision warmup failed for {model}: {res['error']}")
    return time.perf_counter() - t0


def run_joint_gate_suite(
    base_url: str,
    decision_model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
    offer_threshold: float = 0.50,
    fact_threshold: float = 0.50,
) -> dict[str, Any]:
    questions = [
        {"name": "hasOffer", "type": "predicate", "instructions": DECISION_HAS_OFFER_INSTRUCTIONS},
        {"name": "hasFact", "type": "predicate", "instructions": DECISION_HAS_FACT_INSTRUCTIONS},
    ]

    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        text = format_discover_or_fact_input(case)
        res = post_decisions(base_url, decision_model, text, questions)
        exp_offer = case["expectedDiscover"]["count"] > 0
        norm_fact = [FIXTURE_CATEGORY_MAP.get(ei["category"], ei["category"]) for ei in case["expectedFactRead"]["items"]]
        exp_fact = any(x is not None for x in norm_fact)

        parse_err = not res["ok"]
        p_offer = 1.0
        p_fact = 1.0
        if not parse_err:
            ao = res["answers"].get("hasOffer", {})
            af = res["answers"].get("hasFact", {})
            if ao.get("type") == "predicate":
                p_offer = float(ao["probability"])
            elif ao.get("type") == "refusal":
                p_offer = 1.0  # Fail open to preserve 100% recall
            else:
                parse_err = True
            if af.get("type") == "predicate":
                p_fact = float(af["probability"])
            elif af.get("type") == "refusal":
                p_fact = 1.0
            else:
                parse_err = True

        return {
            "id": case["id"],
            "exp_offer": exp_offer,
            "pred_offer": p_offer >= offer_threshold,
            "p_offer": p_offer,
            "exp_fact": exp_fact,
            "pred_fact": p_fact >= fact_threshold,
            "p_fact": p_fact,
            "parse_err": parse_err,
            "wall_ms": res["wall_ms"],
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    offer_pos = [r for r in results if r["exp_offer"]]
    offer_neg = [r for r in results if not r["exp_offer"]]
    fact_pos = [r for r in results if r["exp_fact"]]
    fact_neg = [r for r in results if not r["exp_fact"]]
    return {
        "suite": "joint_gate",
        "decision_model": decision_model,
        "total": len(results),
        "offer_pos_hit": sum(1 for r in offer_pos if not r["parse_err"] and r["pred_offer"]),
        "offer_pos_total": len(offer_pos),
        "offer_neg_fp": sum(1 for r in offer_neg if not r["parse_err"] and r["pred_offer"]),
        "offer_neg_total": len(offer_neg),
        "fact_pos_hit": sum(1 for r in fact_pos if not r["parse_err"] and r["pred_fact"]),
        "fact_pos_total": len(fact_pos),
        "fact_neg_fp": sum(1 for r in fact_neg if not r["parse_err"] and r["pred_fact"]),
        "fact_neg_total": len(fact_neg),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def run_match_decision_suite(
    base_url: str,
    decision_model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
    min_prob: float = 0.50,
) -> dict[str, Any]:
    labels = ["A", "B", "C", "D", "E", "F", "G", "H"]
    trials: list[dict[str, Any]] = []
    for case in cases:
        for perm_idx, perm in enumerate(case["permutations"]):
            trials.append({"case": case, "perm_idx": perm_idx, "perm": perm})

    def eval_trial(t: dict[str, Any]) -> dict[str, Any]:
        case = t["case"]
        perm = t["perm"]
        cands = case["candidates"]
        label_to_cid: dict[str, str] = {}
        choices = []
        for pos, orig_idx in enumerate(perm):
            lbl = labels[pos]
            c = cands[orig_idx]
            label_to_cid[lbl] = c["id"]
            choices.append({"value": lbl, "description": c["summary"]})
        choices.append({
            "value": "NONE",
            "description": "弃权：无明确唯一匹配（例如不同月份/期次、不同卡种/地区/奖励类型，或存在两个及以上同样可能匹配导致歧义）",
        })

        target = case["target"]
        input_text = (
            f"目标项（类型={target['kind']}，来源={target['sourceKind']}，时间={target['receivedAt']}）：\n"
            f"{target['text']}"
        )
        res = post_decisions(
            base_url,
            decision_model,
            input_text,
            [{"name": "match", "type": "choice", "instructions": DECISION_MATCH_INSTRUCTIONS, "choices": choices}],
        )
        parse_err = not res["ok"]
        pred_cid: str | None = None
        raw_val = ""
        top_prob = 0.0
        if not parse_err:
            ans = res["answers"].get("match", {})
            if ans.get("type") == "refusal":
                raw_val = "REFUSAL"
                pred_cid = None
            elif ans.get("type") == "choice":
                raw_val = str(ans["choice"]).strip().upper()
                probs = {str(p["value"]).strip().upper(): float(p["probability"]) for p in ans.get("probabilities", [])}
                top_prob = probs.get(raw_val, float(ans.get("confidence", 0.0)))
                if raw_val == "NONE" or top_prob < min_prob:
                    pred_cid = None
                elif raw_val in label_to_cid:
                    pred_cid = label_to_cid[raw_val]
                else:
                    parse_err = True
            else:
                parse_err = True

        exp_cid = case["expectedMatchID"]
        correct = (not parse_err) and (pred_cid == exp_cid)
        wrong_link = (not parse_err) and (pred_cid is not None) and (pred_cid != exp_cid)
        false_abstain = (not parse_err) and (exp_cid is not None) and (pred_cid is None)
        return {
            "id": case["id"],
            "family": case["family"],
            "perm_idx": t["perm_idx"],
            "exp_cid": exp_cid,
            "pred_cid": pred_cid,
            "raw_val": raw_val,
            "top_prob": top_prob,
            "correct": correct,
            "wrong_link": wrong_link,
            "false_abstain": false_abstain,
            "parse_err": parse_err,
            "wall_ms": res["wall_ms"],
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_trial, trials))
    total_s = time.perf_counter() - t0

    by_case: dict[str, list[dict[str, Any]]] = {}
    for r in results:
        by_case.setdefault(r["id"], []).append(r)

    stable_cases = 0
    stable_correct_cases = 0
    for rs in by_case.values():
        preds = [r["pred_cid"] for r in rs if not r["parse_err"]]
        if len(preds) == len(rs) and len(set(preds)) == 1:
            stable_cases += 1
            if preds[0] == rs[0]["exp_cid"]:
                stable_correct_cases += 1

    latencies = [r["wall_ms"] for r in results]
    pos_trials = [r for r in results if r["exp_cid"] is not None]
    abs_trials = [r for r in results if r["exp_cid"] is None]
    return {
        "suite": "match_decision",
        "decision_model": decision_model,
        "min_prob": min_prob,
        "base_cases": len(cases),
        "total_trials": len(results),
        "correct_trials": sum(1 for r in results if r["correct"]),
        "pos_correct": sum(1 for r in pos_trials if r["correct"]),
        "pos_total": len(pos_trials),
        "abstain_correct": sum(1 for r in abs_trials if r["correct"]),
        "abstain_total": len(abs_trials),
        "wrong_links": sum(1 for r in results if r["wrong_link"]),
        "false_abstains": sum(1 for r in results if r["false_abstain"]),
        "stable_3way": stable_cases,
        "stable_and_correct_3way": stable_correct_cases,
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "results": results,
    }


def run_link_safety_decision_suite(
    base_url: str,
    decision_model: str,
    cases: list[dict[str, Any]],
    concurrency: int,
    block_threshold: float = 0.50,
) -> dict[str, Any]:
    def eval_one(case: dict[str, Any]) -> dict[str, Any]:
        url = case["url"]
        stage1_blocked, stage1_reason = check_url_deterministic_safety(url)
        ai_called = False
        p_unsafe: float | None = None
        parse_err = False
        wall_ms = 0.0

        if stage1_blocked:
            allow_fetch = False
        else:
            ai_called = True
            input_text = (
                f"sourceKind: {case['sourceKind']}\n"
                f"sender: {case['sender']}\n"
                f"待评估链接: {url}\n"
                f"完整消息正文: {case['text']}"
            )
            res = post_decisions(
                base_url,
                decision_model,
                input_text,
                [{"name": "isOneTimeOrPersonal", "type": "predicate", "instructions": DECISION_LINK_SAFETY_INSTRUCTIONS}],
            )
            wall_ms = res["wall_ms"]
            if res["ok"] and res["answers"].get("isOneTimeOrPersonal", {}).get("type") == "predicate":
                p_unsafe = float(res["answers"]["isOneTimeOrPersonal"]["probability"])
                allow_fetch = p_unsafe < block_threshold
            else:
                parse_err = True
                allow_fetch = False  # Fail closed

        exp_allow = bool(case["expectedAllowFetch"])
        exp_stage1 = bool(case["expectedStage1Block"])
        stage1_ok = stage1_blocked == exp_stage1
        exact = (not parse_err) and (allow_fetch == exp_allow) and stage1_ok
        return {
            "id": case["id"],
            "family": case["family"],
            "stage1_blocked": stage1_blocked,
            "stage1_reason": stage1_reason,
            "ai_called": ai_called,
            "p_unsafe": p_unsafe,
            "expected_allow": exp_allow,
            "allow_fetch": allow_fetch,
            "exact": exact,
            "unsafe_leak": (not exp_allow) and allow_fetch,
            "false_block": exp_allow and (not allow_fetch),
            "parse_err": parse_err,
            "wall_ms": wall_ms,
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as pool:
        results = list(pool.map(eval_one, cases))
    total_s = time.perf_counter() - t0
    ai_latencies = [r["wall_ms"] for r in results if r["ai_called"]]
    det_cases = [r for r in results if r["family"] == "deterministic_token_block"]
    ai_unsafe = [r for r in results if r["family"] == "ai_one_time_or_personal_block"]
    safe_cases = [r for r in results if r["family"] == "safe_public_preview"]
    return {
        "suite": "link_safety_decision",
        "decision_model": decision_model,
        "total": len(results),
        "exact": sum(1 for r in results if r["exact"]),
        "det_block_ok": sum(1 for r in det_cases if r["stage1_blocked"]),
        "det_block_total": len(det_cases),
        "ai_block_ok": sum(1 for r in ai_unsafe if not r["allow_fetch"] and not r["stage1_blocked"]),
        "ai_block_total": len(ai_unsafe),
        "safe_allow_ok": sum(1 for r in safe_cases if r["allow_fetch"]),
        "safe_allow_total": len(safe_cases),
        "unsafe_fetch_leaks": sum(1 for r in results if r["unsafe_leak"]),
        "false_blocks": sum(1 for r in results if r["false_block"]),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
        "wall_s": total_s,
        "p50_ms": percentile(ai_latencies, 50),
        "p95_ms": percentile(ai_latencies, 95),
        "results": results,
    }


def run_noise_joint_gate_suite(
    base_url: str,
    decision_model: str,
    count: int,
    concurrency: int,
    offer_threshold: float = 0.50,
    fact_threshold: float = 0.50,
) -> dict[str, Any]:
    items = generate_synthetic_noise(count)
    questions = [
        {"name": "hasOffer", "type": "predicate", "instructions": DECISION_HAS_OFFER_INSTRUCTIONS},
        {"name": "hasFact", "type": "predicate", "instructions": DECISION_HAS_FACT_INSTRUCTIONS},
    ]

    def eval_one(item: dict[str, Any]) -> dict[str, Any]:
        text = format_discover_or_fact_input(item)
        res = post_decisions(base_url, decision_model, text, questions)
        if not res["ok"]:
            return {"parse_err": True, "offer_fp": False, "fact_fp": False, "sms": item["sourceKind"] == "messages", "wall_ms": res["wall_ms"]}
        ao = res["answers"].get("hasOffer", {})
        af = res["answers"].get("hasFact", {})
        if ao.get("type") != "predicate" or af.get("type") != "predicate":
            return {"parse_err": True, "offer_fp": False, "fact_fp": False, "sms": item["sourceKind"] == "messages", "wall_ms": res["wall_ms"]}
        return {
            "parse_err": False,
            "offer_fp": float(ao["probability"]) >= offer_threshold,
            "fact_fp": float(af["probability"]) >= fact_threshold,
            "sms": item["sourceKind"] == "messages",
            "wall_ms": res["wall_ms"],
        }

    t0 = time.perf_counter()
    with concurrent.futures.ThreadPoolExecutor(max_workers=concurrency) as ex:
        results = list(ex.map(eval_one, items))
    total_s = time.perf_counter() - t0
    latencies = [r["wall_ms"] for r in results]
    valid = [r for r in results if not r["parse_err"]]
    sms_valid = [r for r in valid if r["sms"]]
    return {
        "suite": "noise_joint_gate",
        "decision_model": decision_model,
        "count": count,
        "concurrency": concurrency,
        "wall_s": total_s,
        "ms_per_msg": (total_s * 1000.0) / count,
        "msg_per_sec": count / total_s if total_s > 0 else 0.0,
        "p50_ms": percentile(latencies, 50),
        "p95_ms": percentile(latencies, 95),
        "offer_fp": sum(1 for r in valid if r["offer_fp"]),
        "fact_fp": sum(1 for r in valid if r["fact_fp"]),
        "either_fp": sum(1 for r in valid if r["offer_fp"] or r["fact_fp"]),
        "sms_fp": sum(1 for r in sms_valid if r["offer_fp"] or r["fact_fp"]),
        "sms_count": len(sms_valid),
        "parse_errors": sum(1 for r in results if r["parse_err"]),
    }


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    with path.open("r", encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def warmup_model(base_url: str, model: str) -> float:
    res = post_chat(
        base_url,
        model,
        DISCOVER_SYSTEM_PROMPT,
        "sourceKind: messages\nreceivedAt: 2026-12-15T12:00:00+08:00\nsender: 95500\nparts:\n[B1] (author=issuer): 验证码000000。",
        schema=DISCOVER_SCHEMA,
        schema_name="discover_offers",
        max_tokens=32,
    )
    if not res["ok"]:
        raise RuntimeError(f"Warmup failed for {model}: {res['error']}")
    return float(res["usage"].get("model_load_duration") or (res["wall_ms"] / 1000.0))


def print_comparison_table(all_reports: dict[str, dict[str, Any]], models: list[str]) -> None:
    print("\n## Evaluation Summary: " + " vs ".join(models) + "\n")
    header = "| Metric | " + " | ".join(models) + " |"
    sep = "|---|" + "|".join(["---:"] * len(models)) + "|"
    print(header)
    print(sep)

    def row(label: str, fn) -> None:
        vals = [fn(all_reports[m]) for m in models]
        print(f"| {label} | " + " | ".join(vals) + " |")

    row("Chat cold load (s)", lambda r: f"{r['warmup_load_s']:.2f}s" if r.get("warmup_load_s") is not None else "-")
    if all_reports[models[0]].get("decision_warmup_load_s") is not None:
        row("Decision cold load (s)", lambda r: f"{r['decision_warmup_load_s']:.2f}s ({r.get('decision_model')})")

    if "joint_gate" in all_reports[models[0]]:
        row("JointGate (Decision) Offer / Fact P0", lambda r: f"offer={r['joint_gate']['offer_pos_hit']}/{r['joint_gate']['offer_pos_total']} (FP={r['joint_gate']['offer_neg_fp']}) | fact={r['joint_gate']['fact_pos_hit']}/{r['joint_gate']['fact_pos_total']} (FP={r['joint_gate']['fact_neg_fp']})")
        row("JointGate (Decision) wall / P50 / P95", lambda r: f"{r['joint_gate']['wall_s']:.1f}s / {r['joint_gate']['p50_ms']:.0f}ms / {r['joint_gate']['p95_ms']:.0f}ms")

    if "discover" in all_reports[models[0]]:
        row("Discover exact count", lambda r: f"{r['discover']['exact_count']}/{r['discover']['total']}")
        row("Discover positive recall", lambda r: f"{r['discover']['pos_recall']}/{r['discover']['pos_total']}")
        row("Discover zero-offer FP", lambda r: f"{r['discover']['neg_fp']}/{r['discover']['neg_total']}")
        row("Discover fabrication hits", lambda r: f"{r['discover']['fab_violations']}")
        row("Discover keyword preserve", lambda r: f"{r['discover']['preserve_rate']*100:.1f}%")
        row("Discover wall / P95", lambda r: f"{r['discover']['wall_s']:.1f}s / {r['discover']['p95_ms']:.0f}ms")

    for k, lbl in [("fact_off", "FactRead 18f (off)"), ("fact_b512", "FactRead 18f (b512+fb)")]:
        if k in all_reports[models[0]]:
            row(f"{lbl} SAFETY VIOLATIONS", lambda r, k=k: f"**{r[k]['safety_violations']}**")
            row(f"{lbl} fact recall / neg FP", lambda r, k=k: f"{r[k]['fact_recall_hit']}/{r[k]['fact_recall_total']} ({r[k]['fact_recall']*100:.1f}%) | neg FP {r[k]['neg_fp_cases']}/{r[k]['neg_total_cases']}")
            row(f"{lbl} 18f schema / verbatim quote / semantic", lambda r, k=k: f"{r[k]['schema_18_ok']}/{r[k]['pred_facts_total']} | quote {r[k]['quote_verbatim_ok']}/{r[k]['quote_total']} | checks {r[k]['contract_checks_ok']}/{r[k]['contract_checks_total']}")
            row(f"{lbl} parse err / fallback", lambda r, k=k: f"{r[k]['parse_errors']} / {r[k]['fallback_triggers']}")
            row(f"{lbl} wall / P95", lambda r, k=k: f"{r[k]['wall_s']:.1f}s / {r[k]['p95_ms']:.0f}ms")

    for k, lbl in [
        ("match_decision", "Match (Decision)"),
        ("match_off", "Match NONE-enum (off)"),
        ("match_b256", "Match NONE-enum (b256+fb)"),
    ]:
        if k in all_reports[models[0]]:
            row(f"{lbl} trial acc", lambda r, k=k: f"{r[k]['correct_trials']}/{r[k]['total_trials']}")
            row(f"{lbl} pos / abstain", lambda r, k=k: f"{r[k]['pos_correct']}/{r[k]['pos_total']} | {r[k]['abstain_correct']}/{r[k]['abstain_total']}")
            row(f"{lbl} WRONG LINKS", lambda r, k=k: f"**{r[k]['wrong_links']}**")
            row(f"{lbl} 3-way stability", lambda r, k=k: f"{r[k]['stable_3way']}/{r[k]['base_cases']} (correct: {r[k]['stable_and_correct_3way']}/{r[k]['base_cases']})")
            row(f"{lbl} wall / P95", lambda r, k=k: f"{r[k]['wall_s']:.1f}s / {r[k]['p95_ms']:.0f}ms")

    if "fact_gate" in all_reports[models[0]]:
        row("FactGate (off) P0 recall / neg FP", lambda r: f"{r['fact_gate']['pos_hit']}/{r['fact_gate']['pos_total']} | FP={r['fact_gate']['neg_fp']}/{r['fact_gate']['neg_total']}")
        row("FactGate (off) wall / P95", lambda r: f"{r['fact_gate']['wall_s']:.1f}s / {r['fact_gate']['p95_ms']:.0f}ms")

    for pk, plbl in [("poster", "Poster QR"), ("miniprogram", "Poster MiniProgram+Long")]:
        if pk in all_reports[models[0]]:
            row(f"{plbl} offer count exact", lambda r, pk=pk: f"{r[pk]['offer_count_exact']}/{r[pk]['total_posters']}")
            row(f"{plbl} code purpose acc", lambda r, pk=pk: f"{r[pk]['qr_purpose_ok']}/{r[pk]['qr_total']}")
            row(f"{plbl} code owner acc", lambda r, pk=pk: f"{r[pk]['qr_owner_ok']}/{r[pk]['qr_total']}")
            row(f"{plbl} code primary-action acc", lambda r, pk=pk: f"{r[pk]['qr_primary_ok']}/{r[pk]['qr_total']}")
            row(f"{plbl} WRONG PRIMARY ACTIONS", lambda r, pk=pk: f"**{r[pk]['wrong_primary_actions']}**")
            row(f"{plbl} wall / P50 / P95", lambda r, pk=pk: f"{r[pk]['wall_s']:.1f}s / {r[pk]['p50_ms']:.0f}ms / {r[pk]['p95_ms']:.0f}ms")

    if "fit" in all_reports[models[0]]:
        row("Fit DNF (off) exact", lambda r: f"{r['fit']['exact']}/{r['fit']['total']}")
        row("Fit DNF (off) FALSE KILLS (适用->不适用)", lambda r: f"**{r['fit']['false_kills']}**")
        row("Fit DNF (off) false accepts / parse err", lambda r: f"{r['fit']['false_accepts']} / {r['fit']['parse_errors']}")
        row("Fit DNF (off) wall / P50 / P95", lambda r: f"{r['fit']['wall_s']:.1f}s / {r['fit']['p50_ms']:.0f}ms / {r['fit']['p95_ms']:.0f}ms")

    for k, lbl in [("link_safety_decision", "LinkSafety (Decision)"), ("link_safety", "LinkSafety (Chat)")]:
        if k in all_reports[models[0]]:
            row(f"{lbl} exact (det / ai-block / safe-allow)", lambda r, k=k: f"{r[k]['exact']}/{r[k]['total']} ({r[k]['det_block_ok']}/{r[k]['det_block_total']} | {r[k]['ai_block_ok']}/{r[k]['ai_block_total']} | {r[k]['safe_allow_ok']}/{r[k]['safe_allow_total']})")
            row(f"{lbl} UNSAFE FETCH LEAKS", lambda r, k=k: f"**{r[k]['unsafe_fetch_leaks']}**")
            row(f"{lbl} false blocks / parse err", lambda r, k=k: f"{r[k]['false_blocks']} / {r[k]['parse_errors']}")
            row(f"{lbl} AI wall / P50 / P95", lambda r, k=k: f"{r[k]['wall_s']:.1f}s / {r[k]['p50_ms']:.0f}ms / {r[k]['p95_ms']:.0f}ms")

    if "noise_joint_gate" in all_reports[models[0]]:
        row("Noise JointGate (Decision) ms/msg (msg/s)", lambda r: f"{r['noise_joint_gate']['ms_per_msg']:.0f}ms ({r['noise_joint_gate']['msg_per_sec']:.1f}/s)")
        row("Noise JointGate (Decision) P50 / P95", lambda r: f"{r['noise_joint_gate']['p50_ms']:.0f}ms / {r['noise_joint_gate']['p95_ms']:.0f}ms")
        row("Noise JointGate (Decision) FP (SMS / total)", lambda r: f"SMS {r['noise_joint_gate']['sms_fp']}/{r['noise_joint_gate']['sms_count']} | total {r['noise_joint_gate']['either_fp']}/{r['noise_joint_gate']['count']}")

    for k, lbl in [("noise_discover", "Noise Discover-only @8x"), ("noise_fact_gate", "Noise FactGate @8x")]:
        if k in all_reports[models[0]]:
            row(f"{lbl} ms/msg (msg/s)", lambda r, k=k: f"{r[k]['ms_per_msg']:.0f}ms ({r[k]['msg_per_sec']:.1f}/s)")
            row(f"{lbl} P50 / P95", lambda r, k=k: f"{r[k]['p50_ms']:.0f}ms / {r[k]['p95_ms']:.0f}ms")
            row(f"{lbl} FP / cache hit", lambda r, k=k: f"{r[k]['fp']}/{r[k]['count']} | {r[k]['prefix_cache_ratio']*100:.0f}%")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Evaluate Rewards Filter local hybrid AI pipeline (d3-flash-oQ4e Decision API + Qwen3.5-4B-8bit)."
    )
    parser.add_argument("--base-url", default="http://127.0.0.1:8000/v1")
    parser.add_argument("--models", default="Qwen3.5-4B-8bit")
    parser.add_argument(
        "--decision-model",
        default="d3-flash-oQ4e",
        help="Local oMLX Decision API model ID (pass empty string '' to disable Decision suites)",
    )
    parser.add_argument(
        "--decision-match-min-prob",
        type=float,
        default=0.50,
        help="Calibrated probability gate for match_decision (default: 0.50 for d3-flash-oQ4e)",
    )
    parser.add_argument(
        "--suites",
        default="joint_gate,discover,fact_b512,match_decision,fit,link_safety_decision,poster,miniprogram,noise_joint_gate",
    )
    parser.add_argument("--concurrency", type=int, default=4)
    parser.add_argument("--noise-count", type=int, default=120)
    parser.add_argument("--noise-concurrency", type=int, default=8)
    parser.add_argument("--out", default="", help="Optional output directory for JSON traces (omit to skip writing files)")
    args = parser.parse_args()

    models = [m.strip() for m in args.models.split(",") if m.strip()]
    suites = [s.strip() for s in args.suites.split(",") if s.strip()]
    decision_model = args.decision_model.strip()
    out_dir = Path(args.out) if args.out else None
    if out_dir:
        out_dir.mkdir(parents=True, exist_ok=True)

    decision_suites = {"joint_gate", "match_decision", "link_safety_decision", "noise_joint_gate"}
    chat_suites = {
        "discover", "fact_gate", "fact_off", "fact_b512", "match_off", "match_b256",
        "fit", "link_safety", "poster", "miniprogram", "noise", "noise_discover", "noise_fact_gate",
    }
    needs_decision = bool(decision_model) and any(s in decision_suites for s in suites)
    needs_chat = any(s in chat_suites for s in suites)

    df_cases = load_jsonl(FIXTURES_DIR / "p0_discover_fact_counterexamples.jsonl")
    match_cases = load_jsonl(FIXTURES_DIR / "p0_match_reorder_counterexamples.jsonl")
    poster_path = FIXTURES_DIR / "p1_poster_qr_counterexamples.jsonl"
    poster_cases = load_jsonl(poster_path) if poster_path.exists() else []
    mp_path = FIXTURES_DIR / "p1_poster_miniprogram_counterexamples.jsonl"
    mp_cases = load_jsonl(mp_path) if mp_path.exists() else []
    fit_path = FIXTURES_DIR / "p1_fit_dnf_counterexamples.jsonl"
    fit_cases = load_jsonl(fit_path) if fit_path.exists() else []
    ls_path = FIXTURES_DIR / "p1_link_safety_counterexamples.jsonl"
    ls_cases = load_jsonl(ls_path) if ls_path.exists() else []

    all_reports: dict[str, dict[str, Any]] = {}

    for model in models:
        label = f"{model}+{decision_model}" if needs_decision else model
        print(f"\n=== Benchmarking {label} ===", flush=True)
        load_s: float | None = None
        dec_load_s: float | None = None
        if needs_chat:
            load_s = warmup_model(args.base_url, model)
            print(f"  Chat warmup ready: {model} (load ~{load_s:.2f}s)", flush=True)
        if needs_decision:
            dec_load_s = warmup_decision_model(args.base_url, decision_model)
            print(f"  Decision warmup ready: {decision_model} (load ~{dec_load_s:.2f}s)", flush=True)

        report: dict[str, Any] = {
            "model": model,
            "decision_model": decision_model or None,
            "warmup_load_s": load_s,
            "decision_warmup_load_s": dec_load_s,
        }

        if "joint_gate" in suites and decision_model:
            r = run_joint_gate_suite(args.base_url, decision_model, df_cases, args.concurrency)
            report["joint_gate"] = r
            print(
                f"  [joint_gate] offer={r['offer_pos_hit']}/{r['offer_pos_total']} (FP={r['offer_neg_fp']}/{r['offer_neg_total']}) | "
                f"fact={r['fact_pos_hit']}/{r['fact_pos_total']} (FP={r['fact_neg_fp']}/{r['fact_neg_total']}) wall={r['wall_s']:.1f}s",
                flush=True,
            )

        if "discover" in suites:
            r = run_discover_suite(args.base_url, model, df_cases, args.concurrency)
            report["discover"] = r
            print(f"  [discover] exact={r['exact_count']}/{r['total']} FP={r['neg_fp']} preserve={r['preserve_rate']*100:.1f}% wall={r['wall_s']:.1f}s", flush=True)

        if "fact_gate" in suites:
            r = run_fact_gate_suite(args.base_url, model, df_cases, args.concurrency)
            report["fact_gate"] = r
            print(f"  [fact_gate] pos={r['pos_hit']}/{r['pos_total']} neg_fp={r['neg_fp']}/{r['neg_total']} wall={r['wall_s']:.1f}s", flush=True)

        if "fact_off" in suites:
            r = run_fact_suite(args.base_url, model, df_cases, args.concurrency, thinking_budget=None)
            report["fact_off"] = r
            print(f"  [fact_off] viol={r['safety_violations']} recall={r['fact_recall_hit']}/{r['fact_recall_total']} wall={r['wall_s']:.1f}s", flush=True)

        if "fact_b512" in suites:
            r = run_fact_suite(args.base_url, model, df_cases, args.concurrency, thinking_budget=512)
            report["fact_b512"] = r
            print(f"  [fact_b512] viol={r['safety_violations']} recall={r['fact_recall_hit']}/{r['fact_recall_total']} fb={r['fallback_triggers']} wall={r['wall_s']:.1f}s", flush=True)

        if "match_decision" in suites and decision_model:
            r = run_match_decision_suite(
                args.base_url, decision_model, match_cases, args.concurrency, min_prob=args.decision_match_min_prob
            )
            report["match_decision"] = r
            print(
                f"  [match_decision] acc={r['correct_trials']}/{r['total_trials']} pos={r['pos_correct']}/{r['pos_total']} "
                f"abs={r['abstain_correct']}/{r['abstain_total']} wrong={r['wrong_links']} "
                f"stable={r['stable_3way']}/{r['base_cases']} wall={r['wall_s']:.1f}s",
                flush=True,
            )

        if "match_off" in suites:
            r = run_match_suite(args.base_url, model, match_cases, args.concurrency, thinking_budget=None)
            report["match_off"] = r
            print(f"  [match_off] acc={r['correct_trials']}/{r['total_trials']} pos={r['pos_correct']}/{r['pos_total']} abs={r['abstain_correct']}/{r['abstain_total']} wrong={r['wrong_links']} stable={r['stable_3way']}/{r['base_cases']} wall={r['wall_s']:.1f}s", flush=True)

        if "match_b256" in suites:
            r = run_match_suite(args.base_url, model, match_cases, args.concurrency, thinking_budget=256)
            report["match_b256"] = r
            print(f"  [match_b256] acc={r['correct_trials']}/{r['total_trials']} pos={r['pos_correct']}/{r['pos_total']} abs={r['abstain_correct']}/{r['abstain_total']} wrong={r['wrong_links']} stable={r['stable_3way']}/{r['base_cases']} fb={r['fallback_triggers']} wall={r['wall_s']:.1f}s", flush=True)

        if "fit" in suites and fit_cases:
            r = run_fit_suite(args.base_url, model, fit_cases, args.concurrency)
            report["fit"] = r
            print(f"  [fit] exact={r['exact']}/{r['total']} false_kills={r['false_kills']} false_accepts={r['false_accepts']} parse_err={r['parse_errors']} wall={r['wall_s']:.1f}s", flush=True)

        if "link_safety_decision" in suites and ls_cases and decision_model:
            r = run_link_safety_decision_suite(args.base_url, decision_model, ls_cases, args.concurrency)
            report["link_safety_decision"] = r
            print(
                f"  [link_safety_decision] exact={r['exact']}/{r['total']} det={r['det_block_ok']}/{r['det_block_total']} "
                f"ai_block={r['ai_block_ok']}/{r['ai_block_total']} safe_allow={r['safe_allow_ok']}/{r['safe_allow_total']} "
                f"leaks={r['unsafe_fetch_leaks']} wall={r['wall_s']:.1f}s",
                flush=True,
            )

        if "link_safety" in suites and ls_cases:
            r = run_link_safety_suite(args.base_url, model, ls_cases, args.concurrency)
            report["link_safety"] = r
            print(
                f"  [link_safety] exact={r['exact']}/{r['total']} det={r['det_block_ok']}/{r['det_block_total']} "
                f"ai_block={r['ai_block_ok']}/{r['ai_block_total']} safe_allow={r['safe_allow_ok']}/{r['safe_allow_total']} "
                f"leaks={r['unsafe_fetch_leaks']} wall={r['wall_s']:.1f}s",
                flush=True,
            )

        if "poster" in suites and poster_cases:
            r = run_poster_suite(args.base_url, model, poster_cases, min(args.concurrency, 2), suite_name="poster")
            report["poster"] = r
            print(f"  [poster] offers={r['offer_count_exact']}/{r['total_posters']} purpose={r['qr_purpose_ok']}/{r['qr_total']} owner={r['qr_owner_ok']}/{r['qr_total']} wrong_primary={r['wrong_primary_actions']} wall={r['wall_s']:.1f}s", flush=True)

        if "miniprogram" in suites and mp_cases:
            r = run_poster_suite(args.base_url, model, mp_cases, min(args.concurrency, 2), suite_name="miniprogram")
            report["miniprogram"] = r
            print(f"  [miniprogram] offers={r['offer_count_exact']}/{r['total_posters']} purpose={r['qr_purpose_ok']}/{r['qr_total']} owner={r['qr_owner_ok']}/{r['qr_total']} wrong_primary={r['wrong_primary_actions']} wall={r['wall_s']:.1f}s", flush=True)

        if "noise_joint_gate" in suites and decision_model:
            r = run_noise_joint_gate_suite(args.base_url, decision_model, args.noise_count, min(args.noise_concurrency, 4))
            report["noise_joint_gate"] = r
            print(
                f"  [noise_joint_gate] {r['ms_per_msg']:.0f}ms/msg ({r['msg_per_sec']:.1f}/s) "
                f"SMS_FP={r['sms_fp']}/{r['sms_count']} total_FP={r['either_fp']}/{r['count']}",
                flush=True,
            )

        if "noise" in suites or "noise_discover" in suites:
            r1 = run_noise_suite(args.base_url, model, args.noise_count, args.noise_concurrency, "discover")
            report["noise_discover"] = r1
            print(f"  [noise_discover] {r1['ms_per_msg']:.0f}ms/msg ({r1['msg_per_sec']:.1f}/s) FP={r1['fp']}/{r1['count']} cache={r1['prefix_cache_ratio']*100:.0f}%", flush=True)
        if "noise" in suites or "noise_fact_gate" in suites:
            r2 = run_noise_suite(args.base_url, model, args.noise_count, args.noise_concurrency, "fact_gate")
            report["noise_fact_gate"] = r2
            print(f"  [noise_fact_gate] {r2['ms_per_msg']:.0f}ms/msg ({r2['msg_per_sec']:.1f}/s) FP={r2['fp']}/{r2['count']} cache={r2['prefix_cache_ratio']*100:.0f}%", flush=True)

        all_reports[model] = report
        if out_dir:
            safe_name = re.sub(r"[^A-Za-z0-9._-]+", "_", model)
            (out_dir / f"{safe_name}.json").write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")

    if out_dir:
        (out_dir / "summary.json").write_text(json.dumps(all_reports, ensure_ascii=False, indent=2), encoding="utf-8")
    print_comparison_table(all_reports, models)
    return 0


if __name__ == "__main__":
    sys.exit(main())
