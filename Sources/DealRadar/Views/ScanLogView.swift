import SwiftUI

struct ScanLogListView: View {
    @Bindable var store: DealStore
    var failedOnly: Bool = false
    @State private var outcomeFilter: ScanOutcome?

    private var filteredLogs: [ScanLogEntry] {
        if failedOnly {
            return store.failedScanLogs
        }
        guard let outcomeFilter else { return store.scanLogs }
        return store.scanLogs.filter { $0.outcome == outcomeFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceBannerStack(store: store)

            Group {
                if filteredLogs.isEmpty {
                    if failedOnly {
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
            } else {
                ToolbarItem(placement: .automatic) {
                    Picker("筛选", selection: $outcomeFilter) {
                        Text("全部").tag(ScanOutcome?.none)
                        ForEach(ScanOutcome.allCases) { outcome in
                            Text(outcome.displayName).tag(ScanOutcome?.some(outcome))
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }
                if store.failedScanLogsCount > 0 {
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
    }
}

struct ScanLogDetailView: View {
    @Bindable var store: DealStore
    let entry: ScanLogEntry

    @State private var isReanalyzing = false
    @State private var overrideMode: AIEngineMode?
    @State private var hintText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.sender.isEmpty ? entry.sourceKind.displayName : entry.sender)
                            .font(.title3.weight(.semibold))
                        Text("\(entry.sourceKind.displayName) · \(entry.timestamp.formatted(date: .abbreviated, time: .shortened)) · \(entry.providerName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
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
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 740, alignment: .leading)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isReanalyzing {
                    ProgressView().controlSize(.small)
                }
                Button("重新分析") {
                    isReanalyzing = true
                    let mode = overrideMode
                    let hint = hintText
                    Task {
                        await store.reanalyzeLogEntry(entry, overrideMode: mode, userHint: hint)
                        isReanalyzing = false
                    }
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
}
