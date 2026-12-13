import CryptoKit
import DealRadarCore
import Foundation

/// Outcome of harvesting `AIFeedbackRecord` and `CascadeDisagreementRecord` entries into PII-clean draft `ExtractionEvalCase` fixtures.
public struct EvalHarvestResult: Equatable, Sendable {
    public let totalRecordsRead: Int
    public let cascadeDisagreementsRead: Int
    public let cases: [ExtractionEvalCase]
    public let skippedEmptyCount: Int
    public let skippedDuplicateCount: Int
    public let skippedResidualPIICount: Int
    public let residualPIIDetails: [String]

    public init(
        totalRecordsRead: Int,
        cascadeDisagreementsRead: Int = 0,
        cases: [ExtractionEvalCase],
        skippedEmptyCount: Int,
        skippedDuplicateCount: Int,
        skippedResidualPIICount: Int,
        residualPIIDetails: [String]
    ) {
        self.totalRecordsRead = totalRecordsRead
        self.cascadeDisagreementsRead = cascadeDisagreementsRead
        self.cases = cases
        self.skippedEmptyCount = skippedEmptyCount
        self.skippedDuplicateCount = skippedDuplicateCount
        self.skippedResidualPIICount = skippedResidualPIICount
        self.residualPIIDetails = residualPIIDetails
    }
}

/// Converts real user AI calibration feedback (`AIFeedbackRecord`) and Cascade routing disagreements
/// (`CascadeDisagreementRecord`) into sanitized, deduplicated draft `ExtractionEvalCase` JSONL fixtures
/// ready for human review and promotion.
public enum EvalHarvester {
    /// Normalizes a sanitized text string for duplicate detection across fixtures and feedback batches.
    public static func normalizedDedupKey(for text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Pure transformation from feedback records, optional hydrated `DealItem` lookup, and Cascade
    /// Tier-1/Tier-2 disagreement records into draft eval cases.
    /// Guarantees that any record with residual PII after sanitization is skipped rather than written.
    public static func buildCases(
        from records: [AIFeedbackRecord],
        dealLookup: [UUID: DealItem] = [:],
        existingTexts: [String] = [],
        cascadeDisagreements: [CascadeDisagreementRecord] = [],
        timeZone: TimeZone = .current
    ) -> EvalHarvestResult {
        var seenDedupKeys = Set<String>()
        for text in existingTexts {
            let directKey = normalizedDedupKey(for: text)
            if !directKey.isEmpty {
                seenDedupKeys.insert(directKey)
            }
            let sanitizedKey = normalizedDedupKey(for: PIISanitizer.sanitize(text))
            if !sanitizedKey.isEmpty {
                seenDedupKeys.insert(sanitizedKey)
            }
        }

        var seenIDs = Set<String>()
        var harvested: [ExtractionEvalCase] = []
        var skippedEmpty = 0
        var skippedDuplicate = 0
        var skippedPII = 0
        var piiDetails: [String] = []

        for record in records {
            let linkedDeal = record.dealID.flatMap { dealLookup[$0] }

            let rawTextCandidate: String
            if let deal = linkedDeal,
               !deal.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawTextCandidate = deal.rawText
            } else {
                rawTextCandidate = record.snippet
            }

            let trimmedRawText = rawTextCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRawText.isEmpty else {
                skippedEmpty += 1
                continue
            }

            let sanitizedText = PIISanitizer.sanitize(trimmedRawText)
            let rawSenderCandidate: String
            if let deal = linkedDeal,
               !deal.sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawSenderCandidate = deal.sender
            } else {
                rawSenderCandidate = "harvested"
            }
            let sanitizedSender = PIISanitizer.sanitizeSender(rawSenderCandidate)

            let textLeaks = PIISanitizer.auditForResidualPII(sanitizedText)
            let senderLeaks = PIISanitizer.auditForResidualPII(sanitizedSender, isSender: true)
            if !textLeaks.isEmpty || !senderLeaks.isEmpty {
                skippedPII += 1
                let combined = (textLeaks.map { "text: \($0)" } + senderLeaks.map { "sender: \($0)" })
                    .joined(separator: "; ")
                piiDetails.append("Feedback \(record.id.uuidString): \(combined)")
                continue
            }

            let dedupKey = normalizedDedupKey(for: sanitizedText)
            guard !dedupKey.isEmpty else {
                skippedEmpty += 1
                continue
            }
            guard seenDedupKeys.insert(dedupKey).inserted else {
                skippedDuplicate += 1
                continue
            }

            let caseID = makeCaseID(for: sanitizedText, existingIDs: &seenIDs)
            let expected = makeExpectedOffer(from: record, linkedDeal: linkedDeal, timeZone: timeZone)
            let expectedMessageType = record.isDeal ? "actionable_deal" : "other_noise"
            let receivedAt = linkedDeal?.discoveredAt ?? record.createdAt
            let sourceKind = linkedDeal?.sourceKind ?? .messages

            let evalCase = ExtractionEvalCase(
                id: caseID,
                schemaVersion: 1,
                kind: .extraction,
                tags: ["harvested", record.correctionKind.rawValue],
                expectedMessageType: expectedMessageType,
                sender: sanitizedSender,
                text: sanitizedText,
                imageRelativePaths: [],
                receivedAt: receivedAt,
                sourceKind: sourceKind,
                userHint: nil,
                expected: expected
            )
            harvested.append(evalCase)
        }

