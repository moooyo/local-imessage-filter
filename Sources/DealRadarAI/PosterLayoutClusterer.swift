import Foundation

/// Pure-Swift (<5ms) deterministic spatial clustering engine for promotional posters, bank app screenshots,
/// and multi-card WeChat chat screenshots.
///
/// Performs 4 ordered geometry passes on Vision top-left normalized bounding boxes:
/// 1. **Status-bar & system-chrome denoise** (top `y < 0.045` clock/signal/battery, bottom `y > 0.96` nav/home bar).
/// 2. **Spatial card/column segmentation** (horizontal column valley split when independent cards sit side-by-side,
///    and vertical whitespace valley split across `gap > 2.2 * medianLineHeight`).
/// 3. **Row clustering & ` | ` table restoration** (same-row `|cy1 - cy2| <= 0.55 * min(h1, h2)`, left-to-right sort,
///    wide horizontal gaps `> 1.8 * avgRowHeight` joined with ` | ` to preserve multi-tier spend tables).
/// 4. **1-to-1 geometric QR binding** (attaches each `SpatialQRCode` exclusively to its containing or nearest region).
public enum PosterLayoutClusterer {
    private static let clockRegex = try! NSRegularExpression(pattern: #"^(?:[01]?\d|2[0-3]):[0-5]\d$"#)
    private static let batteryRegex = try! NSRegularExpression(pattern: #"^\d{1,3}%$"#)
    private static let statusCarrierTokens: Set<String> = [
        "5g", "4g", "3g", "lte", "wi-fi", "wifi", "vpn", "hd", "volte",
        "中国移动", "中国联通", "中国电信", "中国广电", "无服务", "仅限紧急呼叫"
    ]
    private static let bottomChromeTokens: Set<String> = [
        "首页", "返回", "取消", "完成", "关闭", "分享", "收藏", "发现", "我的", "通讯录", "微信", "更多"
    ]
    private static let tableNumericCueRegex = try! NSRegularExpression(
        pattern: #"(?:\d+\s*(?:元|万|千|笔|次|积分|里程|航段|折|%|天|月)|满\s*\d|返\s*\d|立减\s*\d|赠\s*\d|达标|档位|门槛|奖励)"#
    )
    private static let promoRegionCueRegex = try! NSRegularExpression(
        pattern: #"(?:满\s*\d|立减|满减|返现|刷卡金|立减金|消费券|优惠券|代金券|抵扣券|随机减|抽奖|积分|里程|航段|兑换码|优惠码|口令|达标|报名|专享|特惠|好礼|免费领|领券|点击领取|扫码参与)"#
    )

    public static func cluster(
        imagePath: String,
        textBoxes: [SpatialTextBox],
        qrCodes: [SpatialQRCode]
    ) -> AnalyzedPosterImage {
        // 1. Clean empty boxes and drop top status bar / bottom system chrome.
        var keptBoxes: [SpatialTextBox] = []
        var droppedNoiseCount = 0
        for item in textBoxes {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if isStatusBarOrChromeNoise(text: trimmed, box: item.box) {
                droppedNoiseCount += 1
                continue
            }
            keptBoxes.append(SpatialTextBox(text: trimmed, box: item.box, confidence: item.confidence))
        }

        // If no text boxes survived but QR codes exist, create a single QR-only region per QR.
        if keptBoxes.isEmpty {
            let qrOnlyRegions: [PosterLayoutRegion] = qrCodes.enumerated().map { idx, qr in
                let issuer = IssuerRegistry.findFirstKnownIssuer(in: qr.payload)?.canonicalName
                return PosterLayoutRegion(
                    index: idx + 1,
                    boundingBox: qr.box,
                    lines: [],
                    formattedText: "",
                    boundQRCodes: [qr],
                    detectedIssuer: issuer
                )
            }
            return AnalyzedPosterImage(
                imagePath: imagePath,
                rawTextBoxes: textBoxes,
                qrCodes: qrCodes,
                regions: qrOnlyRegions,
                renderedText: "",
                droppedNoiseBoxCount: droppedNoiseCount
            )
        }

        let medianHeight = computeMedianHeight(of: keptBoxes)

        // 2. Spatial segmentation: check side-by-side column split first, then vertical valley split.
        let columnGroups = splitIntoSideBySideColumnsIfAppropriate(
            boxes: keptBoxes,
            qrCodes: qrCodes,
            medianLineHeight: medianHeight
        )

        var rawRegionBoxGroups: [[SpatialTextBox]] = []
        for colBoxes in columnGroups {
            let verticalBands = splitVerticallyByWhitespaceValleys(
                boxes: colBoxes,
                medianLineHeight: medianHeight
            )
            rawRegionBoxGroups.append(contentsOf: verticalBands)
        }

        // Merge tiny orphan 1-line fragments without independent issuer/promo cues into nearest neighbor
        // so single-offer posters never over-fragment across decorative banners.
        let consolidatedGroups = consolidateOrphanFragments(
            groups: rawRegionBoxGroups,
            qrCodes: qrCodes
        )

        // 3. Reconstruct horizontal rows & ` | ` tables inside each region.
        var provisionalRegions: [(boundingBox: NormalizedRect, lines: [String], formattedText: String, issuer: String?)] = []
        for group in consolidatedGroups {
            guard let unionRect = unionBox(of: group) else { continue }
            let lines = reconstructLinesWithTables(from: group)
            let formatted = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formatted.isEmpty else { continue }
            let issuer = detectPrimaryIssuer(in: formatted)
            provisionalRegions.append((unionRect, lines, formatted, issuer))
        }

        // Sort regions top-to-bottom, then left-to-right for deterministic reading order.
        provisionalRegions.sort { lhs, rhs in
            if abs(lhs.boundingBox.minY - rhs.boundingBox.minY) > max(0.04, medianHeight * 1.5) {
                return lhs.boundingBox.minY < rhs.boundingBox.minY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        // 4. Geometric 1-to-1 QR binding.
        var boundQRsByRegion = Array<[SpatialQRCode]>(repeating: [], count: provisionalRegions.count)
        for qr in qrCodes {
            if let targetIdx = findBestRegionIndex(for: qr, regions: provisionalRegions.map(\.boundingBox)) {
                boundQRsByRegion[targetIdx].append(qr)
            }
        }

        let regions: [PosterLayoutRegion] = provisionalRegions.enumerated().map { idx, item in
            let bound = boundQRsByRegion[idx]
            let resolvedIssuer: String? = item.issuer ?? bound.compactMap {
                IssuerRegistry.findFirstKnownIssuer(in: $0.payload)?.canonicalName
            }.first
            return PosterLayoutRegion(
                index: idx + 1,
                boundingBox: item.boundingBox,
                lines: item.lines,
                formattedText: item.formattedText,
                boundQRCodes: bound,
                detectedIssuer: resolvedIssuer
            )
        }

        let renderedText = renderRegionsText(regions)
        return AnalyzedPosterImage(
            imagePath: imagePath,
            rawTextBoxes: textBoxes,
            qrCodes: qrCodes,
            regions: regions,
            renderedText: renderedText,
            droppedNoiseBoxCount: droppedNoiseCount
        )
    }

    // MARK: - Step 1: Status Bar & System Chrome Denoising

    static func isStatusBarOrChromeNoise(text: String, box: NormalizedRect) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lowered = trimmed.lowercased()

        // Top phone status bar (`y < 0.045`): clock, battery percentage, signal/carrier tags, tiny status glyphs.
        if box.minY < 0.045 && box.height < 0.045 {
            let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if clockRegex.firstMatch(in: trimmed, range: fullRange) != nil {
                return true
            }
            if batteryRegex.firstMatch(in: trimmed, range: fullRange) != nil {
                return true
            }
            if statusCarrierTokens.contains(lowered) {
                return true
            }
            // Combined status strings like "5G 86%" or "中国移动 5G"
            let parts = lowered.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if parts.count >= 2 && parts.allSatisfy({ token in
                statusCarrierTokens.contains(token)
                    || clockRegex.firstMatch(in: token, range: NSRange(token.startIndex..<token.endIndex, in: token)) != nil
                    || batteryRegex.firstMatch(in: token, range: NSRange(token.startIndex..<token.endIndex, in: token)) != nil
            }) {
                return true
            }
            // Isolated single non-CJK status icon character (e.g., "●", "▲", "🔋", "4")
            if trimmed.count <= 2 && !trimmed.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                return true
            }
        }

        // Bottom home indicator / tab chrome (`y > 0.96`): short navigation labels without digits or promo cues.
        if box.minY > 0.96 && box.height < 0.04 {
            if bottomChromeTokens.contains(trimmed) {
                return true
            }
            if trimmed.allSatisfy({ $0 == "-" || $0 == "_" || $0 == "—" || $0 == "·" || $0 == "•" }) {
                return true
            }
        }

        return false
    }

    // MARK: - Step 2: Side-by-Side Column & Vertical Valley Splitting

    private static func computeMedianHeight(of boxes: [SpatialTextBox]) -> Double {
        let heights = boxes.map(\.box.height).filter { $0 > 0.002 }.sorted()
        guard !heights.isEmpty else { return 0.025 }
        return heights[heights.count / 2]
    }

    /// Detects a genuine side-by-side 2-column card layout while strictly avoiding splitting multi-column
    /// spend/tier tables (whose rows share aligned `midY` coordinates with numeric/threshold values).
    private static func splitIntoSideBySideColumnsIfAppropriate(
        boxes: [SpatialTextBox],
        qrCodes: [SpatialQRCode],
        medianLineHeight: Double
    ) -> [[SpatialTextBox]] {
        guard boxes.count >= 4 else { return [boxes] }

        // Look for an empty vertical valley near the horizontal middle `[0.35, 0.65]`
        // that is at least `max(0.06, 2.0 * medianLineHeight)` wide with no text box crossing it.
        let minValleyWidth = max(0.06, medianLineHeight * 2.0)
        let sortedByX = boxes.sorted { $0.box.minX < $1.box.minX }

        var maxEndX = sortedByX[0].box.maxX
        var bestSplitX: Double?
        var bestValleyWidth: Double = 0

        for idx in 1..<sortedByX.count {
            let box = sortedByX[idx].box
            if box.minX > maxEndX {
                let gap = box.minX - maxEndX
                let center = (maxEndX + box.minX) * 0.5
                if gap >= minValleyWidth && center >= 0.32 && center <= 0.68 && gap > bestValleyWidth {
                    bestValleyWidth = gap
                    bestSplitX = center
                }
            }
            maxEndX = max(maxEndX, box.maxX)
        }

        guard let splitX = bestSplitX else { return [boxes] }
        let left = boxes.filter { $0.box.midX < splitX }
        let right = boxes.filter { $0.box.midX >= splitX }
        guard left.count >= 2 && right.count >= 2 else { return [boxes] }

        // Guard against splitting a 2-column tier table (`满5000元 | 返20元刷卡金`):
        // If most rows in `left` align horizontally (`|cy1 - cy2| <= 0.6 * medianLineHeight`) with a box in `right`
        // AND the layout does NOT have distinct primary issuers or separate QR codes on both sides, keep it unified
        // so Step 3 joins rows cleanly with ` | `.
        let leftQRs = qrCodes.filter { $0.box.midX < splitX }
        let rightQRs = qrCodes.filter { $0.box.midX >= splitX }
        let hasQRPerColumn = !leftQRs.isEmpty && !rightQRs.isEmpty

        let leftIssuer = detectPrimaryIssuer(in: left.map(\.text).joined(separator: "\n"))
        let rightIssuer = detectPrimaryIssuer(in: right.map(\.text).joined(separator: "\n"))
        let hasDistinctIssuers = (leftIssuer != nil && rightIssuer != nil && leftIssuer != rightIssuer)

        if !hasQRPerColumn && !hasDistinctIssuers {
            var alignedPairs = 0
            for lBox in left {
                if right.contains(where: { abs($0.box.midY - lBox.box.midY) <= max(0.015, medianLineHeight * 0.7) }) {
                    alignedPairs += 1
                }
            }
            let minSide = min(left.count, right.count)
            let alignedRatio = Double(alignedPairs) / Double(max(1, minSide))
            let combinedText = boxes.map(\.text).joined(separator: " ")
            let tableHits = tableNumericCueRegex.numberOfMatches(
                in: combinedText,
                range: NSRange(combinedText.startIndex..<combinedText.endIndex, in: combinedText)
            )
            if alignedRatio >= 0.5 && tableHits >= 2 {
                return [boxes]
            }
        }

        return [left, right]
    }

    private static func splitVerticallyByWhitespaceValleys(
        boxes: [SpatialTextBox],
        medianLineHeight: Double
    ) -> [[SpatialTextBox]] {
        guard boxes.count >= 2 else { return [boxes] }
        let sorted = boxes.sorted { lhs, rhs in
            if abs(lhs.box.minY - rhs.box.minY) > 0.002 {
                return lhs.box.minY < rhs.box.minY
            }
            return lhs.box.minX < rhs.box.minX
        }

        let valleyThreshold = max(0.045, medianLineHeight * 2.2)
        var groups: [[SpatialTextBox]] = []
        var current: [SpatialTextBox] = [sorted[0]]
        var currentMaxY = sorted[0].box.maxY

        for box in sorted.dropFirst() {
            let verticalGap = box.box.minY - currentMaxY
            if verticalGap > valleyThreshold {
                groups.append(current)
                current = [box]
                currentMaxY = box.box.maxY
            } else {
                current.append(box)
                currentMaxY = max(currentMaxY, box.box.maxY)
            }
        }
        if !current.isEmpty {
            groups.append(current)
        }
        return groups
    }

    private static func consolidateOrphanFragments(
        groups: [[SpatialTextBox]],
        qrCodes: [SpatialQRCode]
    ) -> [[SpatialTextBox]] {
        guard groups.count >= 2 else { return groups }

        func hasBoundQR(_ group: [SpatialTextBox]) -> Bool {
            guard let rect = unionBox(of: group) else { return false }
            return qrCodes.contains(where: { rect.contains(x: $0.box.midX, y: $0.box.midY, padding: 0.05) })
        }

        func isStandaloneCard(_ group: [SpatialTextBox], neighborLacksIssuer: Bool) -> Bool {
            let text = group.map(\.text).joined(separator: " ")
            let qrAttached = hasBoundQR(group)
            // Multi-line/multi-box regions with substantial content are standalone cards unless they are tiny noise.
            if group.count >= 2 && text.count >= 14 {
                return true
            }
            // A 1-box region with its own attached QR is standalone (e.g., a bare QR + label card).
            if qrAttached {
                return true
            }
            // A 1-box banner headline sitting directly above a body/table that has no issuer of its own
            // is the poster's title, NOT a separate offer card.
            if group.count == 1 && neighborLacksIssuer {
                return false
            }
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            let hasPromoCue = promoRegionCueRegex.firstMatch(in: text, range: nsRange) != nil
            return hasPromoCue && text.count >= 12
        }

        var working = groups
        var changed = true
        while changed && working.count >= 2 {
            changed = false
            for idx in working.indices {
                guard let rect = unionBox(of: working[idx]) else { continue }
                var bestTarget: Int?
                var bestDist = Double.infinity
                for otherIdx in working.indices where otherIdx != idx {
                    guard let otherRect = unionBox(of: working[otherIdx]) else { continue }
                    let dist = otherRect.distanceToPoint(x: rect.midX, y: rect.midY)
                    if dist < bestDist {
                        bestDist = dist
                        bestTarget = otherIdx
                    }
                }
                guard let target = bestTarget else { continue }
                let targetText = working[target].map(\.text).joined(separator: " ")
                let neighborLacksIssuer = detectPrimaryIssuer(in: targetText) == nil
                if !isStandaloneCard(working[idx], neighborLacksIssuer: neighborLacksIssuer) {
                    working[target].append(contentsOf: working[idx])
                    working.remove(at: idx)
                    changed = true
                    break
                }
            }
        }
        return working
    }

    // MARK: - Step 3: Row Clustering & ` | ` Table Restoration

    public static func reconstructLinesWithTables(from boxes: [SpatialTextBox]) -> [String] {
        guard !boxes.isEmpty else { return [] }
        let sortedByY = boxes.sorted { lhs, rhs in
            if abs(lhs.box.midY - rhs.box.midY) > 0.002 {
                return lhs.box.midY < rhs.box.midY
            }
            return lhs.box.minX < rhs.box.minX
        }

        var rows: [[SpatialTextBox]] = []
        for item in sortedByY {
            var placed = false
            for rowIdx in rows.indices {
                let row = rows[rowIdx]
                let rowMidY = row.map(\.box.midY).reduce(0, +) / Double(row.count)
                let rowMinH = row.map(\.box.height).min() ?? item.box.height
                let tol = 0.55 * min(rowMinH, item.box.height)
                if abs(item.box.midY - rowMidY) <= max(0.006, tol) {
                    rows[rowIdx].append(item)
                    placed = true
                    break
                }
            }
            if !placed {
                rows.append([item])
            }
        }

        // Order rows top-to-bottom by average midY.
        rows.sort { lhs, rhs in
            let lY = lhs.map(\.box.midY).reduce(0, +) / Double(lhs.count)
            let rY = rhs.map(\.box.midY).reduce(0, +) / Double(rhs.count)
            return lY < rY
        }

        return rows.map { row in
            let ordered = row.sorted { $0.box.minX < $1.box.minX }
            guard ordered.count > 1 else { return ordered[0].text }
            let avgRowHeight = max(0.01, ordered.map(\.box.height).reduce(0, +) / Double(ordered.count))
            let tableGapThreshold = 1.8 * avgRowHeight

            var line = ordered[0].text
            for idx in 1..<ordered.count {
                let prev = ordered[idx - 1]
                let curr = ordered[idx]
                let horizontalGap = curr.box.minX - prev.box.maxX
                if horizontalGap > tableGapThreshold {
                    line += " | " + curr.text
                } else {
                    line += " " + curr.text
                }
            }
            return line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - Step 4: Geometric 1-to-1 QR Binding

    private static func findBestRegionIndex(for qr: SpatialQRCode, regions: [NormalizedRect]) -> Int? {
        guard !regions.isEmpty else { return nil }
        let qx = qr.box.midX
        let qy = qr.box.midY

        // 1. Direct containment (with small margin for QR codes sitting on a card edge).
        var containingCandidates: [(Int, Double)] = []
        for (idx, rect) in regions.enumerated() {
            if rect.contains(x: qx, y: qy, padding: 0.03) {
                let centerDist = hypot(qx - rect.midX, qy - rect.midY)
                containingCandidates.append((idx, centerDist))
            }
        }
        if let bestContaining = containingCandidates.min(by: { $0.1 < $1.1 }) {
            return bestContaining.0
        }

        // 2. Nearest region by Euclidean distance from QR center to region bounding box.
        var bestIdx = 0
        var bestScore = Double.infinity
        for (idx, rect) in regions.enumerated() {
            var dist = rect.distanceToPoint(x: qx, y: qy)
            // Slight tie-breaker preference when a QR sits horizontally aligned directly below a card.
            let horizontallyAligned = qx >= (rect.minX - 0.06) && qx <= (rect.maxX + 0.06)
            if horizontallyAligned && qy >= rect.minY {
                dist *= 0.88
            }
            if dist < bestScore {
                bestScore = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    // MARK: - Formatting & Helpers

    private static func unionBox(of boxes: [SpatialTextBox]) -> NormalizedRect? {
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first.box) { $0.union($1.box) }
    }

    private static func detectPrimaryIssuer(in text: String) -> String? {
        guard let issuer = IssuerRegistry.findFirstKnownIssuer(in: text) else { return nil }
        switch issuer.domain {
        case .bank, .airline, .cardNetwork:
            return issuer.canonicalName
        case .payment:
            return issuer.canonicalName
        }
    }

    private static func renderRegionsText(_ regions: [PosterLayoutRegion]) -> String {
        guard !regions.isEmpty else { return "" }
        if regions.count == 1 {
            return regions[0].formattedText
        }
        return regions.map { region in
            var lines: [String] = ["[区域 \(region.index)]"]
            if !region.formattedText.isEmpty {
                lines.append(region.formattedText)
            }
            if !region.boundQRCodes.isEmpty {
                let payloads = region.boundQRCodes.map(\.payload).filter { !$0.isEmpty }
                if !payloads.isEmpty {
                    lines.append("【该区域二维码】" + payloads.joined(separator: " "))
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}
