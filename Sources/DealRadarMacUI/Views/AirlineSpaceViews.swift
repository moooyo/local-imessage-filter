import DealRadarCore
import DealRadarMacEngine
import SwiftUI

/// Dedicated list column for `卡包 → 航司会籍` (Decision D1 & D3).
/// Shows connected airline memberships with balance, expiry status, and session health;
/// when empty, surfaces the 11 built-in airlines directly for 1-click official login onboarding.
public struct AirlineMembershipsListColumnView: View {
    @Bindable var store: WorkspaceStore
    let scrollbarGutter: CGFloat
    let onStartOnboarding: (String) -> Void
    let onOpenConnectPicker: () -> Void
    let onOpenManualCreate: () -> Void
    let onRefreshAccount: ((String) -> Void)?
    let onReauthenticateAccount: ((String) -> Void)?

    @State private var confirmDeleteAccount: AirlineAccountProjection?

    public init(
        store: WorkspaceStore,
        scrollbarGutter: CGFloat,
        onStartOnboarding: @escaping (String) -> Void,
        onOpenConnectPicker: @escaping () -> Void,
        onOpenManualCreate: @escaping () -> Void,
        onRefreshAccount: ((String) -> Void)? = nil,
        onReauthenticateAccount: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.scrollbarGutter = scrollbarGutter
        self.onStartOnboarding = onStartOnboarding
        self.onOpenConnectPicker = onOpenConnectPicker
        self.onOpenManualCreate = onOpenManualCreate
        self.onRefreshAccount = onRefreshAccount
        self.onReauthenticateAccount = onReauthenticateAccount
    }

