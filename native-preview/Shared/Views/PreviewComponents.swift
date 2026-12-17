import DealRadarCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif

/// Compact semantic pill tag pairing text with optional symbol (never color alone).
public struct SemanticTag: View {
    public enum Tone {
        case positive
        case warning
        case neutral
        case accent
        case destructive
    }

    let text: String
    let systemImage: String?
    let tone: Tone

    public init(_ text: String, systemImage: String? = nil, tone: Tone = .neutral) {
        self.text = text
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
            }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(foregroundColor)
        .background(backgroundColor, in: Capsule())
    }

    private var foregroundColor: Color {
        switch tone {
        case .positive: return .green
        case .warning: return .orange
        case .neutral: return .secondary
        case .accent: return .accentColor
        case .destructive: return .red
        }
    }

    private var backgroundColor: Color {
        switch tone {
        case .positive: return Color.green.opacity(0.14)
        case .warning: return Color.orange.opacity(0.15)
        case .neutral: return Color.secondary.opacity(0.12)
        case .accent: return Color.accentColor.opacity(0.14)
        case .destructive: return Color.red.opacity(0.14)
        }
    }
}

/// Visual badge for FitStatus (`适用` / `待定` / `不适用`).
public struct FitStatusBadge: View {
    let status: FitStatus

    public init(status: FitStatus) {
        self.status = status
    }

    public var body: some View {
        switch status {
        case .eligible:
            SemanticTag(status.rawValue, systemImage: "checkmark.circle.fill", tone: .positive)
        case .pending:
            SemanticTag(status.rawValue, systemImage: "questionmark.circle", tone: .warning)
        case .ineligible:
            SemanticTag(status.rawValue, systemImage: "minus.circle", tone: .neutral)
        }
    }
}

/// Visual badge for EntitlementState (M6: `.fulfilled` -> `已兑现`).
public struct EntitlementStateBadge: View {
    let state: EntitlementState

    public init(state: EntitlementState) {
        self.state = state
    }

    public var body: some View {
        switch state {
        case .available:
            SemanticTag("可用", systemImage: "checkmark.circle", tone: .positive)
        case .claimable:
            SemanticTag("待领取", systemImage: "gift", tone: .warning)
        case .promised:
            SemanticTag("待发放", systemImage: "clock", tone: .neutral)
        case .used:
            SemanticTag("已使用", systemImage: "checkmark", tone: .neutral)
        case .expired:
            SemanticTag("已过期", systemImage: "exclamationmark.triangle", tone: .neutral)
        case .fulfilled:
            SemanticTag("已兑现", systemImage: "checkmark.seal", tone: .neutral)
        case .credited:
            SemanticTag("已入账", systemImage: "checkmark.circle", tone: .positive)
        }
    }
}

/// Loads real bundled PNG logos from `IssuerLogoResources` with a crisp tinted SF Symbol fallback.
public struct IssuerMarkView: View {
    let issuer: String
    let size: CGFloat

    public init(issuer: String, size: CGFloat = 24) {
        self.issuer = issuer
        self.size = size
    }

    public var body: some View {
        Group {
            #if canImport(AppKit)
            if let url = IssuerLogoResources.imageURL(for: issuer),
               let nsImage = Self.cachedImage(for: url) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(2)
                    .frame(width: size, height: size)
                    .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
            } else {
                fallbackBadge
            }
            #else
            fallbackBadge
            #endif
        }
        .accessibilityHidden(true)
    }

    private var fallbackBadge: some View {
        let domain: IssuerDomain? = issuer == SyntheticWorkspaceFixtures.otherPaymentPlatformKey
            ? .payment
            : IssuerRegistry.matchKnownIssuer(rawIssuer: issuer)?.domain
        let symbol: String = {
            switch domain {
            case .bank: return "building.columns"
            case .airline: return "airplane"
            case .payment: return "qrcode"
            case .cardNetwork: return "creditcard"
            case .merchant, .none: return "tag"
            }
        }()
        let tint: Color = {
            switch domain {
            case .bank: return .blue
            case .airline: return .indigo
            case .payment: return .teal
            case .cardNetwork: return .orange
            case .merchant, .none: return .secondary
            }
        }()
        return Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: Circle())
    }

    #if canImport(AppKit)
    @MainActor private static var imageCache: [URL: NSImage] = [:]

    @MainActor
    private static func cachedImage(for url: URL) -> NSImage? {
        if let existing = imageCache[url] { return existing }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        imageCache[url] = loaded
        return loaded
    }
    #endif
}

/// Quiet reading card surface for Chinese text, quantities, and source evidence.
public struct QuietCard<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.065), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
            }
        }
    }
}

