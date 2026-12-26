import Foundation
import Testing
@testable import DealRadarCore

@Suite("Step 1 — DealRadarCore Kernel Invariants")
struct DealRadarCoreKernelTests {

    // MARK: - 1. Deterministic UUIDv5 Participations

    @Test("Manual enrollment and Mac SMS receipt converge on one deterministic participation without duplicate rows")
    func testParticipationDeterministicConvergence() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let macWallet = WalletRepository(container: macDB)

        let offerId = "offer-dec-challenge"

        let campaign = OfferRecord(id: offerId, issuer: "Sample", title: "Enrollment", benefit: "10", category: .taskCampaign)
        let storedCampaign = try OfferRepository(container: macDB).insertOffer(campaign)

        // Manual enrollment & quota use
        let manualPart = try macWallet.confirmEnrollment(
            offerId: offerId,
            periodKey: "2026-12",
            subjectHoldingId: nil,
            state: .enrolled,
            now: "2026-12-10T09:00:00Z"
        )
        _ = try macWallet.recordPeriodQuotaUse(
            offerId: offerId,
            periodKey: "2026-12",
            useActionId: "use-1",
            now: "2026-12-10T09:05:00Z"
        )

        // Official SMS enrollment receipt & second quota use
        let smsPart = try seedEnrollment(macDB, storedCampaign, sourceId: "src-sms-1", now: "2026-12-10T09:02:00Z")
        _ = try macWallet.recordPeriodQuotaUse(
            offerId: offerId,
            periodKey: "2026-12",
            useActionId: "use-2",
            now: "2026-12-10T09:06:00Z"
        )

        // Same deterministic UUIDv5!
        #expect(manualPart.id == smsPart.id)
        #expect(manualPart.id.count == 36)

