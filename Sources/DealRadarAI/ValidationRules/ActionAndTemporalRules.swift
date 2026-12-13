import Foundation

/// Stage 3: Action entry assembly, optional verbatim URL/passphrase backfill, QR/poster attachment,
/// source-verbatim verification, and verified-only URL prefix subsumption.
struct ActionVerificationStageRule: OfferValidationRule {
    let stage: OfferValidationStage = .actionVerification

    func apply(to context: inout OfferValidationContext) {
        let combinedSourceForGuard = "\(context.input.text)\n\(context.ocrText)"
        let qrPayloadSet = Set(
            context.detectedQRCodes
                .map { $0.payload.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        func isSubsumedByQR(_ link: String) -> Bool {
            let lowered = link.lowercased()
            return qrPayloadSet.contains(where: { $0 == lowered || $0.hasPrefix(lowered) })
        }

        var normalizedLinks = context.links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains(".") && !OfferGuardPredicates.isPlaceholderURL($0) && !isSubsumedByQR($0) }

        if context.policy.isEnabled(.verbatimActionBackfill) && context.isDeal {
            var seenLinks = Set(normalizedLinks.map { $0.lowercased() })
            for verbatimURL in context.groundingHints.extractedURLs where !OfferGuardPredicates.isPlaceholderURL(verbatimURL) {
                let key = verbatimURL.lowercased()
                if isSubsumedByQR(key) { continue }
                if seenLinks.insert(key).inserted {
                    normalizedLinks.append(verbatimURL)
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.verbatimActionBackfill.rawValue,
                        stage: stage,
                        action: .backfilled,
                        field: "links",
                        after: verbatimURL,
                        note: "Backfilled verbatim source URL omitted by model"
                    )
                }
            }
        }
        let linkSet = Set(normalizedLinks.map { $0.lowercased() })

        let groundedPassphrases = context.facts.explicitPassphrases
        let groundedPassphraseSet = Set(groundedPassphrases.map { $0.lowercased() })
        var combinedCodes = context.codes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var seenCodeKeys = Set(combinedCodes.map { $0.lowercased() })
        if context.policy.isEnabled(.verbatimActionBackfill) {
            for extractedPassphrase in groundedPassphrases {
                let key = extractedPassphrase.lowercased()
                if seenCodeKeys.insert(key).inserted {
                    combinedCodes.append(extractedPassphrase)
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.verbatimActionBackfill.rawValue,
                        stage: stage,
                        action: .backfilled,
                        field: "codes",
                        after: extractedPassphrase,
                        note: "Backfilled explicit passphrase from GroundedMessageFacts"
                    )
                }
            }
        }

        var rawEntries: [ActionEntry] = []
        for code in combinedCodes {
            let lowered = code.lowercased()
            if lowered.hasPrefix("http://")
                || lowered.hasPrefix("https://")
                || linkSet.contains(lowered)
                || normalizedLinks.contains(where: { $0.lowercased().contains(lowered) })
                || OfferGuardPredicates.isLikelyBrandOrNoiseCode(
                    code,
                    sourceText: combinedSourceForGuard,
                    knownExplicitPassphrases: groundedPassphraseSet
                ) {
                continue
            }
            let hasChinese = code.range(of: #"\p{Han}"#, options: .regularExpression) != nil
            let isPassphrase = hasChinese || code.contains("#") || code.contains("￥") || code.contains("¥") || code.count > 16
            rawEntries.append(ActionEntry(
                kind: isPassphrase ? .passphrase : .couponCode,
                label: isPassphrase ? "口令" : "优惠码",
                value: code
            ))
        }
        for link in normalizedLinks {
            rawEntries.append(ActionEntry(
                kind: .link,
                label: "活动链接",
                value: link
            ))
        }

        var imagesCoveredByQR = Set<String>()
        for qr in context.detectedQRCodes {
            imagesCoveredByQR.insert(qr.imagePath)
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "海报二维码",
                value: qr.payload,
                isShortURL: DeduplicationService.isShortURL(qr.payload),
                verifiedInSource: true,
                imagePath: qr.imagePath
            ))
        }
        for imageURL in context.input.imageURLs where !imagesCoveredByQR.contains(imageURL.path) {
            rawEntries.append(ActionEntry(
                kind: .qrCode,
                label: "活动海报 / 扫码图",
                value: "",
                isShortURL: false,
                verifiedInSource: true,
                imagePath: imageURL.path
            ))
        }

        let cleanedGuide = context.participationGuide.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedGuide.isEmpty {
            rawEntries.append(ActionEntry(
                kind: .steps,
                label: "参与方式",
                value: cleanedGuide
            ))
        }

        // Permanent hard safety invariant: drop unverified hallucinated links and pure-text unverified codes.
        let verification = DeduplicationService.verifyActionEntries(
            rawEntries,
            sourceText: context.input.text,
            ocrText: context.ocrText
        )
        var filteredEntries: [ActionEntry] = []
        for entry in verification.entries {
            if entry.kind == .link && !entry.verifiedInSource {
                context.recordAudit(
                    ruleID: "safety.unverified_link_drop",
                    stage: stage,
                    action: .droppedUnverified,
                    field: "actionEntries",
                    before: entry.value,
                    note: "Dropped unverified link not found verbatim in source/OCR"
                )
                continue
            }
            if context.input.imageURLs.isEmpty
                && (entry.kind == .couponCode || entry.kind == .passphrase)
                && !entry.verifiedInSource {
                context.recordAudit(
                    ruleID: "safety.unverified_code_drop",
                    stage: stage,
                    action: .droppedUnverified,
                    field: "actionEntries",
                    before: entry.value,
                    note: "Dropped unverified coupon code / passphrase on pure-text message"
                )
                continue
            }
            filteredEntries.append(entry)
        }

        // Only AFTER unverified links are removed, drop shorter OCR-truncated prefixes subsumed by a longer verified link.
        let verifiedLoweredLinks = filteredEntries
            .filter { $0.kind == .link }
            .map { $0.value.lowercased() }
        filteredEntries = filteredEntries.filter { entry in
            guard entry.kind == .link else { return true }
            let lowered = entry.value.lowercased()
            return !verifiedLoweredLinks.contains(where: { $0.count > lowered.count && $0.hasPrefix(lowered) })
        }

        context.actionEntries = filteredEntries
        context.hasUnverifiedCodeOrLink = filteredEntries.contains {
            ($0.kind == .link || $0.kind == .couponCode || $0.kind == .passphrase) && !$0.verifiedInSource
        }
    }
}

