import CoreGraphics
import DealRadarCore
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import Vision

public struct PosterImageMaterial: Equatable, Sendable {
    public let assetHash: String
    public let filename: String
    public let imageData: Data
    public let mimeType: String

    public init(assetHash: String, filename: String, imageData: Data) {
        self.assetHash = assetHash
        self.filename = filename
        let encoded = VisionPosterAnalyzer.vlmEncodedImage(from: imageData)
        self.imageData = encoded.data
        self.mimeType = encoded.mimeType
    }

    /// Computes base64 lazily on demand so multi-poster runs don't permanently retain both raw bytes and base64 copies.
    public var base64EncodedImage: String {
        imageData.base64EncodedString()
    }
}

public struct PosterVisualAttributionResult: Equatable, Sendable {
    public let offers: [String]
    public let qrEntries: [PosterCodeAttribution]

    public init(offers: [String], qrEntries: [PosterCodeAttribution]) {
        self.offers = offers
        self.qrEntries = qrEntries
    }
}

/// Native macOS Apple Vision square QR code detector (`VNDetectBarcodesRequest`)
/// paired with VLM visual code attribution (withholding decoded semantic URL payloads).
public enum VisionPosterAnalyzer {
    public static let systemPrompt = """
    你负责阅读活动海报图片，并独立判断宿主通过 Vision 检测到的每一个二维码（QR#）的「归属活动」「用途」和「是否可作为主行动入口」。
    仅返回 JSON 对象 {"offers": [...], "qrEntries": [...]}：
    1. "offers": 字符串数组，使用中文提取海报中所有明确正收益的独立优惠。同一次消费的多档位阶梯合并为 1 条；两项及以上独立活动分别列出；绝不把活动细则/免责声明当成优惠。
    2. "qrEntries": 必须覆盖输入中列出的每一个码编号（按 qrId 与宿主给出的 QR# 一一对应），每项包含：
       - "qrId": 宿主提供的码编号（如 "QR1"）
       - "purpose": 仅限 ["enrollment", "claim", "redemption", "lookup", "support", "follow", "referral", "reference", "unknown"] 之一
       - "ownerOffer": 若有文字明确指向某个具体活动，写简短活动名；若为关注/客服/推荐/下载App，或放在两个活动中间无明确归属，必须填 "NONE"。
       - "isPrimaryAction": 只有当 purpose 为 "enrollment"、"claim" 或 "redemption" 且 ownerOffer != "NONE" 时才可为 true；关注码/客服码/推荐码/下载App码/无明确归属码必须为 false。
    重要：严禁按数组顺序硬配对码与活动，必须看清每个码正下方的标注文字！
    """

    public static let schemaJSON: Data = Data("""
    {
      "type": "object",
      "properties": {
        "offers": {"type": "array", "items": {"type": "string"}},
        "qrEntries": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "qrId":            {"type": "string"},
              "purpose":         {"type": "string", "enum": ["enrollment", "claim", "redemption", "lookup", "support", "follow", "referral", "reference", "unknown"]},
              "ownerOffer":      {"type": "string"},
              "isPrimaryAction": {"type": "boolean"}
            },
            "required": ["qrId", "purpose", "ownerOffer", "isPrimaryAction"],
            "additionalProperties": false
          }
        }
      },
      "required": ["offers", "qrEntries"],
      "additionalProperties": false
    }
    """.utf8)

    /// Minimum short-edge threshold above which high-MP camera photos (e.g. 4032x3024 HEIC) are downsampled
    /// before Vision QR detection, while preserving full width on tall narrow WeChat promo screenshots.
    private static let maxVisionQRShortEdge = 1600

    /// Bounded in-memory cache of Vision QR detections keyed by `assetHash` (including empty `[]` results)
    /// so posters scanned during ingestion with 0 QR codes are never decoded and scanned a second time
    /// inside `PipelineOrchestrator.resolveVisionCodesByPoster`.
    private struct QRCacheState {
        var entries: [String: [VisionCodeRegion]] = [:]
        var order: [String] = []
    }
    private static let qrCache = OSAllocatedUnfairLock(initialState: QRCacheState())
    private static let maxQRCacheEntries = 512

