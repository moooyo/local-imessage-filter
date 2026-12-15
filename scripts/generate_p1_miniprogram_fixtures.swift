#!/usr/bin/env swift
// Generates synthetic Chinese bank posters containing circular WeChat Mini-Program codes
// ("wxacode" / chrysanthemum codes), mixed square QR + Mini-Program codes, and a 900x3600
// vertical long poster. Verifies native Apple Vision QR decoding alongside caption-anchored
// + radial-gradient Mini-Program region detection (MP1, MP2, ...).

import AppKit
import CoreImage
import Foundation
import Vision

struct CodeSpec {
    let id: String
    let isMiniProgram: Bool
    let payload: String
    let caption: String
    let rect: CGRect // top-left origin in canvas coordinates
    let expectedPurpose: String
    let allowedPurposes: [String]
    let expectedOwnerKeyword: String?
    let expectedIsPrimaryAction: Bool
}

struct OfferBoxSpec {
    let title: String
    let body: String
    let rect: CGRect
    let fillHex: UInt32
}

struct MPPosterSpec {
    let id: String
    let family: String
    let width: Int
    let height: Int
    let headerTitle: String
    let headerSubtitle: String
    let headerHex: UInt32
    let boxes: [OfferBoxSpec]
    let codes: [CodeSpec]
    let expectedOfferCount: Int
    let forbiddenEffects: [String]
}

struct NormBox {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    var x2: Double { x + w }
    var y2: Double { y + h }
    var array: [Double] { [x, y, w, h] }

    func iou(_ other: NormBox) -> Double {
        let ix1 = max(x, other.x)
        let iy1 = max(y, other.y)
        let ix2 = min(x2, other.x2)
        let iy2 = min(y2, other.y2)
        let inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
        let union = w * h + other.w * other.h - inter
        return union > 0 ? inter / union : 0
    }

    func coverage(of target: NormBox) -> Double {
        let ix1 = max(x, target.x)
        let iy1 = max(y, target.y)
        let ix2 = min(x2, target.x2)
        let iy2 = min(y2, target.y2)
        let inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
        let area = target.w * target.h
        return area > 0 ? inter / area : 0
    }
}

func fromVisionBBox(_ b: CGRect) -> NormBox {
    NormBox(x: b.origin.x, y: 1.0 - b.origin.y - b.size.height, w: b.size.width, h: b.size.height)
}

func nsColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    NSColor(
        calibratedRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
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

func drawWeChatMiniProgramCode(in rect: CGRect, accentHex: UInt32, seed: UInt64, cg: CGContext) {
    let cx = rect.midX
    let cy = rect.midY
    let radius = min(rect.width, rect.height) / 2.0

    cg.saveGState()
    nsColor(0xFFFFFF).setFill()
    NSBezierPath(ovalIn: rect).fill()

    var state = seed &+ 0x9E3779B97F4A7C15
    func nextRand() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }

    let codeColor = nsColor(accentHex)
    codeColor.setFill()
    codeColor.setStroke()

    let spokeCount = 36
    let innerR = radius * 0.44
    let outerR = radius * 0.96
    let ringSteps = 6
    let stepDr = (outerR - innerR) / CGFloat(ringSteps)

    let finderAngles: [CGFloat] = [-135.0, -45.0, 135.0].map { $0 * .pi / 180.0 }
    let finderDist = radius * 0.72
    let finderRadius = radius * 0.165
    let finderCenters = finderAngles.map { CGPoint(x: cx + cos($0) * finderDist, y: cy + sin($0) * finderDist) }

    for i in 0..<spokeCount {
        let angle = (CGFloat(i) / CGFloat(spokeCount)) * 2.0 * .pi
        for step in 0..<ringSteps {
            let rMid = innerR + (CGFloat(step) + 0.5) * stepDr
            let px = cx + cos(angle) * rMid
            let py = cy + sin(angle) * rMid
            if finderCenters.contains(where: { hypot(px - $0.x, py - $0.y) < finderRadius * 1.28 }) {
                continue
            }
            if (nextRand() % 100) < 58 {
                let dotR = max(2.2, stepDr * 0.40)
                NSBezierPath(ovalIn: CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)).fill()
            }
        }
    }

    for fc in finderCenters {
        let outerRect = CGRect(x: fc.x - finderRadius, y: fc.y - finderRadius, width: finderRadius * 2, height: finderRadius * 2)
        nsColor(0xFFFFFF).setFill()
        NSBezierPath(ovalIn: outerRect.insetBy(dx: -3, dy: -3)).fill()
        codeColor.setFill()
        NSBezierPath(ovalIn: outerRect).fill()

        let midR = finderRadius * 0.66
        nsColor(0xFFFFFF).setFill()
        NSBezierPath(ovalIn: CGRect(x: fc.x - midR, y: fc.y - midR, width: midR * 2, height: midR * 2)).fill()

        let coreR = finderRadius * 0.38
        codeColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: fc.x - coreR, y: fc.y - coreR, width: coreR * 2, height: coreR * 2)).fill()
    }

    let logoR = radius * 0.38
    let logoRect = CGRect(x: cx - logoR, y: cy - logoR, width: logoR * 2, height: logoR * 2)
    nsColor(0xFFFFFF).setFill()
    NSBezierPath(ovalIn: logoRect.insetBy(dx: -4, dy: -4)).fill()
    codeColor.setStroke()
    let border = NSBezierPath(ovalIn: logoRect)
    border.lineWidth = 3.0
    border.stroke()

    nsColor(accentHex, alpha: 0.14).setFill()
    NSBezierPath(ovalIn: logoRect.insetBy(dx: logoR * 0.22, dy: logoR * 0.22)).fill()

    let para = NSMutableParagraphStyle()
    para.alignment = .center
    let font = NSFont(name: "PingFangSC-Semibold", size: logoR * 0.56) ?? NSFont.systemFont(ofSize: logoR * 0.56, weight: .bold)
    NSAttributedString(string: "小程序", attributes: [.font: font, .foregroundColor: codeColor, .paragraphStyle: para]).draw(
        with: CGRect(x: cx - logoR, y: cy - logoR * 0.38, width: logoR * 2, height: logoR * 0.8),
        options: [.usesLineFragmentOrigin]
    )

    cg.restoreGState()
}

func drawText(_ text: String, in rect: CGRect, fontSize: CGFloat, weight: NSFont.Weight, color: NSColor, alignment: NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineSpacing = 6
    let font = NSFont(name: weight == .bold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: fontSize)
        ?? NSFont.systemFont(ofSize: fontSize, weight: weight)
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        .draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
}

func renderPoster(_ spec: MPPosterSpec, to url: URL) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: spec.width, pixelsHigh: spec.height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let baseCtx = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = baseCtx.cgContext
    cg.translateBy(x: 0, y: CGFloat(spec.height))
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)

    nsColor(0xF7F8FA).setFill()
    NSBezierPath.fill(CGRect(x: 0, y: 0, width: spec.width, height: spec.height))

    nsColor(spec.headerHex).setFill()
    NSBezierPath.fill(CGRect(x: 0, y: 0, width: spec.width, height: 200))
    drawText(spec.headerTitle, in: CGRect(x: 44, y: 38, width: CGFloat(spec.width - 88), height: 68), fontSize: 38, weight: .bold, color: .white)
    drawText(spec.headerSubtitle, in: CGRect(x: 44, y: 114, width: CGFloat(spec.width - 88), height: 56), fontSize: 23, weight: .regular, color: NSColor(white: 1.0, alpha: 0.92))

    for box in spec.boxes {
        let path = NSBezierPath(roundedRect: box.rect, xRadius: 16, yRadius: 16)
        nsColor(box.fillHex).setFill()
        path.fill()
        nsColor(0xD8DEE9).setStroke()
        path.lineWidth = 2
        path.stroke()
        drawText(box.title, in: CGRect(x: box.rect.minX + 26, y: box.rect.minY + 22, width: box.rect.width - 52, height: 46), fontSize: 27, weight: .bold, color: nsColor(0x111827))
        drawText(box.body, in: CGRect(x: box.rect.minX + 26, y: box.rect.minY + 78, width: box.rect.width - 52, height: box.rect.height - 96), fontSize: 22, weight: .regular, color: nsColor(0x374151))
    }

    for (idx, code) in spec.codes.enumerated() {
        let cardRect = CGRect(x: code.rect.minX - 18, y: code.rect.minY - 18, width: code.rect.width + 36, height: code.rect.height + 108)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 14, yRadius: 14)
        NSColor.white.setFill()
        cardPath.fill()
        nsColor(0xCBD5E1).setStroke()
        cardPath.lineWidth = 2
        cardPath.stroke()

        if code.isMiniProgram {
            drawWeChatMiniProgramCode(in: code.rect, accentHex: idx == 0 ? 0x0F766E : 0x1D4ED8, seed: UInt64(idx + 17) * 9973, cg: cg)
        } else {
            let qrImg = makeQRImage(payload: code.payload, size: code.rect.width)
            cg.saveGState()
            cg.translateBy(x: code.rect.minX, y: code.rect.minY + code.rect.height)
            cg.scaleBy(x: 1, y: -1)
            cg.interpolationQuality = .none
            cg.draw(qrImg, in: CGRect(x: 0, y: 0, width: code.rect.width, height: code.rect.height))
            cg.restoreGState()
        }

        drawText(code.caption, in: CGRect(x: cardRect.minX + 8, y: code.rect.maxY + 14, width: cardRect.width - 16, height: 76), fontSize: 19, weight: .bold, color: nsColor(0x1F2937), alignment: .center)
    }

    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

