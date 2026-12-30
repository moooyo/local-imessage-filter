import DealRadarAI
import DealRadarCore
import DealRadarMacEngine
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

// MARK: - Middle Column: Travel Lookup List View (1A + 2A)

public struct TravelLookupListColumnView: View {
    @Bindable var store: WorkspaceStore
    let scrollbarGutter: CGFloat
    let onOpenImport: (TravelBenefitKind, TravelProgramRecord?) -> Void

    public init(
        store: WorkspaceStore,
        scrollbarGutter: CGFloat = 12,
        onOpenImport: @escaping (TravelBenefitKind, TravelProgramRecord?) -> Void
    ) {
        self.store = store
        self.scrollbarGutter = scrollbarGutter
        self.onOpenImport = onOpenImport
    }

    public var body: some View {
        let groups = store.filteredTravelLookupGroups()
        let issuers = store.travelLookupIssuers(kind: store.travelLookupKind)
        let hasAnyForKind = store.travelPrograms.contains { $0.kind == store.travelLookupKind }
        let hasTrainStations: Bool = {
            if store.travelLookupKind == .transfer {
                return store.travelTransfers.contains { $0.stationKind == .trainStation }
            }
            return store.travelLounges.contains { $0.stationKind == .trainStation }
        }()

        VStack(spacing: 0) {
            // 1. Top kind switcher (`接送机` | `贵宾厅`)
            HStack(spacing: 8) {
                Picker("出行权益类型", selection: $store.travelLookupKind) {
                    ForEach(TravelBenefitKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)

            // 2. Reverse-lookup search bar (city / airport / IATA / district)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DRColor.dim)
                TextField(
                    "速查搜索",
                    text: $store.travelLookupQuery,
                    prompt: Text(
                        store.travelLookupKind == .transfer
                            ? "城市、机场、三字码或区域（如 上海 PVG 徐汇）"
                            : "城市、机场、航站楼或厅名（如 浦东 T2 餐食）"
                    )
                )
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(DRFont.callout)
                .accessibilityIdentifier("travel.searchField")

                if !store.travelLookupQuery.isEmpty {
                    Button {
                        store.travelLookupQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DRColor.dim)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            // 3. Bank & station kind filter pills
            if !issuers.isEmpty || hasTrainStations {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterPill(
                            title: "全部银行",
                            isSelected: store.travelLookupIssuerKey == nil
                        ) {
                            store.travelLookupIssuerKey = nil
                        }
                        ForEach(issuers, id: \.key) { item in
                            filterPill(
                                title: item.name,
                                isSelected: store.travelLookupIssuerKey == item.key
                            ) {
                                store.travelLookupIssuerKey = store.travelLookupIssuerKey == item.key ? nil : item.key
                            }
                        }
                        if hasTrainStations {
                            Rectangle()
                                .fill(DRColor.line)
                                .frame(width: 1, height: 14)
                                .padding(.horizontal, 2)
                            ForEach(TravelStationKind.allCases) { stKind in
                                filterPill(
                                    title: stKind.title,
                                    isSelected: store.travelLookupStationKind == stKind
                                ) {
                                    store.travelLookupStationKind = store.travelLookupStationKind == stKind ? nil : stKind
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 8)
            }

            Rectangle().fill(DRColor.line).frame(height: 1)

            // 4. Grouped reverse-lookup results or empty state
            if groups.isEmpty {
                if !hasAnyForKind {
                    WorkspaceEmptyStateView(
                        title: store.travelLookupKind == .transfer ? "尚未导入接送机规则" : "尚未导入贵宾厅列表",
                        message: "支持上传 PDF、Excel (.xlsx)、CSV、粘贴文本或截图，自动整理为城市/机场速查表。",
                        systemImage: store.travelLookupKind == .transfer ? "car.side" : "airplane.departure",
                        actionTitle: "导入\(store.travelLookupKind.title)规则",
                        action: { onOpenImport(store.travelLookupKind, nil) }
                    )
                } else {
                    WorkspaceEmptyStateView(
                        title: "没有匹配的\(store.travelLookupKind.title)记录",
                        message: "试试换个城市、三字码（如 PVG/PEK）或清除筛选。",
                        systemImage: "magnifyingglass",
                        actionTitle: "清除筛选",
                        action: {
                            store.travelLookupQuery = ""
                            store.travelLookupIssuerKey = nil
                            store.travelLookupStationKind = nil
                        }
                    )
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: group.stationKind == .airport ? "airplane" : "tram.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DRColor.dim)
                                Text(verbatim: group.headerTitle)
                                    .font(DRFont.footnoteStrong)
                                    .foregroundStyle(DRColor.ink)
                                    .lineLimit(1)
                                if group.countryRegion != "中国内地" {
                                    Text(verbatim: group.countryRegion)
                                        .font(DRFont.caption)
                                        .foregroundStyle(DRColor.dim)
                                }
                                Spacer(minLength: 4)
                                Text(verbatim: "\(group.rows.count) 项")
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, idx == 0 ? 10 : 16)
                            .padding(.bottom, 5)

                            ForEach(group.rows) { row in
                                TravelLookupRowView(
                                    row: row,
                                    isSelected: store.selectedTravelEntryId == row.id,
                                    onSelect: {
                                        store.selectedTravelEntryId = row.id
                                    }
                                )
                                .padding(.horizontal, 8)
                            }
                        }
                    }
                    .padding(.bottom, 20)
                    .drStableLegacyScrollbar()
                }
                .drStableLegacyScrollViewport(trailingContentMargin: scrollbarGutter)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .clipped()
                .contentMargins(.trailing, scrollbarGutter, for: .scrollContent)
                .id("travel-list:\(store.travelLookupKind.rawValue)")
                .onAppear {
                    ensureSelectionIfNeeded(in: groups)
                }
                .onChange(of: store.travelLookupKind) { _, _ in
                    store.travelLookupIssuerKey = nil
                    store.travelLookupStationKind = nil
                    let next = store.filteredTravelLookupGroups()
                    store.selectedTravelEntryId = next.first?.rows.first?.id
                }
            }
        }
    }

    private func ensureSelectionIfNeeded(in groups: [TravelStationLookupGroup]) {
        if let current = store.selectedTravelEntryId,
           groups.contains(where: { $0.rows.contains(where: { $0.id == current }) }) {
            return
        }
        store.selectedTravelEntryId = groups.first?.rows.first?.id
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(DRFont.captionStrong)
                .foregroundStyle(isSelected ? Color.white : DRColor.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isSelected ? DRColor.solid : DRColor.hover, in: Capsule())
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
    }
}

private struct TravelLookupRowView: View {
    let row: TravelLookupMatchRow
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            IssuerMarkView(issuer: row.program.issuer, size: 28, cornerRadius: 7)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: row.program.programName)
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let badge = row.balanceBadges.first {
                        SemanticTag(badge, tone: .positive)
                    } else if let provider = row.program.provider, !provider.isEmpty {
                        Text(verbatim: provider)
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .lineLimit(1)
                    }
                }

