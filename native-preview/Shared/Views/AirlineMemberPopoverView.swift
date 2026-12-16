import DealRadarCore
import SwiftUI

/// Anchored popover for airline institution views & Wallet airline accounts.
/// Displays 3 independent units (redeemable miles, qualifying miles, qualifying segments),
/// tier expiry (`tierExpiresAt`), unit-filtered date-grouped validity timeline, stale-login banner,
/// and inline balance calibration.
public struct AirlineMemberPopoverView: View {
    public enum UnitFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case redeemable = "可兑换里程"
        case qualifying = "定级里程 / 航段"

        public var id: String { rawValue }
    }

    let store: SyntheticWorkspaceStore
    let institutionKey: String?
    let onOpenInWallet: ((String) -> Void)?

    @State private var selectedAccountId: String?
    @State private var unitFilter: UnitFilter = .all
    @State private var showCalibrationEditor = false
    @State private var calibrationInput = ""
    @State private var errorMessage: String?

    public init(
        store: SyntheticWorkspaceStore,
        institutionKey: String? = nil,
        onOpenInWallet: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.institutionKey = institutionKey
        self.onOpenInWallet = onOpenInWallet
    }

    public var body: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: institutionKey)
        let active = accounts.first(where: { $0.id == selectedAccountId }) ?? accounts.first

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "airplane.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("航司会员账户")
                    .font(.headline)
                Spacer()
                if accounts.count > 1, let current = active {
                    Picker("账户", selection: Binding(
                        get: { selectedAccountId ?? current.id },
                        set: { selectedAccountId = $0 }
                    )) {
                        ForEach(accounts) { acc in
                            Text(acc.entitlement.airlineMetadata.programName ?? acc.entitlement.title)
                                .tag(acc.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if let account = active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        headerSummary(account)
                        threeIndependentMetrics(account)
                        staleOrCalibrationBanner(account)
                        calibrationSection(account)
                        timelineSection(account)

                        if let onOpenInWallet {
                            Button {
                                onOpenInWallet(account.id)
                            } label: {
                                Label("在卡包中查看完整账户", systemImage: "creditcard")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(14)
                }
            } else {
                ContentUnavailableView(
                    "暂无已录入航司会籍",
                    systemImage: "airplane",
                    description: Text("可通过工具栏「+ → 账户 / 会籍」添加常旅客账户。")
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

    private func headerSummary(_ account: AirlineAccountProjection) -> some View {
        let meta = account.entitlement.airlineMetadata
        return HStack(spacing: 10) {
            IssuerMarkView(issuer: account.entitlement.issuer, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(meta.programName ?? account.entitlement.title)
                        .font(.subheadline.weight(.semibold))
                    if let num = meta.memberNumber, !num.isEmpty {
                        Text("· \(num)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                HStack(spacing: 8) {
                    if let tier = meta.eliteTier {
                        SemanticTag(tier, tone: .accent)
                    }
                    if let tierExp = meta.tierExpiresAt {
                        Text("会籍有效期至 \(tierExp.isoString)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            Spacer()
        }
    }

    private func threeIndependentMetrics(_ account: AirlineAccountProjection) -> some View {
        let meta = account.entitlement.airlineMetadata
        return HStack(spacing: 8) {
            metricBox(title: "可兑换里程", value: account.redeemableBalance.formattedString, tone: .primary)
            metricBox(
                title: "定级里程",
                value: meta.qualifyingMiles?.formattedString ?? "未记录",
                tone: .secondary
            )
            metricBox(
                title: "定级航段",
                value: meta.qualifyingSegments.map {
                    $0.formattedString.replacingOccurrences(of: "次", with: " 航段")
                } ?? "未记录",
                tone: .secondary
            )
        }
    }

    private func metricBox(title: String, value: String, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tone)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func staleOrCalibrationBanner(_ account: AirlineAccountProjection) -> some View {
        let meta = account.entitlement.airlineMetadata
        if meta.sessionNeedsReauth {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("航司登录已过期，当前展示上次官方快照")
                        .font(.caption.weight(.semibold))
                    Text("过期快照的到期与定级事件已暂停计入待办与「按到期」，重新登录后自动恢复。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if meta.redeemableBatchesPendingVerification {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("可兑换里程已手动校准，旧到期批次待下次官方核验")
                        .font(.caption.weight(.semibold))
                    Text("定级里程与定级航段事件保持独立，不受手动校准影响。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func calibrationSection(_ account: AirlineAccountProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("余额校准")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(showCalibrationEditor ? "收起" : "校准可兑换里程") {
                    if !showCalibrationEditor {
                        let current = NSDecimalNumber(decimal: account.redeemableBalance.decimalValue).doubleValue
                        calibrationInput = String(format: "%.0f", current)
                    }
                    showCalibrationEditor.toggle()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if showCalibrationEditor {
                HStack(spacing: 8) {
                    TextField("输入当前可兑换里程", text: $calibrationInput)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") {
                        let cleaned = calibrationInput.replacingOccurrences(of: ",", with: "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let val = Double(cleaned), val >= 0 else {
                            errorMessage = "请输入有效的非负里程数值。"
                            return
                        }
                        do {
                            try store.calibrateBalance(entitlementId: account.id, newBalance: val)
                            showCalibrationEditor = false
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private func timelineSection(_ account: AirlineAccountProjection) -> some View {
        let filteredEvents = account.validityEvents.filter { ev in
            switch unitFilter {
            case .all: return true
            case .redeemable: return ev.kind == .redeemableExpiry
            case .qualifying: return ev.kind == .qualification
            }
        }
        let groupedDates = Array(Set(filteredEvents.map(\.localDate))).sorted()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("到期与定级时间线")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("指标", selection: $unitFilter) {
                    ForEach(UnitFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 230)
            }

            if groupedDates.isEmpty {
                Text("当前筛选下暂无已核验的到期或定级变动事件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(groupedDates, id: \.self) { day in
                    let dayEvents = filteredEvents.filter { $0.localDate == day }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(day.isoString)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        ForEach(dayEvents, id: \.identity.stableID) { ev in
                            HStack(alignment: .top, spacing: 8) {
                                SemanticTag(
                                    ev.kind == .redeemableExpiry ? "可兑换" : "定级",
                                    tone: ev.kind == .redeemableExpiry ? .warning : .accent
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ev.detailSummary)
                                        .font(.footnote.weight(.medium))
                                        .monospacedDigit()
                                    Text("提醒计划：提前 7 天、1 天\(ev.isMuted ? "（已静音）" : "")")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }
}