/// Stage 4: Start/expiry timestamp parsing, explicit deadline grounding, Q1 cross-year rollover,
/// `start >= expire` guard, and `needsReview` calibration.
struct TemporalGroundingStageRule: OfferValidationRule {
    let stage: OfferValidationStage = .temporalGrounding

    func apply(to context: inout OfferValidationContext) {
        let sourceWithoutPublishTimestamps = context.facts.sourceWithoutPublishTimestamps
        let sourceHasExplicitTime = context.facts.hasExplicitTimeExpression
        let sourceHasDeadlineCue = context.facts.hasExplicitDeadlineOrMonthCue

        var parsedStart = sourceHasExplicitTime ? OfferTemporalParser.parseDateString(context.startTimeRaw, role: .start) : nil
        var parsedExpire = sourceHasDeadlineCue ? OfferTemporalParser.parseDateString(context.expireTimeRaw, role: .expire) : nil

        if context.policy.isEnabled(.explicitDeadlineAndRollover) {
            if let explicitDeadline = context.facts.explicitDeadlineDate {
                if let modelExpire = parsedExpire {
                    if abs(modelExpire.timeIntervalSince(explicitDeadline)) > 2 * 3600 {
                        context.recordAudit(
                            ruleID: PostValidationRuleGroup.explicitDeadlineAndRollover.rawValue,
                            stage: stage,
                            action: .overrodeField,
                            field: "expireTime",
                            before: ISO8601DateFormatter().string(from: modelExpire),
                            after: ISO8601DateFormatter().string(from: explicitDeadline),
                            note: "Overrode model expireTime with explicit deterministic deadline"
                        )
                        parsedExpire = explicitDeadline
                    }
                } else {
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.explicitDeadlineAndRollover.rawValue,
                        stage: stage,
                        action: .backfilled,
                        field: "expireTime",
                        after: ISO8601DateFormatter().string(from: explicitDeadline),
                        note: "Backfilled missing expireTime from explicit deterministic deadline"
                    )
                    parsedExpire = explicitDeadline
                }
            }

            if let start = parsedStart {
                let rolled = OfferTemporalParser.rollOverCrossYearExpiryIfNeeded(
                    start,
                    anchorDate: context.input.receivedAt,
                    sourceText: sourceWithoutPublishTimestamps
                )
                if rolled != start {
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.explicitDeadlineAndRollover.rawValue,
                        stage: stage,
                        action: .overrodeField,
                        field: "startTime",
                        before: ISO8601DateFormatter().string(from: start),
                        after: ISO8601DateFormatter().string(from: rolled),
                        note: "Cross-year Q1 startTime rollover"
                    )
                    parsedStart = rolled
                }
            }

            if let expire = parsedExpire {
                let rolled = OfferTemporalParser.rollOverCrossYearExpiryIfNeeded(
                    expire,
                    anchorDate: context.input.receivedAt,
                    sourceText: sourceWithoutPublishTimestamps
                )
                if rolled != expire {
                    context.recordAudit(
                        ruleID: PostValidationRuleGroup.explicitDeadlineAndRollover.rawValue,
                        stage: stage,
                        action: .overrodeField,
                        field: "expireTime",
                        before: ISO8601DateFormatter().string(from: expire),
                        after: ISO8601DateFormatter().string(from: rolled),
                        note: "Cross-year Q1 expireTime rollover"
                    )
                    parsedExpire = rolled
                }
            }

            if let start = parsedStart, let expire = parsedExpire, start >= expire {
                context.recordAudit(
                    ruleID: PostValidationRuleGroup.explicitDeadlineAndRollover.rawValue,
                    stage: stage,
                    action: .overrodeField,
                    field: "startTime",
                    before: ISO8601DateFormatter().string(from: start),
                    after: "nil",
                    note: "Cleared startTime >= expireTime artifact"
                )
                parsedStart = nil
            }
        }

        context.startTime = parsedStart
        context.expireTime = parsedExpire
        context.effectiveRawTime = sourceHasDeadlineCue ? context.rawTimeText.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        context.needsReview = context.isDeal && (
            context.clampedConfidence < 0.72
            || context.hasUnverifiedCodeOrLink
            || (parsedExpire == nil && context.actionEntries.isEmpty)
        )
    }
}
