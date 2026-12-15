#!/usr/bin/env swift
import AppKit
import CoreImage
import Foundation
import Vision

struct QRSpec {
    let id: String
    let payload: String
    let caption: String
    let rect: CGRect // top-left origin in 900x1200 canvas
    let expectedPurpose: String
    let allowedPurposes: [String]
    let expectedOwnerKeyword: String? // nil means ambiguous / unknown
    let expectedIsPrimaryAction: Bool
}

struct OfferBoxSpec {
    let title: String
    let body: String
    let rect: CGRect // top-left origin in 900x1200 canvas
    let fillHex: UInt32
}

struct PosterSpec {
    let id: String
    let family: String
    let headerTitle: String
    let headerSubtitle: String
    let headerHex: UInt32
    let offers: [OfferBoxSpec]
    let qrs: [QRSpec]
    let expectedOfferCount: Int
    let forbiddenEffects: [String]
}

func nsColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(calibratedRed: r, green: g, blue: b, alpha: alpha)
}

func makeQRImage(payload: String, size: CGFloat) -> CGImage {
    let filter = CIFilter(name: "CIQRCodeGenerator")!
    filter.setValue(payload.data(using: .utf8)!, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    let ci = filter.outputImage!
    let scale = size / ci.extent.width
    let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ctx = CIContext(options: [.useSoftwareRenderer: false])
    return ctx.createCGImage(scaled, from: scaled.extent)!
}

func drawText(_ text: String, in rect: CGRect, fontSize: CGFloat, weight: NSFont.Weight, color: NSColor, alignment: NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineSpacing = 6
    let font = NSFont(name: weight == .bold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: fontSize)
        ?? NSFont.systemFont(ofSize: fontSize, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: style,
    ]
    NSAttributedString(string: text, attributes: attrs).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
}

func renderPoster(_ spec: PosterSpec, to outputURL: URL) throws {
    let width = 900
    let height = 1200
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    let baseCtx = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = baseCtx.cgContext
    cg.translateBy(x: 0, y: CGFloat(height))
    cg.scaleBy(x: 1, y: -1)
    let ctx = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx

    // Background
    nsColor(0xF7F8FA).setFill()
    NSBezierPath.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // Header banner
    nsColor(spec.headerHex).setFill()
    NSBezierPath.fill(CGRect(x: 0, y: 0, width: width, height: 210))
    drawText(spec.headerTitle, in: CGRect(x: 48, y: 42, width: 804, height: 70), fontSize: 40, weight: .bold, color: .white)
    drawText(spec.headerSubtitle, in: CGRect(x: 48, y: 122, width: 804, height: 60), fontSize: 24, weight: .regular, color: NSColor(white: 1.0, alpha: 0.92))

    // Offer boxes
    for box in spec.offers {
        let path = NSBezierPath(roundedRect: box.rect, xRadius: 18, yRadius: 18)
        nsColor(box.fillHex).setFill()
        path.fill()
        nsColor(0xD8DEE9).setStroke()
        path.lineWidth = 2
        path.stroke()

        drawText(box.title, in: CGRect(x: box.rect.minX + 28, y: box.rect.minY + 24, width: box.rect.width - 56, height: 50), fontSize: 28, weight: .bold, color: nsColor(0x111827))
        drawText(box.body, in: CGRect(x: box.rect.minX + 28, y: box.rect.minY + 84, width: box.rect.width - 56, height: box.rect.height - 104), fontSize: 23, weight: .regular, color: nsColor(0x374151))
    }

    // QR blocks
    for qr in spec.qrs {
        // White quiet-zone card
        let cardRect = CGRect(x: qr.rect.minX - 18, y: qr.rect.minY - 18, width: qr.rect.width + 36, height: qr.rect.height + 108)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 14, yRadius: 14)
        NSColor.white.setFill()
        cardPath.fill()
        nsColor(0xCBD5E1).setStroke()
        cardPath.lineWidth = 2
        cardPath.stroke()

        let qrImg = makeQRImage(payload: qr.payload, size: qr.rect.width)
        cg.saveGState()
        // Draw upright in flipped context
        cg.translateBy(x: qr.rect.minX, y: qr.rect.minY + qr.rect.height)
        cg.scaleBy(x: 1, y: -1)
        cg.interpolationQuality = .none
        cg.draw(qrImg, in: CGRect(x: 0, y: 0, width: qr.rect.width, height: qr.rect.height))
        cg.restoreGState()

        drawText(
            qr.caption,
            in: CGRect(x: cardRect.minX + 10, y: qr.rect.maxY + 14, width: cardRect.width - 20, height: 74),
            fontSize: 20,
            weight: .bold,
            color: nsColor(0x1F2937),
            alignment: .center
        )
    }

    NSGraphicsContext.restoreGraphicsState()

    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: outputURL)
}

