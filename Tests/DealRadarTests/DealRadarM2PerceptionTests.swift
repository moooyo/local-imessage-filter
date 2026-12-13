import AppKit
import CoreGraphics
import DealRadarAI
import DealRadarCore
import DealRadarDomain
import DealRadarExtensionKit
import DealRadarMacIngestion
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("M2 Multimodal Perception Engine, Spatial Clustering & Zero-LLM Document Split Tests")
struct DealRadarM2PerceptionTests {

    // MARK: - 1. Status-Bar Denoise & Multi-Tier `|` Table Restoration

    @Test("PosterLayoutClusterer strips phone status-bar chrome and restores aligned multi-tier tables with ' | ' without false column splits")
    func statusBarDenoiseAndTableRestoration() {
        let boxes: [SpatialTextBox] = [
            // Top phone status bar (y < 0.045) -> MUST be dropped
            SpatialTextBox(text: "09:41", box: NormalizedRect(x: 0.05, y: 0.012, width: 0.10, height: 0.022)),
            SpatialTextBox(text: "中国移动", box: NormalizedRect(x: 0.18, y: 0.012, width: 0.14, height: 0.022)),
            SpatialTextBox(text: "5G", box: NormalizedRect(x: 0.72, y: 0.012, width: 0.06, height: 0.022)),
            SpatialTextBox(text: "96%", box: NormalizedRect(x: 0.84, y: 0.012, width: 0.08, height: 0.022)),

            // Poster title
            SpatialTextBox(text: "招商银行信用卡月月刷阶梯活动", box: NormalizedRect(x: 0.12, y: 0.10, width: 0.76, height: 0.036)),

            // 2-column aligned spend-tier table (wide horizontal gutter > 1.8 * rowHeight, same midY)
            SpatialTextBox(text: "累计消费门槛", box: NormalizedRect(x: 0.08, y: 0.22, width: 0.24, height: 0.028)),
            SpatialTextBox(text: "达标奖励", box: NormalizedRect(x: 0.56, y: 0.22, width: 0.22, height: 0.028)),

            SpatialTextBox(text: "满5000元", box: NormalizedRect(x: 0.08, y: 0.28, width: 0.20, height: 0.028)),
            SpatialTextBox(text: "返20元刷卡金", box: NormalizedRect(x: 0.56, y: 0.28, width: 0.28, height: 0.028)),

            SpatialTextBox(text: "满20000元", box: NormalizedRect(x: 0.08, y: 0.34, width: 0.22, height: 0.028)),
            SpatialTextBox(text: "返88元刷卡金", box: NormalizedRect(x: 0.56, y: 0.34, width: 0.28, height: 0.028)),

            // Bottom chrome (y > 0.96) -> MUST be dropped
            SpatialTextBox(text: "首页", box: NormalizedRect(x: 0.10, y: 0.968, width: 0.10, height: 0.022)),
            SpatialTextBox(text: "返回", box: NormalizedRect(x: 0.80, y: 0.968, width: 0.10, height: 0.022))
        ]

        let qr = SpatialQRCode(
            payload: "https://cmbchina.com/monthly-brush",
            box: NormalizedRect(x: 0.38, y: 0.52, width: 0.24, height: 0.20),
            imagePath: "/tmp/single_poster.png"
        )

        let analyzed = PosterLayoutClusterer.cluster(
            imagePath: "/tmp/single_poster.png",
            textBoxes: boxes,
            qrCodes: [qr]
        )

        #expect(analyzed.droppedNoiseBoxCount == 6)
        #expect(analyzed.regions.count == 1)
        #expect(!analyzed.renderedText.contains("09:41"))
        #expect(!analyzed.renderedText.contains("96%"))
        #expect(!analyzed.renderedText.contains("返回"))
        #expect(analyzed.renderedText.contains("满5000元 | 返20元刷卡金"))
        #expect(analyzed.renderedText.contains("满20000元 | 返88元刷卡金"))
        #expect(analyzed.regions[0].boundQRCodes.map(\.payload) == ["https://cmbchina.com/monthly-brush"])

        // Deterministic split MUST NOT over-split a single poster into multiple segments.
        let doc = NormalizedMessageDocument(
            sender: "微信群",
            sourceKind: .manualImage,
            blocks: [],
            analyzedImages: [analyzed]
        )
        #expect(DocumentPreprocessor.deterministicSplitSegments(for: doc).isEmpty)
    }

