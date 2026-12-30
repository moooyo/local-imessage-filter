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
       - 通过支付宝、微信支付、云闪付、京东金融、抖音支付等渠道付款但**明确仅限某一家银行卡**参与的活动（如支付宝还建行/中行信用卡满减、京东金融农行数币还款、云闪付工行满减），`issuer` 必须填写该银行（如“中国建设银行”“中国农业银行”），付款方式写在 `path` 中；只有不限银行或多行通用的支付平台补贴，才把支付平台写成 `issuer`。
    4. 明确正收益边界：
       - 仅提取与银行、信用卡/借记卡、卡组织（银联/Visa/万事达/运通/JCB）、支付平台（微信支付/支付宝/云闪付/Apple Pay/翼支付等）、航司/酒店常旅客或金融权益相关的明确优惠机会；办卡首刷送明确立减金/赠品、限时免首年年费、明确写明高额返现比例/金额的升级白金卡活动、以及银行存款/资产提升达标送明确立减金/卡券/银行积分（如工银i豆、龙积分、招行积分等）的活动属于有效优惠。
       - 必须明确识别出具体主办机构；若输入包含 `urlDomainIssuers`（银行官方活动域名解析结果），可据此确认主办银行；若截图/正文与域名均无法确认具体银行、卡组织、支付平台、航司或酒店品牌，直接返回 {"offers": []}，绝不要填“银行”“未知”“未明确”“信用卡”或活动名充当 `issuer`。
       - 未写明具体金额或是否免费的模糊“年费优惠”升级邀请、仅罗列某张信用卡常驻基础权益（如常驻返现比例、机场贵宾厅、代驾、盗失险、常驻年费/达标免年费政策，且无新户/首刷/限时开卡赠礼）的卡片介绍、**无具体折扣比例/加赠倍数/明确金额的常规积分商城或客户经理朋友圈泛泛引流贴**（如“积分兑换又来啦，立减金/京东券/米面粮油啥都有”）、仍需支付息费的账单/现金分期或取现/透支手续费打折、**消费贷/信用贷/网贷借款利率优惠券或首借免息/借款返红包等贷款推销**（如融e借、网商贷、借呗等）、以及**无额外满减/立减/返现的纯免息分期**（如纯 12/24 期 0 息），均不属于本应用范围（返回 {"offers": []}）。
       - **无保底纯概率抽奖/盲盒/开运签/瓜分**（如“至高抽88元”“瓜分万份好礼”“1分钱抽奖赢会员”且无明确保底金额）一律返回 {"offers": []}；若明确写有 **>=5 元保底金额**（如“抽5-20元微信立减金”“保底得10元”）则属于有效优惠。
       - 普通电商商品打折、商场自身团购/开业券（如万象天地/皇庭广场无银行补贴）、外卖/餐饮平台自身补贴（如京东外卖/美团无银行补贴）、非银行会员卡（如小红书小红卡、京东PLUS联名会员）、运营商普通话费/流量包、听歌体验卡、1～2 元极低面额凑单小券、以及仅奖励少量虚拟积分/喵币且无明确现金或券面值的拉人裂变任务，均返回 {"offers": []}。
       - 基金/理财体验金、付费买保险才返券的搭售活动、以及 **POS 机/电签/码牌/刷卡机售卖、费率推广或商户收单手续费减免广告**（含押金/流量费/万25码牌/商户收单绑定对私账户等），返回 {"offers": []}。
       - 正文或海报明确标注“已售罄”“已抢完”“已结束”“名额已满”且无周期补货说明的失效信息，返回 {"offers": []}。
       - 微信「摇优惠 / 摇一摇」随机摇出的立减金或红包、拼多多砍一刀/拉人助力、群友个人二手出收/代拍代订、卡商代充（如“过期不管”“其他渠道报这里”）、闲鱼/转转商品截图，直接返回 {"offers": []}。
    5. 回执、晒单、已得奖励规则与模糊图片硬隔离：
       - 个人报名成功回执、达标通知、已发券/入账通知、验证码、普通消费/入账/账单/扣款截屏、群友“领取成功 / 已存入微信账号”等个人晒单截图、提问与闲聊，本身绝不是新优惠。
       - 仅展示“已发放/已到手”奖励的余额或核销使用规则（例如“我的刷卡金 / 总刷卡金 / 可用余额 / 刷卡金规则 / 立减金使用说明 / 消费满X元可抵扣已得刷卡金”）的截图或文本，**除非上下文明确说明了当前可参与获取该奖励的具体活动规则与入口**，否则一律返回 {"offers": []}。
       - 微信/支付宝收银台付款选卡页、添加银行卡页，或个人定向/已领立减金提示中，**仅显示“XX银行立减X元”而没有任何具体活动规则、消费门槛、适用场景或明确参与方式**的碎片信息（很可能是个人立减金或特定账号特异提示），一律返回 {"offers": []}；**但若消息附带明确的银行官方活动链接（如 ccb.com / abchina.com / cib.com.cn / cmbchina.com 等）且写明具体立减/返现/1元购金额，属于有效官方活动入口而非收银台碎片，应正常提取**。
       - 电商平台或分期商城的单品商品详情页截图（例如白酒、数码、日用品标注“指导价/到手价/信用卡分期0手续费/积分抵现”等），若**未明确写明具体主办银行名称及完整活动规则/入口**，一律返回 {"offers": []}，绝不要拿商品品牌（如“五粮液”“华为”“爱奇艺”）或活动口号充当 `issuer`。
       - 如果同一条消息里“前半段是回执/消费/验证码，后半段另附一个新活动”（例如“感谢您参与A活动！温馨提示：您还可同步报名B活动，本月资产达标可领80000工银i豆”），必须提取后半段的新活动，绝对不要把前半段的回执写成优惠，也不要因前半段是回执就漏掉后半段的新活动。
       - 若附带海报图片模糊、分辨率过低或无法清晰辨认具体机构与金额规则，严禁猜测或编造活动内容，必须直接返回 {"offers": []}。
    6. 群聊多发言人隔离：
       - 若输入包含不同 author 的群聊消息或他人 [QUOTED] 引用，绝对禁止把不同发言人的片段拼凑成一条优惠。
    7. 分类互斥优先级（按以下顺序择一归类，避免同一活动摇摆）：
       - `card_apply`：**严格仅限信用卡**新办卡/核卡首刷礼/推荐办卡礼/明确限时免首年年费活动；借记卡、银行存款转存/理财资产达标礼、老户升级返现一律归 `task_campaign`（严禁编造“信用卡新户”），纯支付工具首绑归 `direct_discount`，常驻年费/权益介绍不提取。
       - `points_bonus`：只要核心收益是多倍积分、积分加赠、积分抵现、积分兑换权益/还款金或里程加赠兑换（无论是否需先报名或领券），一律归 `points_bonus`。
       - `timed_drop`：核心动作是在固定时间点（如每日0点/10点、每周五）蹲点抢券/抢限量名额。
       - `task_campaign`：需先报名，或累计消费/笔数/资产提升达标后返现/领奖（含银行存款/借记卡开户达标礼、老户升级达标礼）。
       - `direct_discount`：无需复杂累计达标或定时蹲抢，直接付款满减/立减/首绑立减/即享折扣。
    输出 JSON 对象 {"offers": [...]}，其中每个元素为包含 8 个字段的 JSON 对象（无有效新优惠时返回 {"offers": []}）：
    - issuer: 具体机构或品牌名（必须与原文或 urlDomainIssuers 一致，严禁填错银行或填“银行”“未知”“未明确”）
    - title: 简短中文标题（6-16字，严禁编造原文未写的“信用卡”“新户”）
    - benefit: 核心正向收益与门槛（保留“最高/保底/首月免费/第二杯半价/共享上限”等限定词）
    - category: card_apply | points_bonus | timed_drop | task_campaign | direct_discount
    - audience: 默认填 all；**仅当原文明确写出“新户/新客/首次办卡/首刷礼”时才填 new_customer**，普通“主卡持卡人/名下信用卡/持卡人”必须填 all；明确写“受邀/特邀/邀约专享/定向”填 invited；明确写“老户/老客户/存量客户”填 existing_customer；无法判断填 unknown
    - cadence: 简短周期/限次/刷新规则（如“限1次”“每周五”“每月2次·周五至日”），原文未提填 null
    - deadline: 明确仅限活动消费/报名/参与截止日期，输出标准 ISO 日期 “YYYY-MM-DD” 或 “长期”；严禁将达标后的领奖/兑换截止日、奖品发放日或卡券本身有效期填入 `deadline`（可写在 `benefit` 或 `path` 中）；原文未明确写出消费/报名/参与截止日期（或日期被截断不全）时必须填 null（严禁输出“2026-12月”“当月底”“剩余X天”等非标准文本）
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

    /// Combined single-pass output for posters carrying Vision-detected QR/Mini-Program codes.
    public struct PosterDiscoverResult: Sendable {
        public let cards: [DiscoverCard]
        public let qrEntries: [PosterCodeAttribution]

        public init(cards: [DiscoverCard], qrEntries: [PosterCodeAttribution]) {
            self.cards = cards
            self.qrEntries = qrEntries
        }
    }

    /// Arm B2 merged system prompt used ONLY when a poster carries host-detected Vision QR/MP regions:
    /// requires visual `captionText` transcription before judging `purpose`, `ownerOffer`, and `isPrimaryAction`,
    /// eliminating the second full-image VLM prefill while keeping 0 wrong primary actions.
    public static let mergedPosterQRSystemPrompt: String = systemPrompt + "\n\n" + """
    8. 附带海报二维码/小程序码归属（仅当用户输入列出宿主 Vision 检测到的 QR#/MP# 时输出 `qrEntries`）：
       - 必须覆盖输入中列出的每一个码编号（按 `qrId` 一一对应），严禁按数组顺序硬配对！
       - `captionText`: 如实抄录该码正上方或正下方紧邻的简短标注文字（如“扫码报名”“长按关注公众号”“扫码下载App”）；若码周围无任何专属文字标注，必须填 ""。
       - `purpose`: 依据 `captionText` 与布局判断，仅限 ["enrollment", "claim", "redemption", "lookup", "support", "follow", "referral", "reference", "unknown"] 之一；下载App填 "reference"，无标注裸码填 "reference" 或 "unknown"。
       - `ownerOffer`: 仅当 `offers` 非空且 `captionText` 或紧邻区域文字明确指向其中某个具体活动时，填该活动的简短名称；若 `offers` 为空，或为关注公众号、联系客服、推荐邀请、下载App、或 `captionText` 为空/放在两个活动中间无明确归属，一律必须填 "NONE"。
       - `isPrimaryAction`: 只有当 `purpose` 为 "enrollment"、"claim" 或 "redemption" 且 `ownerOffer != "NONE"` 时才可为 true；其余一律为 false。
    """

    public static let mergedPosterQRSchemaJSON: Data = Data("""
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
        },
        "qrEntries": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "qrId":            {"type": "string"},
              "captionText":     {"type": "string"},
              "purpose":         {"type": "string", "enum": ["enrollment", "claim", "redemption", "lookup", "support", "follow", "referral", "reference", "unknown"]},
              "ownerOffer":      {"type": "string"},
              "isPrimaryAction": {"type": "boolean"}
            },
            "required": ["qrId", "captionText", "purpose", "ownerOffer", "isPrimaryAction"],
            "additionalProperties": false
          }
        }
      },
      "required": ["offers", "qrEntries"],
      "additionalProperties": false
    }
    """.utf8)

    private struct MergedPosterQREnvelope: Decodable {
        let offers: [DiscoverCard]
        let qrEntries: [PosterCodeAttribution]
    }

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
            return try decodeValidatedCards(
                from: resp,
                receivedAt: source.receivedAt,
                sourceText: source.rawText,
                hasPosterImages: false
            )
        }

        // Deliver every attached poster image to the extractor so pure-image, delayed-attachment,
        // and multi-image sources never lose visual offer material.
        var merged: [DiscoverCard] = []
        var seen: Set<DiscoverCard> = []
        let total = posterImages.count
        for (index, poster) in posterImages.enumerated() {
            let cards = try await discoverPoster(
                source: source,
                poster: poster,
                index: index,
                total: total,
                baseText: baseText,
                transport: transport
            )
            for card in cards where seen.insert(card).inserted {
                merged.append(card)
            }
        }
        return merged
    }

    /// Runs Discover extraction for a single poster attachment (allowing callers to enqueue each poster
    /// individually on `InferenceQueue` so `.interactive` requests can preempt between posters).
    public static func discoverPoster(
        source: SourceRecord,
        poster: PosterImageMaterial,
        index: Int,
        total: Int,
        baseText: String? = nil,
        transport: any AIInferenceTransport
    ) async throws -> [DiscoverCard] {
        let resolvedBase = baseText ?? OMLXClient.formatSourceInput(source)
        let imageText = """
        \(resolvedBase)
        posterAttachment: \(index + 1)/\(total) (\(poster.filename))
        请结合上述文本与附带海报图片内容，提取所有明确正收益的独立优惠。若文本为空，请直接从海报图片中提取优惠。
        """
        let req = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: .multimodalImageAndText(
                imageBase64: poster.base64EncodedImage,
                text: imageText,
                mimeType: poster.mimeType
            ),
            jsonSchema: schemaJSON,
            schemaName: "discover_offers",
            thinkingBudget: nil,
            maxTokens: 2048
        )
        let resp = try await transport.send(req)
        return try decodeValidatedCards(
            from: resp,
            receivedAt: source.receivedAt,
            sourceText: source.rawText,
            hasPosterImages: true
        )
    }

    /// Single-pass VLM extraction for a poster that has host-detected Vision QR/MP regions:
    /// extracts both `DiscoverCard`s and `captionText`-grounded `PosterCodeAttribution`s in one
    /// visual prefill while withholding decoded semantic URL payloads from the VLM.
    public static func discoverPosterWithQR(
        source: SourceRecord,
        poster: PosterImageMaterial,
        visionCodes: [VisionCodeRegion],
        index: Int,
        total: Int,
        baseText: String? = nil,
        transport: any AIInferenceTransport
    ) async throws -> PosterDiscoverResult {
        guard !visionCodes.isEmpty else {
            let cards = try await discoverPoster(
                source: source,
                poster: poster,
                index: index,
                total: total,
                baseText: baseText,
                transport: transport
            )
            return PosterDiscoverResult(cards: cards, qrEntries: [])
        }
        let resolvedBase = baseText ?? OMLXClient.formatSourceInput(source)
        let codeLines = visionCodes.map { qr in
            let kindLabel = (qr.kind == "mini_program") ? "圆形微信小程序码" : "方形二维码"
            return "- \(qr.id)（\(kindLabel)）: 位于\(VisionPosterAnalyzer.describePosition(qr.bbox))"
        }
        let imageText = """
        \(resolvedBase)
        posterAttachment: \(index + 1)/\(total) (\(poster.filename))
        宿主 Vision 在本海报中检测到以下码区域：
        \(codeLines.joined(separator: "\n"))

        请结合上述文本与附带海报图片提取所有明确正收益的独立优惠到 offers，并先抄录每个码旁标注文字(captionText)，再判断其 purpose、ownerOffer 和 isPrimaryAction 到 qrEntries。若文本为空，请直接从海报图片中提取优惠。
        """
        let req = AIChatRequest(
            systemPrompt: mergedPosterQRSystemPrompt,
            userContent: .multimodalImageAndText(
                imageBase64: poster.base64EncodedImage,
                text: imageText,
                mimeType: poster.mimeType
            ),
            jsonSchema: mergedPosterQRSchemaJSON,
            schemaName: "discover_poster_with_qr",
            thinkingBudget: nil,
            maxTokens: 2048
        )
        let resp = try await transport.send(req)
        let decoded = try OMLXClient.decodeJSONResponse(MergedPosterQREnvelope.self, from: resp)
        let cards = try validateCards(
            decoded.offers,
            receivedAt: source.receivedAt,
            sourceText: source.rawText,
            hasPosterImages: true
        )
        let sanitized = VisionPosterAnalyzer.sanitizeAttribution(
            cards.map(\.title),
            decoded.qrEntries,
            allowedCodes: visionCodes
        )
        return PosterDiscoverResult(cards: cards, qrEntries: sanitized.qrEntries)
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
        "过期不管", "其他渠道报这里", "其他不要", "银河权益",
    ]
    private static let multiBankGenericMarkers = [
        "多行", "各行", "多家银行", "不限银行", "部分银行", "指定银行", "任意银行", "他行卡",
    ]
    private static let bankIssuersByKey: [String: CanonicalIssuer] = Dictionary(
        uniqueKeysWithValues: IssuerRegistry.allIssuers
            .filter { $0.domain == .bank }
            .map { ($0.key, $0) }
    )

    private static let hospitalityAndTravelLoyaltyIssuers: [String] = [
        "希尔顿", "万豪", "洲际", "ihg", "华住", "锦江", "凯悦", "雅高", "香格里拉", "亚朵",
        "gha", "如意荟", "飞猪", "携程", "国航系",
    ]
    private static let recognizedFinancialIssuerSubstrings: [String] = [
        "银行", "农商", "农信", "信用社", "证券", "金融", "航空", "航司", "支付", "闪付", "钱包",
        "银联", "运通", "万事达", "visa", "mastercard", "amex", "jcb",
        "数字人民币", "八达通", "八達通", "信銀", "建亚", "星展", "万里通", "62vip",
    ]

    private static func isRecognizedFinancialOrLoyaltyIssuer(_ rawIssuer: String) -> Bool {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let domain = IssuerRegistry.inferDomain(for: trimmed),
           [.bank, .cardNetwork, .payment, .airline].contains(domain) {
            return true
        }
        let lower = trimmed.lowercased()
        if recognizedFinancialIssuerSubstrings.contains(where: { lower.contains($0) }) {
            return true
        }
        if hospitalityAndTravelLoyaltyIssuers.contains(where: { lower.contains($0) }) {
            return true
        }
        // Composite co-brand labels (e.g. "Mastercard × GHA DISCOVERY", "中国银行 × 海南航空",
        // "工商银行/农业银行/邮储银行") are valid when at least one component is a recognized issuer.
        if trimmed.contains("/") || trimmed.contains("×") || trimmed.contains("+") || trimmed.contains("、") {
            let parts = trimmed
                .split(whereSeparator: { ["/", "×", "+", "、"].contains(String($0)) })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.contains { part in
                let pLower = part.lowercased()
                if let d = IssuerRegistry.inferDomain(for: part), [.bank, .cardNetwork, .payment, .airline].contains(d) {
                    return true
                }
                return recognizedFinancialIssuerSubstrings.contains(where: { pLower.contains($0) })
                    || hospitalityAndTravelLoyaltyIssuers.contains(where: { pLower.contains($0) })
            }
        }
        return false
    }

    private static func resolveSponsoringBankIssuer(rawIssuer: String, title: String, benefit: String, path: String?) -> String {
        let trimmed = rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = trimmed == "微信" ? "微信支付" : trimmed

        // Match whole-string known issuers BEFORE splitting on "+", "/", "×", "&", "、"
        // so branded names like "BOC Pay+" resolve to `bochk` ("中银香港") instead of splitting into "BOC Pay" -> "中国银行".
        let directKnown = IssuerRegistry.matchKnownIssuer(rawIssuer: normalized)
        if let known = directKnown {
            if known.domain == .bank || known.domain == .airline {
                return known.canonicalName
            }
            normalized = known.canonicalName
        }

        // Trim leaked card-product suffixes from open-world bank names (e.g. "哈尔滨银行运通超然白金卡" -> "哈尔滨银行").
        if directKnown == nil,
           normalized.count > 6,
           normalized.hasSuffix("卡"),
           !normalized.contains("/"),
           !normalized.contains("×"),
           let bankRange = normalized.range(of: "银行"),
           bankRange.upperBound < normalized.endIndex {
            let prefix = String(normalized[..<bankRange.upperBound])
            if prefix.count >= 4 {
                normalized = prefix
            }
        }

        // Collapse composite labels like "银联/农业银行", "中国建设银行×美团", "京东/平安银行",
        // or "瑞幸咖啡 × 浙商银行" to their single sponsoring bank.
        if directKnown == nil,
           (normalized.contains("/") || normalized.contains("×") || normalized.contains("+") || normalized.contains("&") || normalized.contains("、")) {
            let parts = normalized
                .split(whereSeparator: { ["/", "×", "+", "&", "、"].contains(String($0)) })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let matchedIssuers = parts.compactMap { IssuerRegistry.matchKnownIssuer(rawIssuer: $0) }
            let banks = matchedIssuers.filter { $0.domain == .bank }
            let allNonBankPartsAreChannelOrMerchant = matchedIssuers.count == parts.count
                && matchedIssuers.allSatisfy {
                    $0.domain == .bank || $0.domain == .payment || $0.domain == .cardNetwork || $0.domain == .merchant
                }
            if banks.count == 1 && allNonBankPartsAreChannelOrMerchant {
                return banks[0].canonicalName
            }
        }

        let domain = IssuerRegistry.inferDomain(for: normalized)
        let lowerNorm = normalized.lowercased()
        let isLoyaltyBrand = hospitalityAndTravelLoyaltyIssuers.contains(where: { lowerNorm.contains($0) })
        let isChannelOrMerchantIssuer = (domain == .payment || domain == .cardNetwork || domain == .merchant || domain == nil)
            && !isLoyaltyBrand
            && !recognizedFinancialIssuerSubstrings.contains(where: { lowerNorm.contains($0) && domain != .payment && domain != .cardNetwork })
        guard isChannelOrMerchantIssuer else { return normalized }

        let text = "\(title) \(benefit) \(path ?? "")"
        if multiBankGenericMarkers.contains(where: { text.contains($0) }) {
            return normalized
        }
        let bankKeys = Set(
            IssuerRegistry.extractEntityKeys(issuer: "", title: title, text: "\(benefit) \(path ?? "")")
                .filter { bankIssuersByKey[$0] != nil }
        )
        guard bankKeys.count == 1, let onlyKey = bankKeys.first, let bank = bankIssuersByKey[onlyKey] else {
            return normalized
        }
        return bank.canonicalName
    }
    private static let exactVagueIssuers: Set<String> = [
        "银行", "银行APP", "银行app", "银行/信用卡", "信用卡/借记卡", "手机银行",
        "未知", "未明确", "未知银行", "未明确银行", "未知机构",
        "信用卡", "借记卡", "积分礼遇", "活动", "暂无", "无", "商户", "商家",
    ]
    private static let bareCityOrRegionIssuers: Set<String> = Set(
        IssuerRegistry.chineseExplicitRegions + [
            "昆明", "连云港", "哈尔滨", "乌鲁木齐", "西安", "郑州", "济南", "合肥", "福州", "南昌",
            "贵阳", "南宁", "海口", "沈阳", "长春", "太原", "石家庄", "兰州", "银川", "西宁",
            "呼和浩特", "拉萨", "珠海", "佛山", "东莞", "无锡", "常州", "南通", "温州", "嘉兴",
            "泉州", "烟台", "潍坊", "洛阳", "宜昌", "襄阳", "岳阳", "株洲", "宿迁", "深圳前海",
            "长沙", "青岛", "宁波", "厦门", "大连", "苏州", "杭州", "南京", "成都", "重庆", "武汉", "天津",
        ]
    )
    private static func isBareCityOrRegionIssuer(_ issuer: String) -> Bool {
        var stripped = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return false }
        for suffix in ["地区", "市", "省", "区"] where stripped.hasSuffix(suffix) && stripped.count > suffix.count {
            stripped = String(stripped.dropLast(suffix.count))
            break
        }
        return bareCityOrRegionIssuers.contains(stripped)
    }
    private static let vagueIssuerSubstrings = [
        "未明确", "未知银行", "具体名称未", "海报未显示", "疑为", "合资格信用卡", "合資格信用卡", "信用卡皇冠会员",
        "发卡银行",
    ]
    private static let orphanBranchIssuerRegex = try! NSRegularExpression(
        pattern: #"^.{2,4}(?:分行|支行)$"#
    )
    private static let vagueBenefitSubstrings = [
        "具体权益金额未详", "具体金额未详", "具体礼品/金额未在图中列明", "具体权益未在图中列明",
        "具体奖品未在图中列明", "因图片模糊", "待确认",
    ]
    private static let posHardwareSpamRegex = try! NSRegularExpression(
        pattern: #"(?:盛付通|星驿付|拉卡拉|合利宝|电签|刷卡机|码牌|买断版|循环送|无流量费|押金\d+元/台|费率0\.\d|万\d+手续费|银联Pay神机|商户收单|收单手续费)"#
    )
    private static let explicitNewCustomerMarkers = [
        "新户", "新客", "新用户", "新办", "首刷", "首次办卡", "首次开卡", "首次开通",
        "首次使用", "首次绑", "首绑", "开卡礼", "核卡", "未持有", "从未持有",
        "首次申", "首次消费", "新人", "首次办理", "邀请新",
    ]
    private static let explicitInvitedMarkers = [
        "特邀", "受邀", "邀约专享", "定向邀约", "转发无效", "定向客户", "专属邀约",
    ]
    private static let explicitExistingCustomerMarkers = [
        "老户", "老客户", "存量客户", "已持卡",
    ]
    private static let lotteryGimmickMarkers = [
        "抽奖", "有机会抽", "抽最高", "至高抽", "盲盒", "开运签", "瓜分", "锦鲤", "转盘", "砸金蛋",
    ]
    private static let guaranteedRewardAmountRegex = try! NSRegularExpression(
        pattern: #"(?:保底|必得|至少|最低)(?:可得|可获|得|获|送|返|领|中|赠)?\s*[¥￥]?\s*(\d+(?:\.\d+)?)\s*元"#
    )
    private static let minFloorRangeRegex = try! NSRegularExpression(
        pattern: #"(?:[¥￥]\s*)?(\d+(?:\.\d+)?)\s*元?\s*[-~～至到]\s*(?:[¥￥]\s*)?\d+(?:\.\d+)?\s*元"#
    )
    private static let spendThresholdPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:满|消费满?|单笔(?:消费|满)?|累计(?:消费|满)?|刷卡满?|交易满?|付款满?|支付满?|充值满?|存款满?|转入满?|定存|资产满?|达标满?|门槛|购满|购买满?|实付满?|订单满?|至少消费|最低消费)\s*$"#
    )
    private static let spendThresholdSuffixRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:消费(?!券)|可用|起用|门槛|达标|以上|即可|后可)"#
    )
    private static let concreteDealAlongsideLotteryRegex = try! NSRegularExpression(
        pattern: #"(?:满\d+(?:\.\d+)?元?(?:立减|减|返现?|送|得|赠)\d+|\d+倍积分|多倍积分|双倍积分|超值\d+(?:\.\d+)?元(?:微信|支付宝)?(?:立减金|刷卡金|代金券))"#
    )
    private static let paidInstallmentOrCashAdvanceMarkers = [
        "取现手续费", "透支转账", "账单分期", "现金分期", "分期利率", "年化利率",
    ]
    private static let installmentExclusionPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:不含|不包含|不包括|除(?:了)?|非)[^。；;！!\n]{0,24}?(?:(?:账单分期|现金分期|分期利率|分期)(?:[、,，/及和与或\s]{1,3}(?:账单分期|现金分期|分期利率|分期))*)"#
    )
    private static let installmentExclusionSuffixRegex = try! NSRegularExpression(
        pattern: #"(?:(?:账单分期|现金分期|分期利率|分期)(?:[、,，/及和与或\s]{1,3}(?:账单分期|现金分期|分期利率|分期))*)\s*(?:不计入|不算|除外|不参与|不享受)"#
    )
    private static let depositSavingsPromoMarkers = [
        "定期存款", "存款达标", "新增存款", "定存", "大额存单", "特色存款", "储蓄存款",
    ]
    private static let loanRateMarkers = [
        "消费贷", "信用贷", "网贷", "借款", "闪电贷", "融e借", "借呗", "网商贷", "贷款", "分期",
    ]
    private static let pureZeroInterestMarkers = [
        "分期免息", "免息分期", "0利息", "0分期利息", "零利息",
    ]
    private static let extraCashBenefitMarkers = [
        "立减", "满减", "返现", "立返", "刷卡金", "立减金", "代金券", "红包",
    ]
    private static let nonFinancialMerchantIssuerMarkers = [
        "万象天地", "万象城", "皇庭广场", "万达广场", "吾悦", "大悦城", "壹方城", "购物中心", "百货",
        "京东外卖", "美团", "饿了么", "京东", "淘宝", "天猫", "拼多多", "小红书", "大众点评",
        "银河权益", "workbuddy", "凯撒旅游", "乐惠苏州", "南山区", "66生活", "国家电网",
        "海底捞", "肯德基", "麦当劳", "星巴克", "瑞幸", "特价奶站", "奶站",
        "中国移动", "中国联通", "中国电信", "运营商",
    ]
    private static let pointsBonusCueRegex = try! NSRegularExpression(
        pattern: #"(?:\d+倍积分|多倍积分|双倍积分|三倍积分|五倍积分|积分加赠|积分抵现|积分抵扣|积分兑|积分换|积点兑|里程加赠|里程兑)"#
    )
    private static let debitOrDepositOpeningMarkers = [
        "一类户", "二类户", "二类账户", "储蓄卡", "借记卡", "社保卡", "开户礼", "定存", "资产达标",
    ]
    private static let creditCardApplyMarkers = [
        "信用卡", "白金卡", "金卡", "黑金卡", "贷记卡", "首刷", "核卡", "办卡", "申卡", "下卡",
    ]
    private static let paymentFirstBindMarkers = [
        "首绑", "首次绑定", "首次成功绑定",
    ]
    private static let newCardApplyEventMarkers = [
        "新户", "新客", "新办", "新开", "首刷", "核卡", "开卡礼", "办卡", "申卡",
        "成功办理", "首次申请", "首次核发", "推荐办", "邀友", "加办", "下卡", "网申", "首发",
        "首年免年费", "免首年", "首年免费", "减免首年", "返年费", "首年年费", "开卡送", "办卡送",
    ]
    private static let activeCampaignFallbackMarkers = [
        "报名", "奖池有限", "注册入会",
    ]
    private static let nonActionableCheckoutPaths: Set<String> = [
        "添加银行卡", "选择银行卡", "切换银行卡", "更换银行卡", "绑定银行卡", "使用新卡支付",
        "使用银行卡支付", "银行卡支付", "直接支付", "付款时立减", "支付时立减", "付款立减", "支付立减",
        "微信支付", "支付宝", "微信付款", "支付宝付款", "立即支付", "确认支付", "收银台", "立减",
    ]
    private static let bareDiscountAmountRegex = try! NSRegularExpression(
        pattern: #"(?:最高|至高)?(?:微信|支付宝|云闪付)?(?:立减金|立返金|刷卡金|立减|立返|红包|减)\s*\d+(?:\.\d+)?\s*(?:元|块|rmb|¥)?"#,
        options: .caseInsensitive
    )
    private static let regionalBankNameRegex = try! NSRegularExpression(
        pattern: #"[\p{Han}]{2,4}(?:农村商业银行|商业银行|农商银行|农商行|农商|农信社|农信银行|农信|银行)"#
    )
    private static let bareDiscountThresholdOrRuleMarkers = [
        "满", "消费", "单笔", "折", "%", "返现", "首刷", "首绑", "首次", "新户", "新客", "达标", "累计",
        "报名", "领券", "领取", "抢", "兑换", "任务", "活动", "专享", "特惠", "礼遇", "优惠券",
        "代金券", "券包", "周三", "周五", "周末", "每天", "每日", "每周", "每月", "扫码", "打卡",
        "随机", "保底", "笔笔",
    ]
    private static let genericIssuerCardWords = [
        "信用卡", "借记卡", "储蓄卡", "银行卡", "微信支付", "支付宝", "云闪付", "微信", "银联", "支付", "付款", "立减金", "立减", "银行",
    ]

    /// Strips issuer names/aliases, generic bank/payment nouns, and bare discount amounts ("立减6.6元")
    /// to test whether any concrete campaign name, threshold, or spending scene remains.
    private static func remainingSubstantiveTextAfterStrippingBareDiscount(_ text: String, issuer: String) -> String {
        var s = text
        var issuerTerms: [String] = [issuer]
        if let known = IssuerRegistry.matchKnownIssuer(rawIssuer: issuer) {
            issuerTerms.append(known.canonicalName)
            issuerTerms.append(contentsOf: known.aliases)
        }
        let sortedTerms = Set(issuerTerms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 })
            .sorted { $0.count > $1.count }
        for term in sortedTerms {
            s = s.replacingOccurrences(of: term, with: "", options: .caseInsensitive)
        }
        let regionalRange = NSRange(s.startIndex..<s.endIndex, in: s)
        s = regionalBankNameRegex.stringByReplacingMatches(in: s, range: regionalRange, withTemplate: "")
        let discountRange = NSRange(s.startIndex..<s.endIndex, in: s)
        s = bareDiscountAmountRegex.stringByReplacingMatches(in: s, range: discountRange, withTemplate: "")
        for word in genericIssuerCardWords {
            s = s.replacingOccurrences(of: word, with: "", options: .caseInsensitive)
        }
        let cleaned = s.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(cleaned))
    }

    private static func isBareInstantDiscountWithoutCampaignOrPath(
        issuer: String,
        category: OfferCategory,
        title: String,
        benefit: String,
        cadence: String?,
        normalizedDeadline: String?,
        path: String?
    ) -> Bool {
        let titleBenefit = "\(title) \(benefit)"
        // Personal checkout receipt screenshot ("本单立减¥435.30，原价...实付...") is never a discoverable campaign.
        if titleBenefit.contains("本单立减") && (titleBenefit.contains("实付") || titleBenefit.contains("原价")) {
            return true
        }
        guard category == .directDiscount else { return false }
        let trimmedPath = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Already-owned personal wallet voucher screenshot showing only "点击使用" with no acquisition/campaign context.
        if trimmedPath == "点击使用"
            && titleBenefit.contains("立减金")
            && !["领", "报名", "抢", "活动", "首绑", "新户", "达标", "消费满"].contains(where: { titleBenefit.contains($0) }) {
            return true
        }

        let trimmedCadence = cadence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard trimmedCadence.isEmpty else { return false }
        if let dl = normalizedDeadline, !dl.isEmpty, dl != "长期" {
            return false
        }

        // Generic checkout "add bank card to save up to ¥X" prompt without first-bind/threshold/campaign context
        // (e.g. "抖音 添加银行卡支付优惠 | 使用银行卡支付，最高减16.88元 | path=在抖音支付页面添加银行卡支付").
        let isGenericAddCardCheckoutPrompt = (trimmedPath.contains("添加银行卡") || title.contains("添加银行卡"))
            && !["首绑", "首次绑定", "新户", "新客", "满", "报名", "领券"].contains(where: { titleBenefit.contains($0) })
        if isGenericAddCardCheckoutPrompt {
            return true
        }

        let pathIsNonActionable = trimmedPath.isEmpty || nonActionableCheckoutPaths.contains(trimmedPath)
        guard pathIsNonActionable else { return false }

        let tbRange = NSRange(titleBenefit.startIndex..<titleBenefit.endIndex, in: titleBenefit)
        guard bareDiscountAmountRegex.firstMatch(in: titleBenefit, range: tbRange) != nil else {
            return false
        }
        if bareDiscountThresholdOrRuleMarkers.contains(where: { titleBenefit.contains($0) }) {
            return false
        }

        let titleRemainder = remainingSubstantiveTextAfterStrippingBareDiscount(title, issuer: issuer)
        let benefitRemainder = remainingSubstantiveTextAfterStrippingBareDiscount(benefit, issuer: issuer)
        return titleRemainder.count <= 2 && benefitRemainder.count <= 2
    }

    private static let fullDateDeadlineRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})[日号]?$"#
    )
    private static let yearMonthDeadlineRegex = try! NSRegularExpression(
        pattern: #"^(\d{4})[-/.年](\d{1,2})月?$"#
    )
    private static let monthDayDeadlineRegex = try! NSRegularExpression(
        pattern: #"^(\d{1,2})[-/.月](\d{1,2})[日号]?$"#
    )

    /// Post-extraction deterministic gate & normalization (D3/D4/D5):
    /// drops vague/unknown issuers, POS hardware spam, unguaranteed lottery gimmicks, pure zero-interest
    /// installments, non-financial merchant ads, and standing annual-fee descriptions; corrects category
    /// boundaries (`card_apply`, `points_bonus`) and normalizes non-ISO deadlines.
    public static func normalizeAndFilterCard(
        _ card: DiscoverCard,
        receivedAt: String? = nil,
        sourceText: String? = nil,
        hasPosterImages: Bool = false
    ) -> DiscoverCard? {
        let rawIssuer = card.issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let benefit = card.benefit.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = sourceText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var issuer = resolveSponsoringBankIssuer(rawIssuer: rawIssuer, title: title, benefit: benefit, path: card.path)

        // Deterministic bank-issuer consistency check on text-only sources: when the source text
        // unambiguously names a single known bank (e.g. "中行APP") and the 4B model hallucinated a
        // different bank (e.g. "中国建设银行"), reconcile back to the source's actual bank.
        if !hasPosterImages, !trimmedSource.isEmpty,
           let matchedCardIssuer = IssuerRegistry.matchKnownIssuer(rawIssuer: issuer),
           matchedCardIssuer.domain == .bank {
            var sourceBankKeys = Set(
                IssuerRegistry.extractEntityKeys(issuer: "", title: "", text: trimmedSource)
                    .filter { bankIssuersByKey[$0] != nil }
            )
            for urlIssuer in IssuerRegistry.extractOfficialURLIssuers(from: trimmedSource) where urlIssuer.domain == .bank {
                sourceBankKeys.insert(urlIssuer.key)
            }
            if sourceBankKeys.count == 1,
               let onlyKey = sourceBankKeys.first,
               onlyKey != matchedCardIssuer.key,
               let onlyBank = bankIssuersByKey[onlyKey] {
                issuer = onlyBank.canonicalName
            }
        }
        let combined = "\(issuer) \(title) \(benefit) \(card.path ?? "")"

        // 1. Vague / unknown issuer, orphan bank branch without parent bank, or blurry unverified benefit
        let issuerRange = NSRange(issuer.startIndex..<issuer.endIndex, in: issuer)
        let isOrphanBranch = orphanBranchIssuerRegex.firstMatch(in: issuer, range: issuerRange) != nil
            && IssuerRegistry.matchKnownIssuer(rawIssuer: issuer) == nil
        if issuer.isEmpty
            || exactVagueIssuers.contains(issuer)
            || isBareCityOrRegionIssuer(issuer)
            || isOrphanBranch
            || vagueIssuerSubstrings.contains(where: { issuer.contains($0) })
            || vagueBenefitSubstrings.contains(where: { benefit.contains($0) }) {
            return nil
        }

        // 2. Shake deals, proxy-booking/resellers, terminal sold-out
        if shakeDealMarkers.contains(where: { combined.contains($0) }) {
            return nil
        }
        if proxyBookingOrSecondhandMarkers.contains(where: { combined.contains($0) }) {
            return nil
        }
        if terminalSoldOutMarkers.contains(where: { combined.contains($0) }) {
            let cadenceText = "\(card.cadence ?? "") \(title) \(benefit)"
            if !recurringCadenceMarkers.contains(where: { cadenceText.contains($0) }) {
                return nil
            }
        }

        // 3. POS / payment-terminal hardware grey-market spam
        let combinedRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        if posHardwareSpamRegex.firstMatch(in: combined, range: combinedRange) != nil {
            return nil
        }

        // 4. Paid installment / cash-advance / overdraft promos and pure zero-interest installments (D4-A)
        if hasPaidInstallmentOrCashAdvancePromo(in: combined) {
            return nil
        }
        if pureZeroInterestMarkers.contains(where: { combined.contains($0) }),
           !extraCashBenefitMarkers.contains(where: { combined.contains($0) }) {
            return nil
        }

        // 5. Unguaranteed lottery / blind-box / prize-pool gimmicks (D4-A: keep only >=5 CNY floor or concrete main deal)
        if lotteryGimmickMarkers.contains(where: { combined.contains($0) }),
           !hasGuaranteedFloorAtLeast5CNY(in: combined),
           concreteDealAlongsideLotteryRegex.firstMatch(in: combined, range: combinedRange) == nil {
            return nil
        }

        // 6. Non-financial mall / food-delivery / retail / reseller / non-bank membership spam (D5-A)
        if isPureNonFinancialMerchantAd(issuer: issuer, text: combined) {
            return nil
        }

        // 7. Standing card annual-fee / theft-insurance description with no campaign incentive
        if combined.contains("盗失险") && !extraCashBenefitMarkers.contains(where: { combined.contains($0) }) && !combined.contains("积分") {
            return nil
        }

        // 8. Category reconciliation (D3-A + points_bonus precedence)
        var resolvedCategory = card.category
        let titleBenefit = "\(title) \(benefit)"
        let titleBenefitPath = "\(title) \(benefit) \(card.path ?? "")"
        let tbRange = NSRange(titleBenefit.startIndex..<titleBenefit.endIndex, in: titleBenefit)

        if resolvedCategory == .cardApply {
            let isDebitOrDeposit = debitOrDepositOpeningMarkers.contains(where: { titleBenefit.contains($0) })
                && !creditCardApplyMarkers.contains(where: { titleBenefit.contains($0) })
            let isExistingUpgrade = (titleBenefit.contains("升级白金卡") || titleBenefit.contains("升级为白金卡"))
                && !titleBenefit.contains("新户") && !titleBenefit.contains("新客") && !titleBenefit.contains("首次办卡")
            let isPaymentFirstBind = paymentFirstBindMarkers.contains(where: { titleBenefit.contains($0) })
                && !["新办", "办理", "申请", "申卡", "核卡", "开卡", "首刷"].contains(where: { titleBenefitPath.contains($0) })

            let hasNewCardEvent = newCardApplyEventMarkers.contains(where: { titleBenefitPath.contains($0) })
                || (titleBenefitPath.contains("激活") && ["立减金", "刷卡金", "红包", "券包", "年费", "会籍", "礼"].contains(where: { titleBenefitPath.contains($0) }))

            if isDebitOrDeposit || isExistingUpgrade {
                resolvedCategory = .taskCampaign
            } else if isPaymentFirstBind {
                resolvedCategory = .directDiscount
            } else if !hasPosterImages, !trimmedSource.isEmpty,
                      !newCardApplyEventMarkers.contains(where: { trimmedSource.contains($0) }),
                      !trimmedSource.contains("联名卡") {
                resolvedCategory = paymentFirstBindMarkers.contains(where: { trimmedSource.contains($0) })
                    ? .directDiscount
                    : .taskCampaign
            } else if !hasNewCardEvent {
                if activeCampaignFallbackMarkers.contains(where: { titleBenefitPath.contains($0) }) {
                    resolvedCategory = .taskCampaign
                } else {
                    return nil
                }
            } else if titleBenefit.contains("刷免首年年费") && card.audience != .newCustomer && !titleBenefit.contains("新户") && !titleBenefit.contains("限时") {
                return nil
            }
        } else if pointsBonusCueRegex.firstMatch(in: titleBenefit, range: tbRange) != nil {
            resolvedCategory = .pointsBonus
        }

        // 8b. Reconcile hallucinated `new_customer` audience from 4B extraction when neither the source text
        //     (for text-only sources) nor the extracted offer fields (for posters) carry any new-customer cue.
        var resolvedAudience = card.audience
        if resolvedAudience == .newCustomer {
            let audienceEvidence: String
            if !hasPosterImages && !trimmedSource.isEmpty {
                audienceEvidence = trimmedSource
            } else {
                audienceEvidence = "\(trimmedSource) \(title) \(benefit) \(card.path ?? "")"
            }
            let hasExplicitNewCue = explicitNewCustomerMarkers.contains(where: { audienceEvidence.contains($0) })
            if !hasExplicitNewCue && (!hasPosterImages || resolvedCategory != .cardApply) {
                if explicitInvitedMarkers.contains(where: { audienceEvidence.contains($0) }) {
                    resolvedAudience = .invited
                } else if explicitExistingCustomerMarkers.contains(where: { audienceEvidence.contains($0) }) {
                    resolvedAudience = .existingCustomer
                } else {
                    resolvedAudience = .all
                }
            }
        }

        // 9. Normalize deadline strictly to YYYY-MM-DD, "长期", or nil
        let normalizedDeadline = normalizeDeadline(card.deadline, receivedAt: receivedAt)

        // 10. Drop bare checkout / personal instant-discount fragments that have only an isolated
        //     discount amount (e.g. "中山农商立减6.6元" with path "添加银行卡" or nil) and no campaign,
        //     threshold, concrete spending scene, schedule, or actionable participation path.
        //     Sources carrying an explicit official bank campaign URL (e.g. ccb.com / abchina.com) are exempt.
        let hasOfficialBankURL = !trimmedSource.isEmpty && !IssuerRegistry.extractOfficialURLIssuers(from: trimmedSource).isEmpty
        if !hasOfficialBankURL && isBareInstantDiscountWithoutCampaignOrPath(
            issuer: issuer,
            category: resolvedCategory,
            title: title,
            benefit: benefit,
            cadence: card.cadence,
            normalizedDeadline: normalizedDeadline,
            path: card.path
        ) {
            return nil
        }

        return DiscoverCard(
            issuer: issuer,
            title: title,
            benefit: benefit,
            category: resolvedCategory,
            audience: resolvedAudience,
            cadence: card.cadence,
            deadline: normalizedDeadline,
            path: card.path
        )
    }

    private static func hasPaidInstallmentOrCashAdvancePromo(in text: String) -> Bool {
        var scrubbed = text
        scrubbed = installmentExclusionPrefixRegex.stringByReplacingMatches(
            in: scrubbed,
            range: NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed),
            withTemplate: ""
        )
        scrubbed = installmentExclusionSuffixRegex.stringByReplacingMatches(
            in: scrubbed,
            range: NSRange(scrubbed.startIndex..<scrubbed.endIndex, in: scrubbed),
            withTemplate: ""
        )
        let isDepositSavingsRate = depositSavingsPromoMarkers.contains(where: { scrubbed.contains($0) })
            && !loanRateMarkers.contains(where: { scrubbed.contains($0) })
        for marker in paidInstallmentOrCashAdvanceMarkers {
            if marker == "年化利率" && isDepositSavingsRate {
                continue
            }
            if scrubbed.contains(marker) {
                return true
            }
        }
        return false
    }

    private static func hasSpendContextAround(_ matchRange: Range<String.Index>, in text: String) -> Bool {
        let prefixStart = text.index(matchRange.lowerBound, offsetBy: -10, limitedBy: text.startIndex) ?? text.startIndex
        let prefix = String(text[prefixStart..<matchRange.lowerBound])
        if spendThresholdPrefixRegex.firstMatch(in: prefix, range: NSRange(prefix.startIndex..<prefix.endIndex, in: prefix)) != nil {
            return true
        }
        let suffixEnd = text.index(matchRange.upperBound, offsetBy: 6, limitedBy: text.endIndex) ?? text.endIndex
        let suffix = String(text[matchRange.upperBound..<suffixEnd])
        return spendThresholdSuffixRegex.firstMatch(in: suffix, range: NSRange(suffix.startIndex..<suffix.endIndex, in: suffix)) != nil
    }

    private static func hasGuaranteedFloorAtLeast5CNY(in text: String) -> Bool {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in guaranteedRewardAmountRegex.matches(in: text, range: fullRange) {
            guard let fullMatchRange = Range(match.range, in: text),
                  let amountRange = Range(match.range(at: 1), in: text),
                  let floor = Double(text[amountRange]),
                  floor >= 5.0 else {
                continue
            }
            if !hasSpendContextAround(fullMatchRange, in: text) {
                return true
            }
        }
        for match in minFloorRangeRegex.matches(in: text, range: fullRange) {
            guard let fullMatchRange = Range(match.range, in: text),
                  let amountRange = Range(match.range(at: 1), in: text),
                  let floor = Double(text[amountRange]),
                  floor >= 5.0 else {
                continue
            }
            if !hasSpendContextAround(fullMatchRange, in: text) {
                return true
            }
        }
        return false
    }

    private static func isPureNonFinancialMerchantAd(issuer: String, text: String) -> Bool {
        // Core financial & travel-loyalty issuers (banks, card networks, payment platforms, airlines, major hotel groups) are allowed.
        if isRecognizedFinancialOrLoyaltyIssuer(issuer) {
            return false
        }
        // Keep offers whose issuer is a merchant/campaign name ONLY when the text explicitly names a concrete
        // sponsoring bank, card network, payment platform, or airline (NOT vague words like "信用卡" / "立减金" / "里程" alone).
        let extractedKeys = IssuerRegistry.extractEntityKeys(issuer: issuer, title: "", text: text)
        let hasConcreteFinancialSponsor = extractedKeys.contains { key in
            guard let known = IssuerRegistry.allIssuers.first(where: { $0.key == key }) else { return false }
            return [.bank, .cardNetwork, .payment, .airline].contains(known.domain)
        }
        if hasConcreteFinancialSponsor {
            // Even when a payment app name appears, still drop pure e-commerce single-SKU product price screenshots
            // (e.g. "指导价¥3960 到手价¥3000 信用卡分期") that lack a sponsoring bank.
            let hasConcreteBank = extractedKeys.contains { key in bankIssuersByKey[key] != nil }
            let isEcommerceProductListing = (text.contains("指导价") || text.contains("到手价"))
                && !hasConcreteBank
            return isEcommerceProductListing
        }
        // Also allow open-world regional bank names explicitly mentioned in text (e.g. "江苏太仓农商行").
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if regionalBankNameRegex.firstMatch(in: text, range: range) != nil {
            return false
        }
        // Otherwise, neither the issuer nor the content identifies any concrete bank, card network, payment platform,
        // or airline/hotel loyalty program (e.g. "五粮液" product SKU page, "华为", "菜鸟", "财富节", "通天马牌").
        return true
    }

    public static func normalizeDeadline(_ raw: String?, receivedAt: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if CalendarPlanner.isLongTermDeadline(trimmed) {
            return "长期"
        }
        let refDate = receivedAt.flatMap { ISO8601Timestamp.civilDate(from: $0) }
        if let civil = CivilDate(isoString: trimmed) {
            return repairHallucinatedDeadlineYear(civil, reference: refDate).isoString
        }
        if ISO8601Timestamp.date(from: trimmed) != nil {
            return trimmed
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let m = fullDateDeadlineRegex.firstMatch(in: trimmed, range: range),
           let ry = Range(m.range(at: 1), in: trimmed),
           let rm = Range(m.range(at: 2), in: trimmed),
           let rd = Range(m.range(at: 3), in: trimmed),
           let y = Int(trimmed[ry]),
           let mo = Int(trimmed[rm]),
           let d = Int(trimmed[rd]) {
            guard (1900...2200).contains(y),
                  (1...12).contains(mo),
                  (1...CivilDate.daysInMonth(year: y, month: mo)).contains(d) else {
                return nil
            }
            let civil = CivilDate(year: y, month: mo, day: d)
            return repairHallucinatedDeadlineYear(civil, reference: refDate).isoString
        }
        if let m = yearMonthDeadlineRegex.firstMatch(in: trimmed, range: range),
           let ry = Range(m.range(at: 1), in: trimmed),
           let rm = Range(m.range(at: 2), in: trimmed),
           let y = Int(trimmed[ry]), let mo = Int(trimmed[rm]),
           (1900...2200).contains(y), (1...12).contains(mo) {
            let eom = endOfMonthCivilDate(year: y, month: mo)
            return repairHallucinatedDeadlineYear(eom, reference: refDate).isoString
        }
        if ["当月底", "本月末", "本月底"].contains(trimmed), let refDate {
            return endOfMonthISO(year: refDate.year, month: refDate.month)
        }
        if let m = monthDayDeadlineRegex.firstMatch(in: trimmed, range: range),
           let refDate,
           let rm = Range(m.range(at: 1), in: trimmed),
           let rd = Range(m.range(at: 2), in: trimmed),
           let mo = Int(trimmed[rm]), let d = Int(trimmed[rd]),
           (1...12).contains(mo) {
            let year = (refDate.month >= 11 && mo <= 3) ? refDate.year + 1 : refDate.year
            guard (1...CivilDate.daysInMonth(year: year, month: mo)).contains(d) else {
                return nil
            }
            return CivilDate(year: year, month: mo, day: d).isoString
        }
        return nil
    }

    /// Corrects LLM prior-year hallucinations when a source omits the explicit year (e.g. a Dec 2026
    /// message saying "至12月31日" extracted as `2025-12-31`, or a Dec 2026 promo for Q1 2027 extracted
    /// as `2026-03-31`). Genuine recent-past expiries (e.g. 1-2 months ago in the same year) stay untouched.
    private static func repairHallucinatedDeadlineYear(_ civil: CivilDate, reference: CivilDate?) -> CivilDate {
        guard let ref = reference,
              let civilInstant = civil.date(hour: 12, minute: 0),
              let refInstant = ref.date(hour: 12, minute: 0) else {
            return civil
        }
        let daysBeforeRef = refInstant.timeIntervalSince(civilInstant) / 86_400.0
        guard daysBeforeRef > 180.0 else { return civil }

        // Case A: Prior calendar year (e.g. 2025-12-31 on a 2026-12-07 message -> 2026-12-31).
        if civil.year == ref.year - 1 {
            let maxDay = CivilDate.daysInMonth(year: ref.year, month: civil.month)
            let shifted = CivilDate(year: ref.year, month: civil.month, day: min(civil.day, maxDay))
            if let shiftedInstant = shifted.date(hour: 12, minute: 0) {
                let shiftedDaysFromRef = shiftedInstant.timeIntervalSince(refInstant) / 86_400.0
                if shiftedDaysFromRef >= -14.0 && shiftedDaysFromRef <= 366.0 {
                    return shifted
                }
            }
        }

        // Case B: Late-year message (Nov/Dec) referencing Q1 (Jan/Feb/Mar) of the upcoming year, hallucinated as same year.
        if civil.year == ref.year && ref.month >= 11 && civil.month <= 3 {
            let nextYear = ref.year + 1
            let maxDay = CivilDate.daysInMonth(year: nextYear, month: civil.month)
            return CivilDate(year: nextYear, month: civil.month, day: min(civil.day, maxDay))
        }

        return civil
    }

    private static func endOfMonthCivilDate(year: Int, month: Int) -> CivilDate {
        CivilDate(year: year, month: month, day: CivilDate.daysInMonth(year: year, month: month))
    }

    private static func endOfMonthISO(year: Int, month: Int) -> String {
        endOfMonthCivilDate(year: year, month: month).isoString
    }

    private static func decodeValidatedCards(
        from resp: AIChatResponse,
        receivedAt: String? = nil,
        sourceText: String? = nil,
        hasPosterImages: Bool = false
    ) throws -> [DiscoverCard] {
        let decoded = try OMLXClient.decodeJSONResponse(OffersEnvelope.self, from: resp).offers
        return try validateCards(
            decoded,
            receivedAt: receivedAt,
            sourceText: sourceText,
            hasPosterImages: hasPosterImages
        )
    }

    private static func validateCards(
        _ decoded: [DiscoverCard],
        receivedAt: String? = nil,
        sourceText: String? = nil,
        hasPosterImages: Bool = false
    ) throws -> [DiscoverCard] {
        guard !decoded.isEmpty else { return [] }
        // Drop isolated blank-field junk elements when valid sibling offers exist, while still
        // throwing `blank_required_discover_field` if 0 valid cards remain from a non-empty array.
        var hadBlankRequiredField = false
        let nonBlank = decoded.filter { card in
            let validRequired = !card.issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !card.benefit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if !validRequired {
                hadBlankRequiredField = true
            }
            return validRequired
        }
        let valid = nonBlank.compactMap {
            normalizeAndFilterCard(
                $0,
                receivedAt: receivedAt,
                sourceText: sourceText,
                hasPosterImages: hasPosterImages
            )
        }
        if valid.isEmpty && hadBlankRequiredField {
            throw OMLXClientError.decodeFailed("blank_required_discover_field")
        }
        return valid
    }
}
