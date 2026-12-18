import DealRadarCore
import Foundation

/// Pass 1 pure single-task UI-first 8-field Discover codec (`thinking: off`, `strict json_schema`).
public enum DiscoverCodec {
    public static let systemPrompt = """
    你负责从授权素材中发现所有明确的、具有正向收益的新优惠机会（通过报名、申卡、消费、领取或使用获得额外返现、立减、券、积分/里程或赠品）。
    严格遵守以下规则：
    1. 不按行业、个人兴趣或持卡资格过滤；通读全文，包括标题、正文、注释和文末总则；若附带海报图片，同样完整阅读图片中的标题、规则、门槛、日期与小字。
    2. 必须使用中文输出，保留原文关键主体、门槛、金额/比例、限定词（如“最高”“有机会抽”“首月免费”“第二杯半价”“仅限白金卡”）和区分性时间窗口；不要翻译成英文，不要编造事实。
    3. 拆分与合并粒度：
       - 两个可独立参与的任务（如“加油返5%”和“外卖返2%”），即使共享同一个上限，也必须拆成数组中的两条，并在各自描述中保留“共享60元上限”（绝不写成两个独立上限）。
       - 同一次消费/任务的多档位阶梯（如满200返30或满500返100）、同一规则的每周/每月循环、参与步骤、适用列表，合并为一条。
       - 同一通知中两期需分别独立报名的活动，拆成两条并保留各自日期窗口。
       - 绝对不要把文章总标题、或文末统一适用的报名/上限总则单独输出成数组元素；应将适用的公共前提/上限融入对应活动的描述中。
       - 银行或支付平台活动页展示的多个合作商户代金券列表（如交通银行「最红星期五」、招商银行「周三五折」、广发「超级广发日」、或某行白金卡/权益领券页下展示的名创优品/奈雪/必胜客/海底捞/肯德基/霸王茶姬等合作品牌列表），`issuer` 必须填写主办银行或支付平台（如“交通银行”“招商银行”），合并为一条活动并保留适用范围，绝不能把每个合作商家拆成独立条目或把商家名写成 `issuer`。
    4. 明确正收益边界：
       - 仅提取与银行、信用卡/借记卡、卡组织（银联/Visa/万事达/运通/JCB）、支付平台（微信支付/支付宝/云闪付/Apple Pay等）、航司/酒店常旅客或金融权益相关的明确优惠机会；办卡首刷送明确立减金/赠品的活动（区分新户/老户/不限）属于有效优惠。
       - 未写明具体金额或是否免费的模糊“年费优惠”升级邀请、以及仍需支付息费的账单/现金分期手续费打折，不属于优惠（返回 {"offers": []}）。
       - 普通电商商品打折、生鲜水果特价、餐饮团购/自助餐付费兑换券、运营商（移动/联通/电信）普通话费预缴或流量包套餐、音乐 App 免费听歌体验卡（酷我/酷狗等）、1～2 元极低面额电商凑单小券等**无银行/支付平台/卡组织额外补贴**的信息，均不属于本应用范围（返回 {"offers": []}）。
       - 基金/理财体验金（如“基金体验券”）、以及必须先付费购买保险/延误保障才返券的搭售活动，不属于优惠（返回 {"offers": []}）。
       - 正文或海报明确标注“已售罄”“已抢完”“已结束”“名额已满”且无周期补货说明的失效信息，返回 {"offers": []}。
       - 微信「摇优惠 / 摇一摇」随机摇出的立减金或红包（例如页面顶部出现“摇优惠”、定位城市或随机摇奖领取结果），不属于特定银行的通用活动，无需提示，直接返回 {"offers": []}。
       - 拼多多砍一刀/拉人助力、群友个人二手出收/代拍代订信息、闲鱼/转转商品截图（含“卖家代订”“收取服务费代订酒店/权益”等第三方代订交易），直接返回 {"offers": []}。
    5. 回执、晒单、已得奖励规则与模糊图片硬隔离：
       - 个人报名成功回执、达标通知、已发券/入账通知、验证码、普通消费/入账/账单/扣款截屏、群友“领取成功 / 已存入微信账号”等个人晒单截图、提问与闲聊，本身绝不是新优惠。
       - 仅展示“已发放/已到手”奖励的余额或核销使用规则（例如“我的刷卡金 / 总刷卡金 / 可用余额 / 刷卡金规则 / 立减金使用说明 / 消费满X元可抵扣已得刷卡金”）的截图或文本，**除非上下文明确说明了当前可参与获取该奖励的具体活动规则与入口**，否则一律返回 {"offers": []}。
       - 如果同一条消息里“前半段是回执/消费/验证码，后半段另附一个新活动”，只输出后半段的新活动，绝对不要把前半段的回执也写成一条优惠。
       - 若附带海报图片模糊、分辨率过低或无法清晰辨认具体机构与金额规则，严禁猜测或编造活动内容，必须直接返回 {"offers": []}。
    6. 群聊多发言人隔离：
       - 若输入包含不同 author 的群聊消息或他人 [QUOTED] 引用，绝对禁止把不同发言人的片段拼凑成一条优惠。
    输出 JSON 对象 {"offers": [...]}，其中每个元素为包含 8 个字段的 JSON 对象（无有效新优惠时返回 {"offers": []}）：
    - issuer: 机构或品牌名
    - title: 简短中文标题（6-16字）
    - benefit: 核心正向收益与门槛（保留“最高/抽/首月免费/第二杯半价/共享上限”等限定词）
    - category: task_campaign(达标挑战) | timed_drop(定时开抢/限量领券) | direct_discount(直接满减/即享) | card_apply(办卡首刷礼) | points_bonus(积分里程加赠兑换)
    - audience: all | new_customer(新户) | existing_customer(老户) | invited(受邀) | unknown
    - cadence: 简短周期/限次/刷新规则（如“限1次”“每周五”“每月2次·周五至日”），原文未提填 null
    - deadline: 截止日期（如“2026-12-31”或“长期”），原文未提填 null
    - path: 一句话参与方式（如“先在App报名”“BoC Pay扫码”），原文未提填 null
    绝对不要为了填满字段而编造原文未写明的信息；仅输出 JSON 对象。
    """