/// Classifies an `OfferEntry` into one of 4 real-world Mac presentation modes so invalid QR codes are never fabricated.
public enum EntryPresentationMode: Equatable, Sendable {
    case webURL
    case miniProgramJumpCode
    case posterSunCode
    case appPassphrase

    public static func classify(_ entry: OfferEntry) -> EntryPresentationMode {
        if entry.fromPoster {
            return .posterSunCode
        }
        let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#小程序://") {
            return .miniProgramJumpCode
        }
        switch entry.kind {
        case .url:
            return .webURL
        case .passphrase:
            return .appPassphrase
        }
    }
}

/// Type-aware entry control (Decision A + 2B):
/// - Web URL: split `[ label | QR ]` pill; left copies immediately (with optional browser action), right opens click-anchored QR + full URL popover.
/// - Poster sun-code: `[ 扫码报名 ]` opening click-anchored original poster sun-code popover + View Full Poster.
/// - `#小程序://` jump code or App passphrase: single 1-click copy pill (never fabricates an invalid QR code).
public struct EntrySplitActionControl: View {
    let entry: OfferEntry
    let titleOverride: String?
    let prominent: Bool
    let compact: Bool
    let onCopied: (String, URL?) -> Void
    let onOpenPoster: (() -> Void)?

    @State private var showQRPopover = false

    public init(
        entry: OfferEntry,
        titleOverride: String? = nil,
        prominent: Bool = false,
        compact: Bool = false,
        onCopied: @escaping (String, URL?) -> Void,
        onOpenPoster: (() -> Void)? = nil
    ) {
        self.entry = entry
        self.titleOverride = titleOverride
        self.prominent = prominent
        self.compact = compact
        self.onCopied = onCopied
        self.onOpenPoster = onOpenPoster
    }

    private var mode: EntryPresentationMode {
        EntryPresentationMode.classify(entry)
    }

