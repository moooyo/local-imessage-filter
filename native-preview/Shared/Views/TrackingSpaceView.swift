import DealRadarCore
import SwiftUI

/// One row per tracked campaign, ordered newest-added first, with unsettled prior periods inline.
public struct TrackedCampaignRowView: View {
    let row: TrackedCampaignRow

    public init(row: TrackedCampaignRow) {
        self.row = row
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                IssuerMarkView(issuer: row.offer.issuer)
                Text(row.offer.title)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                SemanticTag(
                    reminderLevelDisplay(row.currentParticipation.reminderLevel),
                    tone: row.currentParticipation.reminderLevel == .mustGrab ? .warning : .neutral
                )
            }

            Text(row.offer.benefit)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .monospacedDigit()

            HStack(spacing: 8) {
                Text(row.periodLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.secondary)
                Text(row.statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
                    .monospacedDigit()
            }

            if let prior = row.priorPeriodNote {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("\(prior.label) · \(prior.statusText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch row.statusCategory {
        case .needsEnrollment: return .orange
        case .claimable: return .green
        case .inProgress, .all: return .secondary
        }
    }
}

/// Filter bar for Tracking space.
public struct TrackingFilterBarView: View {
    @Binding var filter: TrackingStatusFilter

    public init(filter: Binding<TrackingStatusFilter>) {
        self._filter = filter
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TrackingStatusFilter.allCases) { item in
                    Button {
                        filter = item
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                    .tint(filter == item ? .accentColor : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

/// Detail surface for a tracked campaign, including in-place occurrence confirmation.
public struct TrackingDetailView: View {
    let store: SyntheticWorkspaceStore
    let offerId: String
    let onOpenOfferInDiscovery: ((String) -> Void)?

    @State private var errorMessage: String?

    public init(
        store: SyntheticWorkspaceStore,
        offerId: String,
        onOpenOfferInDiscovery: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.offerId = offerId
        self.onOpenOfferInDiscovery = onOpenOfferInDiscovery
    }

    public var body: some View {
        let rows = store.trackedCampaigns(filter: .all)
        Group {
            if let row = rows.first(where: { $0.offer.id == offerId }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        QuietCard {
                            HStack(spacing: 8) {
                                IssuerMarkView(issuer: row.offer.issuer)
                                Text(row.offer.issuer)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                SemanticTag(
                                    reminderLevelDisplay(row.currentParticipation.reminderLevel),
                                    tone: row.currentParticipation.reminderLevel == .mustGrab ? .warning : .neutral
                                )
                            }
                            Text(row.offer.title)
                                .font(.title3.weight(.semibold))
                            Text(row.offer.benefit)
                                .font(.subheadline)
                                .monospacedDigit()
                        }

                        QuietCard {
                            Text("当期进度 · \(row.periodLabel)")
                                .font(.subheadline.weight(.semibold))

                            Text(row.statusText)
                                .font(.subheadline)
                                .foregroundStyle(.primary)

                            if let occurrence = row.openOccurrence {
                                Divider()
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("手动报名场次：\(occurrence.periodLabel)")
                                            .font(.footnote.weight(.medium))
                                        Text(occurrence.deadlineLabel)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if occurrence.canConfirmNow {
                                        Button("记录本期报名") {
                                            do {
                                                try store.confirmOpenOccurrence(identity: occurrence.identity)
                                            } catch {
                                                errorMessage = error.localizedDescription
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.green)
                                    } else {
                                        SemanticTag("已报名", systemImage: "checkmark", tone: .positive)
                                    }
                                }
                            }

                            if let progress = row.headlineProgress {
                                Divider()
                                LabeledContent("最新进度", value: progress.label)
                                    .font(.footnote)
                                if let cutoff = progress.cutoffDate {
                                    LabeledContent("统计截止", value: cutoff.isoString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        if let prior = row.priorPeriodNote {
                            QuietCard {
                                Text("历史未结清周期")
                                    .font(.subheadline.weight(.semibold))
                                LabeledContent(prior.label, value: prior.statusText)
                                    .font(.footnote)
                            }
                        }

                        QuietCard {
                            HStack(spacing: 10) {
                                if let onOpenOfferInDiscovery {
                                    Button("在发现中查看原活动") {
                                        onOpenOfferInDiscovery(row.offer.id)
                                    }
                                    .buttonStyle(.bordered)
                                }

                                Button("停止跟踪", role: .destructive) {
                                    store.toggleTracking(offerId: row.offer.id)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    .padding(16)
                }
                .navigationTitle(row.offer.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            } else {
                ContentUnavailableView(
                    "请选择跟踪活动",
                    systemImage: "calendar.badge.checkmark",
                    description: Text("在列表中选择正在跟踪的活动以记录报名或查看周期进度。")
                )
            }
        }
        .alert("操作提示", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