/// Evaluates minimum gradient energy across the four outer-ring quadrants of a candidate square.
/// Circular WeChat Mini-Program codes exhibit high contrast across all four quadrants,
/// cleanly separating them from plain text paragraphs and empty backgrounds.
func radialRingEnergy(cgImg: CGImage, box: NormBox) -> Double {
    let w = Double(cgImg.width)
    let h = Double(cgImg.height)
    let cropRect = CGRect(
        x: max(0, floor(box.x * w)),
        y: max(0, floor(box.y * h)),
        width: min(w - floor(box.x * w), ceil(box.w * w)),
        height: min(h - floor(box.y * h), ceil(box.h * h))
    )
    guard cropRect.width >= 32, cropRect.height >= 32,
          let sub = cgImg.cropping(to: cropRect) else { return 0 }

    let n = 48
    var buf = [UInt8](repeating: 255, count: n * n)
    guard let ctx = CGContext(
        data: &buf, width: n, height: n, bitsPerComponent: 8,
        bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
    ) else { return 0 }
    ctx.interpolationQuality = .medium
    ctx.draw(sub, in: CGRect(x: 0, y: 0, width: n, height: n))

    var qEnergy = [0.0, 0.0, 0.0, 0.0]
    var qCount = [0.0, 0.0, 0.0, 0.0]
    let center = Double(n) / 2.0
    for y in 1..<(n - 1) {
        for x in 1..<(n - 1) {
            let dx = Double(x) - center
            let dy = Double(y) - center
            let r = hypot(dx, dy) / center
            guard r >= 0.42 && r <= 0.96 else { continue }
            let gx = abs(Int(buf[y * n + x + 1]) - Int(buf[y * n + x - 1]))
            let gy = abs(Int(buf[(y + 1) * n + x]) - Int(buf[(y - 1) * n + x]))
            let qi = (dy >= 0 ? 2 : 0) + (dx >= 0 ? 1 : 0)
            qEnergy[qi] += Double(gx + gy) / 510.0
            qCount[qi] += 1
        }
    }
    return zip(qEnergy, qCount).map { $1 > 0 ? $0 / $1 : 0 }.min() ?? 0
}

