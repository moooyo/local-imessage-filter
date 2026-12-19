import AppKit
import DealRadarCore
@testable import DealRadarMacUI
import SwiftUI
import XCTest

extension OffscreenSnapshotTests {
    func makeDiscoverySurfaceSnapshots(_ fixtures: WorkspaceSnapshotFixtures) throws -> [Snapshot] {
        let container = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: container)
        var offer = fixtures.offer
        offer.isFavorite = true
        offer.userNotes = "报名成功后保留截图；月底前核对到账。"
        offer.userFieldTimestamps = ["benefit": fixtures.timestamp]
        offer.evidence = [
            OfferEvidence(sourceId: "official-terms", kind: .official,
                          note: "名额有限，每人每期最多参加两次。", observedAt: fixtures.timestamp),
            OfferEvidence(sourceId: "community-update", kind: .community,
                          note: "周末已看到报名入口，部分门店不参加。", observedAt: fixtures.timestamp),
        ]
        _ = try offers.insertOffer(offer)
        let duplicate = try offers.insertOffer(OfferRecord(
            id: "snapshot-discovery-duplicate", issuer: offer.issuer, title: "周末餐饮立减补充说明",
            benefit: "单笔满 ¥100 减 ¥20", category: .directDiscount,
            publishedAt: fixtures.timestamp, createdAt: fixtures.timestamp
        ))
        let store = WorkspaceStore(container: container, fixedReferenceDate: fixtures.store.referenceDate)
        let issuerKey = IssuerRegistry.canonicalKey(for: offer.issuer)
        store.openInstitution(issuerKey)
        store.discoveryScope = .favorites
        store.discoveryFitMode = .all
        store.selectedIssuerFilters = [issuerKey]
        store.selectedCategoryFilters = [offer.category]
        let detail = try XCTUnwrap(store.offerDetail(offerId: offer.id))
        let sources = SourceRepository(container: container)
        _ = try sources.captureSource(SourceRecord(
            id: "snapshot-poster-terms", kind: .wxGroup, streamKey: "wxdb:group:fuel", senderId: "羊毛研究所",
            receivedAt: fixtures.timestamp, discoverStatus: .done, factStatus: .done,
            rawText: "每周五中石化加油满 200 返 20 元，每月最高返 60 元。",
            createdAt: fixtures.timestamp, updatedAt: fixtures.timestamp
        ), now: fixtures.timestamp)
        let posterOffer = try offers.insertOffer(OfferRecord(
            id: "snapshot-poster-offer", issuer: "北京银行", title: "12 月车主加油礼",
            benefit: "加油满 ¥200 返 ¥20，月上限 ¥60", category: .directDiscount,
            deadline: "2026-12-31", path: "中石化加油站扫码报名",
            entries: [OfferEntry(label: "复制报名链接", kind: .url, value: "https://example.invalid/bob-fuel",
                                 purpose: .enrollment, fromPoster: true)],
            evidence: [OfferEvidence(sourceId: "snapshot-poster-terms", kind: .official,
                                     note: "每周五中石化加油满 200 返 20 元，每月最高返 60 元。",
                                     observedAt: fixtures.timestamp)],
            publishedAt: fixtures.timestamp, createdAt: fixtures.timestamp
        ))
        let posterStore = WorkspaceStore(container: container, fixedReferenceDate: fixtures.day)
        let posterDetail = try XCTUnwrap(posterStore.offerDetail(offerId: posterOffer.id))

        let airlineStore = WorkspaceStore(container: container, fixedReferenceDate: fixtures.store.referenceDate)
        airlineStore.openInstitution("airchina")
        airlineStore.institutionSpace = .tracking