        let allParts = try macWallet.fetchParticipations(offerId: offerId)
        #expect(allParts.count == 1)
        #expect(allParts[0].enrollmentState == .enrolled)
        #expect(allParts[0].quotaUseIds == ["use-1", "use-2"])
        #expect(allParts[0].sourceIds == ["src-sms-1"])
    }

    // MARK: - 2. Per-Field user_field_ts_json AI Protection

    @Test("Per-field user edits survive AI fit enrichment without clobbering user-locked fields")
    func testPerFieldUserTimestampsAndAIProtection() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let macOffers = OfferRepository(container: macDB)

        let base = try macOffers.insertOffer(
            OfferRecord(
                id: "offer-1",
                issuer: "招商银行",
                title: "年末刷卡礼",
                benefit: "满5000返50",
                category: .taskCampaign,
                deadline: "2026-12-20",
                planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-18"),
                publishedAt: "2026-12-01T00:00:00Z",
                createdAt: "2026-12-01T00:00:00Z"
            )
        )

        // User edits deadline, planning rules, notes, favorite, title, and fitOverride
        let afterDeadline = try macOffers.updateOfferFields(
            offerId: "offer-1",
            patch: OfferFieldPatch(
                deadline: .some("2026-12-31"),
                planningRules: .some(OfferPlanningRules(enrollmentMode: .manual, enrollmentDeadline: "2026-12-25"))
            ),
            basedOn: base,
            now: "2026-12-10T10:00:00Z"
        )
        let afterNotes = try macOffers.updateUserNotes(offerId: "offer-1", notes: "客服确认需先绑卡", basedOn: afterDeadline, now: "2026-12-10T10:01:00Z")
        let afterFav = try macOffers.setFavorite(offerId: "offer-1", isFavorite: true, now: "2026-12-10T10:05:00Z")
        _ = try macOffers.updateOfferFields(
            offerId: "offer-1",
            patch: OfferFieldPatch(title: "招行年末十元风暴"),
            basedOn: afterFav,
            now: "2026-12-10T10:05:00Z"
        )
        _ = try macOffers.setFitOverride(offerId: "offer-1", override: .eligible, now: "2026-12-10T10:05:00Z")
        #expect(afterNotes.userNotes == "客服确认需先绑卡")

        // AI Fit enrichment tries to overwrite locked title and deadline while updating unlocked benefit & fitPredicate
        let newFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        let enriched = try macOffers.applyAIEnrichment(
            offerId: "offer-1",
            fitPredicate: newFit,
            updatedTitle: "AI不应覆盖标题",
            updatedBenefit: "满5000返60",
            updatedDeadline: "2026-12-19",
            now: "2026-12-10T10:06:00Z"
        )

        #expect(enriched.title == "招行年末十元风暴")               // User-locked title survived AI
        #expect(enriched.deadline == "2026-12-31")                 // User-locked deadline survived AI
        #expect(enriched.benefit == "满5000返60")                  // Unlocked benefit updated by AI
        #expect(enriched.userNotes == "客服确认需先绑卡")           // User notes survived
        #expect(enriched.isFavorite == true)                       // Favorite survived
        #expect(enriched.fitOverride == .eligible)                 // fitOverride survived
        #expect(enriched.fitPredicate == newFit)                   // AI fit_json updated cleanly
        #expect(enriched.planningRules?.enrollmentDeadline == "2026-12-25") // User planning_json survived AI fit update
    }

    // MARK: - 4. LocalSearchEngine (2-char CJK, Pinyin, Aliases, Synonyms & Tokens)

    @Test("LocalSearchEngine supports 2-char CJK, Pinyin, Traditional Chinese, issuer aliases, synonyms & token filters")
    func testLocalSearchEngine() {
        let cmbOffer = OfferRecord(
            id: "o-cmb",
            issuer: "掌上生活",
            entityKeys: IssuerRegistry.extractEntityKeys(issuer: "掌上生活", title: "年末消费返现", text: "招商银行信用卡"),
            title: "年末消费返现",
            benefit: "消费满5000返现50元",
            category: .taskCampaign,
            isFavorite: true
        )
        let loungeOffer = OfferRecord(
            id: "o-lounge",
            issuer: "中国工商银行",
            entityKeys: IssuerRegistry.extractEntityKeys(issuer: "工行", title: "机场龙腾权益", text: "中石化加油"),
            title: "机场龙腾权益",
            benefit: "白金卡送6点龙腾点数，周五中石化加油返5%",
            category: .pointsBonus
        )
        let engine = LocalSearchEngine(offers: [cmbOffer, loungeOffer])

        #expect(engine.search(query: "招行").map(\.offer.id) == ["o-cmb"])
        #expect(engine.search(query: "cmb").map(\.offer.id) == ["o-cmb"])
        #expect(engine.search(query: "zhaohang").map(\.offer.id) == ["o-cmb"])
        #expect(engine.search(query: "返现").map(\.offer.id) == ["o-cmb"])
        #expect(engine.search(query: "貴賓廳").map(\.offer.id) == ["o-lounge"]) // Traditional + synonym -> 龙腾
        #expect(engine.search(query: "加油").map(\.offer.id) == ["o-lounge"])   // Synonym -> 中石化
        #expect(engine.search(query: "", tokens: [.favoriteOnly]).map(\.offer.id) == ["o-cmb"])
        #expect(engine.search(query: "", tokens: [.issuer("工行"), .category(.pointsBonus)]).map(\.offer.id) == ["o-lounge"])
    }

    // MARK: - 5. 3.5-Point Shared Pool Math & Same-Source Dominance & Sign Enforcement

    @Test("Shared pool 3.5-point math, same-source usage+checkpoint dominance, and EvidenceGuard sign enforcement")
    func testSharedPoolMathAndSameSourceDominance() throws {
        // 3 cards share 1 allowance pool of 6 points -> two 1-point uses + one 0.5-point use = 3.5 points
        let sharedPool = EntitlementRecord(
            id: "pool-lounge",
            family: .allowancePool,
            issuer: "工行",
            title: "机场贵宾厅共享点数",
            valueDisplay: "6点",
            linkedHoldingIds: ["card-1", "card-2", "card-3"],
            logs: [
                EntitlementLogEntry(kind: .grant, deltaMinorUnits: 600, unit: .points, effectiveAt: "2026-01-01T00:00:00Z", origin: .official),
                EntitlementLogEntry(kind: .use, deltaMinorUnits: 100, unit: .points, effectiveAt: "2026-02-01T00:00:00Z", origin: .manualMac),    // sign forced to -100
                EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .points, effectiveAt: "2026-03-01T00:00:00Z", origin: .manualMac),
                EntitlementLogEntry(kind: .use, deltaMinorUnits: 50, unit: .points, effectiveAt: "2026-04-01T00:00:00Z", origin: .official),      // sign forced to -50
            ]
        )
        let bal = try #require(BalanceCalculator.remainingBalance(from: sharedPool.logs))
        #expect(bal.minorUnits == 350)
        #expect(bal.formattedString == "3.5点")
        // Counting across duplicate card views never multiplies balance
        #expect(BalanceCalculator.deduplicatedTotalBalance(for: [sharedPool, sharedPool, sharedPool], unit: .points).minorUnits == 350)

        // Same-source dominance: one SMS emits usage(-1) and balance_checkpoint(5) -> balance stays 5, not 4!
        let src = SourceRecord(
            id: "sms-lounge-1",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00Z",
            rawText: "已核销使用1次，剩余5次",
            blocks: [SourceBlock(id: "B1", author: "95588", text: "已核销使用1次，剩余5次")]
        )
        // Deliberately feed POSITIVE +1 from LLM for usage to verify EvidenceGuard enforces negative sign!
        let usageFact = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工行", summary: "已核销1次", amount: 1.0, unit: .count)
        let ckptFact = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "工行", summary: "剩余5次", amount: 5.0, unit: .count)

        guard case .appendEntitlementLog(_, _, let usageEntry) = EvidenceGuard.validateFact(usageFact, source: src),
              case .appendEntitlementLog(_, _, let ckptEntry) = EvidenceGuard.validateFact(ckptFact, source: src) else {
            Issue.record("Expected both usage and checkpoint to pass EvidenceGuard")
            return
        }
        #expect(usageEntry.deltaMinorUnits == -100)
        #expect(ckptEntry.deltaMinorUnits == 500)

        // Even if usage sorts after checkpoint with same sourceId, checkpoint dominates and keeps balance at 5.
        let logs = [ckptEntry, usageEntry]
        #expect(BalanceCalculator.remainingBalance(from: logs)?.minorUnits == 500)

        // A later independent use from another source deducts cleanly to 4.
        let laterUse = EntitlementLogEntry(
            kind: .use, deltaMinorUnits: 100, unit: .count,
            effectiveAt: "2026-12-16T10:00:00Z", origin: .manualMac, sourceId: nil
        )
        #expect(BalanceCalculator.remainingBalance(from: [ckptEntry, usageEntry, laterUse])?.minorUnits == 400)
    }

    // MARK: - 6. Soft-Delete Tombstone Non-Resurrection in logs_json

    @Test("Soft-deleted progress and entitlement log entries never resurrect across local merges")
    func testLogsSoftDeleteNonResurrection() {
        let pActive = ProgressSnapshot(id: "log-p1", label: "已消费 ¥1,000", value: ScaledQuantity(minorUnits: 100_000, unit: .cny), origin: .official, createdAt: "2026-12-10T00:00:00Z")
        var pDeleted = pActive
        pDeleted.deletedAt = "2026-12-11T00:00:00Z"

        let mergedP1 = LocalMerge.mergeProgressLogs([pActive], [pDeleted])
        let mergedP2 = LocalMerge.mergeProgressLogs([pDeleted], [pActive])
        #expect(mergedP1.count == 1 && mergedP1[0].deletedAt == "2026-12-11T00:00:00Z")
        #expect(mergedP2.count == 1 && mergedP2[0].deletedAt == "2026-12-11T00:00:00Z")
        #expect(BalanceCalculator.headlineProgressSnapshot(from: mergedP1) == nil)

        let eActive = EntitlementLogEntry(id: "log-e1", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: "2026-12-10T00:00:00Z", origin: .manualMac)
        var eDeleted = eActive
        eDeleted.deletedAt = "2026-12-10T00:00:05Z"
        let mergedE = LocalMerge.mergeEntitlementLogs([eActive], [eDeleted])
        #expect(mergedE.count == 1 && mergedE[0].deletedAt != nil)
        #expect(BalanceCalculator.remainingBalance(from: mergedE) == nil)
    }

    // MARK: - 7. Flat Offer Merge (Field Promotion) & Evidence Split

    @Test("Flat merge promotes richer official fields without overwriting locked fields; split isolates sources and blocks re-merge")
    func testFlatOfferMergeAndSplit() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        // Offer A from informal group chat (missing deadline & path; user locked title)
        let offerA = try offerRepo.insertOffer(
            OfferRecord(
                id: "offer-a",
                issuer: "北京银行",
                title: "用户改过的好标题",
                benefit: "周五加油返20",
                category: .directDiscount,
                evidence: [OfferEvidence(sourceId: "src-group", blockId: "B1", kind: .community, speaker: "alice", note: "群友分享周五中石化加油返20", observedAt: "2026-12-01T10:00:00Z")],
                sourceIds: ["src-group"],
                publishedAt: "2026-12-01T10:00:00Z",
                userFieldTs: ["title": "2026-12-01T11:00:00Z"]
            )
        )
        // Offer B from official article (has deadline, path, poster attachment & participation)
        let posterRef = AttachmentRef(sha256: "abc123", ext: "png", role: .poster, sourceId: "src-official")
        let offerB = try offerRepo.insertOffer(
            OfferRecord(
                id: "offer-b",
                issuer: "北京银行",
                title: "北银周五中石化加油满200返20",
                benefit: "每周五在中石化刷北银信用卡满200元立返20元，每月限2次",
                category: .directDiscount,
                deadline: "2026-12-31",
                path: "先在北银App报名，周五中石化刷卡",
                attachments: [posterRef],
                evidence: [OfferEvidence(sourceId: "src-official", blockId: "B1", kind: .official, note: "官方细则全文", assetHash: "abc123", observedAt: "2026-12-02T10:00:00Z")],
                sourceIds: ["src-official"],
                publishedAt: "2026-12-02T10:00:00Z"
            )
        )
        _ = try walletRepo.confirmEnrollment(offerId: offerB.id, periodKey: "2026-12")

        // Flat merge B -> A
        let merged = try offerRepo.mergeOffers(sourceOfferId: offerB.id, into: offerA.id)
        #expect(try offerRepo.fetchOffer(id: offerB.id) == nil)        // B hard-deleted, no parent chain!
        #expect(merged.title == "用户改过的好标题")                      // User-locked title preserved
        #expect(merged.deadline == "2026-12-31")                        // Promoted from official B
        #expect(merged.path == "先在北银App报名，周五中石化刷卡")         // Promoted from official B
        #expect(merged.attachments.map(\.sha256) == ["abc123"])         // Synced attachment absorbed
        #expect(merged.evidence.count == 2)
        // Participation reconciled under A's deterministic UUIDv5 ID
        let movedPart = try walletRepo.fetchParticipation(offerId: offerA.id, periodKey: "2026-12")
        #expect(movedPart?.enrollmentState == .enrolled)

        // Split src-official out into Offer C
        let (remaining, splitOff) = try offerRepo.splitEvidence(from: offerA.id, sourceIds: ["src-official"], newTitle: "拆分出的独立活动")
        #expect(remaining.evidence.count == 1 && remaining.evidence[0].sourceId == "src-group")
        #expect(splitOff.evidence.count == 1 && splitOff.evidence[0].sourceId == "src-official")
        #expect(splitOff.attachments.map(\.sha256) == ["abc123"])
        #expect(remaining.attachments.isEmpty)

        // Re-merging split offers is deterministically blocked
        #expect(throws: OfferRepositoryError.mergeBlockedByExplicitSplit) {
            try offerRepo.mergeOffers(sourceOfferId: splitOff.id, into: remaining.id)
        }
    }

    // MARK: - 8. Progress Snapshot Cutoff Dominance (Manual Override vs. Older/Undated Official)

    @Test("Older or undated official progress snapshot never displaces newer manual override; remaining gap & achieved stay honest")
    func testProgressSnapshotDominance() {
        let manual = ProgressSnapshot(
            label: "已消费 ¥2,400",
            value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 14),
            origin: .manualMac,
            createdAt: "2026-12-14T18:00:00Z"
        )
        let olderOfficial = ProgressSnapshot(
            label: "截至12月12日已消费 ¥1,800",
            value: ScaledQuantity(minorUnits: 180_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 12),
            origin: .official,
            createdAt: "2026-12-15T09:00:00Z" // Arrived later, older cutoff!
        )
        let undatedOfficial = ProgressSnapshot(
            label: "距达标还差 ¥600",
            value: ScaledQuantity(minorUnits: 60_000, unit: .cny),
            progressKind: .remainingGap,
            cutoffDate: nil,
            origin: .official,
            createdAt: "2026-12-16T09:00:00Z" // Undated!
        )
        let headline1 = BalanceCalculator.headlineProgressSnapshot(from: [manual, olderOfficial, undatedOfficial])
        #expect(headline1?.id == manual.id)
        #expect(headline1?.value?.minorUnits == 240_000)

        // Newer official cutoff (Dec 16) DOES advance headline
        let newerOfficial = ProgressSnapshot(
            label: "已达标",
            value: nil,
            progressKind: .achieved,
            cutoffDate: CivilDate(year: 2026, month: 12, day: 16),
            origin: .official,
            createdAt: "2026-12-16T12:00:00Z"
        )
        let headline2 = BalanceCalculator.headlineProgressSnapshot(from: [manual, olderOfficial, undatedOfficial, newerOfficial])
        #expect(headline2?.id == newerOfficial.id)
        #expect(headline2?.isAchieved == true)
        #expect(headline2?.value == nil) // Never fabricates ¥3,000!
    }

    // MARK: - 9. Dual-Voucher Grant (R1), originKey Idempotency & Trash Purge (B6/Q1)

    @Test("Dual vouchers with distinct codes persist independently, originKey is idempotent, and trash purge preserves entitlements")
    func testDualVoucherIdempotencyAndTrashPurge() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let walletRepo = WalletRepository(container: db)

        let offer = try offerRepo.insertOffer(
            OfferRecord(id: "offer-dec", issuer: "星海银行", title: "12月消费达标礼", benefit: "送2张25元券", category: .taskCampaign)
        )
        _ = try walletRepo.confirmEnrollment(offerId: offer.id, periodKey: "2026-12")

        let src = SourceRecord(
            id: "sms-jan-grant",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2027-01-05T10:00:00Z",
            rawText: "12月达标礼2张25元券已发放：CODE-A、CODE-B",
            blocks: [SourceBlock(id: "B1", author: "95500", text: "12月达标礼2张25元券已发放：CODE-A、CODE-B")]
        )

        let f1 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "星海银行", campaignName: "12月消费达标礼", summary: "25元代金券", quantity: 1, amount: 25, unit: .cny, credentialCode: "CODE-A", expiresAt: "2027-02-28", period: "2026-12")
        let f2 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "星海银行", campaignName: "12月消费达标礼", summary: "25元代金券", quantity: 1, amount: 25, unit: .cny, credentialCode: "CODE-B", expiresAt: "2027-02-28", period: "2026-12")

        guard case .grantEntitlements(let r1) = EvidenceGuard.validateFact(f1, source: src, match: .selected(offer.id)),
              case .grantEntitlements(let r2) = EvidenceGuard.validateFact(f2, source: src, match: .selected(offer.id)) else {
            Issue.record("Expected two voucher grants")
            return
        }
        let granted = try walletRepo.grantEntitlements(r1 + r2)
        // Replay exact same grants -> idempotent by deterministic UUIDv5 + origin_key!
        _ = try walletRepo.grantEntitlements(r1 + r2)

        let activeEnts = try walletRepo.fetchActiveEntitlements()
        #expect(activeEnts.count == 2)
        #expect(Set(activeEnts.compactMap(\.credentialCode)) == ["CODE-A", "CODE-B"])
        #expect(Set(activeEnts.compactMap(\.issuanceBatchId)).count == 1)
        #expect(activeEnts.allSatisfy { $0.periodKey == "2026-12" })

        // Use one voucher; the other remains available
        _ = try walletRepo.recordEntitlementUse(
            entitlementId: granted[0].id,
            entry: EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, origin: .manualMac)
        )
        #expect(try walletRepo.fetchEntitlement(id: granted[0].id)?.state == .used)
        #expect(try walletRepo.fetchEntitlement(id: granted[1].id)?.state == .available)

        // Soft-delete -> Toast Undo restores cleanly
        let undoToken = try offerRepo.softDeleteOffer(offerId: offer.id, now: "2027-01-10T00:00:00Z")
        #expect(try offerRepo.fetchOffer(id: offer.id)?.deletedAt != nil)
        try offerRepo.performUndo(undoToken)
        #expect(try offerRepo.fetchOffer(id: offer.id)?.deletedAt == nil)

        // Soft-delete again and purge after 30 days: participation cascades, independent entitlements SURVIVE!
        _ = try offerRepo.softDeleteOffer(offerId: offer.id, now: "2027-01-10T00:00:00Z")
        let purgeCutoff = try #require(ISO8601Timestamp.date(from: "2027-02-15T00:00:00Z"))
        let purged = try offerRepo.purgeExpiredTrash(olderThan: purgeCutoff)
        #expect(purged == 1)
        #expect(try offerRepo.fetchOffer(id: offer.id) == nil)
        #expect(try walletRepo.fetchParticipations(offerId: offer.id).isEmpty)
        #expect(try walletRepo.fetchActiveEntitlements().count == 2) // Independent owned vouchers preserved!
    }

    // MARK: - 10. All EvidenceGuard Safety Blocks & Poster QR Validation

    @Test("EvidenceGuard enforces all deterministic safety boundaries")
    func testEvidenceGuardBlocks() {
        let groupSource = SourceRecord(
            id: "src-grp",
            kind: .wxGroup,
            streamKey: "wx:group1",
            receivedAt: "2026-12-15T10:00:00Z",
            blocks: [SourceBlock(id: "B1", author: "member_a", text: "我刚报名成功了")]
        )
        let personalInGroup = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: "十元风暴", summary: "报名成功")
        if case .rejected(let reason) = EvidenceGuard.validateFact(personalInGroup, source: groupSource, match: .selected("o1")) {
            #expect(reason == "wx_group_personal_mutation_blocked")
        } else {
            Issue.record("wx_group personal mutation must be rejected")
        }

        let smsSource = SourceRecord(
            id: "src-sms",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00Z",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "本月刷卡消费提醒")],
            visionCodes: [
                VisionCodeRegion(id: "QR1", payload: "https://promo.bank.invalid/enroll/?Act=1", bbox: [0.1, 0.5, 0.2, 0.2]),
                VisionCodeRegion(id: "QR2", payload: "https://weixin.invalid/follow", bbox: [0.6, 0.5, 0.2, 0.2]),
            ]
        )

        // Missing campaignName -> rejected
        let vagueProgress = FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "招行", campaignName: nil, summary: "本月消费3000元", amount: 3000, unit: .cny)
        if case .rejected(let r) = EvidenceGuard.validateFact(vagueProgress, source: smsSource, match: .selected("o1")) {
            #expect(r == "missing_explicit_campaign_name")
        } else {
            Issue.record("Missing campaignName must be rejected")
        }

        // Ambiguous >= 2 matched offers -> routed to PendingFactItem (R3/D5)
        let ambiguous = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: "消费礼", summary: "已报名")
        if case .queueAmbiguousPendingFact(let pending) = EvidenceGuard.validateFact(ambiguous, source: smsSource, match: .unresolved(["o1", "o2"])) {
            #expect(pending.candidateOfferIds == ["o1", "o2"])
        } else {
            Issue.record("Ambiguous multi-candidate receipt must route to pending_facts")
        }

        // Airline mileage SMS -> ordinary balance rejected, explicit expiry notice accepted (6A)
        let airlineSMS = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "中国南方航空", summary: "里程余额52000", amount: 52000, unit: .miles)
        if case .rejected(let r) = EvidenceGuard.validateFact(airlineSMS, source: smsSource) {
            #expect(r == "airline_mileage_sms_excluded")
        } else {
            Issue.record("Airline mileage SMS must be rejected")
        }

        let expirySource = SourceRecord(
            id: "s-csair-exp",
            kind: .messages,
            streamKey: "messages:default",
            senderId: "95539",
            receivedAt: "2026-12-25T02:08:00Z",
            rawText: "【南航】您尾号7382的会员卡有302里程将在2027-01-01零点到期。",
            blocks: [SourceBlock(id: "B1", author: "95539", quoted: false, text: "【南航】您尾号7382的会员卡有302里程将在2027-01-01零点到期。")]
        )
        let expiryFact = FactReadItem(
            src: "B1",
            category: .awardDelivered,
            polarity: .confirmed,
            issuer: "中国南方航空",
            summary: "南航302里程即将到期",
            quantity: 302,
            amount: 302,
            unit: .miles,
            expiresAt: "2027-01-01",
            rewardKind: .voucher
        )
        if case .grantEntitlements(let records) = EvidenceGuard.validateFact(expiryFact, source: expirySource) {
            #expect(records.count == 1)
            #expect(records[0].canonicalIssuer == "中国南方航空")
            #expect(records[0].expiresAt == "2027-01-01")
            #expect(records[0].state == .available)
        } else {
            Issue.record("Explicit airline mileage expiry SMS must create an expiring entitlement")
        }

        // Negation -> rejected
        let negated = FactReadItem(src: "B1", category: .enrollment, polarity: .negatedOrFailed, issuer: "招行", campaignName: "十元风暴", summary: "未成功报名")
        if case .rejected(let r) = EvidenceGuard.validateFact(negated, source: smsSource, match: .selected("o1")) {
            #expect(r == "negated_or_failed_no_positive_mutation")
        } else {
            Issue.record("Negated fact must be rejected")
        }

        // Future cutoffDate clamped to nil
        let clamped = EvidenceGuard.clampFutureCutoff(rawCutoff: "2026-12-31", receivedDate: CivilDate(year: 2026, month: 12, day: 15))
        #expect(clamped == nil)
        let validPast = EvidenceGuard.clampFutureCutoff(rawCutoff: "2026-12-12", receivedDate: CivilDate(year: 2026, month: 12, day: 15))
        #expect(validPast == CivilDate(year: 2026, month: 12, day: 12))

        // Poster QR: valid enrollment accepted, follow trap & NONE owner rejected
        let goodQR = PosterCodeAttribution(qrId: "QR1", purpose: .enrollment, ownerOffer: "周五加油", isPrimaryAction: true)
        if case .accepted(let entry) = EvidenceGuard.validatePosterCode(goodQR, source: smsSource) {
            #expect(entry.fromPoster == true)
            #expect(entry.value == "https://promo.bank.invalid/enroll?Act=1")
        } else {
            Issue.record("Valid enrollment QR must be accepted")
        }
        let trapQR = PosterCodeAttribution(qrId: "QR2", purpose: .follow, ownerOffer: "周五加油", isPrimaryAction: false)
        if case .rejected = EvidenceGuard.validatePosterCode(trapQR, source: smsSource) {
            // expected
        } else {
            Issue.record("Follow QR must be blocked")
        }
        let noneQR = PosterCodeAttribution(qrId: "QR1", purpose: .enrollment, ownerOffer: "NONE", isPrimaryAction: false)
        if case .rejected = EvidenceGuard.validatePosterCode(noneQR, source: smsSource) {
            // expected
        } else {
            Issue.record("NONE owner QR must be blocked")
        }
    }

    // MARK: - 11. FitEvaluator (Flat DNF + Kleene 3-Valued + fit_override) & OfferVisibility

    @Test("FitEvaluator prevents cross-card splicing, honors catalog_initialized & fit_override; OfferVisibility is dynamic")
    func testFitAndVisibility() {
        let holdings = [
            HoldingRecord(kind: .card, institution: "招行", name: "经典白", network: .unionpay, tier: .platinum, cardType: .credit, region: "北京"),
            HoldingRecord(kind: .card, institution: "建行", name: "龙卡全球支付", network: .visa, tier: .gold, cardType: .credit, region: "北京"),
        ]
        // Single-card conjunction: CMB + Visa -> must NOT splice CMB UnionPay + CCB Visa!
        let cmbVisa = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, network: .visa)])
        // The bank is represented but a missing product is unknown, not proof of exclusion.
        #expect(FitEvaluator.evaluate(predicate: cmbVisa, holdings: holdings, catalogInitialized: true) == .pending)

        // Missing bank: unknown before init, ineligible after init
        let bocOnly = FitPredicate(clauses: [SingleCardClause(bank: "中国银行", cardType: .credit)])
        #expect(FitEvaluator.evaluate(predicate: bocOnly, holdings: holdings, catalogInitialized: false) == .pending)
        #expect(FitEvaluator.evaluate(predicate: bocOnly, holdings: holdings, catalogInitialized: true) == .ineligible)

        // Invited condition -> pending, overridden to eligible via fit_override
        let invitedPred = FitPredicate(
            clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, minTier: .platinum, audience: .invited)],
            hasUnmodeledCondition: true
        )
        var offer = OfferRecord(issuer: "招行", title: "特邀礼", benefit: "返100", category: .taskCampaign, fitPredicate: invitedPred)
        #expect(FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: true) == .pending)
        offer.fitOverride = .eligible
        #expect(FitEvaluator.evaluate(offer: offer, holdings: holdings, catalogInitialized: true) == .eligible)

        #expect(OfferVisibility.includes(offer, scope: .discovery, holdings: holdings, catalogInitialized: true))
        offer.isDismissed = true
        #expect(!OfferVisibility.includes(offer, scope: .discovery, holdings: holdings, catalogInitialized: true))
    }

    // MARK: - 12. EntryNormalizer URL Dedup & Primary Ordering

    @Test("EntryNormalizer normalizes scheme/host, preserves path/query case, deduplicates text+QR & orders primary first")
    func testEntryNormalizer() {
        let textLink = OfferEntry(label: "短信链接", kind: .url, value: "HTTPS://Promo.Bank.Invalid/Enroll?ActId=AbC/", purpose: .lookup, fromPoster: false)
        let qrLink = OfferEntry(label: "海报报名二维码", kind: .url, value: "https://promo.bank.invalid/Enroll?ActId=AbC/", purpose: .enrollment, fromPoster: true)
        let refLink = OfferEntry(label: "规则页", kind: .url, value: "https://promo.bank.invalid/rules", purpose: .lookup, fromPoster: false)

        let merged = EntryNormalizer.mergeAndSort([refLink, textLink, qrLink])
        #expect(merged.count == 2)
        #expect(merged[0].purpose == .enrollment)
        #expect(merged[0].fromPoster == true)
        #expect(merged[0].value == "https://promo.bank.invalid/Enroll?ActId=AbC/") // Query string preserved verbatim!
        #expect(merged[1].value == "https://promo.bank.invalid/rules")
    }

    // MARK: - 13. 3-Trigger CalendarPlanner (Q1, Q2 & Quiet Hours)

    @Test("CalendarPlanner schedules 3 triggers, respects Q1 mute, Q2 must_grab & quiet hours")
    func testCalendarPlanner() throws {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let now = try #require(ISO8601Timestamp.date(from: "2026-12-10T02:00:00Z")) // 10:00 CST

        let profile = UserProfileRecord(quietStartHour: 23, quietEndHour: 8)
        let offer = OfferRecord(
            id: "o-drop",
            issuer: "招行",
            title: "周五10点抢券",
            benefit: "20元立减金",
            category: .timedDrop,
            deadline: "2026-12-20",
            planningRules: OfferPlanningRules(
                enrollmentMode: .manual,
                dropSchedule: DropSchedule(cadence: .daily, hour: 10, minute: 0, timezone: "Asia/Shanghai")
            )
        )
        let part = ParticipationRecord(
            offerId: offer.id,
            periodKey: "2026-12",
            trackingEnabled: true,
            reminderLevel: .mustGrab
        )
        let activeVoucher = EntitlementRecord(
            id: "v-1", family: .voucherInstance, issuer: "招行", title: "25元券", valueDisplay: "¥25",
            expiresAt: "2026-12-20", state: .available, muted: false
        )
        let mutedVoucher = EntitlementRecord(
            id: "v-muted", family: .voucherInstance, issuer: "招行", title: "静音券", valueDisplay: "¥10",
            expiresAt: "2026-12-20", state: .available, muted: true
        )

        // Mac gets wallet expiry (7d + 1d) for activeVoucher, zero for mutedVoucher, plus tracked & drops.
        let plan = CalendarPlanner.planReminders(
            offers: [offer], participations: [part], entitlements: [activeVoucher, mutedVoucher],
            profile: profile, now: now, horizonDays: 10, localTimeZone: tz
        )
        #expect(plan.filter { $0.targetRecordID == "v-1" }.count == 2)
        #expect(plan.filter { $0.targetRecordID == "v-muted" }.isEmpty)
        #expect(plan.contains { $0.kind == .timedDrop && $0.isMustGrab })
    }

    // MARK: - 14. AttachmentStore Atomic Write & SourceRepository Bounded Retries + Pending Facts

    @Test("AttachmentStore deduplicates by SHA-256; SourceRepository bounds .icloud retries & manages pending_facts")
    func testAttachmentStoreAndSourceRepository() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let store = try AttachmentStore(libraryRoot: tmpRoot)
        let bytes = Data("synthetic-poster-png-bytes".utf8)
        let ref1 = try store.store(data: bytes, ext: ".PNG", role: .poster, sourceId: "s1")
        let ref2 = try store.store(data: bytes, ext: "png", role: .poster, sourceId: "s2")
        #expect(ref1.sha256 == ref2.sha256)
        #expect(ref1.ext == "png")
        #expect(try store.readData(for: ref1) == bytes)

        let db = try DatabaseContainer(inMemory: true)
        let srcRepo = SourceRepository(container: db)
        let src = SourceRecord(
            id: "s-retry", kind: .messages, streamKey: "messages", upstreamId: "guid-1",
            attachmentRetryAttempts: 1, rawText: "含海报短信"
        )
        _ = try srcRepo.captureSource(src, cursorKey: LocalKVKey.streamLiveCursor("messages"), cursorValue: 42)
        #expect(try srcRepo.readCursor(key: LocalKVKey.streamLiveCursor("messages")) == 42)
        #expect(try srcRepo.listAttachmentRetrySources().count == 1)

        // Retry 2 still eligible -> attempt becomes 2; retry 3 transitions to exhausted (3) and exits queue!
        _ = try srcRepo.updateAttachmentRetry(sourceId: "s-retry", stillMissing: true)
        #expect(try srcRepo.listAttachmentRetrySources().count == 1)
        _ = try srcRepo.updateAttachmentRetry(sourceId: "s-retry", stillMissing: true)
        #expect(try srcRepo.listAttachmentRetrySources().isEmpty)

        // A real pending fact can be dismissed and restored, but not against a newer source revision.
        let updated = try #require(try srcRepo.fetchPendingSources().first)
        let target = try OfferRepository(container: db).insertOffer(.init(
            id: "o1", issuer: "招行", title: "消费礼", benefit: "10", category: .taskCampaign))
        let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed,
                                issuer: "招行", campaignName: "消费礼", summary: "已报名")
        _ = try srcRepo.commitFacts([.init(fact: fact, unresolved: [target])], source: updated)
        let pending = try #require(try srcRepo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undo = try srcRepo.receipts.dismissCampaignFact(sourceId: updated.id, pending: pending)
        _ = try srcRepo.updateAttachmentRetry(sourceId: updated.id, materializedHashes: ["later.png"])
        #expect(throws: WriteConflict.stale("receipt")) { try srcRepo.receipts.undoCampaignDismissal(undo) }
        #expect(try srcRepo.fetchSourcesWithPendingFacts().isEmpty)
    }
}