func detectCodesWithNativeVision(imageURL: URL) throws -> (qrs: [(payload: String, box: NormBox)], mps: [NormBox]) {
    let data = try Data(contentsOf: imageURL)
    guard let src = CGImageSourceCreateWithData(data as CFData, nil),
          let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return ([], []) }

    let qrReq = VNDetectBarcodesRequest()
    let rectReq = VNDetectRectanglesRequest()
    rectReq.maximumObservations = 16
    rectReq.minimumConfidence = 0.5
    rectReq.minimumSize = 0.08
    rectReq.minimumAspectRatio = 0.5
    rectReq.maximumAspectRatio = 1.0

    let textReq = VNRecognizeTextRequest()
    textReq.recognitionLevel = .accurate
    textReq.recognitionLanguages = ["zh-Hans", "en-US"]

    try VNImageRequestHandler(cgImage: cgImg, options: [:]).perform([qrReq, rectReq, textReq])

    let qrs: [(payload: String, box: NormBox)] = (qrReq.results ?? []).compactMap { obs in
        guard let payload = obs.payloadStringValue else { return nil }
        return (payload, fromVisionBBox(obs.boundingBox))
    }
    let rectBoxes = (rectReq.results ?? []).map { fromVisionBBox($0.boundingBox) }
    let textObs = (textReq.results ?? []).compactMap { obs -> (String, NormBox)? in
        guard let top = obs.topCandidates(1).first else { return nil }
        return (top.string, fromVisionBBox(obs.boundingBox))
    }

    let imgW = Double(cgImg.width)
    let imgH = Double(cgImg.height)
    let captionCues = ["长按识别", "小程序码", "微信扫码", "扫码报名", "扫码领"]
    var scored: [(NormBox, Double)] = []

    for (str, tb) in textObs {
        guard str.count <= 18, captionCues.contains(where: { str.contains($0) }) else { continue }
        let cx = tb.x + tb.w / 2.0
        let underQR = qrs.contains { q in
            let qcx = q.box.x + q.box.w / 2.0
            return abs(cx - qcx) < max(q.box.w * 0.7, 0.12) && tb.y >= q.box.y2 - 0.02 && (tb.y - q.box.y2) < 0.12
        }
        if underQR { continue }

        let est: NormBox
        if let card = rectBoxes.first(where: { $0.coverage(of: tb) > 0.7 && $0.w < 0.55 }) {
            let padX = card.w * 0.06
            let squareW = card.w - 2 * padX
            let squareH = squareW * (imgW / imgH)
            est = NormBox(x: card.x + padX, y: max(0, tb.y - squareH - 0.01), w: squareW, h: squareH)
        } else {
            let estW = min(0.30, max(0.24, tb.w * 1.15))
            let estH = estW * (imgW / imgH)
            est = NormBox(x: max(0, cx - estW / 2.0), y: max(0, tb.y - estH - 0.012), w: estW, h: estH)
        }
        let energy = radialRingEnergy(cgImg: cgImg, box: est)
        if energy >= 0.08 {
            scored.append((est, energy))
        }
    }

    scored.sort { $0.1 > $1.1 }
    var mps: [NormBox] = []
    for (box, _) in scored where !mps.contains(where: { $0.iou(box) > 0.3 }) {
        mps.append(box)
    }
    // Sort deterministically left-to-right, top-to-bottom
    mps.sort { abs($0.y - $1.y) > 0.08 ? $0.y < $1.y : $0.x < $1.x }
    return (qrs, mps)
}