        let web = OfferEntry(label: "打开报名页", kind: .url,
                             value: "https://example.invalid/enroll", purpose: .enrollment)
        let miniProgram = OfferEntry(label: "通过小程序报名", kind: .url,
                                     value: "#小程序://示例报名/DEMO123", purpose: .enrollment)
        let poster = OfferEntry(label: "扫码报名", kind: .url,
                                 value: "poster", purpose: .enrollment, fromPoster: true)
        let passphrase = OfferEntry(label: "App 口令", kind: .passphrase,
                                     value: "SNAPSHOT-JOIN-123", purpose: .enrollment)
        let search = OfferEntry(label: "App 搜索词", kind: .passphrase,
                                 value: "周末餐饮", purpose: .lookup)
        let posterImage = try XCTUnwrap(NSImage(contentsOf: fixtures.posterURL))
        // Pre-warm the bounded poster cache so synchronous offscreen `cacheDisplay` snapshots render the image immediately.
        _ = PosterImageCache.cachedOrLoad(for: fixtures.posterURL, maxPixelSize: OfferPosterZoomSheet.maxPosterPixelSize)

        return [
            Snapshot("discovery-filter-header", width: 420, height: 92) {
                DiscoveryFilterHeaderView(store: store)
            },
            Snapshot("discovery-filter-sheet", width: 448, height: 540) {
                DiscoveryFilterSheetView(store: store)
            },
            Snapshot("institution-bank-switcher", width: 420, height: 58) {
                InstitutionSpaceSwitcherView(store: store)
            },
            Snapshot("institution-airline-switcher", width: 420, height: 58) {
                InstitutionSpaceSwitcherView(store: airlineStore)
            },
            Snapshot("offer-fit-sheet", width: 360, height: 245) {
                OfferFitSheet(detail: detail, onSelect: { _ in })
            },
            Snapshot("offer-edit-sheet", width: 460, height: 350) {
                OfferEditWithLockSheet(store: store, detail: detail)
            },
            Snapshot("offer-notes-sheet", width: 420, height: 250) {
                OfferNotesSheet(store: store, detail: detail)
            },
            Snapshot("offer-ai-summary-sheet", width: 430, height: 235) {
                OfferAISummarySheet(markdown: "周末消费满 ¥100 可立减 ¥20。\n每人每期最多参加两次，名额有限。",
                                    hasOriginal: true, onInspectOriginal: {})
            },
            Snapshot("offer-merge-split-sheet", width: 470, height: 420) {
                OfferMergeSplitSheet(store: store, detail: detail, mergeTargetId: duplicate.id,
                                     selectedSplitSourceIds: ["community-update"])
            },
            Snapshot("offer-poster-sheet", width: 1060, height: 732) {
                OfferPosterZoomSheet(store: posterStore, detail: posterDetail, posterURL: fixtures.posterURL)
            },
            Snapshot("offer-poster-zoomed", width: 1060, height: 732) {
                OfferPosterZoomSheet(store: posterStore, detail: posterDetail, posterURL: fixtures.posterURL, isZoomed: true)
            },
            Snapshot("entry-actions", width: 480, height: 220) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        EntrySplitActionControl(entry: web, prominent: true, onCopied: { _, _ in })
                        EntrySplitActionControl(entry: miniProgram, onCopied: { _, _ in })
                    }
                    HStack(spacing: 12) {
                        EntrySplitActionControl(entry: poster, onCopied: { _, _ in }, posterImageURL: fixtures.posterURL,
                                                onOpenPoster: {})
                        EntrySplitActionControl(entry: passphrase, onCopied: { _, _ in })
                        EntrySplitActionControl(entry: search, onCopied: { _, _ in })
                    }
                }
                .padding(16)
            },
            Snapshot("entry-web-qr", width: 250, height: 250) {
                EntryWebQRContent(value: web.value)
            },
            Snapshot("entry-poster-code", width: 400, height: 540) {
                EntryPosterCodeContent(poster: posterImage, onOpenPoster: {})
            },
            Snapshot("entry-link-web", width: 380, height: 390) {
                EntryLinkSheet(entry: web, campaignTitle: offer.title)
            },
            Snapshot("entry-link-mini-program", width: 380, height: 215) {
                EntryLinkSheet(entry: miniProgram, campaignTitle: offer.title)
            },
            Snapshot("entry-link-poster", width: 380, height: 215) {
                EntryLinkSheet(entry: poster, campaignTitle: offer.title)
            },
            Snapshot("entry-link-passphrase", width: 380, height: 215) {
                EntryLinkSheet(entry: passphrase, campaignTitle: offer.title)
            },
        ]
    }
}
