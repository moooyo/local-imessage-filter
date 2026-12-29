import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class CardSpendNoticeTests: XCTestCase {
    private let today = CivilDate(year: 2026, month: 12, day: 20)

    func testManualNoticeSeparatesTheCalculationAndPreservesFullRuleUntilEdited() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: container)
        let card = try repo.saveHolding(.init(kind: .card, institution: "中信银行", name: "测试卡"))
        let store = WorkspaceStore(container: container, fixedReferenceDate: today)
        var draft = CardSpendNoticeDraft()
        draft.calculation = "  1,000 × 10 = ¥10,000  "
        XCTAssertNil(draft.notice)
        draft.lines = [" 每月 1,000 里程 ", "  ", "每 10 元积 1 里程", ""]
        let notice = try XCTUnwrap(draft.notice)
        let saved = try store.createManualEntitlement(
            issuer: "其他银行", title: "南航里程", valueDisplay: "", family: .standingPrivilege,
            holdingId: card.id, expiresAt: nil, credentialCode: nil, initialPoints: nil, spendNotice: notice
        )
        XCTAssertEqual(saved.issuer, card.institution)
        XCTAssertTrue(saved.valueDisplay.contains("¥10,000"))
        XCTAssertTrue(saved.isFieldLocked("value_display"))
        let group = try XCTUnwrap(store.walletCardGroups(statusFilter: .current, institutionKey: nil).first)
        let section = try XCTUnwrap(group.spendNotices.first)
        XCTAssertEqual(section.notice.items.map(\.label), ["每月上限", "累积规则"])
        XCTAssertEqual(section.notice.items.map(\.text), ["每月 1,000 里程", "每 10 元积 1 里程"])
        XCTAssertEqual(section.notice.calculation, "1,000 × 10 = ¥10,000")
        XCTAssertFalse(store.walletCardTodoSummary(for: card.id).hasTodo)
        XCTAssertTrue(store.walletExpiryRows().isEmpty)
        let summary = try XCTUnwrap(store.linkedAirlineEarningCards(forIssuer: "中国南方航空").first)
        XCTAssertTrue(summary.rateSummary.contains("1,000 里程"))
        XCTAssertFalse(summary.rateSummary.contains("¥10,000"))

        let updated = try repo.updateEntitlementFields(entitlementId: saved.id, patch: .init(valueDisplay: "规则已变更"), basedOn: saved)
        XCTAssertNil(updated.rewardMetadata.cardSpendNotice)
        store.reload()
        XCTAssertTrue(store.walletCardGroups().first?.spendNotices.isEmpty == true)
    }

    func testOnlyCurrentExplicitlyLinkedCardRulesAppearWithoutGuessingFromText() throws {
        let container = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: container)
        let card = try repo.saveHolding(.init(kind: .card, institution: "中国农业银行", name: "联名卡"))
        let other = try repo.saveHolding(.init(kind: .card, institution: card.institution, name: card.name))
        let account = try repo.saveHolding(.init(kind: .account, institution: card.institution, name: "账户"))
        let notice = CardSpendNotice(items: [.init(label: "指定商户", text: "同一账户月限 3,000 分")], references: [
            OfferEntry(label: "积分细则", kind: .url, value: "https://example.invalid/rules", purpose: .reference)
        ])
        func rule(_ title: String, expires: String? = nil, state: EntitlementState = .available,
                  note: CardSpendNotice? = nil) -> EntitlementRecord {
            EntitlementRecord(family: .standingPrivilege, issuer: card.institution, title: title,
                              valueDisplay: "① 每月 3,000 分\n② 约 ¥3,000", linkedHoldingIds: [card.id, account.id],
                              expiresAt: expires, rewardMetadata: RewardMetadata(cardSpendNotice: note), state: state)
        }
        let active = rule("积分上限", note: notice)
        _ = try repo.grantEntitlements([
            active, rule("文本权益"), rule("国航里程", expires: today.addingDays(-1).isoString, note: notice),
            rule("空白", note: .init(items: [])), rule("待发放", state: .promised, note: notice)
        ])
        let store = WorkspaceStore(container: container, fixedReferenceDate: today)
        XCTAssertTrue(store.linkedAirlineEarningCards(forIssuer: "中国国航").isEmpty)
        let groups = store.walletCardGroups(statusFilter: .current, institutionKey: nil)
        XCTAssertEqual(groups.first { $0.id == card.id }?.spendNotices.map(\.notice), [notice])
        XCTAssertEqual(groups.first { $0.id == other.id }?.spendNotices.count, 0)
        XCTAssertEqual(groups.first { $0.id == account.id }?.spendNotices.count, 0)
        XCTAssertThrowsError(try store.createManualEntitlement(
            issuer: card.institution, title: "错误绑定", valueDisplay: "", family: .standingPrivilege,
            holdingId: account.id, expiresAt: nil, credentialCode: nil, initialPoints: nil, spendNotice: notice
        ))
        try repo.softDeleteEntitlement(id: active.id)
        store.reload()
        XCTAssertTrue(store.walletCardGroups(statusFilter: .current, institutionKey: nil).flatMap(\.spendNotices).isEmpty)
    }
}