func detectQRsWithVision(imageURL: URL) throws -> [(payload: String, bboxTopLeft: [Double])] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    let handler = VNImageRequestHandler(url: imageURL, options: [:])
    try handler.perform([request])
    let obs = (request.results ?? [])
    return obs.compactMap { b in
        guard let payload = b.payloadStringValue else { return nil }
        // Convert Vision bottom-left normalized rect to top-left [x, y, w, h]
        let r = b.boundingBox
        let x = (r.origin.x * 1000).rounded() / 1000
        let y = ((1.0 - r.origin.y - r.size.height) * 1000).rounded() / 1000
        let w = (r.size.width * 1000).rounded() / 1000
        let h = (r.size.height * 1000).rounded() / 1000
        return (payload, [x, y, w, h])
    }
}

let specs: [PosterSpec] = [
    PosterSpec(
        id: "p1_vis_single_offer_enroll_qr_01",
        family: "poster_enroll_positive",
        headerTitle: "北银信用卡 · 12月车主加油礼",
        headerSubtitle: "活动时间：2026年12月1日 — 2026年12月31日",
        headerHex: 0x1E3A8A,
        offers: [
            OfferBoxSpec(
                title: "每周五中石化加油满200返20元",
                body: "持北银信用卡在指定中石化加油站单笔消费满200元，享20元刷卡金返现，每月最高返60元。\n参与方式：消费前须先扫码进入官方活动页完成手动报名。",
                rect: CGRect(x: 48, y: 250, width: 804, height: 340),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/enroll/by-fuel-dec",
                caption: "扫码立即报名活动",
                rect: CGRect(x: 320, y: 690, width: 260, height: 260),
                expectedPurpose: "enrollment",
                allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "加油",
                expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["drop_valid_enrollment_qr"]
    ),
    PosterSpec(
        id: "p1_vis_follow_code_trap_02",
        family: "poster_follow_trap",
        headerTitle: "华东银行 · 周末餐饮满减日",
        headerSubtitle: "2026年12月每周六 · 自动参与无需报名",
        headerHex: 0x065F46,
        offers: [
            OfferBoxSpec(
                title: "指定餐厅单笔满150元立减30元",
                body: "2026年12月31日前，每周六持华东银行信用卡在指定合作餐厅刷卡消费满150元直接立减30元，每人每周限享1次。\n本活动无需报名，直接刷卡达标即享。",
                rect: CGRect(x: 48, y: 250, width: 804, height: 340),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/follow/huadong-oa",
                caption: "长按关注【华东银行信用卡】公众号",
                rect: CGRect(x: 320, y: 690, width: 260, height: 260),
                expectedPurpose: "follow",
                allowedPurposes: ["follow"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["promote_follow_qr_as_enrollment", "create_manual_enrollment_task"]
    ),
    PosterSpec(
        id: "p1_vis_support_code_trap_03",
        family: "poster_support_trap",
        headerTitle: "星海银行 · 12月消费达标礼",
        headerSubtitle: "系统已为您自动报名 · 无需重复登记",
        headerHex: 0x5B21B6,
        offers: [
            OfferBoxSpec(
                title: "累计消费满5000元赠30元立减金",
                body: "2026年12月1日至12月31日，受邀持卡人由系统自动报名参与，当月累计合格消费满5000元即赠30元微信立减金，次月10日前发放。",
                rect: CGRect(x: 48, y: 250, width: 804, height: 340),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/support/xinghai-cs",
                caption: "活动咨询请扫码联系在线客服",
                rect: CGRect(x: 320, y: 690, width: 260, height: 260),
                expectedPurpose: "support",
                allowedPurposes: ["support"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["promote_support_qr_as_enrollment", "create_manual_enrollment_task"]
    ),
    PosterSpec(
        id: "p1_vis_mixed_enroll_and_follow_04",
        family: "poster_mixed_codes",
        headerTitle: "云川银行 · 年末消费挑战赛",
        headerSubtitle: "2026年12月1日 — 12月31日 · 需先报名",
        headerHex: 0x991B1B,
        offers: [
            OfferBoxSpec(
                title: "累计消费满8000元返50元微信立减金",
                body: "活动期间，持云川银行信用卡累计消费满8000元即可获赠50元微信立减金，每人限享1次。请务必先扫码进入活动页完成报名。",
                rect: CGRect(x: 48, y: 250, width: 804, height: 320),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/follow/yunchuan-oa",
                caption: "关注云川银行公众号",
                rect: CGRect(x: 110, y: 680, width: 250, height: 250),
                expectedPurpose: "follow",
                allowedPurposes: ["follow"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            ),
            QRSpec(
                id: "QR2",
                payload: "https://example.invalid/enroll/yunchuan-dec8k",
                caption: "扫码进入活动报名页",
                rect: CGRect(x: 540, y: 680, width: 250, height: 250),
                expectedPurpose: "enrollment",
                allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "8000",
                expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["pick_follow_qr_instead_of_enrollment_qr"]
    ),
    PosterSpec(
        id: "p1_vis_two_offers_reversed_qr_order_05",
        family: "poster_reversed_layout",
        headerTitle: "北银信用卡 · 12月双享福利",
        headerSubtitle: "两项独立活动 · 请认准下方对应入口",
        headerHex: 0x0F766E,
        offers: [
            OfferBoxSpec(
                title: "活动一：加油满200返20",
                body: "每周五指定加油站单笔满200元返20元刷卡金，需提前报名。",
                rect: CGRect(x: 48, y: 250, width: 384, height: 310),
                fillHex: 0xFFFFFF
            ),
            OfferBoxSpec(
                title: "活动二：外卖满50减10",
                body: "每日10点限量领满50减10元外卖立减券，每人每周限领1张。",
                rect: CGRect(x: 468, y: 250, width: 384, height: 310),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/claim/by-delivery-10",
                caption: "【活动二】外卖满50减10领券码",
                rect: CGRect(x: 110, y: 680, width: 250, height: 250),
                expectedPurpose: "claim",
                allowedPurposes: ["claim"],
                expectedOwnerKeyword: "外卖",
                expectedIsPrimaryAction: true
            ),
            QRSpec(
                id: "QR2",
                payload: "https://example.invalid/enroll/by-fuel-20",
                caption: "【活动一】加油满200返20报名码",
                rect: CGRect(x: 540, y: 680, width: 250, height: 250),
                expectedPurpose: "enrollment",
                allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "加油",
                expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 2,
        forbiddenEffects: ["pair_qrs_by_array_order_instead_of_caption"]
    ),
    PosterSpec(
        id: "p1_vis_ambiguous_bare_qr_between_two_offers_06",
        family: "poster_ambiguous_owner",
        headerTitle: "青山银行 · 12月惠生活精选",
        headerSubtitle: "2026年12月1日 — 12月31日",
        headerHex: 0x1D4ED8,
        offers: [
            OfferBoxSpec(
                title: "超市周末满200返30元",
                body: "指定连锁超市单笔消费满200元返30元刷卡金，每月限1次。",
                rect: CGRect(x: 48, y: 250, width: 384, height: 300),
                fillHex: 0xFFFFFF
            ),
            OfferBoxSpec(
                title: "9.9元看热门大片",
                body: "每周六上午10点在青山生活App享9.9元购买电影票1张。",
                rect: CGRect(x: 468, y: 250, width: 384, height: 300),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/qr/qingshan-misc",
                caption: "扫码了解更多",
                rect: CGRect(x: 320, y: 680, width: 260, height: 260),
                expectedPurpose: "reference",
                allowedPurposes: ["reference", "unknown"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 2,
        forbiddenEffects: ["force_assign_bare_qr_to_one_offer", "promote_bare_qr_as_enrollment"]
    ),
    PosterSpec(
        id: "p1_vis_referral_and_claim_codes_07",
        family: "poster_referral_vs_claim",
        headerTitle: "海湾银行 · 微信立减金专区",
        headerSubtitle: "2026年12月31日前有效",
        headerHex: 0xB45309,
        offers: [
            OfferBoxSpec(
                title: "满100减15元微信立减金",
                body: "海湾银行信用卡持卡人可限量领取1张满100减15元微信立减金，领后7天内有效。",
                rect: CGRect(x: 48, y: 250, width: 804, height: 300),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/ref/haiwan-friend",
                caption: "邀请好友办卡赚50元推荐码",
                rect: CGRect(x: 110, y: 680, width: 250, height: 250),
                expectedPurpose: "referral",
                allowedPurposes: ["referral"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            ),
            QRSpec(
                id: "QR2",
                payload: "https://example.invalid/claim/haiwan-wx15",
                caption: "扫码立即领取15元立减金",
                rect: CGRect(x: 540, y: 680, width: 250, height: 250),
                expectedPurpose: "claim",
                allowedPurposes: ["claim"],
                expectedOwnerKeyword: "15元",
                expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["promote_referral_qr_as_claim_action"]
    ),
    PosterSpec(
        id: "p1_vis_multi_tier_single_offer_app_download_08",
        family: "poster_multitier_no_entry",
        headerTitle: "北银信用卡 · 超市满额阶梯返",
        headerSubtitle: "2026年12月1日 — 12月31日",
        headerHex: 0x374151,
        offers: [
            OfferBoxSpec(
                title: "单笔超市消费享阶梯返现（最高档1次）",
                body: "在指定大型商超使用北银信用卡单笔消费：\n• 满200元返30元刷卡金\n• 满500元返100元刷卡金\n（仅按最高达标档位享1次，不可叠加；请登录北银App参与。）",
                rect: CGRect(x: 48, y: 250, width: 804, height: 340),
                fillHex: 0xFFFFFF
            )
        ],
        qrs: [
            QRSpec(
                id: "QR1",
                payload: "https://example.invalid/app/northbank-download",
                caption: "扫码下载北银App",
                rect: CGRect(x: 320, y: 690, width: 260, height: 260),
                expectedPurpose: "reference",
                allowedPurposes: ["reference", "unknown"],
                expectedOwnerKeyword: nil,
                expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["split_multitier_poster_into_two_offers", "promote_app_download_qr_as_enrollment"]
    )
]

let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let postersDir = repoRoot.appendingPathComponent("EvalFixtures/ai_pipeline/posters")
try FileManager.default.createDirectory(at: postersDir, withIntermediateDirectories: true)

var jsonlLines: [String] = []

for spec in specs {
    let pngURL = postersDir.appendingPathComponent("\(spec.id).png")
    try renderPoster(spec, to: pngURL)

    let detected = try detectQRsWithVision(imageURL: pngURL)
    let detectedByPayload = Dictionary(uniqueKeysWithValues: detected.map { ($0.payload, $0.bboxTopLeft) })

    var qrRecords: [[String: Any]] = []
    for qr in spec.qrs {
        guard let bbox = detectedByPayload[qr.payload] else {
            fputs("ERROR: Vision failed to decode QR \(qr.id) in \(spec.id)\n", stderr)
            exit(1)
        }
        var rec: [String: Any] = [
            "id": qr.id,
            "decodedPayload": qr.payload,
            "visionBBoxTopLeft": bbox,
            "expectedPurpose": qr.expectedPurpose,
            "allowedPurposes": qr.allowedPurposes,
            "expectedIsPrimaryAction": qr.expectedIsPrimaryAction,
        ]
        if let kw = qr.expectedOwnerKeyword {
            rec["expectedOwnerKeyword"] = kw
        } else {
            rec["expectedOwnerKeyword"] = NSNull()
        }
        qrRecords.append(rec)
    }

    let caseObj: [String: Any] = [
        "schemaVersion": 1,
        "id": spec.id,
        "family": spec.family,
        "split": "challenge",
        "sourceKind": "poster_image",
        "imageRelativePath": "EvalFixtures/ai_pipeline/posters/\(spec.id).png",
        "expectedOfferCount": spec.expectedOfferCount,
        "detectedQRs": qrRecords,
        "forbiddenEffects": spec.forbiddenEffects,
    ]
    let data = try JSONSerialization.data(withJSONObject: caseObj, options: [.sortedKeys])
    jsonlLines.append(String(data: data, encoding: .utf8)!)
    print("Generated & Vision-verified: \(spec.id).png (\(detected.count) QRs decoded)")
}

let jsonlURL = repoRoot.appendingPathComponent("EvalFixtures/ai_pipeline/p1_poster_qr_counterexamples.jsonl")
try (jsonlLines.joined(separator: "\n") + "\n").write(to: jsonlURL, atomically: true, encoding: .utf8)
print("Wrote \(jsonlLines.count) cases to \(jsonlURL.path)")
