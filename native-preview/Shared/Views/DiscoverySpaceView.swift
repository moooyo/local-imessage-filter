import DealRadarCore
import SwiftUI

/// Three-line Discovery offer row matching the approved information hierarchy.
public struct DiscoveryOfferRowView: View {
    let summary: OfferSummary

    public init(summary: OfferSummary) {
        self.summary = summary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Line 1: Institution + discreet saved/tracked marks + eligibility status
            HStack(spacing: 6) {
                IssuerMarkView(issuer: summary.offer.issuer)
                Text(summary.offer.issuer)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                if summary.offer.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("已收藏")
                }
                if summary.isTracked {
                    SemanticTag("跟踪中", tone: .accent)
                }

                Spacer(minLength: 4)
                FitStatusBadge(status: summary.fitStatus)
            }

            // Line 2: Concrete value including caps/limits
            Text(summary.offer.benefit)
                .font(.headline)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)

            // Line 3: Critical condition + imminent action deadline
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(summary.conditionSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(summary.deadlineDisplay)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(summary.openOccurrence?.canConfirmNow == true ? Color.orange : Color.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
    }
}

/// Discovery list controls shared across Mac and iPhone.
public struct DiscoveryFilterHeaderView: View {
    @Binding var scope: DiscoveryScope
    @Binding var includeIneligible: Bool
    let institutionName: String?
    let onClearInstitution: (() -> Void)?

    public init(
        scope: Binding<DiscoveryScope>,
        includeIneligible: Binding<Bool>,
        institutionName: String? = nil,
        onClearInstitution: (() -> Void)? = nil
    ) {
        self._scope = scope
        self._includeIneligible = includeIneligible
        self.institutionName = institutionName
        self.onClearInstitution = onClearInstitution
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("范围", selection: $scope) {
                ForEach(DiscoveryScope.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                if let institutionName {
                    HStack(spacing: 4) {
                        Text("机构：\(institutionName)")
                            .font(.caption.weight(.medium))
                        if let onClearInstitution {
                            Button {
                                onClearInstitution()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除机构筛选")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }

                Spacer(minLength: 4)

                if scope == .discovery {
                    Toggle("显示不适用", isOn: $includeIneligible)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Offer Detail reading view wired directly to `RewardsWorkspaceContract`.
public struct OfferDetailView: View {
    let store: SyntheticWorkspaceStore
    let offerId: String

    @State private var showOfficialEvidence = false
    @State private var entryPreviewAlert: OfferEntry?
    @State private var errorMessage: String?

    public init(store: SyntheticWorkspaceStore, offerId: String) {
        self.store = store
        self.offerId = offerId
    }

    public var body: some View {
        Group {
            if let detail = store.offerDetail(offerId: offerId) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        headerSection(detail)
                        primaryActionBar(detail)
                        eligibilitySection(detail)
                        rulesAndEntriesSection(detail)
                        evidenceSection(detail)
                    }
                    .padding(16)
                }
                .navigationTitle(detail.offer.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            } else {
                ContentUnavailableView(
                    "请选择活动",
                    systemImage: "sparkles",
                    description: Text("在列表中点选一项活动以查看资格、细则与跟踪操作。")
                )
            }
        }
        .alert("合成入口预览", isPresented: Binding(
            get: { entryPreviewAlert != nil },
            set: { if !$0 { entryPreviewAlert = nil } }
        )) {
            Button("知道了", role: .cancel) { entryPreviewAlert = nil }
        } message: {
            if let entry = entryPreviewAlert {
                Text("不会自动打开外部链接或代为报名。\n示例地址：\(entry.value)")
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

    private func headerSection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            HStack(spacing: 8) {
                IssuerMarkView(issuer: detail.offer.issuer)
                Text(detail.offer.issuer)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                SemanticTag(offerCategoryDisplay(detail.offer.category), tone: .neutral)
                Spacer()
                FitStatusBadge(status: detail.fitStatus)
            }

            Text(detail.offer.benefit)
                .font(.title3.weight(.semibold))
                .monospacedDigit()

            Text(detail.offer.title)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Label(detail.periodDisplay, systemImage: "calendar")
                Label(detail.deadlineDisplay, systemImage: "clock")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
    }

    private func primaryActionBar(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            HStack(spacing: 10) {
                Button {
                    store.toggleTracking(offerId: detail.offer.id)
                } label: {
                    Label(
                        detail.isTracked ? "停止跟踪" : "加入跟踪",
                        systemImage: detail.isTracked ? "checkmark.circle.fill" : "plus.circle"
                    )
                    .frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(detail.isTracked ? .secondary : .accentColor)

                Button {
                    store.toggleFavorite(offerId: detail.offer.id)
                } label: {
                    Label(
                        detail.offer.isFavorite ? "已收藏" : "收藏",
                        systemImage: detail.offer.isFavorite ? "star.fill" : "star"
                    )
                    .frame(minHeight: 32)
                }
                .buttonStyle(.bordered)
            }

            if detail.isTracked {
                Text("当前跟踪状态：\(reminderLevelDisplay(detail.reminderLevel))（首次加入跟踪默认关闭提醒）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Working tracked action: confirm specific open tracked manual occurrence in place.
            if let occurrence = detail.openOccurrence {
                Divider()
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("本期场次：\(occurrence.periodLabel)")
                            .font(.subheadline.weight(.medium))
                        Text(
                            occurrence.canConfirmNow
                                ? "已跟踪且开放报名（\(occurrence.deadlineLabel)）"
                                : "已记录本期报名，后续场次保持独立"
                        )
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
        }
    }

    private func eligibilitySection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            Text("资格判断")
                .font(.subheadline.weight(.semibold))
            LabeledContent("匹配卡片", value: detail.matchedHoldingsSummary)
                .font(.subheadline)
            Text(detail.eligibilityExplanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func rulesAndEntriesSection(_ detail: OfferDetailProjection) -> some View {
        QuietCard {
            Text("规则与入口")
                .font(.subheadline.weight(.semibold))

            if !detail.conditionSummary.isEmpty {
                LabeledContent("关键条件", value: detail.conditionSummary)
                    .font(.footnote)
            }
            if let cadence = detail.offer.cadence {
                LabeledContent("参与频次", value: cadence)
                    .font(.footnote)
            }
            if let path = detail.offer.path {
                LabeledContent("参与路径", value: path)
                    .font(.footnote)
            }

            if !detail.offer.entries.isEmpty {
                Divider()
                ForEach(detail.offer.entries, id: \.self) { entry in
                    Button {
                        entryPreviewAlert = entry
                    } label: {
                        HStack {
                            Image(systemName: "arrow.up.right.square")
                            Text(entry.label)
                            Spacer()
                            Text("仅示例")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func evidenceSection(_ detail: OfferDetailProjection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !detail.officialEvidence.isEmpty {
                QuietCard {
                    DisclosureGroup("官方原文（默认折叠）", isExpanded: $showOfficialEvidence) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(detail.officialEvidence, id: \.dedupKey) { item in
                                Text(item.note)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .padding(.top, 6)
                            }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                }
            }

            if !detail.communityEvidence.isEmpty {
                QuietCard {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .foregroundStyle(.orange)
                        Text("社区反馈（与官方条款分离）")
                            .font(.subheadline.weight(.semibold))
                    }
                    ForEach(detail.communityEvidence, id: \.dedupKey) { item in
                        Text(item.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