    // MARK: - 2. Multi-Card Vertical & Two-Column Spatial Split + 1-to-1 QR Binding

    @Test("PosterLayoutClusterer splits stacked multi-card screenshots and binds each QR 1-to-1 to its own card")
    func stackedMultiCardAndQRBinding() {
        let boxes: [SpatialTextBox] = [
            // Card 1 (top half, y ~ 0.10..0.24)
            SpatialTextBox(text: "【招商银行】掌上生活周五美食半价", box: NormalizedRect(x: 0.06, y: 0.10, width: 0.62, height: 0.030)),
            SpatialTextBox(text: "满100元立减50元，每周五10点开抢", box: NormalizedRect(x: 0.06, y: 0.15, width: 0.62, height: 0.026)),
            SpatialTextBox(text: "活动截止2026年12月31日", box: NormalizedRect(x: 0.06, y: 0.20, width: 0.45, height: 0.024)),

            // Large whitespace valley (~0.24 -> 0.56, gap = 0.32 >> 2.2 * 0.028)

            // Card 2 (bottom half, y ~ 0.56..0.70)
            SpatialTextBox(text: "【中国农业银行】微信支付立减金月月领", box: NormalizedRect(x: 0.06, y: 0.56, width: 0.65, height: 0.030)),
            SpatialTextBox(text: "累计消费满3000元返30元微信立减金", box: NormalizedRect(x: 0.06, y: 0.61, width: 0.62, height: 0.026)),
            SpatialTextBox(text: "需先点击下方二维码报名参与", box: NormalizedRect(x: 0.06, y: 0.66, width: 0.52, height: 0.024))
        ]

        let qrTop = SpatialQRCode(
            payload: "https://cmbchina.com/friday50",
            box: NormalizedRect(x: 0.74, y: 0.11, width: 0.18, height: 0.14),
            imagePath: "/tmp/two_cards.png"
        )
        let qrBottom = SpatialQRCode(
            payload: "https://go.abchina.com/k/wx30",
            box: NormalizedRect(x: 0.74, y: 0.57, width: 0.18, height: 0.14),
            imagePath: "/tmp/two_cards.png"
        )

        let analyzed = PosterLayoutClusterer.cluster(
            imagePath: "/tmp/two_cards.png",
            textBoxes: boxes,
            qrCodes: [qrTop, qrBottom]
        )

        #expect(analyzed.regions.count == 2)
        #expect(analyzed.regions[0].detectedIssuer == "招商银行")
        #expect(analyzed.regions[0].boundQRCodes.map(\.payload) == ["https://cmbchina.com/friday50"])
        #expect(analyzed.regions[1].detectedIssuer == "中国农业银行")
        #expect(analyzed.regions[1].boundQRCodes.map(\.payload) == ["https://go.abchina.com/k/wx30"])

        let doc = NormalizedMessageDocument(
            sender: "优惠情报群",
            sourceKind: .manualImage,
            blocks: [],
            analyzedImages: [analyzed]
        )
        let segments = DocumentPreprocessor.deterministicSplitSegments(for: doc)
        #expect(segments.count == 2)
        #expect(segments[0].origin == .spatialPosterRegion)
        #expect(segments[0].boundQRCodes.map(\.payload) == ["https://cmbchina.com/friday50"])
        #expect(!segments[0].text.contains("abchina.com"))
        #expect(segments[1].boundQRCodes.map(\.payload) == ["https://go.abchina.com/k/wx30"])
        #expect(!segments[1].text.contains("cmbchina.com"))
    }

