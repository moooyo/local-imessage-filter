import DealRadarCore
@testable import DealRadarMacUI
import SwiftUI
import XCTest

extension OffscreenSnapshotTests {
    func makeSettingsAndPendingSnapshots(_ fixtures: WorkspaceSnapshotFixtures) throws -> [Snapshot] {
        let timestamp = fixtures.timestamp
        let day = fixtures.store.referenceDate
        let container = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: container)
        let sources = SourceRepository(container: container)
        let wallet = WalletRepository(container: container)
        let candidates = try [("dining", "餐饮"), ("travel", "出行")].map { key, name in
            try offers.insertOffer(OfferRecord(
                id: "snapshot-enrollment-\(key)", issuer: "招商银行", title: "冬日加赠 · \(name)挑战",
                benefit: "消费满 3 笔加赠 500 积分", category: .taskCampaign,
                planningRules: OfferPlanningRules(enrollmentMode: .manual, enrollmentCycle: .monthly,
                                                  enrollmentDeadline: "2026-12-31"),
                publishedAt: timestamp, createdAt: timestamp
            ))
        }
        try wallet.saveHolding(HoldingRecord(
             id: "snapshot-enrollment-card", kind: .card, institution: "招商银行", name: "经典白金卡",
             network: .unionpay, cardType: .credit, last4: "1234", createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)

        let original = "【招商银行】您已成功报名 12 月冬日加赠活动，回执未注明餐饮或出行挑战。"
        let source = try sources.captureSource(SourceRecord(
            id: "snapshot-enrollment-sms", kind: .messages, streamKey: "snapshot:sms", senderId: "95555",
            receivedAt: timestamp, discoverStatus: .done, rawText: original,
            blocks: [SourceBlock(id: "B1", author: "招商银行", text: original)],
            createdAt: timestamp, updatedAt: timestamp
        ), now: timestamp)
        let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行",
                                campaignName: "12 月冬日加赠", summary: "已成功报名 12 月冬日加赠活动", period: "2026-12")
        let commit = try sources.commitFacts([.init(fact: fact, unresolved: candidates)], source: source, now: timestamp)
        XCTAssertEqual(commit.queued, 1)
        let flagged = try sources.flagSourceError(id: source.id, category: .mergeOrRoutingError,
                                                 note: "应保留餐饮和出行两个候选活动", now: timestamp)
        let store = WorkspaceStore(container: container, fixedReferenceDate: day)
        let receipt = try XCTUnwrap(store.pendingProjection().receipts.first)
        XCTAssertEqual(Set(receipt.pendingFact.candidateOfferIds), Set(candidates.map(\.id)))
        XCTAssertEqual(store.flaggedErrorCounts().sms, 1)

        let emptyStore = WorkspaceStore(container: try DatabaseContainer(inMemory: true), fixedReferenceDate: day)
        XCTAssertTrue(emptyStore.pendingProjection().isEmpty)

        var preferences = AIRuntimePreferences.defaultLocal
        preferences.remoteBackfillEnabled = true
        preferences.remoteBaseURLString = "https://example.invalid/v1"
        preferences.remoteModel = "example-backfill"
        let remotePreferences = preferences

        return [
            Snapshot("pending-empty", width: 420, height: 480) {
                PendingPanelView(store: emptyStore, onSelectOffer: { _ in }, onSelectEntitlement: { _ in }, onClose: {})
                    .background(DRColor.sheetBackground)
            },
            Snapshot("pending-enrollment-receipt", width: 420, height: 520) {
                PendingPanelView(store: store, initialReceiptID: receipt.id,
                                 onSelectOffer: { _ in }, onSelectEntitlement: { _ in }, onClose: {})
                    .background(DRColor.sheetBackground)
            },
            Snapshot("settings-consumed-jsonl", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(.consumed), initialState: .flaggedJSONL,
                                  onOpenOffer: { _ in })
            },
            Snapshot("settings-consumed-error-editor", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(.consumed), initialState: .editingSourceError(flagged),
                                  onOpenOffer: { _ in })
            },
            Snapshot("settings-export-markdown-preview", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(.walletExport), initialState: .exportPreview(.markdown),
                                  onOpenOffer: { _ in }, onOpenAI: {}, onOpenManualCreate: { _ in })
            },
            Snapshot("settings-export-json-preview", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(.walletExport), initialState: .exportPreview(.json),
                                  onOpenOffer: { _ in }, onOpenAI: {}, onOpenManualCreate: { _ in })
            },
            Snapshot("settings-sources-remote-backfill", width: 1080, height: 760, usesNativeWindowToolbar: true) {
                SettingsSplitView(store: store, activeTab: .constant(.sources), initialState: .remoteBackfill(remotePreferences),
                                  onOpenOffer: { _ in })
            },
        ]
    }
}
