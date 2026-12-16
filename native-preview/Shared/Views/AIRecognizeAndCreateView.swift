import DealRadarCore
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

/// `AI 识别` pipeline intake sheet: supports pasted text, clipboard image paste, file image selection,
/// 3 quick sample triggers, 3-step pipeline display, editable parsed preview, dedup detection, and real DB commit with undo.
public struct AIRecognizeSheetView: View {
    let store: SyntheticWorkspaceStore
    let onOpenSettingsTab: ((SettingsTab) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var draft = AIRecognitionDraft()
    @State private var showFileImporter = false
    @State private var errorMessage: String?

    private let selectableIssuers: [CanonicalIssuer] = IssuerRegistry.allIssuers.filter {
        $0.domain == .bank || $0.domain == .payment || $0.domain == .airline
    }

    public init(
        store: SyntheticWorkspaceStore,
        onOpenSettingsTab: ((SettingsTab) -> Void)? = nil
    ) {
        self.store = store
        self.onOpenSettingsTab = onOpenSettingsTab
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("AI 识别", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputArea
                    if let result = draft.result {
                        pipelineBar(result.steps)
                        reviewCard(result)
                    } else {
                        Text("支持粘贴文本、粘贴剪贴板图片或选取海报/银行卡截图；所有识别均在 Mac 本地运行，入库前可修改字段。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let result = draft.result {
                Divider()
                HStack {
                    Button("清空重来") {
                        draft = AIRecognitionDraft()
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    commitActionButton(for: result)
                }
            }
        }
        .padding(18)
        .frame(width: 560, height: 540)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image]
        ) { outcome in
            switch outcome {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    draft.imageData = data
                    draft.imageName = url.lastPathComponent
                    draft.sampleKind = nil
                }
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
    }

    private var inputArea: some View {
        QuietCard {
            TextEditor(text: $draft.text)
                .font(.body)
                .frame(height: 84)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )

            if draft.imageData != nil || draft.imageName != nil {
                HStack(spacing: 10) {
                    #if canImport(AppKit)
                    if let data = draft.imageData, let img = NSImage(data: data) {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 48, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Image(systemName: "photo")
                            .frame(width: 48, height: 36)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    }
                    #endif
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.imageName ?? "剪贴板图片")
                            .font(.caption.weight(.semibold))
                        Text("将由本机 Qwen3.5-4B-8bit 视觉模型提取字段")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("移除图片") {
                        draft.imageData = nil
                        draft.imageName = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            // Quick sample chips
            HStack(spacing: 6) {
                Text("快捷样本")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                ForEach(AIRecognitionSampleKind.allCases) { kind in
                    Button(kind.title) {
                        draft = store.sampleDraft(for: kind)
                        draft.result = store.runAIRecognition(
                            text: draft.text,
                            imageData: draft.imageData,
                            imageName: draft.imageName,
                            sampleKind: kind
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(draft.sampleKind == kind ? .accentColor : .secondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    pasteImageFromPasteboard()
                } label: {
                    Label("粘贴图片", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    showFileImporter = true
                } label: {
                    Label("选择图片…", systemImage: "photo.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button {
                    draft.result = store.runAIRecognition(
                        text: draft.text,
                        imageData: draft.imageData,
                        imageName: draft.imageName,
                        sampleKind: draft.sampleKind
                    )
                } label: {
                    Label("开始 AI 识别", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!draft.hasInput)
            }
        }
    }

    private func pipelineBar(_ steps: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                    Text(step)
                        .font(.caption2.weight(.medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.green.opacity(0.10), in: Capsule())

                if idx < steps.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    @ViewBuilder
    private func reviewCard(_ result: AIRecognitionResult) -> some View {
        QuietCard {
            HStack(spacing: 8) {
                SemanticTag(result.kind == .card ? "银行卡资料" : "优惠活动", tone: .accent)
                dedupTag(result.dedupStatus)
                Spacer()
                Text(result.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if result.kind == .card {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("发卡机构", selection: binding(\.issuerKey)) {
                        ForEach(selectableIssuers, id: \.key) { item in
                            Text(item.canonicalName).tag(item.key)
                        }
                    }
                    HStack(spacing: 10) {
                        TextField("卡种名称", text: binding(\.cardName))
                            .textFieldStyle(.roundedBorder)
                        TextField("尾号（4 位）", text: binding(\.cardLast4))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                    }
                    HStack(spacing: 10) {
                        Picker("卡组织", selection: binding(\.cardNetwork)) {
                            Text("银联").tag(CardNetwork.unionpay)
                            Text("Visa").tag(CardNetwork.visa)
                            Text("万事达").tag(CardNetwork.mastercard)
                            Text("美国运通").tag(CardNetwork.amex)
                            Text("JCB").tag(CardNetwork.jcb)
                        }
                        Picker("等级", selection: binding(\.cardTier)) {
                            Text("普卡").tag(CardTier.classic)
                            Text("金卡").tag(CardTier.gold)
                            Text("白金卡").tag(CardTier.platinum)
                            Text("无限 / 钻石").tag(CardTier.infinite)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("活动名称", text: binding(\.title))
                        .textFieldStyle(.roundedBorder)
                    TextField("优惠收益与门槛", text: binding(\.benefit))
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 10) {
                        Picker("机构", selection: binding(\.issuerKey)) {
                            ForEach(selectableIssuers, id: \.key) { item in
                                Text(item.canonicalName).tag(item.key)
                            }
                        }
                        Picker("类别", selection: binding(\.category)) {
                            ForEach(OfferCategory.allCases, id: \.self) { cat in
                                Text(offerCategoryDisplay(cat)).tag(cat)
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        TextField("截止日期 (YYYY-MM-DD)", text: binding(\.deadline))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 160)
                        TextField("条件 / 路径", text: binding(\.conditionSummary))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dedupTag(_ status: AIRecognitionDedupStatus) -> some View {
        switch status {
        case .new:
            SemanticTag("新增记录", tone: .positive)
        case .merge(_, let existingTitle):
            SemanticTag("命中已有 · 合并到「\(existingTitle)」", tone: .accent)
        case .inTrash:
            SemanticTag("已在回收站中 · 建议先恢复", tone: .warning)
        case .dismissed:
            SemanticTag("已在不感兴趣中隐藏", tone: .warning)
        case .existingCard(_, let name):
            SemanticTag("已有卡片 · \(name)", tone: .accent)
        }
    }

    @ViewBuilder
    private func commitActionButton(for result: AIRecognitionResult) -> some View {
        switch result.dedupStatus {
        case .inTrash, .dismissed:
            Button("前往设置查看") {
                dismiss()
                onOpenSettingsTab?(.hiddenTrash)
            }
            .buttonStyle(.borderedProminent)
        case .merge:
            Button("确认合并来源") {
                commit(result)
            }
            .buttonStyle(.borderedProminent)
        case .existingCard:
            Button("查看已有卡片") {
                commit(result)
            }
            .buttonStyle(.borderedProminent)
        case .new:
            Button(result.kind == .card ? "确认录入卡片" : "确认入库") {
                commit(result)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func commit(_ result: AIRecognitionResult) {
        do {
            _ = try store.commitAIRecognitionResult(result)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AIRecognitionResult, T>) -> Binding<T> {
        Binding(
            get: { draft.result![keyPath: keyPath] },
            set: { draft.result?[keyPath: keyPath] = $0 }
        )
    }

    private func pasteImageFromPasteboard() {
        #if canImport(AppKit)
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            draft.imageData = tiff
            draft.imageName = "剪贴板截图.png"
            draft.sampleKind = nil
        } else if let str = pb.string(forType: .string), !str.isEmpty {
            draft.text = str
            draft.sampleKind = nil
        } else {
            errorMessage = "剪贴板中没有可读取的图片或文本。"
        }
        #endif
    }
}

// MARK: - Manual Creation Sheet (5 Record Types)

public enum ManualCreateKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case offer
    case tracking
    case entitlement
    case card
    case account

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .offer: return "新建优惠"
        case .tracking: return "新建跟踪"
        case .entitlement: return "新建权益"
        case .card: return "新建卡片"
        case .account: return "新建账户 / 会籍"
        }
    }
}

public struct ManualCreateSheetView: View {
    let store: SyntheticWorkspaceStore
    let kind: ManualCreateKind
    @Environment(\.dismiss) private var dismiss

    @State private var issuer = "招商银行"
    @State private var title = ""
    @State private var benefit = ""
    @State private var category: OfferCategory = .directDiscount
    @State private var deadline = "2026-12-31"
    @State private var cadence = ""
    @State private var path = ""
    @State private var notes = ""

    @State private var walletFamily: WalletFamily = .voucherInstance
    @State private var selectedHoldingId = ""
    @State private var credentialCode = ""
    @State private var initialPointsText = "2"

    @State private var cardNetwork: CardNetwork = .unionpay
    @State private var cardTier: CardTier = .platinum
    @State private var cardType: CardType = .credit
    @State private var last4 = ""
    @State private var region = ""

    @State private var selectedExistingOfferId = ""
    @State private var errorMessage: String?

    public init(store: SyntheticWorkspaceStore, kind: ManualCreateKind) {
        self.store = store
        self.kind = kind
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind.title)
                .font(.headline)

            Form {
                switch kind {
                case .offer:
                    TextField("机构", text: $issuer)
                    TextField("活动名称", text: $title)
                    TextField("优惠收益（如：满 ¥100 减 ¥20）", text: $benefit)
                    Picker("类别", selection: $category) {
                        ForEach(OfferCategory.allCases, id: \.self) { cat in
                            Text(offerCategoryDisplay(cat)).tag(cat)
                        }
                    }
                    TextField("截止日期 (YYYY-MM-DD)", text: $deadline)
                    TextField("参与频次（选填）", text: $cadence)
                    TextField("参与路径（选填）", text: $path)
                    TextField("备注（选填）", text: $notes)

                case .tracking:
                    Picker("选择已有活动加入跟踪", selection: $selectedExistingOfferId) {
                        Text("请选择活动…").tag("")
                        ForEach(store.activeOffers, id: \.id) { offer in
                            Text("\(offer.issuer) · \(offer.title)").tag(offer.id)
                        }
                    }

                case .entitlement:
                    TextField("机构", text: $issuer)
                    TextField("权益名称", text: $title)
                    TextField("面值 / 规格（如：¥25 或 4 点）", text: $benefit)
                    Picker("类型", selection: $walletFamily) {
                        Text("单张券").tag(WalletFamily.voucherInstance)
                        Text("共享点数池").tag(WalletFamily.allowancePool)
                        Text("领取资格").tag(WalletFamily.recurringClaimRight)
                        Text("积分里程").tag(WalletFamily.pointsMilesAccount)
                    }
                    Picker("绑定卡片 / 账户", selection: $selectedHoldingId) {
                        Text("独立权益（不绑定）").tag("")
                        ForEach(store.holdings, id: \.id) { h in
                            Text("\(h.canonicalInstitution) · \(h.name)").tag(h.id)
                        }
                    }
                    if walletFamily == .allowancePool || walletFamily == .pointsMilesAccount {
                        TextField(walletFamily == .pointsMilesAccount ? "初始里程数" : "初始点数", text: $initialPointsText)
                    }
                    if walletFamily == .voucherInstance {
                        TextField("券码（选填）", text: $credentialCode)
                    }
                    TextField("到期日期 (YYYY-MM-DD，选填)", text: $deadline)

                case .card:
                    TextField("发卡银行", text: $issuer)
                    TextField("卡种名称（如：经典白金卡）", text: $title)
                    Picker("卡类型", selection: $cardType) {
                        Text("信用卡").tag(CardType.credit)
                        Text("借记卡").tag(CardType.debit)
                    }
                    Picker("卡组织", selection: $cardNetwork) {
                        Text("银联").tag(CardNetwork.unionpay)
                        Text("Visa").tag(CardNetwork.visa)
                        Text("万事达").tag(CardNetwork.mastercard)
                        Text("美国运通").tag(CardNetwork.amex)
                        Text("JCB").tag(CardNetwork.jcb)
                    }
                    Picker("等级", selection: $cardTier) {
                        Text("普卡").tag(CardTier.classic)
                        Text("金卡").tag(CardTier.gold)
                        Text("白金卡").tag(CardTier.platinum)
                        Text("无限 / 钻石").tag(CardTier.infinite)
                    }
                    TextField("卡尾号（4 位，选填）", text: $last4)
                    TextField("所在地区（选填）", text: $region)

                case .account:
                    TextField("航司 / 支付机构（如：中国国航、支付宝）", text: $issuer)
                    TextField("账户 / 会籍名称（如：凤凰知音）", text: $title)
                    TextField("会员号后四位（选填）", text: $last4)
                    TextField("所属地区（选填）", text: $region)
                }
            }
            .formStyle(.grouped)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 460)
    }

    private func submit() {
        do {
            switch kind {
            case .offer:
                _ = try store.createManualOffer(
                    issuer: issuer,
                    title: title,
                    benefit: benefit,
                    category: category,
                    deadline: deadline,
                    cadence: cadence,
                    path: path,
                    notes: notes
                )
            case .tracking:
                guard !selectedExistingOfferId.isEmpty else {
                    errorMessage = "请选择要加入跟踪的活动。"
                    return
                }
                _ = store.toggleTracking(offerId: selectedExistingOfferId)
                store.openTrackedOffer(id: selectedExistingOfferId)
            case .entitlement:
                let saved = try store.createManualEntitlement(
                    issuer: issuer,
                    title: title,
                    valueDisplay: benefit,
                    family: walletFamily,
                    holdingId: selectedHoldingId.isEmpty ? nil : selectedHoldingId,
                    expiresAt: deadline,
                    credentialCode: credentialCode,
                    initialPoints: Double(initialPointsText)
                )
                store.openEntitlement(id: saved.id, holdingId: selectedHoldingId.isEmpty ? nil : selectedHoldingId)
            case .card:
                _ = try store.createManualHolding(
                    kind: .card,
                    institution: issuer,
                    name: title,
                    network: cardNetwork,
                    tier: cardTier,
                    cardType: cardType,
                    last4: last4,
                    region: region
                )
                store.openSpace(.wallet)
            case .account:
                _ = try store.createManualHolding(
                    kind: .account,
                    institution: issuer,
                    name: title,
                    network: nil,
                    tier: nil,
                    cardType: nil,
                    last4: last4,
                    region: region
                )
                store.openSpace(.wallet)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