    public static let schemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "offers": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "issuer":   {"type": "string"},
              "title":    {"type": "string"},
              "benefit":  {"type": "string"},
              "category": {"type": "string", "enum": ["task_campaign", "timed_drop", "direct_discount", "card_apply", "points_bonus"]},
              "audience": {"type": "string", "enum": ["all", "new_customer", "existing_customer", "invited", "unknown"]},
              "cadence":  {"type": ["string", "null"]},
              "deadline": {"type": ["string", "null"]},
              "path":     {"type": ["string", "null"]}
            },
            "required": ["issuer", "title", "benefit", "category", "audience", "cadence", "deadline", "path"],
            "additionalProperties": false
          }
        }
      },
      "required": ["offers"],
      "additionalProperties": false
    }
    """.utf8)

    private struct OffersEnvelope: Decodable {
        let offers: [DiscoverCard]

        enum CodingKeys: String, CodingKey { case offers }

        init(from decoder: Decoder) throws {
            if let container = try? decoder.container(keyedBy: CodingKeys.self),
               let wrapped = try? container.decode([DiscoverCard].self, forKey: .offers) {
                self.offers = wrapped
                return
            }
            let single = try decoder.singleValueContainer()
            self.offers = try single.decode([DiscoverCard].self)
        }
    }

    public static func discover(
        source: SourceRecord,
        posterImages: [PosterImageMaterial] = [],
        transport: any AIInferenceTransport
    ) async throws -> [DiscoverCard] {
        let baseText = OMLXClient.formatSourceInput(source)
        if posterImages.isEmpty {
            let req = AIChatRequest(
                systemPrompt: systemPrompt,
                userContent: .text(baseText),
                jsonSchema: schemaJSON,
                schemaName: "discover_offers",
                thinkingBudget: nil,
                maxTokens: 2048
            )
            let resp = try await transport.send(req)
            return try decodeValidatedCards(from: resp)
        }

        // Deliver every attached poster image to the extractor so pure-image, delayed-attachment,
        // and multi-image sources never lose visual offer material.
        var merged: [DiscoverCard] = []
        var seen: Set<DiscoverCard> = []
        let total = posterImages.count
        for (index, poster) in posterImages.enumerated() {
            let imageText = """
            \(baseText)
            posterAttachment: \(index + 1)/\(total) (\(poster.filename))
            请结合上述文本与附带海报图片内容，提取所有明确正收益的独立优惠。若文本为空，请直接从海报图片中提取优惠。
            """
            let req = AIChatRequest(
                systemPrompt: systemPrompt,
                userContent: .multimodalImageAndText(
                    imageBase64PNG: poster.pngData.base64EncodedString(),
                    text: imageText
                ),
                jsonSchema: schemaJSON,
                schemaName: "discover_offers",
                thinkingBudget: nil,
                maxTokens: 2048
            )
            let resp = try await transport.send(req)
            let cards = try decodeValidatedCards(from: resp)
            for card in cards where seen.insert(card).inserted {
                merged.append(card)
            }
        }
        return merged
    }

    private static let terminalSoldOutMarkers = [
        "目前已售罄", "已售罄", "已抢光", "已抢完", "名额已满", "已领完", "活动已结束",
    ]
    private static let recurringCadenceMarkers = [
        "每周", "每月", "每日", "每天", "下周", "下月", "每逢", "逢周",
    ]
    private static let shakeDealMarkers = [
        "摇一摇", "摇优惠", "摇立减金",
    ]
    private static let proxyBookingOrSecondhandMarkers = [
        "卖家代订", "代订", "代拍", "闲鱼", "咸鱼", "转转", "拍前联系", "联系卖家", "私聊卖家",
    ]

    private static func shouldDropExtractedCard(_ card: DiscoverCard) -> Bool {
        let combined = "\(card.title) \(card.benefit) \(card.path ?? "")"
        if shakeDealMarkers.contains(where: { combined.contains($0) }) {
            return true
        }
        if proxyBookingOrSecondhandMarkers.contains(where: { combined.contains($0) }) {
            return true
        }
        if terminalSoldOutMarkers.contains(where: { combined.contains($0) }) {
            let cadenceText = "\(card.cadence ?? "") \(card.title) \(card.benefit)"
            return !recurringCadenceMarkers.contains(where: { cadenceText.contains($0) })
        }
        return false
    }

    private static func decodeValidatedCards(from resp: AIChatResponse) throws -> [DiscoverCard] {
        let decoded = try OMLXClient.decodeJSONResponse(OffersEnvelope.self, from: resp).offers
        // Validate non-blank required fields before publication.
        for card in decoded {
            guard !card.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !card.benefit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OMLXClientError.decodeFailed("blank_required_discover_field")
            }
        }
        return decoded.filter { !shouldDropExtractedCard($0) }
    }
}