                switch row.payload {
                case .transfer(let transfer):
                    let areaPreview = transfer.supportedAreas.isEmpty
                        ? (transfer.notes ?? "详见通用接送规则")
                        : "覆盖：\(transfer.supportedAreas.prefix(5).joined(separator: "、"))\(transfer.supportedAreas.count > 5 ? " 等\(transfer.supportedAreas.count)区" : "")"
                    Text(verbatim: areaPreview)
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if let km = transfer.distanceLimitKm ?? row.program.rules.defaultDistanceLimitKm {
                            compactChip("≤ \(km) km")
                        }
                        if let lead = transfer.bookingLeadTime ?? row.program.rules.bookingLeadTime {
                            compactChip(lead)
                        }
                        if !transfer.excludedAreas.isEmpty {
                            compactChip("不含 \(transfer.excludedAreas.prefix(2).joined(separator: "/"))", tone: .warning)
                        }
                    }

                case .lounge(let lounge):
                    let titleParts = [lounge.terminal, lounge.loungeName].compactMap { $0 }.filter { !$0.isEmpty }
                    Text(verbatim: titleParts.joined(separator: " · "))
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.ink)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if lounge.securityArea != .unknown {
                            compactChip(lounge.securityArea.title, tone: .accent)
                        }
                        if let dom = lounge.domesticOrInternational {
                            compactChip(dom)
                        }
                        if let firstFeature = lounge.features.first {
                            compactChip(firstFeature)
                        }
                        if let hours = lounge.openHours {
                            compactChip(hours)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(
            DRRowHoverBackground(
                isSelected: isSelected,
                selectedFill: DRColor.tint,
                hoverFill: DRColor.hover,
                cornerRadius: 11,
                highContrastBorderColor: DRColor.accent.opacity(0.6)
            )
        )
        .onTapGesture(perform: onSelect)
    }

    private func compactChip(_ text: String, tone: SemanticTag.Tone = .neutral) -> some View {
        Text(verbatim: text)
            .font(DRFont.caption)
            .foregroundStyle(
                tone == .accent ? DRColor.accent : (tone == .warning ? DRColor.gold : DRColor.dim)
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                tone == .accent ? DRColor.tint : (tone == .warning ? DRColor.sand : DRColor.hover),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .lineLimit(1)
    }
}

// MARK: - Right Column: Travel Lookup Editorial Detail View

public struct TravelLookupDetailView: View {
    let store: WorkspaceStore
    let entryId: String
    let onOpenImport: (TravelBenefitKind, TravelProgramRecord?) -> Void
    let onSelectEntry: (String) -> Void

    @Environment(\.isCompactDetail) private var envIsCompact
    @State private var measuredCompact = false
    @State private var showLinkSheet = false
    @State private var confirmDelete = false
    @State private var errorMessage: String?

    private var isCompact: Bool { envIsCompact || measuredCompact }

    public init(
        store: WorkspaceStore,
        entryId: String,
        onOpenImport: @escaping (TravelBenefitKind, TravelProgramRecord?) -> Void,
        onSelectEntry: @escaping (String) -> Void
    ) {
        self.store = store
        self.entryId = entryId
        self.onOpenImport = onOpenImport
        self.onSelectEntry = onSelectEntry
    }