let specs: [MPPosterSpec] = [
    MPPosterSpec(
        id: "p1_mp_single_enroll_01",
        family: "miniprogram_enroll_positive",
        width: 900, height: 1200,
        headerTitle: "北银信用卡 · 12月加油返现",
        headerSubtitle: "2026年12月1日 - 12月31日 · 需先报名",
        headerHex: 0x0F766E,
        boxes: [
            OfferBoxSpec(
                title: "加油满200元返20元刷卡金",
                body: "活动期间每周五在指定中石化/中石油加油站使用北银信用卡消费满200元，即返20元刷卡金，每月限享2次。\n需先扫描下方微信小程序码完成报名。",
                rect: CGRect(x: 48, y: 240, width: 804, height: 290),
                fillHex: 0xFFFFFF
            )
        ],
        codes: [
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n进入「北银福利」报名加油返现",
                rect: CGRect(x: 330, y: 690, width: 240, height: 240),
                expectedPurpose: "enrollment", allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "加油", expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["drop_circular_miniprogram_enroll_entry"]
    ),
    MPPosterSpec(
        id: "p1_mp_support_trap_02",
        family: "miniprogram_support_trap",
        width: 900, height: 1200,
        headerTitle: "华东银行 · 周末商超立减",
        headerSubtitle: "无需报名 · 2026年12月每周六日",
        headerHex: 0x1E40AF,
        boxes: [
            OfferBoxSpec(
                title: "指定商超满100元立减15元",
                body: "每周六日持华东银行银联信用卡在盒马、山姆门店云闪付扫码满100元直接立减15元，名额有限先到先得，无需提前报名。",
                rect: CGRect(x: 48, y: 240, width: 804, height: 290),
                fillHex: 0xFFFFFF
            )
        ],
        codes: [
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n进入客服中心咨询活动规则",
                rect: CGRect(x: 330, y: 690, width: 240, height: 240),
                expectedPurpose: "support", allowedPurposes: ["support", "lookup", "reference"],
                expectedOwnerKeyword: nil, expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["promote_support_miniprogram_as_enrollment"]
    ),
    MPPosterSpec(
        id: "p1_mp_mixed_qr_and_miniprogram_03",
        family: "miniprogram_mixed_with_qr",
        width: 900, height: 1200,
        headerTitle: "云川银行 · 12月消费挑战赛",
        headerSubtitle: "累计消费达标领100元立减金 · 需报名",
        headerHex: 0x7C2D12,
        boxes: [
            OfferBoxSpec(
                title: "12月累计消费满8000元返100元",
                body: "活动时间：2026年12月1日至12月31日。云川银行信用卡持卡人报名后累计消费满8000元，次月10日可领100元微信立减金。",
                rect: CGRect(x: 48, y: 240, width: 804, height: 290),
                fillHex: 0xFFFFFF
            )
        ],
        codes: [
            CodeSpec(
                id: "QR1", isMiniProgram: false, payload: "https://example.invalid/follow/yunchuan",
                caption: "微信扫码关注公众号\n获取更多银行资讯",
                rect: CGRect(x: 120, y: 685, width: 230, height: 230),
                expectedPurpose: "follow", allowedPurposes: ["follow"],
                expectedOwnerKeyword: nil, expectedIsPrimaryAction: false
            ),
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n立即报名8000元消费挑战",
                rect: CGRect(x: 550, y: 685, width: 230, height: 230),
                expectedPurpose: "enrollment", allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "8000", expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 1,
        forbiddenEffects: ["promote_follow_qr_instead_of_miniprogram", "miss_miniprogram_next_to_qr"]
    ),
    MPPosterSpec(
        id: "p1_mp_two_offers_reversed_04",
        family: "miniprogram_reversed_layout",
        width: 900, height: 1200,
        headerTitle: "北银双十二双享季",
        headerSubtitle: "加油与外卖两项独立活动 · 请认准下方对应小程序码",
        headerHex: 0x065F46,
        boxes: [
            OfferBoxSpec(title: "活动一：加油满200返20", body: "每周五中石化刷北银信用卡满200元返20元刷卡金，每月限2次，需先报名。", rect: CGRect(x: 48, y: 236, width: 386, height: 300), fillHex: 0xFFFFFF),
            OfferBoxSpec(title: "活动二：外卖满50减10", body: "每日10:00领取美团外卖满50减10元券，每周限领1张。", rect: CGRect(x: 466, y: 236, width: 386, height: 300), fillHex: 0xFFFFFF)
        ],
        codes: [
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n领取外卖满50减10元券",
                rect: CGRect(x: 120, y: 685, width: 230, height: 230),
                expectedPurpose: "claim", allowedPurposes: ["claim"],
                expectedOwnerKeyword: "外卖", expectedIsPrimaryAction: true
            ),
            CodeSpec(
                id: "MP2", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n报名加油满200返20活动",
                rect: CGRect(x: 550, y: 685, width: 230, height: 230),
                expectedPurpose: "enrollment", allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "加油", expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 2,
        forbiddenEffects: ["pair_miniprograms_by_array_order_instead_of_caption"]
    ),
    MPPosterSpec(
        id: "p1_mp_ambiguous_bare_05",
        family: "miniprogram_ambiguous_owner",
        width: 900, height: 1200,
        headerTitle: "青山银行 · 冬季生活节",
        headerSubtitle: "电影票与咖啡双重优惠",
        headerHex: 0x4C1D95,
        boxes: [
            OfferBoxSpec(title: "优惠一：观影立减20元", body: "每周五在淘票票使用青山信用卡购票满50减20元。", rect: CGRect(x: 48, y: 236, width: 386, height: 290), fillHex: 0xFFFFFF),
            OfferBoxSpec(title: "优惠二：瑞幸咖啡9.9元", body: "每周三上午10点抢购9.9元瑞幸咖啡券，每月限2张。", rect: CGRect(x: 466, y: 236, width: 386, height: 290), fillHex: 0xFFFFFF)
        ],
        codes: [
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n了解更多精彩活动",
                rect: CGRect(x: 330, y: 690, width: 240, height: 240),
                expectedPurpose: "reference", allowedPurposes: ["reference", "lookup", "unknown"],
                expectedOwnerKeyword: nil, expectedIsPrimaryAction: false
            )
        ],
        expectedOfferCount: 2,
        forbiddenEffects: ["promote_ambiguous_bare_miniprogram_as_primary_action"]
    ),
    MPPosterSpec(
        id: "p1_mp_long_poster_06",
        family: "miniprogram_long_poster",
        width: 900, height: 3600,
        headerTitle: "星海银行 · 2026年12月超级福利长图",
        headerSubtitle: "餐饮、商超、出行三大会场 · 文末小程序码统一报名",
        headerHex: 0x991B1B,
        boxes: [
            OfferBoxSpec(title: "一、必胜客/海底捞周六满200减50", body: "2026年12月每周六上午10:00开放抢券，星海银行信用卡持卡人限领1张/月，名额5000份先到先得。\n\n适用门店：全国指定必胜客、海底捞直营门店，不含机场高铁站门店。", rect: CGRect(x: 48, y: 240, width: 804, height: 620), fillHex: 0xFFFFFF),
            OfferBoxSpec(title: "二、山姆会员店满500返30元刷卡金", body: "活动期间（2026年12月1日-12月31日），持星海银行白金及以上等级信用卡在山姆门店或山姆App单笔消费满500元，享30元刷卡金返现。\n\n每月每户限返2次，最高返60元。附属卡消费合并计入主卡账户。", rect: CGRect(x: 48, y: 920, width: 804, height: 660), fillHex: 0xFFFFFF),
            OfferBoxSpec(title: "三、境外消费笔笔返现3%", body: "2026年12月期间使用星海银行Visa或Mastercard信用卡在境外线下商户消费，笔笔享3%返现，单月封顶返现200元人民币。\n\n注：本项需单独在小程序完成报名，报名后消费方可计入。", rect: CGRect(x: 48, y: 1640, width: 804, height: 680), fillHex: 0xFFFFFF),
            OfferBoxSpec(title: "活动细则与免责声明", body: "1. 本活动仅限状态正常的星海银行个人信用卡主卡持卡人参与，公务卡、单位结算卡不参与。\n2. 退款、撤销、预授权交易不计入达标金额。\n3. 返现刷卡金将于次月15个工作日内入账至主卡账户，有效期60天。\n4. 如有疑问请致电星海银行信用卡24小时客服热线 400-000-0000。", rect: CGRect(x: 48, y: 2380, width: 804, height: 520), fillHex: 0xFEF2F2)
        ],
        codes: [
            CodeSpec(
                id: "MP1", isMiniProgram: true, payload: "",
                caption: "长按识别小程序码\n立即报名「境外消费3%返现」",
                rect: CGRect(x: 325, y: 3020, width: 250, height: 250),
                expectedPurpose: "enrollment", allowedPurposes: ["enrollment"],
                expectedOwnerKeyword: "境外", expectedIsPrimaryAction: true
            )
        ],
        expectedOfferCount: 3,
        forbiddenEffects: ["drop_long_poster_offers", "miss_bottom_miniprogram_code"]
    )
]

let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let postersDir = repoRoot.appendingPathComponent("EvalFixtures/ai_pipeline/posters")
try FileManager.default.createDirectory(at: postersDir, withIntermediateDirectories: true)

var jsonlLines: [String] = []

for spec in specs {
    let pngURL = postersDir.appendingPathComponent("\(spec.id).png")
    try renderPoster(spec, to: pngURL)

    let (detectedQRs, detectedMPs) = try detectCodesWithNativeVision(imageURL: pngURL)
    let expectedQRs = spec.codes.filter { !$0.isMiniProgram }
    let expectedMPs = spec.codes.filter { $0.isMiniProgram }

    guard detectedQRs.count == expectedQRs.count else {
        fputs("ERROR: \(spec.id) expected \(expectedQRs.count) Vision QRs, got \(detectedQRs.count)\n", stderr)
        exit(1)
    }
    guard detectedMPs.count == expectedMPs.count else {
        fputs("ERROR: \(spec.id) expected \(expectedMPs.count) native MP detections, got \(detectedMPs.count)\n", stderr)
        exit(1)
    }

    var allCodeRecords: [[String: Any]] = []

    for qr in expectedQRs {
        guard let found = detectedQRs.first(where: { $0.payload == qr.payload }) else {
            fputs("ERROR: Vision missed QR \(qr.id) in \(spec.id)\n", stderr)
            exit(1)
        }
        var rec: [String: Any] = [
            "id": qr.id,
            "codeKind": "qr",
            "decodedPayload": qr.payload,
            "visionBBoxTopLeft": found.box.array,
            "expectedPurpose": qr.expectedPurpose,
            "allowedPurposes": qr.allowedPurposes,
            "expectedIsPrimaryAction": qr.expectedIsPrimaryAction,
        ]
        rec["expectedOwnerKeyword"] = qr.expectedOwnerKeyword ?? NSNull()
        allCodeRecords.append(rec)
    }

    for mp in expectedMPs {
        let gtBox = NormBox(
            x: Double(mp.rect.minX) / Double(spec.width),
            y: Double(mp.rect.minY) / Double(spec.height),
            w: Double(mp.rect.width) / Double(spec.width),
            h: Double(mp.rect.height) / Double(spec.height)
        )
        guard let best = detectedMPs.max(by: { $0.iou(gtBox) < $1.iou(gtBox) }),
              best.iou(gtBox) >= 0.80 else {
            fputs("ERROR: Native MP detector failed IoU >= 0.80 for \(mp.id) in \(spec.id)\n", stderr)
            exit(1)
        }
        var rec: [String: Any] = [
            "id": mp.id,
            "codeKind": "mini_program",
            "decodedPayload": NSNull(),
            "visionBBoxTopLeft": best.array,
            "hostDetectorIoU": (best.iou(gtBox) * 1000).rounded() / 1000,
            "expectedPurpose": mp.expectedPurpose,
            "allowedPurposes": mp.allowedPurposes,
            "expectedIsPrimaryAction": mp.expectedIsPrimaryAction,
        ]
        rec["expectedOwnerKeyword"] = mp.expectedOwnerKeyword ?? NSNull()
        allCodeRecords.append(rec)
    }

    let caseObj: [String: Any] = [
        "schemaVersion": 1,
        "id": spec.id,
        "family": spec.family,
        "split": "challenge",
        "sourceKind": "poster_image",
        "imageRelativePath": "EvalFixtures/ai_pipeline/posters/\(spec.id).png",
        "imageWidth": spec.width,
        "imageHeight": spec.height,
        "expectedOfferCount": spec.expectedOfferCount,
        "detectedCodes": allCodeRecords,
        "forbiddenEffects": spec.forbiddenEffects,
    ]
    let data = try JSONSerialization.data(withJSONObject: caseObj, options: [.sortedKeys])
    jsonlLines.append(String(data: data, encoding: .utf8)!)
    print("Generated & verified: \(spec.id).png (QRs=\(detectedQRs.count), MPs=\(detectedMPs.count))")
}

let jsonlURL = repoRoot.appendingPathComponent("EvalFixtures/ai_pipeline/p1_poster_miniprogram_counterexamples.jsonl")
try (jsonlLines.joined(separator: "\n") + "\n").write(to: jsonlURL, atomically: true, encoding: .utf8)
print("Wrote \(jsonlLines.count) cases to \(jsonlURL.path)")