    public var body: some View {
        switch mode {
        case .webURL:
            HStack(spacing: 0) {
                Button(action: copyPrimary) {
                    Text(titleOverride ?? entry.label)
                        .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .padding(.leading, compact ? 10 : 14)
                        .padding(.trailing, compact ? 8 : 11)
                        .padding(.vertical, compact ? 5 : 7)
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(prominent ? Color.white.opacity(0.28) : Color.accentColor.opacity(0.22))
                    .frame(width: 1)
                    .padding(.vertical, 5)

                Button {
                    showQRPopover.toggle()
                } label: {
                    Image(systemName: "qrcode")
                        .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .padding(.horizontal, compact ? 8 : 11)
                        .padding(.vertical, compact ? 5 : 7)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("显示二维码")
                .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                    webQRPopoverContent
                }
            }
            .foregroundStyle(prominent ? Color.white : Color.accentColor)
            .background(
                prominent ? Color.accentColor : Color.accentColor.opacity(0.12),
                in: Capsule()
            )

        case .posterSunCode:
            Button {
                showQRPopover.toggle()
            } label: {
                Label("扫码报名", systemImage: "qrcode")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(compact ? .small : .regular)
            .popover(isPresented: $showQRPopover, arrowEdge: .top) {
                posterSunPopoverContent
            }

        case .miniProgramJumpCode:
            actionPill(title: "复制小程序码", systemImage: "doc.on.doc", action: copyPrimary)

        case .appPassphrase:
            actionPill(title: "复制口令", systemImage: "doc.on.doc", action: copyPrimary)
        }
    }

    @ViewBuilder
    private func actionPill(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(action: action) {
                Label(title, systemImage: systemImage)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(compact ? .small : .regular)
        } else {
            Button(action: action) {
                Label(title, systemImage: systemImage)
            }
            .buttonStyle(.bordered)
            .controlSize(compact ? .small : .regular)
        }
    }

    private var webQRPopoverContent: some View {
        VStack(spacing: 10) {
            if let cgImage = QRCodeRenderer.generateCGImage(from: entry.value, dimension: 156) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 144, height: 144)
                    .padding(10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text(entry.value)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            HStack(spacing: 8) {
                Button("复制链接") {
                    copyPrimary()
                    showQRPopover = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let url = URL(string: entry.value) {
                    Button("浏览器打开") {
                        #if canImport(AppKit)
                        NSWorkspace.shared.open(url)
                        #endif
                        showQRPopover = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 248)
    }

    private var posterSunPopoverContent: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.white)
                    .frame(width: 144, height: 144)
                Circle()
                    .strokeBorder(Color.green.opacity(0.75), style: StrokeStyle(lineWidth: 4, dash: [6, 4]))
                    .frame(width: 132, height: 132)
                Circle()
                    .strokeBorder(Color.primary.opacity(0.8), style: StrokeStyle(lineWidth: 4, dash: [10, 5, 3, 5]))
                    .frame(width: 96, height: 96)
                Image(systemName: "qrcode")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.green)
            }
            .padding(10)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let onOpenPoster {
                Button("查看完整海报") {
                    showQRPopover = false
                    onOpenPoster()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 210)
    }

    private func copyPrimary() {
        copyTextToPasteboard(entry.value)
        switch mode {
        case .webURL:
            onCopied("已复制链接", URL(string: entry.value))
        case .miniProgramJumpCode:
            onCopied("已复制小程序码 · 粘贴到微信即可打开", nil)
        case .appPassphrase:
            onCopied("已复制「\(entry.value)」· 打开对应 App 粘贴或搜索", nil)
        case .posterSunCode:
            showQRPopover = true
        }
    }
}

/// Sheet shown when inspecting an entry directly: adapts cleanly to the 4 real entry modes without fabricating invalid QR codes.
public struct EntryLinkSheet: View {
    let entry: OfferEntry
    let campaignTitle: String?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    public init(entry: OfferEntry, campaignTitle: String? = nil) {
        self.entry = entry
        self.campaignTitle = campaignTitle
    }

    private var mode: EntryPresentationMode {
        EntryPresentationMode.classify(entry)
    }

    public var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(entry.label)
                    .font(.headline)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let campaignTitle, !campaignTitle.isEmpty {
                Text(campaignTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if mode == .webURL,
               let cgImage = QRCodeRenderer.generateCGImage(from: entry.value, dimension: 180) {
                Image(decorative: cgImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .padding(14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            Text(entry.value)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 10) {
                Button("关闭") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    copyTextToPasteboard(entry.value)
                    copied = true
                } label: {
                    Label(copied ? "已复制链接" : "复制链接", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}

/// Copies a string to the system pasteboard on macOS.
@MainActor
public func copyTextToPasteboard(_ text: String) {
    #if canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}

/// Displays a human-readable Chinese label for `ReminderLevel`.
public func reminderLevelDisplay(_ level: ReminderLevel) -> String {
    switch level {
    case .off: return "提醒关闭"
    case .normal: return "常规提醒"
    case .mustGrab: return "必抢提醒"
    }
}

/// Displays a human-readable Chinese label for `OfferCategory`.
public func offerCategoryDisplay(_ category: OfferCategory) -> String {
    switch category {
    case .taskCampaign: return "达标挑战"
    case .timedDrop: return "定时抢购"
    case .directDiscount: return "直接满减"
    case .cardApply: return "办卡礼"
    case .pointsBonus: return "积分里程"
    }
}

/// Displays a human-readable Chinese label for `WalletFamily`.
public func walletFamilyDisplay(_ family: WalletFamily) -> String {
    switch family {
    case .voucherInstance: return "单张券"
    case .allowancePool: return "共享点数池"
    case .pointsMilesAccount: return "积分里程"
    case .membershipStatus: return "会员等级"
    case .standingPrivilege: return "常驻礼遇"
    case .recurringClaimRight: return "领取资格"
    }
}

/// Displays a human-readable Chinese label for `SourceErrorCategory`.
public func sourceErrorCategoryDisplay(_ category: SourceErrorCategory) -> String {
    switch category {
    case .falseNegative: return "漏识别（应入库未入库）"
    case .falsePositive: return "误识别（不应入库却入库）"
    case .extractionError: return "字段提取错误"
    case .mergeOrRoutingError: return "合并 / 机构归属错误"
    case .receiptOrProgressError: return "回执 / 进度识别错误"
    case .other: return "其他错误"
    }
}

/// Displays a human-readable Chinese label for `SourceConsumptionOutcome`.
public func sourceOutcomeDisplay(_ outcome: SourceConsumptionOutcome) -> (label: String, tone: SemanticTag.Tone) {
    switch outcome {
    case .ingested: return ("已入库", .positive)
    case .filteredOut: return ("已过滤忽略", .neutral)
    case .failed: return ("识别失败", .warning)
    case .pending: return ("待处理", .accent)
    }
}

/// Displays a concise Chinese label for an `OfferFieldChange`.
public func offerFieldChangeLabel(_ change: OfferFieldChange) -> String {
    let fieldName: String = switch change.field {
    case "deadline": "截止"
    case "benefit": "优惠"
    case "title": "标题"
    case "cadence": "频次"
    case "path": "路径"
    default: change.field
    }
    return "\(fieldName) \(change.previous) → \(change.current)"
}