    public var body: some View {
        let compact = envIsCompact || measuredCompact
        Group {
            if let row = store.travelLookupRow(id: entryId) {
                let program = row.program
                let linkedHoldings = store.travelLinkedHoldings(for: program)
                let linkedEntitlements = store.travelLinkedEntitlements(for: program)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        RecordIdentityHeaderView(
                            issuer: "\(program.canonicalIssuer) · \(program.displayTitle)",
                            subtitle: programSubtitle(program: program, linkedHoldings: linkedHoldings),
                            onTapIssuer: {
                                store.openInstitution(IssuerRegistry.canonicalKey(for: program.issuer))
                            },
                            leading: {
                                IssuerMarkView(issuer: program.issuer, size: 40, cornerRadius: 10)
                            }
                        )

                        switch row.payload {
                        case .transfer(let transfer):
                            transferDetailBody(
                                transfer: transfer,
                                program: program,
                                linkedHoldings: linkedHoldings,
                                linkedEntitlements: linkedEntitlements
                            )
                        case .lounge(let lounge):
                            loungeDetailBody(
                                lounge: lounge,
                                program: program,
                                linkedHoldings: linkedHoldings,
                                linkedEntitlements: linkedEntitlements
                            )
                        }

                        // Quick management bar
                        HStack(spacing: 8) {
                            Button("关联卡片与权益") { showLinkSheet = true }
                                .buttonStyle(.drCompactNeutral)
                            Button("更新 / 补传规则") { onOpenImport(program.kind, program) }
                                .buttonStyle(.drCompactNeutral)
                            Spacer()
                            Button("删除此渠道", role: .destructive) { confirmDelete = true }
                                .buttonStyle(.drCompactNeutral)
                                .foregroundStyle(DRColor.danger)
                        }

                        if let filename = program.sourceFilename {
                            Text(verbatim: "最近导入来源：\(filename) · 更新于 \(String(program.updatedAt.prefix(10)))")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 36)
                    .padding(.top, 18)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .drStableLegacyScrollbar()
                }
                .drStableDetailScroll(resetID: entryId)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
                .background(DRColor.paper)
                .sheet(isPresented: $showLinkSheet) {
                    TravelProgramLinkSheet(store: store, program: program)
                }
                .confirmationDialog("删除「\(program.programName)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("确认删除", role: .destructive) {
                        do {
                            try store.deleteTravelProgram(id: program.id)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将移除该渠道下全部已导入的\(program.kind.title)覆盖记录，不会影响卡包内的卡片和权益余额。")
                }
            } else {
                WorkspaceEmptyStateView(
                    title: "选择一条速查结果查看完整规则",
                    message: "支持按城市、机场、三字码或区域实时反查各家银行的贵宾厅和接送机覆盖范围。",
                    systemImage: "map"
                )
                .background(DRColor.paper)
            }
        }
        .environment(\.isCompactDetail, compact)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 360 }) { next in
            if measuredCompact != next { measuredCompact = next }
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

    // MARK: - Transfer Detail Body

    @ViewBuilder
    private func transferDetailBody(
        transfer: TravelTransferEntryRecord,
        program: TravelProgramRecord,
        linkedHoldings: [HoldingRecord],
        linkedEntitlements: [EntitlementRecord]
    ) -> some View {
        let rules = program.rules
        let stationDisplay = transfer.stationName.contains(transfer.city)
            ? transfer.stationName
            : "\(transfer.city) · \(transfer.stationName)"

        VStack(alignment: .leading, spacing: 6) {
            Text("接送机覆盖范围")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DRColor.dim)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: stationDisplay)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(DRColor.ink)
                if let code = transfer.stationCode {
                    SemanticTag(code, tone: .accent)
                }
                SemanticTag(transfer.stationKind.title, tone: .neutral)
                if transfer.countryRegion != "中国内地" {
                    SemanticTag(transfer.countryRegion, tone: .neutral)
                }
            }
        }

        // Supported Areas Card
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("支持区域")
                    .font(DRFont.bodyStrong)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                if let km = transfer.distanceLimitKm ?? rules.defaultDistanceLimitKm {
                    SemanticTag("免费里程 ≤ \(km) 公里", tone: .positive)
                }
            }

            if transfer.supportedAreas.isEmpty {
                Text(verbatim: transfer.notes ?? "未单独列出行政区，请以里程上限及通用规则为准。")
                    .font(DRFont.callout)
                    .foregroundStyle(DRColor.dim)
            } else {
                TravelChipFlowLayout(spacing: 6) {
                    ForEach(transfer.supportedAreas, id: \.self) { area in
                        Text(verbatim: area)
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if !transfer.excludedAreas.isEmpty {
                Rectangle().fill(DRColor.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    Text("不含 / 不支持区域")
                        .font(DRFont.footnoteStrong)
                        .foregroundStyle(DRColor.gold)
                    TravelChipFlowLayout(spacing: 6) {
                        ForEach(transfer.excludedAreas, id: \.self) { area in
                            Text(verbatim: area)
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.gold)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .drElevatedCard(cornerRadius: 14)

        // Structured Rules KV Card
        let vehicles = transfer.vehicleTypes.isEmpty ? rules.vehicleTypes : transfer.vehicleTypes
        let leadTime = transfer.bookingLeadTime ?? rules.bookingLeadTime
        let distance = transfer.distanceLimitKm ?? rules.defaultDistanceLimitKm
        let ruleRows: [(String, String)] = [
            distance.map { ("免费里程上限", "\($0) 公里") },
            vehicles.isEmpty ? nil : ("支持车型", vehicles.joined(separator: " / ")),
            leadTime.map { ("预约时效", $0) },
            rules.freeWaitMinutes.map { ("免费等候", "\($0) 分钟") },
            (transfer.surchargeNote ?? rules.overageFee).map { ("超距 / 加价", $0) },
            rules.cancellationPolicy.map { ("取消规则", $0) },
            rules.pointsCostNote.map { ("扣点说明", $0) },
            transfer.notes.map { ("站点备注", $0) },
        ].compactMap { $0 }

        if !ruleRows.isEmpty || !rules.extraNotes.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(ruleRows.enumerated()), id: \.offset) { idx, pair in
                    EditorialKVRow(
                        pair.0,
                        value: pair.1,
                        showBottomDivider: idx < ruleRows.count - 1 || !rules.extraNotes.isEmpty
                    )
                }
                if !rules.extraNotes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("补充规则")
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                        ForEach(rules.extraNotes, id: \.self) { note in
                            Text(verbatim: "• \(note)")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.ink)
                        }
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .drElevatedCard(cornerRadius: 14)
        }

        // Linked Wallet Cards & Live Balances prioritized above sibling stations (4A)
        walletLinksCard(program: program, holdings: linkedHoldings, entitlements: linkedEntitlements)

        // Peer stations in same bank program
        let siblings = store.travelTransfers.filter { $0.programId == program.id && $0.id != transfer.id }
        if !siblings.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text(verbatim: "该渠道支持的其他站点 · \(siblings.count)")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ForEach(siblings.prefix(8)) { other in
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    Button {
                        onSelectEntry("transfer::\(other.id)")
                    } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: "\(other.city) · \(other.stationName)")
                                .font(DRFont.body)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let code = other.stationCode {
                                Text(verbatim: code)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .drElevatedCard(cornerRadius: 14)
        }
    }

    // MARK: - Lounge Detail Body

    @ViewBuilder
    private func loungeDetailBody(
        lounge: TravelLoungeEntryRecord,
        program: TravelProgramRecord,
        linkedHoldings: [HoldingRecord],
        linkedEntitlements: [EntitlementRecord]
    ) -> some View {
        let rules = program.rules
        let stationTitle = [lounge.stationName, lounge.stationCode.map { "(\($0))" }, lounge.terminal]
            .compactMap { $0 }
            .joined(separator: " ")

        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: stationTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DRColor.dim)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: lounge.loungeName)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DRColor.ink)
                if lounge.securityArea != .unknown {
                    SemanticTag(lounge.securityArea.title, tone: .accent)
                }
                if let dom = lounge.domesticOrInternational {
                    SemanticTag(dom, tone: .neutral)
                }
            }
        }

        let kvRows: [(String, String)] = [
            ("城市 / 地区", lounge.countryRegion == "中国内地" ? lounge.city : "\(lounge.countryRegion) · \(lounge.city)"),
            ("站点类型", lounge.stationKind.title),
            lounge.terminal.map { ("航站楼 / 区域", $0) },
            lounge.locationDetail.map { ("具体位置", $0) },
            lounge.openHours.map { ("营业时间", $0) },
            (lounge.guestRule ?? rules.guestPolicy).map { ("携伴规则", $0) },
            rules.pointsCostNote.map { ("扣点说明", $0) },
            rules.bookingLeadTime.map { ("预约要求", $0) },
            lounge.notes.map { ("备注", $0) },
        ].compactMap { $0 }

        VStack(spacing: 0) {
            ForEach(Array(kvRows.enumerated()), id: \.offset) { idx, pair in
                EditorialKVRow(
                    pair.0,
                    value: pair.1,
                    showBottomDivider: idx < kvRows.count - 1 || !lounge.features.isEmpty || !rules.extraNotes.isEmpty
                )
            }
            if !lounge.features.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("服务设施与特色")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    TravelChipFlowLayout(spacing: 6) {
                        ForEach(lounge.features, id: \.self) { feat in
                            Text(verbatim: feat)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !rules.extraNotes.isEmpty {
                if !lounge.features.isEmpty { Rectangle().fill(DRColor.line).frame(height: 1) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("渠道通用规则")
                        .font(DRFont.caption)
                        .foregroundStyle(DRColor.dim)
                    ForEach(rules.extraNotes, id: \.self) { note in
                        Text(verbatim: "• \(note)")
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.ink)
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .drElevatedCard(cornerRadius: 14)

        // Linked Wallet Cards & Live Balances prioritized above sibling lounges (4A)
        walletLinksCard(program: program, holdings: linkedHoldings, entitlements: linkedEntitlements)

        // Same station other lounges
        let sameStation = store.travelLounges.filter {
            $0.programId == program.id && $0.id != lounge.id && $0.stationName == lounge.stationName
        }
        if !sameStation.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text(verbatim: "本站点其他可用贵宾厅 · \(sameStation.count)")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ForEach(sameStation.prefix(8)) { other in
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    Button {
                        onSelectEntry("lounge::\(other.id)")
                    } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: [other.terminal, other.loungeName].compactMap { $0 }.joined(separator: " · "))
                                .font(DRFont.body)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if other.securityArea != .unknown {
                                Text(verbatim: other.securityArea.title)
                                    .font(DRFont.caption)
                                    .foregroundStyle(DRColor.dim)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .drElevatedCard(cornerRadius: 14)
        }
    }

    // MARK: - Wallet Card & Live Entitlement Links (4A)

    @ViewBuilder
    private func walletLinksCard(
        program: TravelProgramRecord,
        holdings: [HoldingRecord],
        entitlements: [EntitlementRecord]
    ) -> some View {
        if !holdings.isEmpty || !entitlements.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text("关联卡包卡片与剩余权益")
                        .font(DRFont.bodyStrong)
                        .foregroundStyle(DRColor.ink)
                    Spacer()
                    Button("管理关联") { showLinkSheet = true }
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.accent)
                        .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ForEach(holdings, id: \.id) { card in
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    Button {
                        store.openHolding(id: card.id, fromTitle: "出行速查")
                    } label: {
                        HStack(spacing: 10) {
                            IssuerMarkView(issuer: card.institution, size: 22, cornerRadius: 6)
                            Text(verbatim: "\(card.name)\(card.last4.map { " ··\($0)" } ?? "")")
                                .font(DRFont.body)
                                .foregroundStyle(DRColor.ink)
                            Spacer()
                            Text("卡片")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                ForEach(entitlements, id: \.id) { ent in
                    Rectangle().fill(DRColor.line).frame(height: 1)
                    let balText: String = {
                        if ent.family == .allowancePool, let rem = BalanceCalculator.remainingBalance(from: ent.logs) {
                            return "剩 \(rem.formattedString)"
                        }
                        return ent.valueDisplay
                    }()
                    Button {
                        store.openEntitlement(id: ent.id, fromTitle: "出行速查")
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "square.3.layers.3d")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(DRColor.accent)
                                .frame(width: 22, height: 22)
                                .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(verbatim: ent.title)
                                .font(DRFont.body)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Spacer()
                            if !balText.isEmpty {
                                SemanticTag(balText, tone: .positive)
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(DRColor.dim)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .drElevatedCard(cornerRadius: 14)
        }
    }

    private func programSubtitle(program: TravelProgramRecord, linkedHoldings: [HoldingRecord]) -> String {
        var parts = [program.kind.title]
        if let provider = program.provider { parts.append(provider) }
        if !linkedHoldings.isEmpty {
            parts.append("已关联 \(linkedHoldings.count) 张卡")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Import & Parse Preview Sheet (3A + 4A + 6A)

public struct TravelBenefitImportSheet: View {
    let store: WorkspaceStore
    let initialProgram: TravelProgramRecord?
    @Environment(\.dismiss) private var dismiss

    @State private var kind: TravelBenefitKind
    @State private var issuer: String
    @State private var programName: String
    @State private var provider: String
    @State private var selectedHoldingIds: Set<String>
    @State private var selectedEntitlementIds: Set<String>
    @State private var selectedFileURL: URL?
    @State private var remoteURLText: String = ""
    @State private var pastedText: String = ""
    @State private var pastedImageData: Data?
    @State private var pastedImageName: String?

    @State private var isParsing = false
    @State private var parseDraft: TravelBenefitParseDraft?
    @State private var importMode: TravelImportMode = .replaceProgram
    @State private var showLinkPicker = false
    @State private var didUserEditLinks = false
    @State private var errorMessage: String?

    // Editable rules fields in preview step
    @State private var ruleBookingLead: String = ""
    @State private var ruleDistanceKm: String = ""
    @State private var ruleVehicles: String = ""
    @State private var ruleGuestPolicy: String = ""
    @State private var ruleCancelPolicy: String = ""
    @State private var rulePointsCost: String = ""
    @State private var initialRuleDistanceKm: String = ""
    @State private var initialRuleVehicles: String = ""
    @State private var didEditRuleDistanceKm = false
    @State private var didEditRuleVehicles = false

    private static let commonProviders = ["", "自营", "龙腾出行", "空港易行", "悦途", "Priority Pass", "盛大接送"]

    public init(
        store: WorkspaceStore,
        initialKind: TravelBenefitKind = .transfer,
        existingProgram: TravelProgramRecord? = nil
    ) {
        self.store = store
        self.initialProgram = existingProgram
        let resolvedIssuer = existingProgram?.canonicalIssuer ?? "招商银行"
        let validHoldingIds = Set(store.candidateHoldingsForTravelProgram(issuer: resolvedIssuer).map(\.id))
        let validEntitlementIds = Set(store.candidateEntitlementsForTravelProgram(issuer: resolvedIssuer).map(\.id))
        let prunedLinks = TravelProgramRecord.pruneLinks(
            holdingIds: existingProgram?.linkedHoldingIds ?? [],
            entitlementIds: existingProgram?.linkedEntitlementIds ?? [],
            validHoldingIds: validHoldingIds,
            validEntitlementIds: validEntitlementIds
        )
        _kind = State(initialValue: existingProgram?.kind ?? initialKind)
        _issuer = State(initialValue: resolvedIssuer)
        _programName = State(initialValue: existingProgram?.programName ?? "")
        _provider = State(initialValue: existingProgram?.provider ?? "")
        _selectedHoldingIds = State(initialValue: Set(prunedLinks.holdingIds))
        _selectedEntitlementIds = State(initialValue: Set(prunedLinks.entitlementIds))
    }

    private var selectableIssuers: [CanonicalIssuer] {
        IssuerRegistry.allIssuers.filter { $0.domain == .bank || $0.domain == .cardNetwork }
    }

    private var existingMatch: TravelProgramRecord? {
        if let initialProgram { return initialProgram }
        guard !programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return store.findMatchingTravelProgram(kind: kind, issuer: issuer, programName: programName)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(parseDraft == nil ? "导入贵宾厅 / 接送机规则" : "核对解析结果")
                    .font(DRFont.sheetTitle)
                    .foregroundStyle(DRColor.ink)
                Spacer()
                if let draft = parseDraft {
                    SemanticTag(draft.parseMethodSummary, tone: .accent)
                }
            }

            if parseDraft == nil {
                uploadStepBody
            } else {
                previewStepBody
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                if parseDraft != nil {
                    Button("上一步") {
                        parseDraft = nil
                        didEditRuleDistanceKm = false
                        didEditRuleVehicles = false
                        errorMessage = nil
                    }
                    .buttonStyle(.drNeutral)
                } else {
                    Button("取消") { dismiss() }
                        .buttonStyle(.drNeutral)
                        .keyboardShortcut(.cancelAction)
                }

                if let draft = parseDraft {
                    Button("确认入库（\(draft.entryCount) 条）") {
                        commitImport(draft)
                    }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.entryCount == 0 && buildEditedRules(base: draft.rules).isEmpty)
                } else {
                    Button {
                        runParse()
                    } label: {
                        if isParsing {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(resolvedRemoteURL != nil ? "正在下载并解析…" : "正在解析…")
                            }
                        } else {
                            Text(resolvedRemoteURL != nil ? "下载并解析预览" : "解析并预览")
                        }
                    }
                    .buttonStyle(.drPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        isParsing
                            || programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || (selectedFileURL == nil && resolvedRemoteURL == nil && pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pastedImageData == nil)
                    )
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .frame(maxHeight: .infinity, alignment: .top)
        .drOpaqueSheetSurface()
        .onChange(of: issuer) { _, _ in
            syncLinksForCurrentIssuerAndMatch()
        }
        .onChange(of: existingMatch?.id) { _, _ in
            syncLinksForCurrentIssuerAndMatch()
        }
    }

    // MARK: - Step 1: Upload & Metadata

    private var uploadStepBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    formRow("规则类型") {
                        Picker("规则类型", selection: $kind) {
                            ForEach(TravelBenefitKind.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .disabled(initialProgram != nil)
                    }

                    formRow("银行 / 机构") {
                        Picker("银行", selection: $issuer) {
                            ForEach(selectableIssuers, id: \.canonicalName) { item in
                                Text(verbatim: item.canonicalName).tag(item.canonicalName)
                            }
                        }
                        .labelsHidden()
                    }

                    formRow("权益渠道") {
                        TextField(
                            "权益渠道名称",
                            text: $programName,
                            prompt: Text(kind == .transfer ? "必填，如：经典白金卡 · 机场接送机" : "必填，如：经典白金卡 · 机场贵宾厅")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    }

                    formRow("服务商") {
                        HStack(spacing: 8) {
                            TextField("服务商", text: $provider, prompt: Text("选填，如：自营 / 龙腾出行 / 空港易行"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Menu("快捷") {
                                ForEach(Self.commonProviders.filter { !$0.isEmpty }, id: \.self) { p in
                                    Button(p) { provider = p }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }
                .padding(14)
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }

                // File Picker + Remote PDF/Doc URL + Paste Box
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("贴入文档链接、上传文件或粘贴规则")
                                .font(DRFont.bodyStrong)
                                .foregroundStyle(DRColor.ink)
                            Text("支持银行官网 PDF / Excel / CSV 直链自动下载解析，以及本地文件、文案或 ⌘V 截图")
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                        }
                        Spacer()
                        Button {
                            chooseFile()
                        } label: {
                            Label("选择文件…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.drCompactNeutral)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(resolvedRemoteURL != nil ? DRColor.accent : DRColor.dim)
                        TextField(
                            "文档链接",
                            text: $remoteURLText,
                            prompt: Text("粘贴 PDF / Excel / CSV 或网页链接，如 https://...pdf")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("travel.import.remoteURL")
                        if !remoteURLText.isEmpty {
                            Button {
                                remoteURLText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(DRColor.dim)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .onChange(of: remoteURLText) { _, newVal in
                        applyURLAutofillIfNeeded(from: newVal)
                    }

                    if let fileURL = selectedFileURL {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.fill")
                                .foregroundStyle(DRColor.accent)
                            Text(verbatim: fileURL.lastPathComponent)
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                                .lineLimit(1)
                            Spacer()
                            Button("移除") { selectedFileURL = nil }
                                .font(DRFont.caption)
                                .foregroundStyle(DRColor.dim)
                                .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(DRColor.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    ZStack(alignment: .topLeading) {
                        AIRecognitionPasteEditor(text: $pastedText) { data in
                            pastedImageData = data
                            pastedImageName = "剪贴板截图.png"
                        }
                        .frame(minHeight: 96, maxHeight: 140)

                        if pastedText.isEmpty {
                            Text(
                                kind == .transfer
                                    ? "也可直接粘贴表格或接送机规则文案（如「上海 | 浦东国际机场 | 徐汇、静安、浦东新区 | 不含崇明 | 65公里」），或 ⌘V 粘贴截图…"
                                    : "也可直接粘贴贵宾厅表格或名单文案（如「上海 | 浦东国际机场 | T2 | 73号登机口贵宾厅 | 安检后」），或 ⌘V 粘贴截图…"
                            )
                            .font(DRFont.footnote)
                            .foregroundStyle(DRColor.dim)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 7)
                            .allowsHitTesting(false)
                        }
                    }
                    .padding(6)
                    .background(DRColor.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .onChange(of: pastedText) { _, newVal in
                        if remoteURLText.isEmpty {
                            applyURLAutofillIfNeeded(from: newVal)
                        }
                    }

                    if let imgName = pastedImageName {
                        HStack(spacing: 8) {
                            Image(systemName: "photo")
                                .foregroundStyle(DRColor.accent)
                            Text(verbatim: "已附加截图：\(imgName)")
                                .font(DRFont.footnote)
                                .foregroundStyle(DRColor.ink)
                            Spacer()
                            Button("移除") {
                                pastedImageData = nil
                                pastedImageName = nil
                            }
                            .font(DRFont.caption)
                            .foregroundStyle(DRColor.dim)
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .padding(14)
                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(DRColor.line, lineWidth: 0.5)
                        .allowsHitTesting(false)
                }

                // Optional Wallet Card / Balance Linking (4A)
                let candidateCards = store.candidateHoldingsForTravelProgram(issuer: issuer)
                let candidateEntitlements = store.candidateEntitlementsForTravelProgram(issuer: issuer)
                if !candidateCards.isEmpty || !candidateEntitlements.isEmpty {
                    DisclosureGroup(isExpanded: $showLinkPicker) {
                        VStack(alignment: .leading, spacing: 8) {
                            if !candidateCards.isEmpty {
                                Text("关联卡片")
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.dim)
                                TravelChipFlowLayout(spacing: 6) {
                                    ForEach(candidateCards, id: \.id) { card in
                                        let on = selectedHoldingIds.contains(card.id)
                                        toggleChip("\(card.name)\(card.last4.map { " ··\($0)" } ?? "")", selected: on) {
                                            didUserEditLinks = true
                                            if on { selectedHoldingIds.remove(card.id) } else { selectedHoldingIds.insert(card.id) }
                                        }
                                    }
                                }
                            }
                            if !candidateEntitlements.isEmpty {
                                Text("关联卡包权益余额（查询时自动显示剩余次数/点数）")
                                    .font(DRFont.captionStrong)
                                    .foregroundStyle(DRColor.dim)
                                TravelChipFlowLayout(spacing: 6) {
                                    ForEach(candidateEntitlements, id: \.id) { ent in
                                        let on = selectedEntitlementIds.contains(ent.id)
                                        toggleChip("\(ent.title)（\(ent.valueDisplay)）", selected: on) {
                                            didUserEditLinks = true
                                            if on { selectedEntitlementIds.remove(ent.id) } else { selectedEntitlementIds.insert(ent.id) }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        let activeLinks = TravelProgramRecord.pruneLinks(
                            holdingIds: selectedHoldingIds,
                            entitlementIds: selectedEntitlementIds,
                            validHoldingIds: Set(candidateCards.map(\.id)),
                            validEntitlementIds: Set(candidateEntitlements.map(\.id))
                        )
                        let count = activeLinks.holdingIds.count + activeLinks.entitlementIds.count
                        Text(count > 0 ? "已关联 \(count) 项卡包卡片/权益" : "可选：关联卡包卡片与权益余额")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                    }
                    .padding(12)
                    .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxHeight: 480)
    }

    // MARK: - Step 2: Preview & Confirm (6A)

    @ViewBuilder
    private var previewStepBody: some View {
        if let draft = parseDraft {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !draft.warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(draft.warnings, id: \.self) { w in
                                Text(verbatim: "• \(w)")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(DRColor.gold)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DRColor.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // 6A: Replace vs Incremental Merge picker when updating existing program
                    if existingMatch != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("检测到同名渠道，请选择更新方式")
                                .font(DRFont.footnoteStrong)
                                .foregroundStyle(DRColor.ink)
                            Picker("更新方式", selection: $importMode) {
                                ForEach(TravelImportMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        .padding(12)
                        .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(DRColor.line, lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                    }

                    // Editable general rules summary
                    VStack(alignment: .leading, spacing: 8) {
                        Text("整理后的通用规则（可微调）")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)
                        if kind == .transfer {
                            formRow("默认里程") {
                                TextField("公里", text: $ruleDistanceKm, prompt: Text("如 65（公里）"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                                    .onChange(of: ruleDistanceKm) { _, newValue in
                                        if newValue != initialRuleDistanceKm {
                                            didEditRuleDistanceKm = true
                                        }
                                    }
                            }
                            formRow("支持车型") {
                                TextField("车型", text: $ruleVehicles, prompt: Text("如 舒适型、商务型"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                                    .onChange(of: ruleVehicles) { _, newValue in
                                        if newValue != initialRuleVehicles {
                                            didEditRuleVehicles = true
                                        }
                                    }
                            }
                            formRow("预约提前") {
                                TextField("预约时效", text: $ruleBookingLead, prompt: Text("如 提前 6 小时预约"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                            }
                            formRow("取消规则") {
                                TextField("取消规则", text: $ruleCancelPolicy, prompt: Text("如 用车前 4 小时免费取消"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                            }
                        } else {
                            formRow("携伴规则") {
                                TextField("携伴规则", text: $ruleGuestPolicy, prompt: Text("如 可免费携伴 1 人"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                            }
                            formRow("扣点说明") {
                                TextField("扣点说明", text: $rulePointsCost, prompt: Text("如 每次扣 1 点"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                    .padding(12)
                    .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(DRColor.line, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }

                    // Parsed entries preview with per-row removal
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: "已识别 \(draft.entryCount) 条\(kind.title)覆盖记录")
                            .font(DRFont.footnoteStrong)
                            .foregroundStyle(DRColor.ink)

                        if kind == .transfer {
                            ForEach(draft.transfers) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: "\(item.city) · \(item.stationName)\(item.stationCode.map { " (\($0))" } ?? "")")
                                            .font(DRFont.footnoteStrong)
                                            .foregroundStyle(DRColor.ink)
                                        if !item.supportedAreas.isEmpty {
                                            Text(verbatim: "覆盖：\(item.supportedAreas.joined(separator: "、"))")
                                                .font(DRFont.caption)
                                                .foregroundStyle(DRColor.dim)
                                                .lineLimit(2)
                                        }
                                        if !item.excludedAreas.isEmpty {
                                            Text(verbatim: "不含：\(item.excludedAreas.joined(separator: "、"))")
                                                .font(DRFont.caption)
                                                .foregroundStyle(DRColor.gold)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Button {
                                        parseDraft?.transfers.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(DRColor.dim)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(10)
                                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        } else {
                            ForEach(draft.lounges) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: "\(item.city) · \(item.stationName)\(item.terminal.map { " \($0)" } ?? "") · \(item.loungeName)")
                                            .font(DRFont.footnoteStrong)
                                            .foregroundStyle(DRColor.ink)
                                            .lineLimit(2)
                                        let meta = [
                                            item.securityArea == .unknown ? nil : item.securityArea.title,
                                            item.domesticOrInternational,
                                            item.openHours,
                                            item.locationDetail,
                                        ].compactMap { $0 }.joined(separator: " · ")
                                        if !meta.isEmpty {
                                            Text(verbatim: meta)
                                                .font(DRFont.caption)
                                                .foregroundStyle(DRColor.dim)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Button {
                                        parseDraft?.lounges.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(DRColor.dim)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(10)
                                .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 460)
        }
    }

    // MARK: - Actions

    private func chooseFile() {
        #if canImport(AppKit)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.pdf, .commaSeparatedText, .tabSeparatedText, .plainText, .png, .jpeg, .heic]
        if let xlsx = UTType(filenameExtension: "xlsx") { types.append(xlsx) }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            selectedFileURL = url
            if programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                programName = url.deletingPathExtension().lastPathComponent
            }
        }
        #endif
    }

    private var resolvedRemoteURL: URL? {
        let explicit = remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty, let url = parseSingleHTTPURL(explicit) {
            return url
        }
        // Also recognize a standalone pasted http(s) URL in the paste editor seamlessly
        let pasted = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if selectedFileURL == nil && pastedImageData == nil,
           !pasted.contains(where: \.isNewline),
           let url = parseSingleHTTPURL(pasted) {
            return url
        }
        return nil
    }

    private func parseSingleHTTPURL(_ raw: String) -> URL? {
        guard !raw.contains(where: \.isWhitespace),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else {
            return nil
        }
        return url
    }

    private func applyURLAutofillIfNeeded(from raw: String) {
        guard let url = parseSingleHTTPURL(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        if initialProgram == nil, let inferred = TravelBenefitDocumentParser.inferIssuerFromURL(url) {
            issuer = inferred
            if programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                programName = "\(inferred) · \(kind.title)"
            }
        } else if programName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let base = url.deletingPathExtension().lastPathComponent
            if !base.isEmpty && base != "/" {
                programName = base
            }
        }
    }

    private func syncLinksForCurrentIssuerAndMatch() {
        let validHoldingIds = Set(store.candidateHoldingsForTravelProgram(issuer: issuer).map(\.id))
        let validEntitlementIds = Set(store.candidateEntitlementsForTravelProgram(issuer: issuer).map(\.id))
        if !didUserEditLinks, let matched = existingMatch {
            let pruned = matched.prunedLinks(
                validHoldingIds: validHoldingIds,
                validEntitlementIds: validEntitlementIds
            )
            selectedHoldingIds = Set(pruned.holdingIds)
            selectedEntitlementIds = Set(pruned.entitlementIds)
        } else {
            let pruned = TravelProgramRecord.pruneLinks(
                holdingIds: selectedHoldingIds,
                entitlementIds: selectedEntitlementIds,
                validHoldingIds: validHoldingIds,
                validEntitlementIds: validEntitlementIds
            )
            selectedHoldingIds = Set(pruned.holdingIds)
            selectedEntitlementIds = Set(pruned.entitlementIds)
        }
    }

    private func runParse() {
        errorMessage = nil
        syncLinksForCurrentIssuerAndMatch()
        isParsing = true
        let activeKind = kind
        let issuerHint = issuer
        let source: TravelBenefitDocumentParser.InputSource
        if let fileURL = selectedFileURL {
            source = .fileURL(fileURL)
        } else if let remoteURL = resolvedRemoteURL {
            source = .remoteURL(remoteURL)
        } else {
            source = .pasted(text: pastedText, imageData: pastedImageData)
        }
        Task {
            let draft = await store.parseTravelBenefit(kind: activeKind, source: source, issuerHint: issuerHint)
            isParsing = false
            let initDist = draft.rules.defaultDistanceLimitKm.map(String.init) ?? ""
            let initVehicles = draft.rules.vehicleTypes.joined(separator: "、")
            initialRuleDistanceKm = initDist
            initialRuleVehicles = initVehicles
            didEditRuleDistanceKm = false
            didEditRuleVehicles = false
            ruleBookingLead = draft.rules.bookingLeadTime ?? ""
            ruleDistanceKm = initDist
            ruleVehicles = initVehicles
            ruleGuestPolicy = draft.rules.guestPolicy ?? ""
            ruleCancelPolicy = draft.rules.cancellationPolicy ?? ""
            rulePointsCost = draft.rules.pointsCostNote ?? ""
            parseDraft = draft
            // Default to incremental merge for pasted snippets when updating an existing program; full replace for files/remote docs
            let isDocumentSource = (selectedFileURL != nil || resolvedRemoteURL != nil)
            importMode = (!isDocumentSource && existingMatch != nil) ? .mergeIncremental : .replaceProgram
        }
    }

    private func buildEditedRules(base: TravelProgramRules) -> TravelProgramRules {
        base.applyingPreviewEdits(
            TravelProgramRules.PreviewRuleEdits(
                kind: kind,
                bookingLeadTime: ruleBookingLead,
                cancellationPolicy: ruleCancelPolicy,
                guestPolicy: ruleGuestPolicy,
                pointsCostNote: rulePointsCost,
                vehicleTypesText: ruleVehicles,
                vehicleTypesEdited: didEditRuleVehicles || ruleVehicles != initialRuleVehicles,
                distanceLimitKmText: ruleDistanceKm,
                distanceLimitKmEdited: didEditRuleDistanceKm || ruleDistanceKm != initialRuleDistanceKm
            )
        )
    }

    private func commitImport(_ draft: TravelBenefitParseDraft) {
        do {
            let finalRules = buildEditedRules(base: draft.rules)
            let validHoldingIds = Set(store.candidateHoldingsForTravelProgram(issuer: issuer).map(\.id))
            let validEntitlementIds = Set(store.candidateEntitlementsForTravelProgram(issuer: issuer).map(\.id))
            let prunedLinks = TravelProgramRecord.pruneLinks(
                holdingIds: selectedHoldingIds,
                entitlementIds: selectedEntitlementIds,
                validHoldingIds: validHoldingIds,
                validEntitlementIds: validEntitlementIds
            )
            _ = try store.importTravelBenefit(
                kind: kind,
                issuer: issuer,
                programName: programName,
                provider: provider,
                linkedHoldingIds: prunedLinks.holdingIds,
                linkedEntitlementIds: prunedLinks.entitlementIds,
                rules: finalRules,
                sourceFilename: draft.sourceFilename ?? pastedImageName,
                lounges: draft.lounges,
                transfers: draft.transfers,
                mode: existingMatch != nil ? importMode : .replaceProgram
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func formRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(verbatim: label)
                .font(DRFont.callout)
                .foregroundStyle(DRColor.dim)
                .frame(width: 76, alignment: .trailing)
            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func toggleChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(verbatim: title)
                    .font(DRFont.footnote)
            }
            .foregroundStyle(selected ? DRColor.accent : DRColor.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(selected ? DRColor.tint : DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Manage Linked Cards & Entitlements Sheet (4A)

private struct TravelProgramLinkSheet: View {
    let store: WorkspaceStore
    let program: TravelProgramRecord
    @Environment(\.dismiss) private var dismiss

    @State private var holdingIds: Set<String>
    @State private var entitlementIds: Set<String>
    @State private var errorMessage: String?

    init(store: WorkspaceStore, program: TravelProgramRecord) {
        self.store = store
        self.program = program
        let validHoldingIds = Set(store.candidateHoldingsForTravelProgram(issuer: program.issuer).map(\.id))
        let validEntitlementIds = Set(store.candidateEntitlementsForTravelProgram(issuer: program.issuer).map(\.id))
        let pruned = program.prunedLinks(
            validHoldingIds: validHoldingIds,
            validEntitlementIds: validEntitlementIds
        )
        _holdingIds = State(initialValue: Set(pruned.holdingIds))
        _entitlementIds = State(initialValue: Set(pruned.entitlementIds))
    }

    var body: some View {
        let cards = store.candidateHoldingsForTravelProgram(issuer: program.issuer)
        let ents = store.candidateEntitlementsForTravelProgram(issuer: program.issuer)
        let validHoldingIds = Set(cards.map(\.id))
        let validEntitlementIds = Set(ents.map(\.id))
        let activeSelection = TravelProgramRecord.pruneLinks(
            holdingIds: holdingIds,
            entitlementIds: entitlementIds,
            validHoldingIds: validHoldingIds,
            validEntitlementIds: validEntitlementIds
        )
        let activeCount = activeSelection.holdingIds.count + activeSelection.entitlementIds.count

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("关联卡包卡片与权益")
                    .font(DRFont.sheetTitle)
                Spacer()
                Text(activeCount > 0 ? "已关联 \(activeCount) 项" : "未关联")
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.dim)
            }
            Text(verbatim: "\(program.canonicalIssuer) · \(program.displayTitle)")
                .font(DRFont.footnote)
                .foregroundStyle(DRColor.dim)

            VStack(alignment: .leading, spacing: 12) {
                if !cards.isEmpty {
                    Text("已持卡片")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    TravelChipFlowLayout(spacing: 6) {
                        ForEach(cards, id: \.id) { card in
                            let on = holdingIds.contains(card.id)
                            Button {
                                if on { holdingIds.remove(card.id) } else { holdingIds.insert(card.id) }
                            } label: {
                                Text(verbatim: "\(on ? "✓ " : "")\(card.name)\(card.last4.map { " ··\($0)" } ?? "")")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(on ? DRColor.accent : DRColor.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(on ? DRColor.tint : DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !ents.isEmpty {
                    Text("对应权益池 / 卡券（查询结果将实时展示余额）")
                        .font(DRFont.captionStrong)
                        .foregroundStyle(DRColor.dim)
                    TravelChipFlowLayout(spacing: 6) {
                        ForEach(ents, id: \.id) { ent in
                            let on = entitlementIds.contains(ent.id)
                            Button {
                                if on { entitlementIds.remove(ent.id) } else { entitlementIds.insert(ent.id) }
                            } label: {
                                Text(verbatim: "\(on ? "✓ " : "")\(ent.title)")
                                    .font(DRFont.footnote)
                                    .foregroundStyle(on ? DRColor.accent : DRColor.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(on ? DRColor.tint : DRColor.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if cards.isEmpty && ents.isEmpty {
                    Text("卡包中暂无该银行的卡片或当前权益，后续添加后可随时回来关联。")
                        .font(DRFont.footnote)
                        .foregroundStyle(DRColor.dim)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DRColor.popoverCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(DRFont.caption)
                    .foregroundStyle(DRColor.danger)
            }

            SheetFooterBar {
                Button("取消") { dismiss() }
                    .buttonStyle(.drNeutral)
                    .keyboardShortcut(.cancelAction)
                Button("保存关联") {
                    do {
                        let pruned = TravelProgramRecord.pruneLinks(
                            holdingIds: holdingIds,
                            entitlementIds: entitlementIds,
                            validHoldingIds: validHoldingIds,
                            validEntitlementIds: validEntitlementIds
                        )
                        holdingIds = Set(pruned.holdingIds)
                        entitlementIds = Set(pruned.entitlementIds)
                        try store.updateTravelProgramLinks(
                            programId: program.id,
                            holdingIds: pruned.holdingIds,
                            entitlementIds: pruned.entitlementIds
                        )
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .buttonStyle(.drPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .drOpaqueSheetSurface()
        .onAppear {
            holdingIds.formIntersection(validHoldingIds)
            entitlementIds.formIntersection(validEntitlementIds)
        }
    }
}

// MARK: - Wrapping Flow Layout for District & Feature Chips

struct TravelChipFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = maxWidth.isFinite
            ? ProposedViewSize(width: maxWidth, height: nil)
            : .unspecified
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(childProposal)
            let size = CGSize(
                width: maxWidth.isFinite ? min(rawSize.width, maxWidth) : rawSize.width,
                height: rawSize.height
            )
            if x > 0 && x + size.width > maxWidth + 0.5 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? min(usedWidth, maxWidth) : usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let childProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let rawSize = subview.sizeThatFits(childProposal)
            let size = CGSize(width: min(rawSize.width, maxWidth), height: rawSize.height)
            if x > bounds.minX && x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