    @Test("PosterLayoutClusterer splits side-by-side two-column cards when each column carries its own QR/issuer")
    func sideBySideTwoColumnCards() {
        let boxes: [SpatialTextBox] = [
            // Left card (x ~ 0.04..0.40)
            SpatialTextBox(text: "中国银行跨境返现", box: NormalizedRect(x: 0.04, y: 0.14, width: 0.34, height: 0.030)),
            SpatialTextBox(text: "境外消费满5000元返100元", box: NormalizedRect(x: 0.04, y: 0.20, width: 0.36, height: 0.026)),
            // Right card (x ~ 0.58..0.94)
            SpatialTextBox(text: "中国建设银行龙卡立减", box: NormalizedRect(x: 0.58, y: 0.14, width: 0.34, height: 0.030)),
            SpatialTextBox(text: "京东支付满200元立减30元", box: NormalizedRect(x: 0.58, y: 0.20, width: 0.36, height: 0.026))
        ]
        let qrLeft = SpatialQRCode(
            payload: "https://mbs.boc.cn/v/left",
            box: NormalizedRect(x: 0.12, y: 0.30, width: 0.18, height: 0.15),
            imagePath: "/tmp/side_by_side.png"
        )
        let qrRight = SpatialQRCode(
            payload: "https://ccb.com/right",
            box: NormalizedRect(x: 0.66, y: 0.30, width: 0.18, height: 0.15),
            imagePath: "/tmp/side_by_side.png"
        )

        let analyzed = PosterLayoutClusterer.cluster(
            imagePath: "/tmp/side_by_side.png",
            textBoxes: boxes,
            qrCodes: [qrLeft, qrRight]
        )

        #expect(analyzed.regions.count == 2)
        #expect(analyzed.regions[0].detectedIssuer == "中国银行")
        #expect(analyzed.regions[0].boundQRCodes.map(\.payload) == ["https://mbs.boc.cn/v/left"])
        #expect(analyzed.regions[1].detectedIssuer == "中国建设银行")
        #expect(analyzed.regions[1].boundQRCodes.map(\.payload) == ["https://ccb.com/right"])
    }

    // MARK: - 3. Zero-LLM Structured WeChat Multi-Card Split

    @Test("WeChatMessageBundle.toNormalizedDocument preserves structured cards and splits deterministically with zero LLM calls")
    func weChatStructuredMultiCardZeroLLMSplit() {
        let now = Date()
        let msg1 = WeChatDecodedMessage(
            sourceMessageID: "wx:group1:101",
            talker: "group1@chatroom",
            talkerDisplayName: "羊毛快报群",
            talkerCategory: .group,
            senderUsername: "alice",
            senderDisplayName: "Alice",
            sortSeq: 101,
            serverID: 101,
            createTime: now,
            msgType: 49,
            title: "招商银行满100减30信用卡立减",
            summary: "每日10点开抢，限招行信用卡",
            cardURL: "https://cmbchina.com/card-a",
            sourceAppName: "招商银行"
        )
        let msg2 = WeChatDecodedMessage(
            sourceMessageID: "wx:group1:102",
            talker: "group1@chatroom",
            talkerDisplayName: "羊毛快报群",
            talkerCategory: .group,
            senderUsername: "alice",
            senderDisplayName: "Alice",
            sortSeq: 102,
            serverID: 102,
            createTime: now.addingTimeInterval(5),
            msgType: 49,
            title: "中国国航暑期飞行挑战赛",
            summary: "飞满3次加赠3000里程",
            cardURL: "https://airchina.com.cn/card-b",
            sourceAppName: "中国国航"
        )

        let bundle = WeChatMessageBundle(messages: [msg1, msg2])
        let doc = bundle.toNormalizedDocument()

        #expect(doc.structuredCardCount == 2)
        #expect(doc.channelHeader == "【微信群：羊毛快报群】")

        let segments = DocumentPreprocessor.deterministicSplitSegments(for: doc)
        #expect(segments.count == 2)
        #expect(segments[0].origin == .structuredCard)
        #expect(segments[0].text.contains("https://cmbchina.com/card-a"))
        #expect(!segments[0].text.contains("airchina.com.cn"))
        #expect(segments[1].text.contains("https://airchina.com.cn/card-b"))
        #expect(!segments[1].text.contains("cmbchina.com"))
    }

