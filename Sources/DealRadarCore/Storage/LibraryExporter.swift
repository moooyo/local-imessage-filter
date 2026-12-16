import Foundation
import GRDB

/// Local read-only JSON and Markdown exporter for active personal library records (F5).
/// Exports active non-deleted offers, participations, wallet entitlements, and holdings only.
public enum LibraryExporter {
    public struct ExportSnapshot: Codable, Equatable, Sendable {
        public let exportedAt: String
        public let offers: [OfferRecord]
        public let participations: [ParticipationRecord]
        public let entitlements: [EntitlementRecord]
        public let holdings: [HoldingRecord]

        public init(
            exportedAt: String,
            offers: [OfferRecord],
            participations: [ParticipationRecord],
            entitlements: [EntitlementRecord],
            holdings: [HoldingRecord]
        ) {
            self.exportedAt = exportedAt
            self.offers = offers
            self.participations = participations
            self.entitlements = entitlements
            self.holdings = holdings
        }
    }

    public static func buildSnapshot(
        container: DatabaseContainer,
        now: String = ISO8601Timestamp.string()
    ) throws -> ExportSnapshot {
        try container.writer.read { db in
            let offers = try OfferRecord
                .filter(Column("deleted_at") == nil)
                .order(sql: "julianday(published_at) DESC, id ASC")
                .fetchAll(db)
            let participations = try ParticipationRecord
                .filter(sql: "offer_id NOT IN (SELECT id FROM offers WHERE deleted_at IS NOT NULL)")
                .order(Column("period_key").desc, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
            let rawEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc, Column("id").asc)
                .fetchAll(db)
            let entitlements = WalletRepository.sortProjectedEntitlements(
                WalletRepository.projectVoucherGroups(rawEntitlements)
            )
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("canonical_institution").asc, Column("name").asc, Column("id").asc)
                .fetchAll(db)

            return ExportSnapshot(
                exportedAt: now,
                offers: offers,
                participations: participations,
                entitlements: entitlements,
                holdings: holdings
            )
        }
    }

    public static func exportJSON(
        container: DatabaseContainer,
        now: String = ISO8601Timestamp.string()
    ) throws -> String {
        let snapshot = try buildSnapshot(container: container, now: now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    public static func exportMarkdown(
        container: DatabaseContainer,
        now: String = ISO8601Timestamp.string()
    ) throws -> String {
        let snapshot = try buildSnapshot(container: container, now: now)
        let offersByID = Dictionary(uniqueKeysWithValues: snapshot.offers.map { ($0.id, $0) })
        let holdingsByID = Dictionary(uniqueKeysWithValues: snapshot.holdings.map { ($0.id, $0) })

        var lines: [String] = [
            "# Rewards Filter Library Export",
            "",
            "Exported at: `\(snapshot.exportedAt)`",
            "",
            "## Discovery Offers (\(snapshot.offers.count))",
            "",
        ]

        if snapshot.offers.isEmpty {
            lines.append("_None_")
            lines.append("")
        } else {
            for offer in snapshot.offers {
                var tags: [String] = [offer.category.rawValue]
                if offer.isFavorite { tags.append("favorite") }
                if offer.isManual { tags.append("manual") }
                if offer.isDismissed { tags.append("dismissed") }
                lines.append("- **\(offer.issuer) · \(offer.title)** — \(offer.benefit) (`\(tags.joined(separator: ", "))`)")
                if let deadline = offer.deadline, !deadline.isEmpty {
                    lines.append("  - Deadline: \(deadline)")
                }
                if let cadence = offer.cadence, !cadence.isEmpty {
                    lines.append("  - Cadence: \(cadence)")
                }
                if let notes = offer.userNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    lines.append("  - Notes: \(notes)")
                }
                let changes = offer.changeHistory
                if !changes.isEmpty {
                    let rendered = changes.map { "\($0.field): \($0.previous) -> \($0.current) (\($0.changedAt))" }
                        .joined(separator: "; ")
                    lines.append("  - Changes: \(rendered)")
                }
            }
            lines.append("")
        }

        lines.append("## Tracking Participations (\(snapshot.participations.count))")
        lines.append("")
        if snapshot.participations.isEmpty {
            lines.append("_None_")
            lines.append("")
        } else {
            for part in snapshot.participations {
                let offerLabel: String
                if let offer = offersByID[part.offerId] {
                    offerLabel = "\(offer.issuer) · \(offer.title)"
                } else {
                    offerLabel = part.offerId
                }
                let holdingSuffix = part.subjectHoldingId
                    .flatMap { holdingsByID[$0] }
                    .map { " [\($0.canonicalInstitution) \($0.name)]" } ?? ""
                lines.append("- **\(offerLabel)**\(holdingSuffix) · Period `\(part.periodKey)` · Enrollment `\(part.enrollmentState.rawValue)` · Tracking `\(part.trackingEnabled ? "on" : "off")` · Reminders `\(part.reminderLevel.rawValue)`")
                if let latest = BalanceCalculator.headlineProgressSnapshot(from: part.logs) {
                    let valPart = latest.value.map { " (\($0.formattedString))" } ?? ""
                    let cutoffPart = latest.cutoffDate.map { " · as of \($0.isoString)" } ?? ""
                    lines.append("  - Latest Progress: \(latest.label)\(valPart)\(cutoffPart)")
                }
            }
            lines.append("")
        }

        lines.append("## Wallet Entitlements (\(snapshot.entitlements.count))")
        lines.append("")
        if snapshot.entitlements.isEmpty {
            lines.append("_None_")
            lines.append("")
        } else {
            for ent in snapshot.entitlements {
                lines.append("- **\(ent.issuer) · \(ent.title)** — \(ent.valueDisplay) (`\(ent.family.rawValue)`, `\(ent.state.rawValue)`)")
                if let exp = ent.expiresAt, !exp.isEmpty {
                    lines.append("  - Expires: \(exp)")
                }
                if let code = ent.credentialCode, !code.isEmpty {
                    lines.append("  - Code: `\(code)`")
                }
            }
            lines.append("")
        }

        lines.append("## Holdings & Cards (\(snapshot.holdings.count))")
        lines.append("")
        if snapshot.holdings.isEmpty {
            lines.append("_None_")
            lines.append("")
        } else {
            for holding in snapshot.holdings {
                var attrs: [String] = [holding.kind.rawValue]
                if let cardType = holding.cardType { attrs.append(cardType.rawValue) }
                if let network = holding.network { attrs.append(network.rawValue) }
                if let tier = holding.tier { attrs.append(tier.rawValue) }
                if let last4 = holding.last4, !last4.isEmpty { attrs.append("*\(last4)") }
                if let region = holding.region, !region.isEmpty { attrs.append(region) }
                lines.append("- **\(holding.canonicalInstitution) · \(holding.name)** (`\(attrs.joined(separator: ", "))`)")
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
