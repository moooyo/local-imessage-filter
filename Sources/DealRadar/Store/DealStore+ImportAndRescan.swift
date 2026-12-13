import AppKit
import DealRadarCore
import Foundation

extension DealStore {

    /// Lightweight `Sendable` unified ingestion coordinator wrapping `repository` & `aiAnalyzer`.
    public var ingestionEngine: IngestionEngine {
        IngestionEngine(repository: repository, aiAnalyzer: aiAnalyzer)
    }

    // MARK: - Single Item & Snippet Rescan

    public func reanalyzeDeal(_ deal: DealItem, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        reanalyzingDealID = deal.id
        defer { reanalyzingDealID = nil }

        let previous = deal
        let feedback = (try? await repository.retrieveFeedbackExamples(for: deal.rawText)) ?? []
        let input = DealAnalysisInput(
            sender: deal.sender,
            text: deal.rawText,
            imageURLs: deal.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: deal.discoveredAt,
            sourceKind: deal.sourceKind,
            sourceMessageID: deal.sourceMessageID,
            userHint: userHint,
            feedbackExamples: feedback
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
            updated.regionScope = result.regionScope
            updated.conditions = result.conditions
            updated.startTime = result.startTime
            updated.expireTime = result.expireTime
            updated.rawTimeText = result.rawTimeText
            updated.actionEntries = result.actionEntries
            updated.confidence = result.confidence
            updated.needsReview = result.needsReview
            updated.aiReason = result.reason
            if !result.ocrText.isEmpty { updated.ocrText = result.ocrText }

            _ = try? await repository.upsertLocalDeal(updated, origin: .localUser)
            pendingUndoDeal = (deal.id, previous)
            showToast("已更新识别结果")
        } catch {
            globalErrorBanner = "重新分析失败：\(error.localizedDescription)"
        }
    }

    public func scanSelectedSnippet(_ snippet: String, from parentDeal: DealItem) async {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        reanalyzingDealID = parentDeal.id
        defer { reanalyzingDealID = nil }

        let envelope = RawIngestEnvelope(
            sender: parentDeal.sender,
            text: trimmed,
            receivedAt: parentDeal.discoveredAt,
            sourceKind: .snippetRescan
        )
        var options = IngestOptions.snippetRescan
        options.fallbackProviderName = activeEngineLabel

        do {
            let outcome = try await ingestionEngine.ingest(envelope, settings: settings, options: options)
            appendVisibleScanLog(outcome.scanLogEntry)
            if let inserted = outcome.insertedDeals.first {
                selectedDealID = inserted.id
                if let completed = outcome.autoCompletedCampaigns.first {
                    showToast("已从选中文本提取新\(inserted.offerKind.displayName)，并自动完成活动「\(completed.title)」")
                } else {
                    showToast("已从选中文本提取新\(inserted.offerKind.displayName)")
                }
            } else if let merged = outcome.mergedDeals.first {
                selectedDealID = merged.id
                showToast("选中文本与已有优惠重复，已合并至「\(merged.title)」")
            } else {
                showToast("选中文本未识别为目标优惠：\(outcome.rejectedReason ?? "")")
            }
        } catch {
            globalErrorBanner = "片段扫描失败：\(error.localizedDescription)"
        }
    }