    public var body: some View {
        let accounts = store.airlineAccounts(forInstitutionKey: store.selectedInstitutionKey)

        VStack(spacing: 0) {
            if !accounts.isEmpty {
                headerStrip(accounts: accounts)
                Rectangle().fill(DRColor.line).frame(height: 1)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(accounts) { account in
                            AirlineMembershipListRowView(
                                account: account,
                                store: store,
                                isSelected: store.selectedAirlineEntitlementId == account.id,
                                onSelect: {
                                    store.selectedAirlineEntitlementId = account.id
                                },
                                onRefresh: onRefreshAccount.map { fn in { fn(account.id) } },
                                onReauthenticate: onReauthenticateAccount.map { fn in { fn(account.id) } },
                                onRequestDelete: { confirmDeleteAccount = account }
                            )
                            .padding(.horizontal, 10)
                        }
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 20)
                    .drStableLegacyScrollbar()
                }
                .drStableLegacyScrollViewport(trailingContentMargin: scrollbarGutter)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .clipped()
                .contentMargins(.trailing, scrollbarGutter, for: .scrollContent)
                .id("wallet-airlines:\(store.selectedInstitutionKey ?? "all")")
                .onAppear {
                    ensureSelectionIfNeeded(in: accounts)
                }
                .onChange(of: accounts.map(\.id)) { _, _ in
                    ensureSelectionIfNeeded(in: accounts)
                }
            } else {
                emptyAirlineConnectList
            }
        }
        .confirmationDialog(
            "移除航司会员账户？",
            isPresented: Binding(
                get: { confirmDeleteAccount != nil },
                set: { if !$0 { confirmDeleteAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let account = confirmDeleteAccount {
                Button("移入回收站并清除登录态", role: .destructive) {
                    confirmDeleteAccount = nil
                    Task {
                        try? await store.deleteAirlineAccount(entitlementId: account.id)
                    }
                }
            }
        } message: {
            Text("会籍与里程账户将成对移入回收站（30 天内可恢复），并立即清除本机钥匙串中的官网登录凭证。")
        }
    }

    private func headerStrip(accounts: [AirlineAccountProjection]) -> some View {
        let staleCount = accounts.filter(\.entitlement.airlineMetadata.sessionNeedsReauth).count
        let isRefreshingAll = store.runtime?.isRefreshingAllAirlines ?? false
        let loggedInCount = accounts.filter { store.hasSavedAirlineCredential($0.id) }.count

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("已连接 \(accounts.count) 家航司")
                    .font(DRFont.footnoteStrong)
                    .foregroundStyle(DRColor.ink)
                    .monospacedDigit()
                if staleCount > 0 {
                    Text("\(staleCount) 家需重新登录")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.gold)
                        .monospacedDigit()
                }
            }

            Spacer(minLength: 4)

            if store.runtime != nil && loggedInCount > 0 {
                Button(isRefreshingAll ? "同步中…" : "全部刷新") {
                    Task { await store.refreshAllAirlineAccounts() }
                }
                .buttonStyle(.drCompactNeutral)
                .disabled(isRefreshingAll)
            }

            Button {
                onOpenConnectPicker()
            } label: {
                Label("连接航司", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.drCompactPrimary)
            .accessibilityIdentifier("wallet.airlines.connect")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var emptyAirlineConnectList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("连接航司官网")
                        .font(DRFont.sheetTitle)
                        .foregroundStyle(DRColor.ink)
                    Text("点击航司即打开内置官网登录，自动同步会员等级、可用里程与到期批次；取消登录不留空账户。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 142), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(AirlineMileageCatalog.pickerPresets) { preset in
                        Button {
                            onStartOnboarding(preset.issuerName)
                        } label: {
                            HStack(spacing: 9) {
                                IssuerMarkView(issuer: preset.issuerName, size: 28, cornerRadius: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(preset.displayName)
                                        .font(DRFont.footnoteStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .lineLimit(1)
                                    Text(preset.displaySubtitle)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.7)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    // 12th tile completes the 2x6 grid cleanly for non-builtin airlines or hotel memberships.
                    Button(action: onOpenManualCreate) {
                        HStack(spacing: 9) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(DRColor.hover)
                                    .frame(width: 28, height: 28)
                                Image(systemName: "plus")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DRColor.accent)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text("其他会籍")
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Text("手动录入")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DRColor.paper.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(DRColor.line, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Text("内置支持 \(AirlineMileageCatalog.pickerPresets.count) 家航司常旅客官网直连，凭证仅保存在本机 Mac 钥匙串。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .clipped()
    }

    private func ensureSelectionIfNeeded(in accounts: [AirlineAccountProjection]) {
        if let current = store.selectedAirlineEntitlementId,
           accounts.contains(where: { $0.id == current }) {
            return
        }
        store.selectedAirlineEntitlementId = accounts.first?.id
    }
}

private struct AirlineMembershipListRowView: View {
    let account: AirlineAccountProjection
    let store: WorkspaceStore
    let isSelected: Bool
    let onSelect: () -> Void
    let onRefresh: (() -> Void)?
    let onReauthenticate: (() -> Void)?
    let onRequestDelete: () -> Void

    @State private var isHovered = false

    private var canonicalIssuer: String {
        IssuerRegistry.canonicalName(for: account.entitlement.issuer)
    }

    private var preset: AirlineMileageProgramPreset? {
        AirlineMileageCatalog.preset(for: canonicalIssuer)
    }

    private var meta: AirlineMetadata {
        account.entitlement.airlineMetadata
    }

    private var isRefreshing: Bool {
        store.isAirlineRefreshing(account.id)
    }

    private static let nearTermExpiryWindowDays = 90

    private var upcomingRedeemableExpiry: (event: AirlineValidityEvent, days: Int)? {
        guard let event = account.validityEvents.first(where: {
            $0.kind == .redeemableExpiry && $0.localDate >= store.referenceDate
        }) else {
            return nil
        }
        let days = civilDaysBetween(store.referenceDate, event.localDate)
        guard days <= Self.nearTermExpiryWindowDays else { return nil }
        return (event, days)
    }

    private var displayTitle: String {
        preset?.displayName ?? canonicalIssuer
    }

    var body: some View {
        let subtitleParts: [String] = {
            var list: [String] = []
            if let sub = preset?.displaySubtitle, !sub.isEmpty, sub != displayTitle {
                list.append(sub)
            } else if let prog = meta.programName ?? preset?.programName, prog != displayTitle {
                list.append(prog)
            }
            if let tier = meta.eliteTier, !tier.isEmpty { list.append(tier) }
            if let member = meta.memberNumber, !member.isEmpty { list.append(member) }
            return list
        }()

        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    IssuerMarkView(issuer: canonicalIssuer, size: 30, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(displayTitle)
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(DRColor.ink)
                            .lineLimit(1)
                        if !subtitleParts.isEmpty {
                            Text(subtitleParts.joined(separator: " · "))
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(formattedMilesBalance)
                            .font(DRFont.bodyStrong)
                            .foregroundStyle(meta.sessionNeedsReauth ? DRColor.dim : DRColor.ink)
                            .monospacedDigit()
                            .lineLimit(1)
                        Text(preset?.unitLabel ?? "里程")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                    }
                }

                HStack(spacing: 6) {
                    statusBadge
                    Spacer(minLength: 4)
                    if isRefreshing {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("同步中…")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                    } else if let refreshed = meta.lastRefreshedAt {
                        Text(shortSyncStamp(refreshed))
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? DRColor.tint : (isHovered ? DRColor.hover : DRColor.paper),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? DRColor.accent.opacity(0.45) : DRColor.line, lineWidth: isSelected ? 1 : 0.6)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            if let onRefresh, store.hasSavedAirlineCredential(account.id), !meta.sessionNeedsReauth {
                Button { onRefresh() } label: {
                    Label("立即刷新余额", systemImage: "arrow.clockwise")
                }
            }
            if let onReauthenticate {
                Button { onReauthenticate() } label: {
                    Label(meta.sessionNeedsReauth ? "重新登录官网…" : "官网登录 / 续签…", systemImage: "key.horizontal")
                }
            }
            Divider()
            Button(role: .destructive, action: onRequestDelete) {
                Label("移入回收站…", systemImage: "trash")
            }
        }
    }

    private var formattedMilesBalance: String {
        let value = NSDecimalNumber(decimal: account.redeemableBalance.decimalValue).doubleValue
        return Int(value.rounded()).formatted(.number.grouping(.automatic))
    }

    @ViewBuilder
    private var statusBadge: some View {
        if meta.sessionNeedsReauth {
            SemanticTag("需重新登录", tone: .warning)
        } else if let upcoming = upcomingRedeemableExpiry {
            let exp = upcoming.event
            let days = upcoming.days
            let tone: SemanticTag.Tone = days <= 30 ? .warning : .neutral
            let amountText = exp.redeemableMiles.map {
                let n = NSDecimalNumber(decimal: $0.decimalValue).doubleValue
                return "\(Int(n.rounded()).formatted(.number.grouping(.automatic)))"
            } ?? ""
            let verb = exp.isRollingActivityExpiry ? "保活截止" : "到期"
            let dateLabel = exp.localDate.year != store.referenceDate.year
                ? "\(exp.localDate.year)年\(exp.localDate.month)月\(exp.localDate.day)日"
                : "\(exp.localDate.month)月\(exp.localDate.day)日"
            let dateText = days <= 30 ? "\(max(days, 0)) 天内\(verb)" : "\(dateLabel)\(verb)"
            SemanticTag(amountText.isEmpty ? dateText : "\(amountText) · \(dateText)", tone: tone)
        } else if !store.hasSavedAirlineCredential(account.id) {
            SemanticTag("未登录官网", tone: .neutral)
        }
    }

    private func civilDaysBetween(_ start: CivilDate, _ end: CivilDate) -> Int {
        let tz = TimeZone(identifier: "Asia/Shanghai") ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        guard let d1 = start.date(in: tz.identifier),
              let d2 = end.date(in: tz.identifier) else {
            return 999
        }
        return cal.dateComponents([.day], from: d1, to: d2).day ?? 999
    }

    private func shortSyncStamp(_ iso: String) -> String {
        guard let date = ISO8601Timestamp.date(from: iso) else { return "" }
        let tz = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let civil = CalendarPlanner.civilDate(of: date, in: tz)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let comps = cal.dateComponents([.hour, .minute], from: date)
        let hhmm = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
        return civil == store.referenceDate ? "今天 \(hhmm)" : "\(civil.month)/\(civil.day) \(hhmm)"
    }
}

/// Reusable 11-airline quick-connect modal sheet (Decision D3).
public struct AirlineConnectPickerSheet: View {
    let store: WorkspaceStore
    let onSelectPreset: (AirlineMileageProgramPreset, AirlineAccountProjection?) -> Void
    let onManualFallback: () -> Void
    @Environment(\.dismiss) private var dismiss

    public init(
        store: WorkspaceStore,
        onSelectPreset: @escaping (AirlineMileageProgramPreset, AirlineAccountProjection?) -> Void,
        onManualFallback: @escaping () -> Void
    ) {
        self.store = store
        self.onSelectPreset = onSelectPreset
        self.onManualFallback = onManualFallback
    }

    public var body: some View {
        let existingByKey: [String: AirlineAccountProjection] = Dictionary(
            store.airlineAccounts(forInstitutionKey: nil).map {
                (IssuerRegistry.canonicalKey(for: $0.entitlement.issuer), $0)
            },
            uniquingKeysWith: { first, _ in first }
        )

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "airplane.circle.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(DRColor.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("连接航司官网")
                        .font(DRFont.sheetTitle)
                        .foregroundStyle(DRColor.ink)
                    Text("选择航司后直接打开内置官网登录，识别结果确认后自动建账并存入本机钥匙串。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(.drCompactNeutral)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            Divider().overlay(DRColor.line)

            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 185), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(AirlineMileageCatalog.pickerPresets) { preset in
                        let key = IssuerRegistry.canonicalKey(for: preset.issuerName)
                        let existing = existingByKey[key]
                        Button {
                            dismiss()
                            onSelectPreset(preset, existing)
                        } label: {
                            HStack(spacing: 10) {
                                IssuerMarkView(issuer: preset.issuerName, size: 32, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.displayName)
                                        .font(DRFont.bodyStrong)
                                        .foregroundStyle(DRColor.ink)
                                        .lineLimit(1)
                                    Text(preset.displaySubtitle)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                if let existing {
                                    if existing.entitlement.airlineMetadata.sessionNeedsReauth {
                                        SemanticTag("需续签", tone: .warning)
                                    } else {
                                        SemanticTag("已连接", tone: .positive)
                                    }
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(DRColor.dim)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(DRColor.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(DRColor.line, lineWidth: 0.7)
                            }
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    // 12th tile completes the 3x4 grid cleanly for non-builtin airlines or hotel memberships.
                    Button {
                        dismiss()
                        onManualFallback()
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(DRColor.hover)
                                    .frame(width: 32, height: 32)
                                Image(systemName: "plus")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DRColor.accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("其他会籍")
                                    .font(DRFont.bodyStrong)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                Text("手动录入")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DRColor.page.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(DRColor.line, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(18)
            }

            Divider().overlay(DRColor.line)

            HStack {
                Image(systemName: "lock.shield")
                    .font(.system(size: 12))
                    .foregroundStyle(DRColor.dim)
                Text("登录凭证仅保存在本机 Mac 钥匙串，不经过任何第三方服务器。")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
        }
        .frame(width: 640, height: 404)
        .drOpaqueSheetSurface()
    }
}