        // Also harvest Tier-1 vs Tier-2 Cascade escalation disagreements as high-value edge cases.
        for disagreement in cascadeDisagreements {
            let trimmedRawText = disagreement.sourceSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRawText.isEmpty else {
                skippedEmpty += 1
                continue
            }

            let sanitizedText = PIISanitizer.sanitize(trimmedRawText)
            let textLeaks = PIISanitizer.auditForResidualPII(sanitizedText)
            if !textLeaks.isEmpty {
                skippedPII += 1
                piiDetails.append("Cascade disagreement: \(textLeaks.joined(separator: "; "))")
                continue
            }

            let dedupKey = normalizedDedupKey(for: sanitizedText)
            guard !dedupKey.isEmpty else {
                skippedEmpty += 1
                continue
            }
            guard seenDedupKeys.insert(dedupKey).inserted else {
                skippedDuplicate += 1
                continue
            }

            let caseID = makeCaseID(for: sanitizedText, prefix: "cascade", existingIDs: &seenIDs)
            let tier2IsDeal = (disagreement.tier2Action != .reject)
            let knownIssuer = tier2IsDeal ? IssuerRegistry.findFirstKnownIssuer(in: sanitizedText) : nil
            let expected = ExpectedOffer(
                isDeal: tier2IsDeal,
                offerKind: tier2IsDeal ? (disagreement.tier2Action == .completeAndReward ? .reward : nil) : nil,
                domain: knownIssuer?.domain,
                canonicalIssuerName: knownIssuer?.canonicalName
            )
            let evalCase = ExtractionEvalCase(
                id: caseID,
                schemaVersion: 1,
                kind: .extraction,
                tags: [
                    "harvested",
                    "cascade_disagreement",
                    "t1_\(disagreement.tier1Action.rawValue)",
                    "t2_\(disagreement.tier2Action.rawValue)"
                ],
                expectedMessageType: tier2IsDeal ? "actionable_deal" : "other_noise",
                sender: "cascade",
                text: sanitizedText,
                imageRelativePaths: [],
                receivedAt: disagreement.timestamp,
                sourceKind: .messages,
                userHint: nil,
                expected: expected
            )
            harvested.append(evalCase)
        }