    public func reanalyzeLogEntry(_ entry: ScanLogEntry, overrideMode: AIEngineMode? = nil, userHint: String? = nil) async {
        let envelope = RawIngestEnvelope(
            sender: entry.sender,
            text: entry.rawText,
            imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: entry.effectiveMessageDate,
            sourceKind: entry.sourceKind,
            sourceMessageID: entry.sourceMessageID,
            userHint: userHint
        )
        let options = IngestOptions(
            enableURLMetadataEnrichment: false,
            enableMultiOfferSplit: false,
            enableGrayZoneJudge: true,
            enableFeedbackMemory: true,
            duplicatePolicy: .mergeIntoExisting,
            persistAttachments: true,
            recordScanLog: false,
            skipStage1Triage: true,
            overrideMode: overrideMode,
            mutationOrigin: .localIngestion,
            fallbackProviderName: activeEngineLabel
        )

        do {
            let outcome = try await ingestionEngine.ingest(envelope, settings: settings, options: options)
            let firstResult = outcome.analysisResults.first
            var updatedEntry = entry
            updatedEntry.errorMessage = nil
            updatedEntry.providerName = (firstResult?.providerName.isEmpty == false ? firstResult!.providerName : activeEngineLabel)
            if !outcome.persistedImagePaths.isEmpty {
                updatedEntry.imageFilePaths = outcome.persistedImagePaths
            }

            if let targetDeal = outcome.insertedDeals.first ?? outcome.mergedDeals.first {
                updatedEntry.aiReason = outcome.logReason.isEmpty ? (firstResult?.reason ?? "") : outcome.logReason
                updatedEntry.outcome = .archived
                updatedEntry.linkedDealID = outcome.primaryLinkedDealID ?? targetDeal.id
                openDeal(id: targetDeal.id, destination: destination(for: targetDeal))
                showToast("重新分析命中\(targetDeal.offerKind.displayName)，已收录")
            } else {
                updatedEntry.aiReason = outcome.rejectedReason ?? firstResult?.reason ?? ""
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

        openDeal(id: deal.id, destination: .pendingRewards)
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

    public func runQuickImport(
        text: String,
        imageURLs: [URL],
        sourceNote: String,
        duplicatePolicy: DealIngestionPipeline.DuplicatePolicy = .reportDuplicate
    ) async -> QuickImportOutcome {
        let sender = sourceNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "手动录入"
            : sourceNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind: SourceKind = imageURLs.isEmpty ? .manualPaste : .manualImage
        let envelope = RawIngestEnvelope(
            sender: sender,
            text: text,
            imageURLs: imageURLs,
            receivedAt: Date(),
            sourceKind: kind,
            sourceNote: sourceNote
        )
        var options = IngestOptions.manualQuickImport
        options.duplicatePolicy = duplicatePolicy
        options.fallbackProviderName = activeEngineLabel

        do {
            let outcome = try await ingestionEngine.ingest(envelope, settings: settings, options: options)

            if outcome.isOpaqueAppRedirect {
                let candidate = outcome.rejectedCandidate ?? DealItem(
                    issuerName: "未注明机构",
                    title: "活动链接",
                    sourceKind: kind,
                    sender: sender,
                    rawText: text
                )
                return .notDeal(
                    reason: outcome.rejectedReason ?? "该链接为 App 加密唤起页，网页本身不含活动文案。",
                    candidate: candidate
                )
            }

            appendVisibleScanLog(outcome.scanLogEntry)

            let validCount = outcome.analysisResults.filter(\.isDeal).count
            if validCount == 0 {
                let fallbackCandidate = outcome.rejectedCandidate
                    ?? DealItem(issuerName: "未注明机构", title: String(text.prefix(32)), rawText: text, imageFilePaths: outcome.persistedImagePaths)
                let reason = outcome.rejectedReason ?? "不属于当前关注的银行、卡组织、支付平台或航司优惠活动"
                return .notDeal(reason: reason, candidate: fallbackCandidate)
            }

            if validCount == 1 {
                if let savedDeal = outcome.insertedDeals.first {
                    openDeal(id: savedDeal.id, destination: destination(for: savedDeal))
                    if let completedTitle = outcome.autoCompletedCampaigns.first?.title {
                        showToast("已收录\(savedDeal.offerKind.displayName)，并自动完成活动「\(completedTitle)」")
                    } else {
                        showToast("已识别并收录\(savedDeal.offerKind.displayName)")
                    }
                    return .saved(savedDeal)
                }
                if let dupPair = outcome.duplicatePairs.first {
                    return .duplicate(existing: dupPair.existing, candidate: dupPair.candidate)
                }
                if let mergedDeal = outcome.mergedDeals.first {
                    openDeal(id: mergedDeal.id, destination: destination(for: mergedDeal))
                    showToast("已合并到已有优惠")
                    return .saved(mergedDeal)
                }
            }

            // Multiple distinct offers split from one screenshot or pasted list.
            let savedDeals = outcome.insertedDeals
            let duplicateCount = outcome.duplicateMatches.count + outcome.mergedDeals.count
            if let firstSaved = savedDeals.first {
                openDeal(id: firstSaved.id, destination: destination(for: firstSaved))
                let dupSuffix = duplicateCount > 0 ? "（跳过 \(duplicateCount) 条重复）" : ""
                showToast("已拆分并收录 \(savedDeals.count) 条优惠\(dupSuffix)")
                return .savedMultiple(saved: savedDeals, skippedDuplicates: duplicateCount)
            } else {
                showToast("识别到 \(validCount) 条活动，均已存在未重复收录")
                return .savedMultiple(saved: [], skippedDuplicates: duplicateCount)
            }
        } catch {
            let persistedPaths = await ingestionEngine.persistAttachments(from: imageURLs)
            let failedEntry = await ingestionEngine.recordFailedScanLog(
                for: envelope,
                persistedImagePaths: persistedPaths,
                errorDescription: error.localizedDescription,
                providerName: activeEngineLabel
            )
            appendVisibleScanLog(failedEntry)
            return .failed(error.localizedDescription)
        }
    }

    public func commitManualDeal(_ deal: DealItem, mergeInto existingID: UUID? = nil) {
        if let existingID {
            Task { [weak self, repository] in
                guard let existing = await repository.loadDeal(id: existingID) else { return }
                let merged = DeduplicationService.merge(incoming: deal, into: existing)
                _ = try? await repository.upsertLocalDeal(merged, origin: .localUser)
                self?.openDeal(id: merged.id, destination: self?.destination(for: merged) ?? .pendingRewards)
                self?.showToast("已合并到已有优惠")
            }
        } else {
            openDeal(id: deal.id, destination: destination(for: deal))
            Task { [repository] in
                _ = try? await repository.upsertLocalDeal(deal, origin: .localUser)
            }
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

    func shouldSkipMessage(_ message: IncomingMessage, rescanMode: RescanMode) async -> Bool {
        await ingestionEngine.shouldSkipMessageInSQLite(
            sourceMessageID: message.sourceMessageID,
            text: message.text,
            imagePaths: message.attachmentPaths,
            rescanMode: rescanMode
        )
    }

    func applyAnalysisResult(
        _ outcome: Result<DealAnalysisResult, Error>,
        for message: IncomingMessage,
        notifyUser: Bool,
        fallbackProviderName: String,
        deferLogUIRefresh: Bool = false,
        suppressGlobalErrorBanner: Bool = false
    ) async -> Bool {
        let envelope = RawIngestEnvelope(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID
        )

        switch outcome {
        case .success(let result):
            var options = IngestOptions.liveMessages
            options.notifyUser = notifyUser
            options.fallbackProviderName = fallbackProviderName
            let ingested = await ingestionEngine.persistAnalyzedResults(
                [result],
                envelope: envelope,
                persistedImagePaths: [],
                settings: settings,
                options: options
            )
            if notifyUser && settings.notifyNewDeals {
                for deal in ingested.insertedDeals {
                    notifications.notifyNewDeal(deal)
                }
            }
            if !deferLogUIRefresh {
                appendVisibleScanLog(ingested.scanLogEntry)
            }
            return !ingested.insertedDeals.isEmpty

        case .failure(let error):
            let failedEntry = await ingestionEngine.recordFailedScanLog(
                for: envelope,
                persistedImagePaths: message.attachmentPaths,
                errorDescription: error.localizedDescription,
                providerName: fallbackProviderName
            )
            if !deferLogUIRefresh {
                appendVisibleScanLog(failedEntry)
            } else {
                failedScanLogsCount += 1
            }
            if settings.aiEngineMode == .cloudAPI && !suppressGlobalErrorBanner {
                globalErrorBanner = error.localizedDescription
            }
            return false
        }
    }

    func processIncomingMessage(_ message: IncomingMessage, rescanMode: RescanMode, notifyUser: Bool) async -> MessageProcessOutcome {
        if await shouldSkipMessage(message, rescanMode: rescanMode) {
            return .skipped
        }

        let envelope = RawIngestEnvelope(
            sender: message.sender,
            text: message.text,
            imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
            receivedAt: message.date,
            sourceKind: .messages,
            sourceMessageID: message.sourceMessageID
        )
        var options = IngestOptions.liveMessages
        options.notifyUser = notifyUser
        options.fallbackProviderName = activeEngineLabel

        do {
            let outcome = try await ingestionEngine.ingest(envelope, settings: settings, options: options)
            if notifyUser && settings.notifyNewDeals {
                for deal in outcome.insertedDeals {
                    notifications.notifyNewDeal(deal)
                }
            }
            appendVisibleScanLog(outcome.scanLogEntry)
            return outcome.insertedDeals.isEmpty ? .analyzedNoDeal : .foundDeal
        } catch {
            let failedEntry = await ingestionEngine.recordFailedScanLog(
                for: envelope,
                persistedImagePaths: message.attachmentPaths,
                errorDescription: error.localizedDescription,
                providerName: activeEngineLabel
            )
            appendVisibleScanLog(failedEntry)
            if settings.aiEngineMode == .cloudAPI {
                globalErrorBanner = error.localizedDescription
            }
            return .analyzedNoDeal
        }
    }

    func appendVisibleScanLog(_ entry: ScanLogEntry?) {
        guard let entry else { return }
        if entry.outcome == .failed {
            failedScanLogsCount += 1
        }
        if matchesCurrentScanLogFilters(entry) {
            scanLogs.insert(entry, at: 0)
            if scanLogs.count > 500 {
                scanLogs = Array(scanLogs.prefix(500))
            }
        }
        if entry.outcome == .failed && matchesCurrentScanLogFilters(entry, ignoreOutcomeFilter: true) {
            failedScanLogs.insert(entry, at: 0)
        }
    }

    func persistAttachments(from urls: [URL]) async -> [String] {
        await ingestionEngine.persistAttachments(from: urls)
    }
}