    public static func cachedQRCodes(forAssetHash assetHash: String) -> [VisionCodeRegion]? {
        let key = assetHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return qrCache.withLock { $0.entries[key] }
    }

    private static func storeQRCache(assetHash: String?, regions: [VisionCodeRegion]) {
        guard let key = assetHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !key.isEmpty else { return }
        qrCache.withLock { state in
            if state.entries[key] == nil {
                state.order.append(key)
                if state.entries.count >= maxQRCacheEntries {
                    let evictCount = max(1, maxQRCacheEntries / 2)
                    let toDrop = state.order.prefix(evictCount)
                    for oldKey in toDrop {
                        state.entries.removeValue(forKey: oldKey)
                    }
                    state.order.removeFirst(min(evictCount, state.order.count))
                }
            }
            state.entries[key] = regions
        }
    }

    /// Reads EXIF orientation from an already-created `CGImageSource` without decoding pixels.
    private static func exifOrientation(of cgSource: CGImageSource) -> CGImagePropertyOrientation {
        guard let props = CGImageSourceCopyPropertiesAtIndex(cgSource, 0, nil) as? [CFString: Any],
              let raw = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
              let orientation = CGImagePropertyOrientation(rawValue: raw) else {
            return .up
        }
        return orientation
    }

    /// Reads visually oriented pixel dimensions from an already-created `CGImageSource` without decompressing pixels.
    private static func pixelDimensions(of cgSource: CGImageSource) -> (width: Int, height: Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(cgSource, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        if let rawOrientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
           [5, 6, 7, 8].contains(rawOrientation) {
            return (height, width)
        }
        return (width, height)
    }

    /// Detects and decodes all square QR codes in `imageData` via `VNDetectBarcodesRequest`,
    /// returning deterministic top-to-bottom, left-to-right `QR1`..`QRn` anchors with top-left `[x, y, w, h]` bboxes.
    public static func detectSquareQRCodes(in imageData: Data, assetHash: String? = nil) throws -> [VisionCodeRegion] {
        if let assetHash, let cached = cachedQRCodes(forAssetHash: assetHash) {
            return cached
        }
        guard let cgSource = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            return []
        }
        let orientation = exifOrientation(of: cgSource)
        let cgImage: CGImage?
        let handlerOrientation: CGImagePropertyOrientation
        if let dims = pixelDimensions(of: cgSource), min(dims.width, dims.height) > maxVisionQRShortEdge {
            let shortEdge = min(dims.width, dims.height)
            let longEdge = max(dims.width, dims.height)
            let targetLongEdge = max(maxVisionQRShortEdge, Int((Double(longEdge) * (Double(maxVisionQRShortEdge) / Double(shortEdge))).rounded()))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: targetLongEdge,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, options as CFDictionary) {
                cgImage = thumb
                handlerOrientation = .up
            } else {
                cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, nil)
                handlerOrientation = orientation
            }
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
            ]
            cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, options as CFDictionary)
            handlerOrientation = orientation
        }
        guard let cgImage else {
            return []
        }

        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: handlerOrientation, options: [:])
        try handler.perform([request])

        let observations = (request.results ?? []).compactMap { obs -> (payload: String, bbox: [Double])? in
            guard let payload = obs.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty else {
                return nil
            }
            // Convert Vision bottom-left normalized bbox to top-left [x, y, w, h].
            let r = obs.boundingBox
            let topLeftY = max(0.0, min(1.0, 1.0 - r.origin.y - r.size.height))
            return (payload, [Double(r.origin.x), Double(topLeftY), Double(r.size.width), Double(r.size.height)])
        }

        let sorted = observations.sorted { lhs, rhs in
            if abs(lhs.bbox[1] - rhs.bbox[1]) > 0.05 { return lhs.bbox[1] < rhs.bbox[1] }
            return lhs.bbox[0] < rhs.bbox[0]
        }

        let rawRegions = sorted.map { item in
            VisionCodeRegion(
                id: "",
                kind: "qr",
                payload: item.payload,
                bbox: item.bbox,
                assetHash: assetHash
            )
        }
        let merged = VisionCodeRegion.merging([], with: rawRegions)
        storeQRCache(assetHash: assetHash, regions: merged)
        return merged
    }

    /// Minimum readable pixel edge (`max(width, height)`) for a poster image to be fed to VLM extraction.
    /// WeChat un-downloaded preview thumbnails (`quality == "thumb"`) are typically 80–210 px and cause VLM hallucinations.
    public static let minimumReadablePosterLongEdge = 260

    /// Reads decoded pixel dimensions from image headers without decompressing pixels.
    public static func pixelDimensions(of rawData: Data) -> (width: Int, height: Int)? {
        guard !rawData.isEmpty,
              let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }
        return pixelDimensions(of: source)
    }

    /// Returns `true` when `rawData` decodes as a valid raster image with positive pixel dimensions.
    public static func isDecodableImage(_ rawData: Data) -> Bool {
        pixelDimensions(of: rawData) != nil
    }

    /// Returns `true` when `rawData` decodes as a real image whose longest edge is below `minimumReadablePosterLongEdge`.
    public static func isUnreadableThumbnail(_ rawData: Data) -> Bool {
        guard let dims = pixelDimensions(of: rawData) else { return false }
        return max(dims.width, dims.height) < minimumReadablePosterLongEdge
    }

    /// Filters official-account article illustrations to real static promo posters, dropping animated GIFs,
    /// small decorative icons/QR tiles, thin horizontal button strips (e.g. 750x121), and footer ad banners (1024x260).
    public static func isArticleContentPoster(_ rawData: Data) -> Bool {
        guard !rawData.isEmpty,
              !rawData.starts(with: Data("GIF8".utf8)),
              let dims = pixelDimensions(of: rawData) else {
            return false
        }
        guard dims.width >= 450, dims.height >= 400 else { return false }
        let widthToHeight = Double(dims.width) / Double(dims.height)
        return widthToHeight <= 2.5
    }

    // MARK: - Checkout / Payment-Selection Screenshot Guard (Preserving Legitimate First-Bind Posters)

    private struct CheckoutCacheState {
        var entries: [String: Bool] = [:]
        var order: [String] = []
    }
    private static let checkoutCache = OSAllocatedUnfairLock(initialState: CheckoutCacheState())
    private static let maxCheckoutCacheEntries = 512

    private static let campaignAcquisitionMarkers: [String] = [
        "活动时间", "活动规则", "活动期间", "参与方式", "活动对象", "活动详情",
        "消费统计时间", "消费累计满", "暂未达标", "达标领奖时间",
        "每人限", "名额有限", "先到先得", "一图速览", "薅羊毛", "今日剩余",
        "扫码参与", "扫码领券", "立即领券", "点击领券", "抢券",
        "如何参与", "报名", "领取攻略", "还款优惠",
        "免费领取", "立即领取", "去领取", "立即购买", "立即抢购", "1元购", "0.01元购",
    ]

    private static let officialCouponRuleGuardMarkers: [String] = [
        "使用须知", "票券有效期", "使用说明", "使用限制", "适用银行卡",
    ]

    private static let officialCampaignGuardMarkers: [String] = campaignAcquisitionMarkers + officialCouponRuleGuardMarkers + [
        "有效期至",
    ]

    private static let standaloneUseButtonRegex = try! NSRegularExpression(
        pattern: #"(?<![^\s])使用(?=$|\s)"#
    )

    private static let personalWalletBalanceChromeMarkers: [String] = [
        "可用额度（元）", "可用额度(元)", "现金金额（元）", "现金金额(元)",
        "返现（元）", "返现(元)", "礼品卡（元）", "礼品卡(元)",
        "余额（元）", "余额(元)", "拿去花", "先享后付",
    ]

    private static let checkoutScreenHeaderMarkers: [String] = [
        "选择支付方式", "选择付款方式", "确认付款", "立即付款", "确认支付", "去付款", "密码支付",
    ]

    private static let checkoutRowChromeMarkers: [String] = [
        "最近使用过", "使用银行卡支付", "使用新卡支付", "更换银行卡", "添加银行卡",
        "还需支付", "优惠合计", "免息+减", "订单信息", "确认付款",
    ]

    private static let maskedCardTailRegex = try! NSRegularExpression(
        pattern: #"(?:[（(\[［]\d{4}[）)\]］]|尾号\s*为?\s*\d{4}|\*{4}\s*\d{4}|(?:MasterCard|Visa|UNIONPAY\s*CARD)\s+\d{4})"#,
        options: [.caseInsensitive]
    )

    private static let explicitEndDateRegex = try! NSRegularExpression(
        pattern: #"\d{4}[./年-]\d{1,2}[./月-]\d{1,2}日?\s*(?:结束|截止|到期)"#
    )

    /// Returns `true` strictly for payment checkout / card-selection screens (e.g., Douyin / WeChat /
    /// Alipay / JD / UnionPay "选择支付方式 / 确认付款 / 密码支付" or stacked-voucher checkout pages).
    /// Explicitly returns `false` for legitimate first-bind campaign posters, official coupon rule pages,
    /// and editorial roundup guides.
    public static func isCheckoutScreenText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 10 else { return false }

        let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
        let hasExplicitEndDate = explicitEndDateRegex.firstMatch(in: trimmed, range: fullRange) != nil

        // Personal already-owned voucher wallet / voucher detail screens often contain "有效期至" or "使用说明",
        // so evaluate them BEFORE the broad `officialCampaignGuardMarkers` bypass while still guarding against
        // real campaign acquisition markers ("活动规则", "扫码领券", "立即领券", "点击领券", "抢券", etc.).
        let hasCampaignAcquisitionCue = campaignAcquisitionMarkers.contains(where: { trimmed.contains($0) })
        let hasOfficialCouponRuleGuard = officialCouponRuleGuardMarkers.contains(where: { trimmed.contains($0) })
        if !hasCampaignAcquisitionCue {
            // Pattern I1: WeChat Pay / Alipay personal already-claimed coupon wallet list
            // ("优惠券 / 我的卡券" + "银行立减金 / 多笔立减优惠" + repeated "有效期至" / standalone "使用" buttons or "剩余可用").
            // Respects official coupon rule headers ("使用须知", "使用说明", "适用银行卡", ...) and explicit campaign end dates,
            // and ignores prose mentions like "使用说明" / "使用微信支付".
            if !hasOfficialCouponRuleGuard && !hasExplicitEndDate {
                let hasVoucherListHeader = trimmed.contains("优惠券") || trimmed.contains("我的卡券") || trimmed.contains("卡券包")
                let hasBankVoucherRow = trimmed.contains("银行立减金") || trimmed.contains("多笔立减优惠") || trimmed.contains("立减金")
                let expiryCount = trimmed.components(separatedBy: "有效期至").count - 1
                let useActionCount = standaloneUseButtonRegex.numberOfMatches(in: trimmed, range: fullRange)
                if hasVoucherListHeader && hasBankVoucherRow
                    && (expiryCount >= 2 || useActionCount >= 3 || trimmed.contains("剩余可用")) {
                    return true
                }
            }
            // Pattern I2: Bank-app single already-claimed voucher detail ("券详情 / 劵详情 / 卡券详情" + "立即使用"
            // + "有效日期 / 【有效期】 / 【使用细则】 / 我的卡券") with zero acquisition/claim path.
            let hasVoucherDetailHeader = trimmed.contains("券详情") || trimmed.contains("劵详情") || trimmed.contains("卡券详情")
            if hasVoucherDetailHeader
                && trimmed.contains("立即使用")
                && (trimmed.contains("有效日期") || trimmed.contains("【有效期】") || trimmed.contains("【使用细则】") || trimmed.contains("我的卡券")) {
                return true
            }
            // Pattern J: Payment/travel app personal wallet home screen ("银行卡（张）" + multiple account-balance/credit labels)
            // whose footer merely shows bare bank-promo teaser badges ("最高减99元") with no rules.
            let hasPersonalWalletHeader = trimmed.contains("银行卡（张）") || trimmed.contains("银行卡(张)") || trimmed.contains("我的钱包")
            if hasPersonalWalletHeader {
                let balanceChromeHits = personalWalletBalanceChromeMarkers.filter { trimmed.contains($0) }.count
                if balanceChromeHits >= 2 {
                    return true
                }
            }
        }

        // Hard guard: never drop legitimate official campaign / coupon / first-bind posters or guides.
        if officialCampaignGuardMarkers.contains(where: { trimmed.contains($0) }) {
            return false
        }
        if hasExplicitEndDate {
            return false
        }

        let hasMaskedCardTail = maskedCardTailRegex.firstMatch(in: trimmed, range: fullRange) != nil
        let hasCheckoutHeader = checkoutScreenHeaderMarkers.contains(where: { trimmed.contains($0) })
        let hasCheckoutChrome = checkoutRowChromeMarkers.contains(where: { trimmed.contains($0) })
        let hasPaymentMethodLabel = trimmed.contains("付款方式") || trimmed.contains("支付方式")

        // Pattern A: Explicit checkout selection / confirmation header + personal card tail or checkout picker chrome
        if hasCheckoutHeader && (hasMaskedCardTail || hasCheckoutChrome) {
            return true
        }
        // Pattern B: Stacked personal checkout breakdown ("原价" + "优惠合计" + "付款方式")
        if hasPaymentMethodLabel && trimmed.contains("原价") && trimmed.contains("优惠合计") {
            return true
        }
        // Pattern C: Repayment / installment checkout screen with concrete order/repayment amount + masked personal card
        if hasMaskedCardTail && hasPaymentMethodLabel && (trimmed.contains("信用卡还款") || trimmed.contains("还款金额") || trimmed.contains("合计：") || trimmed.contains("免息+")) {
            return true
        }
        // Pattern D: Installment checkout picker ("合计：" + "免息+分期立减" / "免息+减" + masked personal card)
        if hasMaskedCardTail && (trimmed.contains("合计：") || trimmed.contains("合计:")) && (trimmed.contains("分期立减") || trimmed.contains("免息+减")) {
            return true
        }
        // Pattern E: Personal payment-success or repayment-settled receipt screenshot
        // (e.g. Douyin repayment receipt, UnionPay/AlipayHK "支付成功 + 付款方式 + masked card", often with unrelated bottom ads)
        let isPaymentSuccessHeader = trimmed.contains("支付成功")
            || (trimmed.contains("银行处理中") && trimmed.contains("还款已到账"))
        if isPaymentSuccessHeader && (hasPaymentMethodLabel || hasMaskedCardTail || trimmed.contains("立减优惠") || trimmed.contains("原价")) {
            return true
        }
        // Pattern F: Personal transaction / order detail receipt ("收款方 + 订单编号 + 交易时间/订单金额" or SMS-banner + "原价 + 付款方式")
        if trimmed.contains("收款方") && trimmed.contains("订单编号") && (trimmed.contains("交易时间") || trimmed.contains("订单金额")) {
            return true
        }
        if hasMaskedCardTail && hasPaymentMethodLabel && trimmed.contains("原价") && trimmed.contains("消费") {
            return true
        }
        // Pattern G: Personal already-received cashback / voucher wallet list or savings summary screenshots
        // (e.g. ICBC "刷卡金使用指南 / 这样消费后刷卡金即可到账", BOC "我的专属权益 + 待使用/历史权益",
        //  Alipay "银行卡支付累计已省 + 省钱明细", WeChat Pay "多次优惠已使用 + 本次节省")
        if trimmed.contains("刷卡金使用指南") || trimmed.contains("这样消费后刷卡金即可到账") {
            return true
        }
        if (trimmed.contains("我的刷卡金") || trimmed.contains("总刷卡金") || trimmed.contains("可用刷卡金"))
            && (trimmed.contains("定向商户") || trimmed.contains("待使用") || trimmed.contains("已使用")) {
            return true
        }
        if trimmed.contains("我的专属权益")
            && (trimmed.contains("历史权益") || trimmed.contains("待使用") || trimmed.contains("尚未使用")) {
            return true
        }
        if trimmed.contains("省钱明细") && (trimmed.contains("累计已省") || trimmed.contains("本月已省")) {
            return true
        }
        if trimmed.contains("多次优惠已使用") && trimmed.contains("本次节省") {
            return true
        }
        // Pattern H: Personal merchant order confirmation screen ("确认订单 + 商品小计 + 共优惠/已使用/合计")
        if trimmed.contains("确认订单") && trimmed.contains("商品小计")
            && (trimmed.contains("共优惠") || trimmed.contains("已使用") || trimmed.contains("合计¥") || trimmed.contains("合计￥")) {
            return true
        }
        return false
    }

    /// Runs native offline Apple Vision OCR (`.accurate` for CJK) to detect whether a raw image
    /// is a personal payment checkout / card-selection screen.
    public static func isCheckoutScreenshot(_ imageData: Data, assetHash: String? = nil) -> Bool {
        if let key = assetHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty,
           let cached = checkoutCache.withLock({ $0.entries[key] }) {
            return cached
        }
        guard !imageData.isEmpty,
              let cgSource = CGImageSourceCreateWithData(imageData as CFData, nil) else {
            return false
        }
        let orientation = exifOrientation(of: cgSource)
        let cgImage: CGImage?
        let handlerOrientation: CGImagePropertyOrientation
        if let dims = pixelDimensions(of: cgSource), min(dims.width, dims.height) > 1200 {
            let maxEdge = max(dims.width, dims.height)
            let targetMax = Int(Double(maxEdge) * (1200.0 / Double(min(dims.width, dims.height))))
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(targetMax, 2400),
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, opts as CFDictionary) {
                cgImage = thumb
                handlerOrientation = .up
            } else {
                cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
                handlerOrientation = orientation
            }
        } else {
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, opts as CFDictionary)
            handlerOrientation = orientation
        }
        guard let cgImage else { return false }

        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hans", "en-US"]
        req.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: handlerOrientation, options: [:])
        let matched: Bool
        do {
            try handler.perform([req])
            let text = (req.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ")
            matched = isCheckoutScreenText(text)
        } catch {
            matched = false
        }

        if let key = assetHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !key.isEmpty {
            checkoutCache.withLock { state in
                if state.entries[key] == nil {
                    state.order.append(key)
                    if state.entries.count >= maxCheckoutCacheEntries {
                        let evict = max(1, maxCheckoutCacheEntries / 2)
                        for old in state.order.prefix(evict) {
                            state.entries.removeValue(forKey: old)
                        }
                        state.order.removeFirst(min(evict, state.order.count))
                    }
                }
                state.entries[key] = matched
            }
        }
        return matched
    }

    public static func isPNGData(_ data: Data) -> Bool {
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return data.count >= pngSignature.count && data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    public static func isJPEGData(_ data: Data) -> Bool {
        let jpegSignature: [UInt8] = [0xFF, 0xD8, 0xFF]
        return data.count >= jpegSignature.count && data.prefix(jpegSignature.count).elementsEqual(jpegSignature)
    }

    /// Bounded concurrent queue so Vision `VNImageRequestHandler.perform` and ImageIO transcoding
    /// run in parallel across multi-poster sources without blocking Swift's fixed-size cooperative pool.
    private static let visionWorkQueue = DispatchQueue(
        label: "com.dealradar.vision.qr",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static let visionWorkLimit = DispatchSemaphore(
        value: max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
    )

    /// Runs a synchronous Vision/ImageIO closure off Swift's cooperative thread pool with bounded concurrency.
    public static func runOffCooperativePool<T: Sendable>(
        _ work: @escaping @Sendable () -> T
    ) async -> T {
        await withCheckedContinuation { continuation in
            visionWorkQueue.async {
                visionWorkLimit.wait()
                defer { visionWorkLimit.signal() }
                continuation.resume(returning: work())
            }
        }
    }

    /// Async wrapper running `detectSquareQRCodes` off Swift's cooperative thread pool.
    public static func detectSquareQRCodesAsync(
        in imageData: Data,
        assetHash: String? = nil
    ) async throws -> [VisionCodeRegion] {
        if let assetHash, let cached = cachedQRCodes(forAssetHash: assetHash) {
            return cached
        }
        return try await withCheckedThrowingContinuation { continuation in
            visionWorkQueue.async {
                visionWorkLimit.wait()
                defer { visionWorkLimit.signal() }
                do {
                    continuation.resume(returning: try detectSquareQRCodes(in: imageData, assetHash: assetHash))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Maximum pixel edge used when transcoding oversized posters for VLM inference.
    /// Keeps long WeChat promo posters and 4K HEIC photos compact while preserving QR/text legibility.
    public static let maxVLMPosterLongEdge = 2048

    /// Maximum byte size below which an already-PNG image within `maxVLMPosterLongEdge` is passed through without
    /// JPEG transcoding. Larger PNGs and HEIC/WebP/oversized JPEGs are transcoded to compact JPEG (0.85).
    private static let passthroughPNGByteLimit = 512 * 1024

    /// Encodes raster poster images into compact JPEG (or passes through compact JPEG/PNG within
    /// `maxVLMPosterLongEdge`) for multimodal VLM requests, eliminating 6-15x lossless PNG bloat
    /// and downscaling oversized (> 2048px) images. Non-raster test fixtures are preserved untouched.
    public static func vlmEncodedImage(from rawData: Data) -> (data: Data, mimeType: String) {
        guard !rawData.isEmpty,
              let cgSource = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return (rawData, isJPEGData(rawData) ? "image/jpeg" : "image/png")
        }
        let dims = pixelDimensions(of: cgSource)
        let orientation = exifOrientation(of: cgSource)
        let hasNonUpOrientation = (orientation != .up)
        let needsDownscale = dims.map { max($0.width, $0.height) > maxVLMPosterLongEdge } ?? false
        if isJPEGData(rawData) && !needsDownscale && !hasNonUpOrientation {
            return (rawData, "image/jpeg")
        }
        if isPNGData(rawData) && !needsDownscale && !hasNonUpOrientation && rawData.count <= passthroughPNGByteLimit {
            return (rawData, "image/png")
        }
        let cgImage: CGImage?
        if needsDownscale || hasNonUpOrientation {
            // Bake EXIF orientation into the pixel buffer even on non-downscaled images before JPEG transcode strips EXIF.
            let targetLongEdge = needsDownscale
                ? maxVLMPosterLongEdge
                : (dims.map { max($0.width, $0.height) } ?? maxVLMPosterLongEdge)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceThumbnailMaxPixelSize: targetLongEdge,
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(cgSource, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(cgSource, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        } else {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
            ]
            cgImage = CGImageSourceCreateImageAtIndex(cgSource, 0, options as CFDictionary)
        }
        guard let cgImage else {
            return (rawData, isJPEGData(rawData) ? "image/jpeg" : "image/png")
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return (rawData, isJPEGData(rawData) ? "image/jpeg" : "image/png")
        }
        let encodeOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.85,
        ]
        CGImageDestinationAddImage(dest, cgImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return (rawData, isJPEGData(rawData) ? "image/jpeg" : "image/png")
        }
        return (out as Data, "image/jpeg")
    }

    /// Calls VLM to attribute Vision-detected `QR#` regions using visual layout & captions only
    /// (literal decoded URL strings are deliberately withheld from the VLM), reusing the poster's
    /// already-encoded image bytes from the current processing run.
    public static func attributePosterCodes(
        poster: PosterImageMaterial,
        visionCodes: [VisionCodeRegion],
        transport: any AIInferenceTransport
    ) async throws -> PosterVisualAttributionResult {
        guard !visionCodes.isEmpty else {
            return PosterVisualAttributionResult(offers: [], qrEntries: [])
        }
        let lines = visionCodes.map { qr in
            "- \(qr.id)（方形二维码）: 位于\(describePosition(qr.bbox))"
        }
        let text = """
        宿主 Vision 在本海报中检测到以下码区域：
        \(lines.joined(separator: "\n"))

        请提取海报优惠，并逐一判断每个码（按编号 QR#）的 purpose、ownerOffer 和 isPrimaryAction。
        """
        let req = AIChatRequest(
            systemPrompt: systemPrompt,
            userContent: .multimodalImageAndText(
                imageBase64: poster.base64EncodedImage,
                text: text,
                mimeType: poster.mimeType
            ),
            jsonSchema: schemaJSON,
            schemaName: "poster_qr_attribution",
            thinkingBudget: nil,
            maxTokens: 512
        )
        let resp = try await transport.send(req)
        struct RawResp: Decodable {
            let offers: [String]
            let qrEntries: [PosterCodeAttribution]
        }
        let decoded = try OMLXClient.decodeJSONResponse(RawResp.self, from: resp)
        return sanitizeAttribution(decoded.offers, decoded.qrEntries, allowedCodes: visionCodes)
    }

    /// Rejects hallucinated QR IDs outside `allowedCodes` and drops contradictory duplicate attributions
    /// for the same `qrId` instead of arbitrarily guessing an owner.
    static func sanitizeAttribution(
        _ rawOffers: [String],
        _ rawEntries: [PosterCodeAttribution],
        allowedCodes: [VisionCodeRegion]
    ) -> PosterVisualAttributionResult {
        var offers: [String] = []
        var seenOffers: Set<String> = []
        for offer in rawOffers {
            let trimmed = offer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seenOffers.insert(trimmed).inserted {
                offers.append(trimmed)
            }
        }

        let allowedIDs = Set(allowedCodes.map(\.id))
        var groupedByID: [String: [PosterCodeAttribution]] = [:]
        for entry in rawEntries {
            let id = entry.qrId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowedIDs.contains(id) else { continue }
            let normalized = PosterCodeAttribution(
                qrId: id,
                purpose: entry.purpose,
                ownerOffer: entry.ownerOffer.trimmingCharacters(in: .whitespacesAndNewlines),
                isPrimaryAction: entry.isPrimaryAction
            )
            groupedByID[id, default: []].append(normalized)
        }

        var accepted: [PosterCodeAttribution] = []
        for code in allowedCodes {
            guard let candidates = groupedByID[code.id], let first = candidates.first else { continue }
            // Contradictory duplicate attributions for the same QR code must not fabricate a winner.
            if candidates.allSatisfy({ $0 == first }) {
                accepted.append(first)
            }
        }
        return PosterVisualAttributionResult(offers: offers, qrEntries: accepted)
    }

    public static func describePosition(_ bbox: [Double]) -> String {
        guard bbox.count == 4 else { return "海报区域" }
        let cx = bbox[0] + bbox[2] / 2.0
        let cy = bbox[1] + bbox[3] / 2.0
        let horiz = cx < 0.38 ? "左侧" : (cx > 0.62 ? "右侧" : "居中")
        let vert = cy < 0.35 ? "上方" : (cy > 0.55 ? "下方" : "中部")
        return String(format: "海报%@%@ (x=%.2f..%.2f, y=%.2f..%.2f)", vert, horiz, bbox[0], bbox[0] + bbox[2], bbox[1], bbox[1] + bbox[3])
    }
}