        return EvalHarvestResult(
            totalRecordsRead: records.count,
            cascadeDisagreementsRead: cascadeDisagreements.count,
            cases: harvested,
            skippedEmptyCount: skippedEmpty,
            skippedDuplicateCount: skippedDuplicate,
            skippedResidualPIICount: skippedPII,
            residualPIIDetails: piiDetails
        )
    }

    /// Reads `AIFeedbackRecord` and `CascadeDisagreementRecord` rows from a `DealRepository`,
    /// hydrates linked `DealItem`s when available, loads deduplication texts from existing JSONL fixtures,
    /// and builds sanitized draft cases.
    public static func harvestFromRepository(
        _ repository: DealRepository,
        limit: Int = 200,
        dedupAgainstURLs: [URL] = []
    ) async throws -> EvalHarvestResult {
        let records = try await repository.loadAIFeedbackRecords(limit: limit)
        let disagreements = (try? await repository.loadCascadeDisagreements(limit: limit)) ?? []

        var dealLookup: [UUID: DealItem] = [:]
        let uniqueDealIDs = Set(records.compactMap(\.dealID))
        for dealID in uniqueDealIDs {
            if let deal = await repository.loadDeal(id: dealID) {
                dealLookup[dealID] = deal
            }
        }

        var existingTexts: [String] = []
        for url in dedupAgainstURLs {
            let kind = try EvalFixtureLoader.detectFixtureKind(at: url)
            switch kind {
            case .extraction:
                let cases = try EvalFixtureLoader.loadExtractionCases(from: url)
                existingTexts.append(contentsOf: cases.map(\.text))
            case .multiOffer:
                let cases = try EvalFixtureLoader.loadMultiOfferCases(from: url)
                existingTexts.append(contentsOf: cases.map(\.text))
            case .progress:
                let cases = try EvalFixtureLoader.loadProgressCases(from: url)
                existingTexts.append(contentsOf: cases.map(\.text))
            case .grayZone:
                let cases = try EvalFixtureLoader.loadGrayZoneCases(from: url)
                existingTexts.append(contentsOf: cases.flatMap { [$0.existing.rawText, $0.candidate.rawText] })
            case .stateMachine:
                let cases = try EvalFixtureLoader.loadStateMachineCases(from: url)
                existingTexts.append(contentsOf: cases.map(\.text))
            }
        }

        return buildCases(
            from: records,
            dealLookup: dealLookup,
            existingTexts: existingTexts,
            cascadeDisagreements: disagreements
        )
    }

    // MARK: - Helpers

    private static func makeCaseID(for sanitizedText: String, prefix: String = "harvest", existingIDs: inout Set<String>) -> String {
        let digest = SHA256.hash(data: Data(sanitizedText.utf8))
        let hex8 = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        let base = "\(prefix)_\(hex8)"
        if existingIDs.insert(base).inserted {
            return base
        }
        var suffix = 2
        while !existingIDs.insert("\(base)_\(suffix)").inserted {
            suffix += 1
        }
        return "\(base)_\(suffix)"
    }

    private static func makeExpectedOffer(
        from record: AIFeedbackRecord,
        linkedDeal: DealItem?,
        timeZone: TimeZone
    ) -> ExpectedOffer {
        guard record.isDeal else {
            return ExpectedOffer(isDeal: false)
        }

        let rawIssuer = !record.issuerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? record.issuerName
            : (linkedDeal?.issuerName ?? "")
        let canonicalIssuer: String?
        if rawIssuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            canonicalIssuer = nil
        } else {
            canonicalIssuer = IssuerRegistry.canonicalName(for: rawIssuer)
        }

        let regionScope = linkedDeal.map { RegionExtractor.normalize($0.regionScope) } ?? RegionExtractor.nationalScope
        let startISO = linkedDeal?.startTime.map { formatDateOnly($0, timeZone: timeZone) }
        let expireISO = linkedDeal?.expireTime.map { formatDateOnly($0, timeZone: timeZone) }

        let expectedCampaign: ExpectedCampaign?
        if record.offerKind == .campaign {
            if let camp = linkedDeal?.campaign {
                let target = camp.targetValue > 0
                    ? camp.targetValue
                    : (camp.tiers.map(\.targetValue).max() ?? 0)
                expectedCampaign = ExpectedCampaign(
                    recurrence: camp.recurrence,
                    progressUnit: camp.progressUnit,
                    targetValue: target,
                    tiers: camp.tiers.map { ExpectedTier(targetValue: $0.targetValue, rewardKeywords: []) }
                )
            } else {
                expectedCampaign = ExpectedCampaign(
                    recurrence: .oneTime,
                    progressUnit: .checklist,
                    targetValue: 1
                )
            }
        } else {
            expectedCampaign = nil
        }

        return ExpectedOffer(
            isDeal: true,
            offerKind: record.offerKind,
            domain: record.domain,
            canonicalIssuerName: canonicalIssuer,
            regionScope: regionScope,
            isCompletionNotice: false,
            startTimeISO: startISO,
            expireTimeISO: expireISO,
            requiredCodes: [],
            requiredLinks: [],
            allowUnverifiedActionEntries: false,
            campaign: expectedCampaign
        )
    }

    private static func formatDateOnly(_ date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}