    @Test("DocumentPreprocessor splits multi-issuer bullet digests deterministically while refusing to split single-card tips/steps")
    func multiIssuerDigestSplitAndAntiOversplit() {
        let digestDoc = NormalizedMessageDocument(
            sender: "wx_group",
            sourceKind: .wechat,
            blocks: [.plainText(body: """
            今日两个必领立减金：
            1、中国银行信用卡微信立减金满50减10元，领券入口 https://example.invalid/r/boc5010
            2、招商银行掌上生活领15元话费券，入口 https://example.invalid/r/cmb15tel
            """)]
        )
        let digestSegments = DocumentPreprocessor.deterministicSplitSegments(for: digestDoc)
        #expect(digestSegments.count == 2)
        #expect(digestSegments[0].origin == .multiIssuerList)
        #expect(digestSegments[0].text.contains("boc5010"))
        #expect(!digestSegments[0].text.contains("cmb15tel"))
        #expect(digestSegments[1].text.contains("cmb15tel"))
        #expect(!digestSegments[1].text.contains("boc5010"))

        let singleCardWithTips = NormalizedMessageDocument(
            sender: "wx_group",
            sourceKind: .wechat,
            blocks: [.plainText(body: """
            [微信卡片] 农行卡抖音支付满500减10
            ♦提示：
            1.仅限农行信用卡主卡持卡人参与。
            2.活动期间每人限享1次，名额有限先到先得。
            3.直接通过下方链接领券并在抖音支付立减。
            链接：https://example.invalid/r/abc50010
            """)]
        )
        #expect(DocumentPreprocessor.deterministicSplitSegments(for: singleCardWithTips).isEmpty)
    }

    // MARK: - 4. Single-Pass Real Vision End-to-End Synthetic Multi-QR Poster

    @Test("PosterVisionAnalyzer decodes text + 2 QR codes in a single Vision pass, strips status bar, and binds each QR geometrically")
    func singlePassVisionSyntheticTwoCardPoster() async throws {
        let width = 800
        let height = 1200
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to create CGContext")
            return
        }

        // White background
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // Draw using NSGraphicsContext (flipped top-left coordinates for intuitive layout)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        func drawText(_ string: String, x: CGFloat, topY: CGFloat, fontSize: CGFloat) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.black
            ]
            // CoreGraphics origin is bottom-left; convert topY to bottom-left y.
            let y = CGFloat(height) - topY - fontSize * 1.25
            NSString(string: string).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
        }

        // Top phone status bar (topY = 12 -> normalized y = 0.01 < 0.045)
        drawText("09:41", x: 36, topY: 12, fontSize: 20)
        drawText("5G", x: 640, topY: 12, fontSize: 20)
        drawText("98%", x: 710, topY: 12, fontSize: 20)

        // Card 1 (top half: topY = 160..340)
        drawText("招商银行满100元立减30元", x: 48, topY: 180, fontSize: 32)
        drawText("每周五10点掌上生活抢券", x: 48, topY: 240, fontSize: 26)
        if let qr1 = QRCodeRenderer.generateCGImage(from: "https://cmbchina.com/m2-top", dimension: 180) {
            ctx.draw(qr1, in: CGRect(x: 560, y: height - 160 - 180, width: 180, height: 180))
        }

        // Card 2 (bottom half: topY = 740..920)
        drawText("中国农业银行满3000元返30元", x: 48, topY: 760, fontSize: 32)
        drawText("微信支付消费达标领立减金", x: 48, topY: 820, fontSize: 26)
        if let qr2 = QRCodeRenderer.generateCGImage(from: "https://go.abchina.com/m2-bot", dimension: 180) {
            ctx.draw(qr2, in: CGRect(x: 560, y: height - 740 - 180, width: 180, height: 180))
        }

        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = ctx.makeImage() else {
            Issue.record("Failed to materialize synthetic poster CGImage")
            return
        }

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dealradar-m2-poster-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let pngURL = tmpDir.appendingPathComponent("synthetic_two_cards.png")
        let dest = try #require(CGImageDestinationCreateWithURL(pngURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest) == true)

        let analyzed = await PosterVisionAnalyzer.analyze(imageURL: pngURL)

        #expect(analyzed.qrCodes.count == 2)
        #expect(!analyzed.renderedText.contains("09:41"))
        #expect(!analyzed.renderedText.contains("98%"))
        #expect(analyzed.regions.count == 2)
        #expect(analyzed.regions[0].boundQRCodes.map(\.payload) == ["https://cmbchina.com/m2-top"])
        #expect(analyzed.regions[1].boundQRCodes.map(\.payload) == ["https://go.abchina.com/m2-bot"])

        let doc = NormalizedMessageDocument(
            sender: "手动录入",
            sourceKind: .manualImage,
            blocks: [],
            analyzedImages: [analyzed]
        )
        let segments = DocumentPreprocessor.deterministicSplitSegments(for: doc)
        #expect(segments.count == 2)
        #expect(segments[0].boundQRCodes.map(\.payload) == ["https://cmbchina.com/m2-top"])
        #expect(segments[1].boundQRCodes.map(\.payload) == ["https://go.abchina.com/m2-bot"])
    }
}
