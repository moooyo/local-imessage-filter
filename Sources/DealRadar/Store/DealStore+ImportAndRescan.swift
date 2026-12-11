import AppKit
import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Single Item & Snippet Rescan

    public func reanalyzeDeal(_ deal: DealItem, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        reanalyzingDealID = deal.id
        defer { reanalyzingDealID = nil }

        let previous = deal
        let otherDeals = deals.filter { $0.id != deal.id }
        let input = DealAnalysisInput(
            sender: deal.sender,
            text: deal.rawText,
            imageURLs: deal.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: deal.discoveredAt,
            sourceKind: deal.sourceKind,
            sourceMessageID: deal.sourceMessageID,
            userHint: userHint,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: deal.rawText, from: otherDeals)
        )

        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings, overrideMode: overrideMode)
            var updated = deal
            updated.offerKind = result.offerKind
            if result.offerKind == .campaign {
                var mergedCampaign = result.campaignDetails ?? CampaignDetails(rewardDescription: result.benefitSummary)
                // Preserve user's tracked event-sourced progress ledger when re-analyzing.
                if let existing = deal.campaign {
                    mergedCampaign.periodKey = existing.periodKey
                    mergedCampaign.progressEvents = existing.progressEvents
                    mergedCampaign.verifiedValue = existing.verifiedValue
                    mergedCampaign.verifiedAsOf = existing.verifiedAsOf
                    mergedCampaign.estimatedDelta = existing.estimatedDelta
                    mergedCampaign.currentValue = existing.currentValue
                    mergedCampaign.linkedRewardDealIDs = existing.linkedRewardDealIDs
                    mergedCampaign.completedCycles = existing.completedCycles
                }
                updated.campaign = mergedCampaign
                if updated.campaignLifecycle == nil {
                    updated.lifecycle = .campaign(deal.isDone ? .completed : (deal.isIgnored ? .ignored : result.suggestedCampaignLifecycle))
                }
            } else {
                updated.campaign = nil
                if updated.rewardLifecycle == nil {
                    updated.lifecycle = .reward(deal.isDone ? .redeemed : (deal.isIgnored ? .ignored : .available))
                }
            }
            if !result.issuerName.isEmpty { updated.issuerName = result.issuerName }
            updated.domain = result.domain
            if !result.title.isEmpty { updated.title = result.title }
            if !result.benefitSummary.isEmpty { updated.benefitSummary = result.benefitSummary }
            updated.conditions = result.conditions
            updated.startTime = result.startTime
            updated.expireTime = result.expireTime
            updated.rawTimeText = result.rawTimeText
            updated.actionEntries = result.actionEntries
            updated.confidence = result.confidence
            updated.needsReview = result.needsReview
            updated.aiReason = result.reason
            if !result.ocrText.isEmpty { updated.ocrText = result.ocrText }

            if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
                deals[idx] = updated
                if let (persisted, _) = try? await repository.upsertLocalDeal(updated, origin: .localUser) {
                    replaceDealInMemory(persisted)
                }
                pendingUndoDeal = (deal.id, previous)
                showToast("已更新识别结果")
            }
        } catch {
            globalErrorBanner = "重新分析失败：\(error.localizedDescription)"
        }
    }

    public func scanSelectedSnippet(_ snippet: String, from parentDeal: DealItem) async {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        reanalyzingDealID = parentDeal.id
        defer { reanalyzingDealID = nil }

        let input = DealAnalysisInput(
            sender: parentDeal.sender,
            text: trimmed,
            receivedAt: parentDeal.discoveredAt,
            sourceKind: .snippetRescan
        )

        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings)
            if result.isDeal {
                let newDeal = DealIngestionPipeline.buildDealItem(
                    from: result,
                    input: input,
                    persistedImagePaths: []
                )
                deals.insert(newDeal, at: 0)
                if let (persisted, _) = try? await repository.upsertLocalDeal(newDeal, origin: .localIngestion) {
                    replaceDealInMemory(persisted, insertIfMissing: true)
                }
                selectedDealID = newDeal.id
                showToast("已从选中文本提取新\(newDeal.offerKind.displayName)")
            } else {
                showToast("选中文本未识别为目标优惠：\(result.reason)")
            }
        } catch {
            globalErrorBanner = "片段扫描失败：\(error.localizedDescription)"
        }
    }

    public func reanalyzeLogEntry(_ entry: ScanLogEntry, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        let input = DealAnalysisInput(
            sender: entry.sender,
            text: entry.rawText,
            imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: entry.effectiveMessageDate,
            sourceKind: entry.sourceKind,
            sourceMessageID: entry.sourceMessageID,
            userHint: userHint
        )
        do {
            let result = try await aiAnalyzer.analyze(input: input, settings: settings, overrideMode: overrideMode)
            var updatedEntry = entry
            updatedEntry.aiReason = result.reason
            updatedEntry.errorMessage = nil
            updatedEntry.providerName = result.providerName

            if result.isDeal {
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: input,
                    persistedImagePaths: entry.imageFilePaths,
                    deals: &deals,
                    duplicateHandling: .autoMerge,
                    notifyUser: false
                )
                applyIngestionSideEffects(ingested, notifyUser: false)
                updatedEntry.aiReason = ingested.logReason
                updatedEntry.outcome = .archived
                updatedEntry.linkedDealID = ingested.linkedDealID
                if let targetID = ingested.linkedDealID,
                   let targetDeal = deals.first(where: { $0.id == targetID }) {
                    selectedDestination = targetDeal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                    selectedDealID = targetDeal.id
                    showToast("重新分析命中\(targetDeal.offerKind.displayName)，已收录")
                }
            } else {
                updatedEntry.outcome = .notDeal
                showToast("重新分析结果仍为非目标优惠")
            }

            if let idx = scanLogs.firstIndex(where: { $0.id == entry.id }) {
                scanLogs[idx] = updatedEntry
            }
            try? await repository.upsertScanLog(updatedEntry)
            await reloadScanLogsFromDisk()
        } catch {
            globalErrorBanner = "重新分析失败：\(error.localizedDescription)"
        }
    }

    public func recoverLogEntryAsDeal(_ entry: ScanLogEntry) {
        let deal = DealItem(
            offerKind: .reward,
            issuerName: entry.sender.isEmpty ? "未注明机构" : entry.sender,
            domain: .bank,
            title: String(entry.snippet.prefix(40)),
            benefitSummary: "手动从扫描记录捞回，请补充关键信息",
            needsReview: true,
            aiReason: entry.aiReason.isEmpty ? "用户手动捞回" : entry.aiReason,
            lifecycle: .reward(.available),
            isRead: false,
            sourceKind: entry.sourceKind,
            sender: entry.sender,
            sourceMessageID: entry.sourceMessageID,
            contentHash: entry.contentHash,
            rawText: entry.rawText,
            imageFilePaths: entry.imageFilePaths,
            discoveredAt: entry.effectiveMessageDate,
            userEdited: true
        )
        deals.insert(deal, at: 0)

        var updatedLog = entry
        if let idx = scanLogs.firstIndex(where: { $0.id == entry.id }) {
            scanLogs[idx].outcome = .archived
            scanLogs[idx].linkedDealID = deal.id
            updatedLog = scanLogs[idx]
        } else {
            updatedLog.outcome = .archived
            updatedLog.errorMessage = nil
            updatedLog.linkedDealID = deal.id
        }

        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.upsertLocalDeal(deal, origin: .localUser) {
                self?.replaceDealInMemory(persisted, insertIfMissing: true)
                try? await repository.recordAIFeedback(AIFeedbackRecord(
                    dealID: persisted.id,
                    snippet: persisted.rawText.isEmpty ? persisted.title : persisted.rawText,
                    isDeal: true,
                    issuerName: persisted.issuerName,
                    domain: persisted.domain,
                    offerKind: persisted.offerKind,
                    correctionKind: .promotedFromLog
                ))
            }
            try? await repository.upsertScanLog(updatedLog)
            await self?.reloadScanLogsFromDisk()
        }

        selectedDestination = .pendingRewards
        selectedDealID = deal.id
        showToast("已捞回至「待领奖励」")
    }

    // MARK: - Quick Paste / Drag-and-Drop Import

    public func openQuickImportFromClipboard() {
        let pasteboard = NSPasteboard.general
        var pastedText = ""
        var imageURLs: [URL] = []

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                    imageURLs.append(url)
                }
            }
        }

        if imageURLs.isEmpty, let image = NSImage(pasteboard: pasteboard), let savedURL = persistTempImage(image) {
            imageURLs.append(savedURL)
        }

        if let str = pasteboard.string(forType: .string) {
            pastedText = str
        }

        quickImportInitialText = pastedText
        quickImportInitialImageURLs = imageURLs
        showQuickImportSheet = true
    }

    public func openQuickImportWithDroppedURLs(_ urls: [URL]) {
        var images: [URL] = []
        var texts: [String] = []

        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"].contains(ext) {
                images.append(url)
            } else if ["txt", "md"].contains(ext), let text = try? String(contentsOf: url, encoding: .utf8) {
                texts.append(text)
            }
        }

        quickImportInitialText = texts.joined(separator: "\n\n")
        quickImportInitialImageURLs = images
        showQuickImportSheet = true
    }

    public func runQuickImport(text: String, imageURLs: [URL], sourceNote: String) async -> QuickImportOutcome {
        let persistedPaths = await persistAttachments(from: imageURLs)
        let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }
        let kind: SourceKind = persistedPaths.isEmpty ? .manualPaste : .manualImage
        let sender = sourceNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "手动录入" : sourceNote.trimmingCharacters(in: .whitespacesAndNewlines)

        // When user pastes a bare URL (no screenshot and minimal copy), fetch page metadata (HTTP + headless WKWebView).
        var enrichedText = text
        if persistedPaths.isEmpty,
           URLMetadataService.isMostlyBareURL(text),
           let url = URLMetadataService.extractFirstURL(from: text) {
            let meta = await URLMetadataService.fetchMetadata(for: url)
            if meta.hasUsefulContent {
                enrichedText = "\(text)\n\n\(meta.combinedSummary)"
            } else if meta.isOpaqueAppRedirect {
                let placeholderDeal = DealItem(
                    issuerName: url.host ?? "未注明机构",
                    title: url.host ?? "活动链接",
                    actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: url.absoluteString, verifiedInSource: true)],
                    sourceKind: .manualPaste,
                    sender: sender,
                    rawText: text
                )
                return .notDeal(
                    reason: "该链接为 App 加密唤起页，网页本身不含活动文案。请返回补充粘贴活动标题，或直接拖入微信/银行卡片截图（链接已保留）。",
                    candidate: placeholderDeal
                )
            }
        }

        let input = DealAnalysisInput(
            sender: sender,
            text: enrichedText,
            imageURLs: persistedURLs,
            receivedAt: Date(),
            sourceKind: kind,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: enrichedText, from: deals)
        )

        do {
            let results = try await aiAnalyzer.analyzeMultiple(input: input, settings: settings)
            let validResults = results.filter(\.isDeal)

            if validResults.isEmpty {
                let first = results.first
                let fallbackCandidate = first.map {
                    DealIngestionPipeline.buildDealItem(from: $0, input: input, persistedImagePaths: persistedPaths)
                } ?? DealItem(issuerName: "未注明机构", title: String(text.prefix(32)), rawText: text, imageFilePaths: persistedPaths)
                let reason = first?.reason ?? ""
                recordLog(
                    for: input,
                    persistedPaths: persistedPaths,
                    outcome: .notDeal,
                    reason: reason,
                    errorMessage: nil,
                    providerName: first?.providerName ?? activeEngineLabel,
                    linkedDealID: nil
                )
                return .notDeal(reason: reason.isEmpty ? "不属于当前关注的银行、卡组织、支付平台或航司优惠活动" : reason, candidate: fallbackCandidate)
            }

            if validResults.count == 1, let result = validResults.first {
                let candidatePreview = DealIngestionPipeline.buildDealItem(from: result, input: input, persistedImagePaths: persistedPaths)
                if case .unique = DeduplicationService.findDuplicate(for: candidatePreview, in: deals) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(for: candidatePreview, in: deals)
                    for item in grayZone {
                        if await aiAnalyzer.judgeSameOffer(candidate: candidatePreview, existing: item.existing, settings: settings) {
                            return .duplicate(existing: item.existing, candidate: candidatePreview)
                        }
                    }
                }
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: input,
                    persistedImagePaths: persistedPaths,
                    deals: &deals,
                    duplicateHandling: .reportDuplicate,
                    notifyUser: false
                )
                switch ingested.action {
                case .inserted(let savedDeal):
                    let completedTitle = applyIngestionSideEffects(ingested, notifyUser: false)
                    recordLog(for: input, persistedPaths: persistedPaths, outcome: .archived, reason: savedDeal.aiReason, errorMessage: nil, providerName: result.providerName, linkedDealID: savedDeal.id)
                    selectedDestination = savedDeal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                    selectedDealID = savedDeal.id
                    if let completedTitle {
                        showToast("已收录\(savedDeal.offerKind.displayName)，并自动完成活动「\(completedTitle)」")
                    } else {
                        showToast("已识别并收录\(savedDeal.offerKind.displayName)")
                    }
                    return .saved(savedDeal)
                case .duplicateFound(let existing, let candidate):
                    return .duplicate(existing: existing, candidate: candidate)
                case .updatedExact(let deal), .mergedSimilar(let deal):
                    return .saved(deal)
                }
            }

            // Multiple distinct offers split from one screenshot or pasted list: save each unique deal independently.
            var savedDeals: [DealItem] = []
            var duplicateCount = 0
            for (idx, result) in validResults.enumerated() {
                var segInput = input
                if segInput.text.isEmpty {
                    segInput.text = "\(result.issuerName)：\(result.title)\n\(result.benefitSummary)"
                }
                // Give each split card a distinct contentHash so two cards from the same image never collide on Level-1 hash.
                let segmentHash = DeduplicationService.contentHash(
                    text: "\(result.issuerName)#\(result.title)#\(idx)",
                    imagePaths: persistedPaths
                )
                let ingested = DealIngestionPipeline.ingest(
                    result: result,
                    input: segInput,
                    persistedImagePaths: persistedPaths,
                    deals: &deals,
                    duplicateHandling: .reportDuplicate,
                    notifyUser: false,
                    contentHashOverride: segmentHash
                )
                switch ingested.action {
                case .inserted(let savedDeal):
                    applyIngestionSideEffects(ingested, notifyUser: false)
                    recordLog(
                        for: segInput,
                        persistedPaths: persistedPaths,
                        outcome: .archived,
                        reason: result.reason,
                        errorMessage: nil,
                        providerName: result.providerName,
                        linkedDealID: savedDeal.id
                    )
                    savedDeals.append(savedDeal)
                case .duplicateFound, .updatedExact, .mergedSimilar:
                    duplicateCount += 1
                }
            }

            if let firstSaved = savedDeals.first {
                selectedDestination = firstSaved.offerKind == .campaign ? .activeCampaigns : .pendingRewards
                selectedDealID = firstSaved.id
                let dupSuffix = duplicateCount > 0 ? "（跳过 \(duplicateCount) 条重复）" : ""
                showToast("已拆分并收录 \(savedDeals.count) 条优惠\(dupSuffix)")
                return .savedMultiple(saved: savedDeals, skippedDuplicates: duplicateCount)
            } else {
                showToast("识别到 \(validResults.count) 条活动，均已存在未重复收录")
                return .savedMultiple(saved: [], skippedDuplicates: duplicateCount)
            }
        } catch {
            recordLog(for: input, persistedPaths: persistedPaths, outcome: .failed, reason: "", errorMessage: error.localizedDescription, providerName: activeEngineLabel, linkedDealID: nil)
            return .failed(error.localizedDescription)
        }
    }

    public func commitManualDeal(_ deal: DealItem, mergeInto existingID: UUID? = nil) {
        if let existingID, let idx = deals.firstIndex(where: { $0.id == existingID }) {
            let merged = DeduplicationService.merge(incoming: deal, into: deals[idx])
            deals[idx] = merged
            Task { [weak self, repository] in
                if let (persisted, _) = try? await repository.upsertLocalDeal(merged, origin: .localUser) {
                    self?.replaceDealInMemory(persisted)
                }
            }
            selectedDestination = merged.offerKind == .campaign ? .activeCampaigns : .pendingRewards
            selectedDealID = merged.id
            showToast("已合并到已有优惠")
        } else {
            deals.insert(deal, at: 0)
            Task { [weak self, repository] in
                if let (persisted, _) = try? await repository.upsertLocalDeal(deal, origin: .localUser) {
                    self?.replaceDealInMemory(persisted, insertIfMissing: true)
                }
            }
            selectedDestination = deal.offerKind == .campaign ? .activeCampaigns : .pendingRewards
            selectedDealID = deal.id
            showToast("已收录新\(deal.offerKind.displayName)")
        }
    }

    public func persistTempImage(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let url = repository.attachmentsDirectoryURL.appendingPathComponent("paste-\(UUID().uuidString).png")
        do {
            try png.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    public func openBlankQuickImport() {
        quickImportInitialText = ""
        quickImportInitialImageURLs = []
        showQuickImportSheet = true
    }

    // MARK: - Private Pipeline Helpers

    enum MessageProcessOutcome {
        case foundDeal
        case analyzedNoDeal
        case skipped
    }

    func shouldSkipMessage(_ message: IncomingMessage, rescanMode: RescanMode) -> Bool {
        let hash = DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths)
        let alreadyInDeals = deals.first(where: { $0.sourceMessageID == message.sourceMessageID || $0.contentHash == hash })
        let existingLog = scanLogs.first(where: { $0.sourceMessageID == message.sourceMessageID || $0.contentHash == hash })

        switch rescanMode {
        case .unscannedAndFailed:
            if alreadyInDeals != nil { return true }
            if let log = existingLog, log.outcome != .failed { return true }
            return false
        case .includeNotDeals:
            return alreadyInDeals != nil
        case .full:
            return false
        }
    }

    func applyAnalysisResult(
        _ outcome: Result<DealAnalysisResult, Error>,
        for message: IncomingMessage,
        notifyUser: Bool,
        fallbackProviderName: String,
        deferLogUIRefresh: Bool = false,
        suppressGlobalErrorBanner: Bool = false
    ) -> Bool {
        let input = DealAnalysisInput(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID
        )

        switch outcome {
        case .success(let result):
            guard result.isDeal else {
                recordLog(for: input, persistedPaths: message.attachmentPaths, outcome: .notDeal, reason: result.reason, errorMessage: nil, providerName: result.providerName, linkedDealID: nil, updateMemoryList: !deferLogUIRefresh)
                return false
            }

            let ingested = DealIngestionPipeline.ingest(
                result: result,
                input: input,
                persistedImagePaths: message.attachmentPaths,
                deals: &deals,
                duplicateHandling: .autoMerge,
                notifyUser: notifyUser
            )
            applyIngestionSideEffects(ingested, notifyUser: notifyUser)
            recordLog(
                for: input,
                persistedPaths: message.attachmentPaths,
                outcome: .archived,
                reason: ingested.logReason,
                errorMessage: nil,
                providerName: result.providerName,
                linkedDealID: ingested.linkedDealID,
                updateMemoryList: !deferLogUIRefresh
            )
            if case .inserted = ingested.action {
                return true
            }
            return false
        case .failure(let error):
            recordLog(for: input, persistedPaths: message.attachmentPaths, outcome: .failed, reason: "", errorMessage: error.localizedDescription, providerName: fallbackProviderName, linkedDealID: nil, updateMemoryList: !deferLogUIRefresh)
            if settings.aiEngineMode == .cloudAPI && !suppressGlobalErrorBanner {
                globalErrorBanner = error.localizedDescription
            }
            return false
        }
    }

    func processIncomingMessage(_ message: IncomingMessage, rescanMode: RescanMode, notifyUser: Bool) async -> MessageProcessOutcome {
        if shouldSkipMessage(message, rescanMode: rescanMode) {
            return .skipped
        }

        let input = DealAnalysisInput(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID,
            feedbackExamples: UserFeedbackMemory.retrieveRelevantExamples(for: message.text, from: deals)
        )

        let result: Result<DealAnalysisResult, Error>
        do {
            let analyzed = try await aiAnalyzer.analyze(input: input, settings: settings)
            // Gray-zone cross-source deduplication refinement for live incoming messages.
            if analyzed.isDeal {
                let preview = DealIngestionPipeline.buildDealItem(from: analyzed, input: input, persistedImagePaths: message.attachmentPaths)
                if case .unique = DeduplicationService.findDuplicate(for: preview, in: deals) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(for: preview, in: deals)
                    for item in grayZone {
                        if await aiAnalyzer.judgeSameOffer(candidate: preview, existing: item.existing, settings: settings),
                           let idx = deals.firstIndex(where: { $0.id == item.existing.id }) {
                            let merged = DeduplicationService.merge(incoming: preview, into: deals[idx])
                            deals[idx] = merged
                            if let (persisted, _) = try? await repository.upsertLocalDeal(merged, origin: .localIngestion) {
                                replaceDealInMemory(persisted)
                            }
                            recordLog(
                                for: input,
                                persistedPaths: message.attachmentPaths,
                                outcome: .archived,
                                reason: "灰区语义判重已合并到：\(item.existing.title)",
                                errorMessage: nil,
                                providerName: analyzed.providerName,
                                linkedDealID: item.existing.id
                            )
                            return .analyzedNoDeal
                        }
                    }
                }
            }
            result = .success(analyzed)
        } catch {
            result = .failure(error)
        }
        let found = applyAnalysisResult(result, for: message, notifyUser: notifyUser, fallbackProviderName: activeEngineLabel)
        return found ? .foundDeal : .analyzedNoDeal
    }

    func recordLog(
        for input: DealAnalysisInput,
        persistedPaths: [String],
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        updateMemoryList: Bool = true
    ) {
        let baseText = input.text.isEmpty ? "[图片] \(persistedPaths.count) 张" : input.text
        let snippet = baseText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = ScanLogEntry(
            timestamp: Date(),
            messageDate: input.receivedAt,
            sourceKind: input.sourceKind,
            sender: input.sender,
            sourceMessageID: input.sourceMessageID,
            contentHash: DeduplicationService.contentHash(text: input.text, imagePaths: persistedPaths),
            snippet: String(snippet.prefix(120)),
            rawText: input.text,
            imageFilePaths: persistedPaths,
            outcome: outcome,
            aiReason: reason,
            errorMessage: errorMessage,
            providerName: providerName,
            linkedDealID: linkedDealID
        )
        Task { [repository] in
            try? await repository.upsertScanLog(entry)
        }
        if outcome == .failed {
            failedScanLogsCount += 1
        }
        if updateMemoryList {
            scanLogs.insert(entry, at: 0)
            if scanLogs.count > 500 {
                scanLogs = Array(scanLogs.prefix(500))
            }
            if outcome == .failed {
                failedScanLogs.insert(entry, at: 0)
            }
        }
    }

    func persistAttachments(from urls: [URL]) async -> [String] {
        var saved: [String] = []
        for url in urls {
            if let data = try? Data(contentsOf: url),
               let stored = try? await repository.attachments.ingestImageData(data) {
                saved.append(stored.fileURL.path)
            } else if FileManager.default.fileExists(atPath: url.path) {
                saved.append(url.path)
            }
        }
        return saved
    }
}
