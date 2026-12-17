import DealRadarCore
import DealRadarMacUI
import Foundation

/// Synthetic preview alias backed directly by the production `WorkspaceStore` and shared `DealRadarMacUI` views,
/// initialized against a strictly disposable in-memory `DatabaseContainer` seeded with `SyntheticWorkspaceFixtures`.
public typealias SyntheticWorkspaceStore = WorkspaceStore

public extension WorkspaceStore {
    convenience init() {
        let seeded = Self.makeSyntheticSeededRepositories()
        self.init(
            container: seeded.0,
            runtime: nil,
            libraryRootURL: nil,
            isSyntheticPreview: true,
            fixedReferenceDate: SyntheticWorkspaceFixtures.referenceDate,
            timeZone: TimeZone(identifier: "Asia/Shanghai"),
            catalog: SyntheticWorkspaceFixtures.makeDisplayCatalog(),
            sidebarBankKeysOverride: SyntheticWorkspaceFixtures.sidebarBankKeys,
            sidebarAirlineKeysOverride: SyntheticWorkspaceFixtures.sidebarAirlineKeys,
            initialSelection: (
                offerId: SyntheticWorkspaceFixtures.OfferID.market,
                trackedOfferId: SyntheticWorkspaceFixtures.OfferID.market,
                walletRowId: "\(SyntheticWorkspaceFixtures.HoldingID.cmbClassic)::\(SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)"
            ),
            resetHandler: { Self.makeSyntheticSeededRepositories() }
        )
    }

    convenience init(container: DatabaseContainer) {
        self.init(
            container: container,
            runtime: nil,
            libraryRootURL: nil,
            isSyntheticPreview: true,
            fixedReferenceDate: SyntheticWorkspaceFixtures.referenceDate,
            timeZone: TimeZone(identifier: "Asia/Shanghai"),
            catalog: SyntheticWorkspaceFixtures.makeDisplayCatalog(),
            sidebarBankKeysOverride: SyntheticWorkspaceFixtures.sidebarBankKeys,
            sidebarAirlineKeysOverride: SyntheticWorkspaceFixtures.sidebarAirlineKeys,
            initialSelection: (
                offerId: SyntheticWorkspaceFixtures.OfferID.market,
                trackedOfferId: SyntheticWorkspaceFixtures.OfferID.market,
                walletRowId: "\(SyntheticWorkspaceFixtures.HoldingID.cmbClassic)::\(SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)"
            ),
            resetHandler: { Self.makeSyntheticSeededRepositories() }
        )
    }

    private static func makeSyntheticSeededRepositories() -> (DatabaseContainer, OfferRepository, WalletRepository, SourceRepository) {
        do {
            let container = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: container)
            let walletRepo = WalletRepository(container: container)
            let sourceRepo = SourceRepository(container: container)
            try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)
            return (container, offerRepo, walletRepo, sourceRepo)
        } catch {
            fatalError("Failed to initialize synthetic in-memory preview database: \(error)")
        }
    }
}
