import AppKit
import SwiftUI

struct ScanLogListView: View {
    @Bindable var store: DealStore
    var failedOnly: Bool = false
    @State private var outcomeFilter: ScanOutcome?
    @State private var searchQuery: String = ""

    private var hasActiveFilter: Bool {
        (!failedOnly && outcomeFilter != nil) || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var filteredLogs: [ScanLogEntry] {
        let base: [ScanLogEntry]
        if failedOnly {
            base = store.failedScanLogs
        } else if let outcomeFilter {
            base = store.scanLogs.filter { $0.outcome == outcomeFilter }
        } else {
            base = store.scanLogs
        }

        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { entry in
            entry.sender.localizedCaseInsensitiveContains(query)
                || entry.snippet.localizedCaseInsensitiveContains(query)
                || entry.rawText.localizedCaseInsensitiveContains(query)
                || entry.aiReason.localizedCaseInsensitiveContains(query)
                || (entry.errorMessage?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBannerStack(store: store)

            if !failedOnly {
                Picker("筛选", selection: $outcomeFilter) {
                    Text("全部").tag(ScanOutcome?.none)
                    ForEach(ScanOutcome.allCases) { outcome in
                        Text(outcome.displayName).tag(ScanOutcome?.some(outcome))
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Group {
                if filteredLogs.isEmpty {
                    if hasActiveFilter {
                        ContentUnavailableView {
                            Label("无匹配扫描记录", systemImage: "magnifyingglass")
                        } description: {
                            Text("尝试更换关键词，或清除当前的筛选条件。")
                        } actions: {
                            Button("清除筛选") {
                                outcomeFilter = nil
                                searchQuery = ""
                            }
                            .buttonStyle(.glass)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if failedOnly {
                        ContentUnavailableView(
                            "没有识别失败的消息",
                            systemImage: "checkmark.shield",
                            description: Text("所有自动重试后仍失败的消息都会集中在这里，确保不会静默漏掉任何优惠。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            "暂无扫描记录",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("AI 判定为非优惠或识别失败的消息会记录在这里，方便核对和一键捞回。")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    List(selection: $store.selectedLogID) {
                        ForEach(filteredLogs) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.sender.isEmpty ? entry.sourceKind.displayName : entry.sender)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    outcomeBadge(entry.outcome)
                                }
                                Text(entry.snippet)
                                    .font(.callout)
                                    .lineLimit(2)
                                if !entry.aiReason.isEmpty {
                                    Text(entry.aiReason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else if let err = entry.errorMessage {
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .lineLimit(1)
                                }
                                Text(entry.timestamp, format: .dateTime.month().day().hour().minute())
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                            .tag(entry.id)
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
        .navigationTitle(failedOnly ? "识别失败" : "扫描记录")
        .searchable(text: $searchQuery, placement: .toolbar, prompt: "搜索发件人、内容或判定说明")
        .onAppear {
            Task {
                await store.reloadScanLogsFromDisk()
                if failedOnly {
                    store.syncSelectionWithFilteredList()
                }
            }
        }
        .toolbar {
            if failedOnly {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.retryAllFailedLogs()
                    } label: {
                        Label("全部重试", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(store.failedScanLogs.isEmpty || store.scanProgress != nil)
                    .help("用当前 AI 引擎重新扫描所有失败记录")
                }
            } else if store.failedScanLogsCount > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.retryAllFailedLogs()
                    } label: {
                        Label("重试失败项 (\(store.failedScanLogsCount))", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.scanProgress != nil)
                }
            }
        }
    }

    private func outcomeBadge(_ outcome: ScanOutcome) -> some View {
        let color: Color = switch outcome {
        case .archived: .green
        case .notDeal: .secondary
        case .failed: .red
        }
        return Text(outcome.displayName)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

struct ScanLogDetailView: View {
    @Bindable var store: DealStore
    let entry: ScanLogEntry

    @State private var isReanalyzing = false
    @State private var overrideMode: AIEngineMode?
    @State private var hintText = ""
    @State private var lightboxImagePath: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.sender.isEmpty ? entry.sourceKind.displayName : entry.sender)
                            .font(.title3.weight(.semibold))
                        Text("\(entry.sourceKind.displayName) · \(entry.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(entry.providerName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let linkedID = entry.linkedDealID {
                        Button {
                            store.openDealByID(linkedID)
                        } label: {
                            Label("查看已收录优惠", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                    }
                }

                if let err = entry.errorMessage, !err.isEmpty {
                    SystemStatusBanner(
                        tone: .error,
                        message: err,
                        primaryActionTitle: nil,
                        primaryAction: nil,
                        secondaryActionTitle: nil,
                        secondaryAction: nil,
                        onDismiss: nil
                    )
                }

                if !entry.aiReason.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("AI 判定说明")
                            .font(.headline)
                        Text(entry.aiReason)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if !entry.imageFilePaths.isEmpty {
                    let validPaths = entry.imageFilePaths.filter { FileManager.default.fileExists(atPath: $0) }
                    if !validPaths.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("附带图片（\(validPaths.count)）")
                                .font(.headline)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(validPaths, id: \.self) { path in
                                        if let nsImage = NSImage(contentsOfFile: path) {
                                            Button {
                                                lightboxImagePath = path
                                            } label: {
                                                Image(nsImage: nsImage)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 112, height: 84)
                                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                            .help("点击查看大图")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("原始内容")
                        .font(.headline)
                    Text(entry.rawText.isEmpty ? "[纯图片消息]" : entry.rawText)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                }

                GroupBox("重新分析选项") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("使用引擎", selection: $overrideMode) {
                            Text("当前默认（\(store.activeEngineLabel)）").tag(AIEngineMode?.none)
                            ForEach(AIEngineMode.allCases) { mode in
                                Text(mode.displayName).tag(AIEngineMode?.some(mode))
                            }
                        }
                        TextField("补充一句提示词（可选），例如：这是会员续费优惠", text: $hintText)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Spacer()
                            if isReanalyzing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Button("重新分析") {
                                runReanalyze()
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                            .disabled(isReanalyzing)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 740, alignment: .leading)
        }
        .sheet(isPresented: Binding(
            get: { lightboxImagePath != nil },
            set: { if !$0 { lightboxImagePath = nil } }
        )) {
            if let path = lightboxImagePath {
                ImageLightboxSheet(imagePath: path)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isReanalyzing {
                    ProgressView().controlSize(.small)
                }
                if let linkedID = entry.linkedDealID {
                    Button("查看已收录优惠") {
                        store.openDealByID(linkedID)
                    }
                    .buttonStyle(.glass)
                }
                Button("重新分析") {
                    runReanalyze()
                }
                .buttonStyle(.glass)
                .disabled(isReanalyzing)

                if entry.outcome == .failed {
                    Button("标为已核对") {
                        store.dismissFailedLog(entry)
                    }
                    .buttonStyle(.glass)
                    .help("人工核对确认为非目标优惠后移出失败列表")
                }

                if entry.outcome != .archived {
                    Button("捞回为优惠") {
                        store.recoverLogEntryAsDeal(entry)
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
    }

    private func runReanalyze() {
        isReanalyzing = true
        let mode = overrideMode
        let hint = hintText
        Task {
            await store.reanalyzeLogEntry(entry, overrideMode: mode, userHint: hint)
            isReanalyzing = false
        }
    }
}
