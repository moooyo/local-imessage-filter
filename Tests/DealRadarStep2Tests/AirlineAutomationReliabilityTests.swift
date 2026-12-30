import DealRadarCore
import DealRadarMacEngine
import Foundation
import os
import Testing

private final class ReliabilityCredentialStore: AirlineCredentialStore, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String: AirlineAuthSessionCredential]())

    func save(_ credential: AirlineAuthSessionCredential, entitlementId: String) throws {
        lock.withLock { $0[entitlementId] = credential }
    }

    func load(entitlementId: String) -> AirlineAuthSessionCredential? {
        lock.withLock { $0[entitlementId] }
    }

    func delete(entitlementId: String) {
        lock.withLock { _ = $0.removeValue(forKey: entitlementId) }
    }
}

private struct AsyncScriptedAirlineClient: AirlineMileageDirectClient {
    let onRefresh: @Sendable (AirlineAuthSessionCredential) async -> (AirlineDirectAPIRefreshOutcome, AirlineAuthSessionCredential)
    let onKeepAlive: @Sendable (AirlineAuthSessionCredential) async -> (AirlineSessionKeepAliveOutcome, AirlineAuthSessionCredential)

    init(
        onRefresh: @escaping @Sendable (AirlineAuthSessionCredential) async -> (AirlineDirectAPIRefreshOutcome, AirlineAuthSessionCredential) = { (.failed("unused"), $0) },
        onKeepAlive: @escaping @Sendable (AirlineAuthSessionCredential) async -> (AirlineSessionKeepAliveOutcome, AirlineAuthSessionCredential) = { (.skipped, $0) }
    ) {
        self.onRefresh = onRefresh
        self.onKeepAlive = onKeepAlive
    }

    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await onRefresh(credential)
    }

    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await onKeepAlive(credential)
    }
}

private final class ReliabilityURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Responder = @Sendable (URLRequest) -> (statusCode: Int, headers: [String: String], body: Data)
    private static let responders = OSAllocatedUnfairLock(initialState: [String: Responder]())

    static func register(host: String, responder: @escaping Responder) {
        responders.withLock { $0[host.lowercased()] = responder }
    }

    static func unregister(host: String) {
        responders.withLock { _ = $0.removeValue(forKey: host.lowercased()) }
    }

    static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.protocolClasses = [ReliabilityURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host?.lowercased(),
              let responder = Self.responders.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let result = responder(request)
        if (300...399).contains(result.statusCode),
           let loc = result.headers.first(where: { $0.key.caseInsensitiveCompare("Location") == .orderedSame })?.value,
           let redirectURL = URL(string: loc, relativeTo: url)?.absoluteURL,
           let response = HTTPURLResponse(url: url, statusCode: result.statusCode, httpVersion: "HTTP/1.1", headerFields: result.headers) {
            var nextReq = URLRequest(url: redirectURL)
            nextReq.httpMethod = "GET"
            // Mimic URLSession's header inheritance across redirects so tests verify explicit Cookie clearing.
            if let existingCookie = request.value(forHTTPHeaderField: "Cookie") {
                nextReq.setValue(existingCookie, forHTTPHeaderField: "Cookie")
            }
            client?.urlProtocol(self, wasRedirectedTo: nextReq, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result.body)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let response = HTTPURLResponse(url: url, statusCode: result.statusCode, httpVersion: "HTTP/1.1", headerFields: result.headers) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Airline Automation Reliability Fixes", .serialized)
struct AirlineAutomationReliabilityTests {
    private let refDate = CivilDate(year: 2026, month: 12, day: 15).date(in: "Asia/Shanghai", hour: 10, minute: 0)!

    // MARK: - 1. East-of-UTC+8 Timezone (+1 Day Shift Fix)

    @Test("ANA expiry dates parse in Asia/Tokyo and persist as exact civil dates without +1 day shift")
    func anaExpiryDatesPreserveCivilDateInAsiaTokyo() throws {
        let tokyoTZ = try #require(TimeZone(identifier: "Asia/Tokyo"))

        // Direct parser with explicit Asia/Tokyo timeZone
        let parsedYM = try #require(AirlineJSONParser.parseExpiryDate("2027-08", referenceDate: refDate, timeZone: tokyoTZ))
        #expect(CalendarPlanner.civilDate(of: parsedYM, in: tokyoTZ) == CivilDate(year: 2027, month: 8, day: 31))

        let parsedYMD = try #require(AirlineJSONParser.parseExpiryDate("2027-08-31", referenceDate: refDate, timeZone: tokyoTZ))
        #expect(CalendarPlanner.civilDate(of: parsedYMD, in: tokyoTZ) == CivilDate(year: 2027, month: 8, day: 31))

        // HTML current-month expiry in Asia/Tokyo at 2026-12-31 23:30 +08:00 (already 2027-01-01 00:30 in Tokyo) resolves to 2027-01-31
        let tokyoNewYearRef = CivilDate(year: 2026, month: 12, day: 31).date(in: "Asia/Shanghai", hour: 23, minute: 30)!
        let curMonthSpec = AirlineHTMLXPathSpec(
            programName: "ANA Mileage Club",
            balanceXPaths: [.init("//*[@id='bal']")],
            currentMonthExpiringXPaths: [.init("//*[@id='exp']")]
        )
        let curMonthRes = AirlineHTMLXPathEvaluator.parse(
            html: #"<html><body><span id="bal">10000</span><span id="exp">500</span></body></html>"#,
            from: URL(string: "https://www.ana.co.jp/zh/cn/amc/"),
            spec: curMonthSpec,
            issuerName: "全日空",
            normalizeTier: { $0 },
            referenceDate: tokyoNewYearRef
        )
        if case .parsed(let curSnap) = curMonthRes {
            #expect(curSnap.expiringBatches.count == 1)
            #expect(CalendarPlanner.civilDate(of: curSnap.expiringBatches[0].expireDate, in: tokyoTZ) == CivilDate(year: 2027, month: 1, day: 31))
        } else {
            Issue.record("Expected current-month Tokyo HTML parse to succeed")
        }

        // End-to-end ANA JSON payload through ANAMileageAdapter and AirlineMileageRefreshService
        let anaJSON = """
        {"loginStatus":"1","data":{"member":{"mileBalance":54000,"amcNumber":"3900112233","serviceStatus":"PLT","expiringMilesList":[{"expireMonth":"2027-08","expireMiles":6500}]}}}
        """
        let snap = AirlineMileageAPIClient.parseResponsePayload(anaJSON, for: "全日空", referenceDate: refDate)
        #expect(snap.expiringBatches.count == 1)
        #expect(CalendarPlanner.civilDate(of: snap.expiringBatches[0].expireDate, in: tokyoTZ) == CivilDate(year: 2027, month: 8, day: 31))

        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        _ = try wallet.createOrUpdateConnectedAirlineAccount(
            entitlementId: "ana-tz-test",
            issuer: "全日空",
            programName: "ANA Mileage Club",
            accountTimeZone: "Asia/Tokyo"
        )
        let svc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: AsyncScriptedAirlineClient(),
            credentialStore: ReliabilityCredentialStore()
        )
        try svc.applySnapshot(snap, entitlementId: "ana-tz-test", now: refDate)
        let stored = try #require(try wallet.fetchEntitlement(id: "ana-tz-test"))
        #expect(stored.buckets.count == 1)
        #expect(stored.buckets[0].expiresAt == CivilDate(year: 2027, month: 8, day: 31))

        // ANA HTML expiry table also parses in Asia/Tokyo
        let anaHTML = """
        <html><body>
          <div><span>Mile Balance</span><span>54,000 miles</span></div>
          <table>
            <tr><th>Expiration</th><th>Miles</th></tr>
            <tr><td>2027-08</td><td>6,500</td></tr>
          </table>
        </body></html>
        """
        let anaAdapter = ANAMileageAdapter()
        if case .parsed(let htmlSnap) = anaAdapter.parseHTMLResponse(
            anaHTML,
            from: URL(string: "https://www.ana.co.jp/zh/cn/amc/"),
            referenceDate: refDate
        ) {
            #expect(htmlSnap.expiringBatches.count == 1)
            #expect(CalendarPlanner.civilDate(of: htmlSnap.expiringBatches[0].expireDate, in: tokyoTZ) == CivilDate(year: 2027, month: 8, day: 31))
        } else {
            Issue.record("Expected ANA HTML to parse")
        }
    }

    // MARK: - 2. Fixed + Rolling Expiry Batch Double-Counting Fix

    @Test("Fixed + rolling expiry batches allocate only remaining balance and never trigger hasDisprovedRedeemableExpiryBatches")
    func fixedAndRollingBatchesDoNotDoubleCount() throws {
        // Case A: Single Cathay JSON payload with both fixed awardMilesExpiryInfo and rolling activityBucketInfo (no expiryMiles)
        let singlePayload = """
        {
          "data": {
            "profile": { "asiaMiles": 95000, "membershipNumber": "1765432100", "tierCode": "GO" },
            "awardMilesExpiryInfo": [
              { "expiryDate": "2027-06-30", "expiryMiles": 15000 }
            ],
            "activityBucketInfo": { "expiryDate": "2028-04-30" }
          }
        }
        """
        let singleSnap = AirlineMileageAPIClient.parseResponsePayload(singlePayload, for: "国泰航空", referenceDate: refDate)
        #expect(singleSnap.expiringBatches.count == 2)
        #expect(singleSnap.expiringBatches[0].milesAmount == 15_000)
        #expect(singleSnap.expiringBatches[1].milesAmount == 80_000)

        // Persist into WalletRepository and verify reminders are NOT suppressed by hasDisprovedRedeemableExpiryBatches
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        _ = try wallet.createOrUpdateConnectedAirlineAccount(
            entitlementId: "cx-mix-test",
            issuer: "国泰航空",
            programName: "亚洲万里通"
        )
        let svc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: AsyncScriptedAirlineClient(),
            credentialStore: ReliabilityCredentialStore()
        )
        try svc.applySnapshot(singleSnap, entitlementId: "cx-mix-test", now: refDate)
        let stored = try #require(try wallet.fetchEntitlement(id: "cx-mix-test"))
        #expect(stored.hasDisprovedRedeemableExpiryBatches == false)
        #expect(stored.airlineMetadata.redeemableBatchesPendingVerification == false)
        let events = CalendarPlanner.planAirlineValidityEvents(entitlements: [stored])
        #expect(events.count == 2)

        // Case B: Cross-endpoint merge (`memberProfile` balance + `milesDetails` fixed + rolling without expiryMiles)
        let cxProfile = #"{"data":{"profile":{"asiaMiles":95000,"membershipNumber":"1765432100","tierCode":"GO"}}}"#
        let cxDetails = #"{"data":{"awardMilesExpiryInfo":[{"expiryDate":"2027-06-30","expiryMiles":15000}],"activityBucketInfo":{"expiryDate":"2028-04-30"}}}"#
        let merged = AirlineWebScraper.previewSnapshot(
            from: [
                CapturedAirlineWebRequest(url: "https://www.cathaypacific.com/mpo/memberProfile", responseText: cxProfile),
                CapturedAirlineWebRequest(url: "https://www.cathaypacific.com/mpo/milesDetails", responseText: cxDetails),
            ],
            issuerName: "国泰航空",
            referenceDate: refDate
        )
        #expect(merged?.expiringBatches.count == 2)
        #expect(merged?.expiringBatches[0].milesAmount == 15_000)
        #expect(merged?.expiringBatches[1].milesAmount == 80_000)

        // Case C: HTML page with both expiry table AND rollingExpiryDateXPaths
        let cxHTML = """
        <html><body>
          <div><span>亚洲万里通里数</span><span>95,000 Asia Miles</span></div>
          <div><span>里数有效期</span><span>2028-04-30</span></div>
          <table>
            <tr><th>到期日期</th><th>里数</th></tr>
            <tr><td>2027-06-30</td><td>20,000</td></tr>
          </table>
        </body></html>
        """
        let cxAdapter = CathayPacificMileageAdapter()
        if case .parsed(let htmlSnap) = cxAdapter.parseHTMLResponse(
            cxHTML,
            from: URL(string: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html"),
            referenceDate: refDate
        ) {
            #expect(htmlSnap.expiringBatches.count == 2)
            #expect(htmlSnap.expiringBatches[0].milesAmount == 20_000)
            #expect(htmlSnap.expiringBatches[1].milesAmount == 75_000)
        } else {
            Issue.record("Expected Cathay HTML with fixed table + rolling date to parse")
        }

        // Case D: Fixed batches already equal/exceed available balance -> rolling batch is skipped
        let allFixedPayload = """
        {
          "data": {
            "profile": { "asiaMiles": 25000 },
            "awardMilesExpiryInfo": [
              { "expiryDate": "2027-06-30", "expiryMiles": 15000 },
              { "expiryDate": "2027-12-31", "expiryMiles": 10000 }
            ],
            "activityBucketInfo": { "expiryDate": "2028-04-30" }
          }
        }
        """
        let allFixedSnap = AirlineMileageAPIClient.parseResponsePayload(allFixedPayload, for: "国泰航空", referenceDate: refDate)
        #expect(allFixedSnap.expiringBatches.count == 2)
        #expect(allFixedSnap.expiringBatches.reduce(0) { $0 + $1.milesAmount } == 25_000)

        // Case E: HTML inferred rolling batch merged with JSON fixed batch recomputes remaining balance cleanly
        let cxRollingOnlyHTML = """
        <html><body>
          <div><span>亚洲万里通里数</span><span>95,000 Asia Miles</span></div>
          <div><span>里数有效期</span><span>2028-04-30</span></div>
        </body></html>
        """
        let assembled = AirlineWebScraper.assembleCredential(
            issuerName: "国泰航空",
            finalURL: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
            storedCookies: [StoredHTTPCookie(name: "cx_sid", value: "ok", domain: ".cathaypacific.com")],
            capturedRequests: [
                CapturedAirlineWebRequest(url: "https://www.cathaypacific.com/mpo/milesDetails", responseText: cxDetails)
            ],
            pageHTML: cxRollingOnlyHTML,
            referenceDate: refDate
        )
        #expect(assembled.liveSnapshot?.expiringBatches.count == 2)
        #expect(assembled.liveSnapshot?.expiringBatches[0].milesAmount == 15_000)
        #expect(assembled.liveSnapshot?.expiringBatches[1].milesAmount == 80_000)
    }

    // MARK: - 3. False expiryBatchesVerified on curMonth == 0, Page-Wide "暂无" & Dedicated Expiry Failures

    @Test("Current-month zero and unrelated portal '暂无' never falsely verify zero expiry; scoped/dedicated empty states still verify")
    func zeroExpiryVerificationRequiresAuthoritativeContext() async throws {
        // 3A. Air China LoginInfo with mileageExpiring == 0 does NOT verify zero future expiry
        let loginInfoZeroCurMonth = #"{"code":"0","body":{"mileageBlance":"38404","mileageExpiring":"0","memberNumber":"CA0012345532"}}"#
        let jsonSnap = AirlineMileageAPIClient.parseResponsePayload(loginInfoZeroCurMonth, for: "中国国航", referenceDate: refDate)
        #expect(jsonSnap.availableBalance == 38_404)
        #expect(jsonSnap.expiryBatchesVerified == false)

        // 3B. Air China homepage HTML with `.mileage .expire == 0` does NOT verify zero future expiry
        let airChina = AirChinaMileageAdapter()
        let acHomeZeroHTML = """
        <html><body>
          <div class="mileage"><span class="balance">38,404</span><span class="expire">0</span></div>
          <div class="orders">暂无订单</div>
        </body></html>
        """
        if case .parsed(let snap) = airChina.parseHTMLResponse(
            acHomeZeroHTML,
            from: URL(string: "https://ffp.airchina.com.cn/"),
            referenceDate: refDate
        ) {
            #expect(snap.availableBalance == 38_404)
            #expect(snap.expiryBatchesVerified == false)
        } else {
            Issue.record("Expected Air China homepage HTML to parse")
        }

        // 3C. Generic "暂无订单" on non-expiry portal pages must NOT set expiryBatchesVerified == true
        let ceair = ChinaEasternMileageAdapter()
        let ceNonExpiryHTML = """
        <html><body>
          <dl><dt>可用积分</dt><dd>24,600</dd></dl>
          <section class="orders"><p>暂无订单记录</p></section>
        </body></html>
        """
        if case .parsed(let snap) = ceair.parseHTMLResponse(
            ceNonExpiryHTML,
            from: URL(string: "https://www.ceair.com/easternmiles/zh/index.html"),
            referenceDate: refDate
        ) {
            #expect(snap.availableBalance == 24_600)
            #expect(snap.expiryBatchesVerified == false)
        } else {
            Issue.record("Expected China Eastern portal HTML to parse")
        }

        // 3D. Table-scoped "暂无数据" INSIDE an expiry table DOES set expiryBatchesVerified == true
        let ceScopedTableHTML = """
        <html><body>
          <dl><dt>可用积分</dt><dd>24,600</dd></dl>
          <table>
            <thead><tr><th>到期日期</th><th>即将到期积分</th></tr></thead>
            <tbody><tr><td colspan="2">暂无数据</td></tr></tbody>
          </table>
        </body></html>
        """
        if case .parsed(let snap) = ceair.parseHTMLResponse(
            ceScopedTableHTML,
            from: URL(string: "https://www.ceair.com/easternmiles/zh/integralDetails.html"),
            referenceDate: refDate
        ) {
            #expect(snap.expiryBatchesVerified == true)
            #expect(snap.expiringBatches.isEmpty)
        } else {
            Issue.record("Expected China Eastern table-scoped empty expiry to verify")
        }

        // 3E. Dedicated expiry endpoint returning HTTP 500 must NOT allow homepage/summary zero-expiry to wipe future batches
        let host = "ffp.airchina.com.cn"
        let memberCenterZero3M = """
        <!DOCTYPE html><html><body>
          <span class="badge">普通卡</span>
          <div>可用里程余额 <span>38,404</span></div>
          <div>未来三个月到期里程 <span>0</span></div>
        </body></html>
        """
        StubLoop: do {
            ReliabilityURLProtocol.register(host: host) { req in
                switch req.url?.path {
                case "/app/index/member/", "/app/index/member":
                    return (200, ["Content-Type": "text/html; charset=utf-8"], Data(memberCenterZero3M.utf8))
                case "/app/mileage/member/queryMileagePreFailure":
                    return (500, ["Content-Type": "text/plain"], Data("Internal Server Error".utf8))
                default:
                    return (200, ["Content-Type": "application/json"], Data(#"{"isLogin":true}"#.utf8))
                }
            }
            defer { ReliabilityURLProtocol.unregister(host: host) }

            let cred = AirlineAuthSessionCredential(
                issuerName: "中国国航",
                cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "live", domain: "ffp.airchina.com.cn")]
            )
            let (outcome, _) = await AirlineMileageAPIClient.refreshDirectly(
                credential: cred,
                session: ReliabilityURLProtocol.makeSession(),
                timeoutSeconds: 5
            )
            if case .success(let snap, _, _) = outcome {
                #expect(snap.availableBalance == 38_404)
                #expect(snap.expiryBatchesVerified == false)
                #expect(snap.expiringBatches.isEmpty)

                // Verify applying this snapshot preserves pre-existing future batches in WalletRepository
                let db = try DatabaseContainer(inMemory: true)
                let wallet = WalletRepository(container: db)
                let existingEnt = EntitlementRecord(
                    id: "ca-preserve-batches",
                    family: .pointsMilesAccount,
                    issuer: "中国国航",
                    title: "凤凰知音",
                    valueDisplay: "38000 里程",
                    buckets: [
                        EntitlementBucket(
                            label: "国航预失效明细",
                            quantity: ScaledQuantity(minorUnits: 500_000, unit: .miles),
                            expiresAt: CivilDate(year: 2027, month: 9, day: 30)
                        )
                    ]
                )
                _ = try wallet.grantEntitlements([existingEnt])
                let svc = AirlineMileageRefreshService(
                    walletRepository: wallet,
                    client: AsyncScriptedAirlineClient(),
                    credentialStore: ReliabilityCredentialStore()
                )
                try svc.applySnapshot(snap, entitlementId: "ca-preserve-batches", now: refDate)
                let after = try #require(try wallet.fetchEntitlement(id: "ca-preserve-batches"))
                #expect(after.buckets.count == 1)
                #expect(after.buckets[0].expiresAt == CivilDate(year: 2027, month: 9, day: 30))
            } else {
                Issue.record("Expected .success with expiryBatchesVerified == false, got \(outcome)")
            }
            break StubLoop
        }

        // 3F. Dedicated expiry endpoint returning HTTP 401 must return .tokenExpired instead of swallowing auth failure
        ReliabilityURLProtocol.register(host: host) { req in
            switch req.url?.path {
            case "/app/index/member/", "/app/index/member":
                return (200, ["Content-Type": "text/html; charset=utf-8"], Data(memberCenterZero3M.utf8))
            case "/app/mileage/member/queryMileagePreFailure":
                return (401, [:], Data())
            default:
                return (200, ["Content-Type": "application/json"], Data(#"{"isLogin":true}"#.utf8))
            }
        }
        defer { ReliabilityURLProtocol.unregister(host: host) }
        let cred401 = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "partial", domain: "ffp.airchina.com.cn")]
        )
        let (authOutcome, _) = await AirlineMileageAPIClient.refreshDirectly(
            credential: cred401,
            session: ReliabilityURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        if case .tokenExpired = authOutcome {
            // expected
        } else {
            Issue.record("Expected .tokenExpired when dedicated expiry endpoint returns 401, got \(authOutcome)")
        }
    }

    // MARK: - 4. Same-Day Multi-Batch Summation vs Cross-Endpoint Deduplication

    @Test("Same-day batches sum within a single endpoint and deduplicate across overlapping endpoints")
    func sameDayBatchSummationAndCrossEndpointDeduplication() {
        // XiamenAir single endpoint with two 2027-12-31 rows: 4200 + 1800 = 6000
        let mfList = #"{"code":0,"result":[{"validDate":"2027-12-31","balance":4200},{"validDate":"2027-12-31","balance":1800}]}"#
        let mfListSnap = AirlineMileageAPIClient.parseResponsePayload(mfList, for: "厦门航空", referenceDate: refDate)
        #expect(mfListSnap.expiringBatches.count == 1)
        #expect(mfListSnap.expiringBatches[0].milesAmount == 6_000)

        // Cross-endpoint merge with queryAnnualCumulative (returning 4200 for 2027-12-31) deduplicates to 6000 (not 10200)
        let mfAnnual = #"{"code":0,"result":{"generalBalance":35000,"expiringDate":"2027-12-31","expiringPoint":4200}}"#
        let mfMerged = AirlineWebScraper.previewSnapshot(
            from: [
                CapturedAirlineWebRequest(url: XiamenAirMileageAdapter.annualCumulativeURL, responseText: mfAnnual),
                CapturedAirlineWebRequest(url: XiamenAirMileageAdapter.validDateListURL, responseText: mfList),
            ],
            issuerName: "厦门航空",
            referenceDate: refDate
        )
        #expect(mfMerged?.availableBalance == 35_000)
        #expect(mfMerged?.expiringBatches.count == 1)
        #expect(mfMerged?.expiringBatches[0].milesAmount == 6_000)

        // HTML expiry table with two same-day rows sums to 6000
        let mfHTML = """
        <html><body>
          <div><span>可用积分</span><span>35,000</span></div>
          <table>
            <tr><th>有效期</th><th>积分</th></tr>
            <tr><td>2027-12-31</td><td>4,200</td></tr>
            <tr><td>2027-12-31</td><td>1,800</td></tr>
          </table>
        </body></html>
        """
        let xiamen = XiamenAirMileageAdapter()
        if case .parsed(let htmlSnap) = xiamen.parseHTMLResponse(
            mfHTML,
            from: URL(string: "https://ffp.xiamenair.com/scoreDetail"),
            referenceDate: refDate
        ) {
            #expect(htmlSnap.expiringBatches.count == 1)
            #expect(htmlSnap.expiringBatches[0].milesAmount == 6_000)
        } else {
            Issue.record("Expected Xiamen HTML same-day rows to sum")
        }

        // ANA flat payload (no nested `member`) sums same-day rows without double-counting `data.expiringMilesList` alias
        let anaFlat = #"{"loginStatus":"1","data":{"mileBalance":50000,"expiringMilesList":[{"expireMonth":"2027-08","expireMiles":3000},{"expireMonth":"2027-08","expireMiles":2000}]}}"#
        let anaSnap = AirlineMileageAPIClient.parseResponsePayload(anaFlat, for: "全日空", referenceDate: refDate)
        #expect(anaSnap.expiringBatches.count == 1)
        #expect(anaSnap.expiringBatches[0].milesAmount == 5_000)
    }

    // MARK: - 5. Transient HTTP 200 Business Errors vs Auth Failure

    @Test("Transient HTTP 200 business errors return .failed instead of .tokenExpired and preserve sessionNeedsReauth")
    func transientBusinessErrorsReturnFailedNotTokenExpired() async throws {
        struct CaseSpec {
            let issuer: String
            let host: String
            let url: String
            let cookieName: String
            let cookieDomain: String
            let transientBody: String
            let authExpiredBody: String
        }

        let cases: [CaseSpec] = [
            CaseSpec(
                issuer: "中国东方航空",
                host: "www.ceair.com",
                url: ChinaEasternMileageAdapter.accountSummaryURL,
                cookieName: "ceair.login.token",
                cookieDomain: ".ceair.com",
                transientBody: #"{"resultCode":"A500","resultMsg":"系统繁忙，请稍后再试"}"#,
                authExpiredBody: #"{"resultCode":"A500","bizCode":"A5001003","resultMsg":"认证失败"}"#
            ),
            CaseSpec(
                issuer: "中国南方航空",
                host: "skypearl.csair.com",
                url: ChinaSouthernMileageAdapter.topURL,
                cookieName: "SKYPEARL-CSRF",
                cookieDomain: "skypearl.csair.com",
                transientBody: #"{"code":"99","success":false,"msg":"系统繁忙"}"#,
                authExpiredBody: #"{"code":"11","msg":"unlogin"}"#
            ),
            CaseSpec(
                issuer: "中国国航",
                host: "ffp.airchina.com.cn",
                url: AirChinaMileageAdapter.loginInfoURL,
                cookieName: "ffp_id_v1",
                cookieDomain: "ffp.airchina.com.cn",
                transientBody: #"{"code":"5001","msg":"服务暂时不可用"}"#,
                authExpiredBody: #"{"isLogin":false}"#
            ),
            CaseSpec(
                issuer: "吉祥航空",
                host: "www.juneyaoair.com",
                url: JuneyaoAirMileageAdapter.remainScoreURL,
                cookieName: "ho_sid",
                cookieDomain: ".juneyaoair.com",
                transientBody: #"{"code":"SYSTEM_ERROR","message":"内部异常"}"#,
                authExpiredBody: #"{"code":"INVALID_TOKEN","message":"token invalid"}"#
            ),
            CaseSpec(
                issuer: "国泰航空",
                host: "www.cathaypacific.com",
                url: "https://www.cathaypacific.com/mpo/memberProfile",
                cookieName: "cx_sid",
                cookieDomain: ".cathaypacific.com",
                transientBody: #"{"errors":[{"code":"INTERNAL_ERROR","message":"Upstream timeout"}]}"#,
                authExpiredBody: #"{"errors":[{"code":"401","message":"Session expired"}]}"#
            ),
        ]

        for c in cases {
            let cred = AirlineAuthSessionCredential(
                issuerName: c.issuer,
                cookies: [StoredHTTPCookie(name: c.cookieName, value: "tok", domain: c.cookieDomain)],
                endpoints: [AirlineCapturedEndpoint(urlString: c.url, method: "POST")]
            )

            // 1. Transient business error -> .failed (NOT .tokenExpired)
            ReliabilityURLProtocol.register(host: c.host) { _ in
                (200, ["Content-Type": "application/json"], Data(c.transientBody.utf8))
            }
            let (transientOutcome, _) = await AirlineMileageAPIClient.refreshDirectly(
                credential: cred,
                session: ReliabilityURLProtocol.makeSession(),
                timeoutSeconds: 5
            )
            if case .failed = transientOutcome {
                // expected
            } else {
                Issue.record("Expected .failed for \(c.issuer) transient error, got \(transientOutcome)")
            }

            // 2. Genuine auth failure -> .tokenExpired
            ReliabilityURLProtocol.register(host: c.host) { _ in
                (200, ["Content-Type": "application/json"], Data(c.authExpiredBody.utf8))
            }
            let (authOutcome, _) = await AirlineMileageAPIClient.refreshDirectly(
                credential: cred,
                session: ReliabilityURLProtocol.makeSession(),
                timeoutSeconds: 5
            )
            if case .tokenExpired = authOutcome {
                // expected
            } else {
                Issue.record("Expected .tokenExpired for \(c.issuer) auth error, got \(authOutcome)")
            }

            ReliabilityURLProtocol.unregister(host: c.host)
        }

        // Verify keep-alive HTTP 503 returns .failed, not .expired
        let ffpHost = "ffp.airchina.com.cn"
        ReliabilityURLProtocol.register(host: ffpHost) { _ in
            (503, ["Content-Type": "text/plain"], Data("Service Unavailable".utf8))
        }
        defer { ReliabilityURLProtocol.unregister(host: ffpHost) }
        let caCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "alive", domain: "ffp.airchina.com.cn")]
        )
        let (kaOutcome, _) = await AirlineMileageAPIClient.pingKeepAlive(
            credential: caCred,
            session: ReliabilityURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        #expect(kaOutcome == .failed)
    }

    // MARK: - 6. Cookie/CSRF Specificity Matching & Redirect Stale Cookie Clearing

    @Test("CSRF/token headers pick the most specific cookie matching cookieHeader(for:), and redirects clear stale Cookie headers")
    func cookieSpecificityAndRedirectCookieClearing() async {
        // China Southern: most specific domain/path wins even when a less-specific stale cookie appears last in array
        let csURL = URL(string: ChinaSouthernMileageAdapter.topURL)!
        let csCred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [
                StoredHTTPCookie(name: "SKYPEARL-CSRF", value: "fresh-host-path", domain: "skypearl.csair.com", path: "/skypearl"),
                StoredHTTPCookie(name: "SKYPEARL-CSRF", value: "stale-wildcard", domain: ".csair.com", path: "/"),
            ]
        )
        let csCookieHeader = csCred.cookieHeader(for: csURL)
        #expect(csCookieHeader.contains("SKYPEARL-CSRF=fresh-host-path"))
        #expect(csCred.cookieValue(named: "SKYPEARL-CSRF", for: csURL) == "fresh-host-path")

        var csReq = URLRequest(url: csURL)
        ChinaSouthernMileageAdapter().decorateRequest(
            &csReq,
            endpoint: AirlineCapturedEndpoint(urlString: csURL.absoluteString, method: "POST"),
            credential: csCred
        )
        #expect(csReq.value(forHTTPHeaderField: "SKYPEARL-CSRF") == "fresh-host-path")

        // China Eastern: /portal/v3/ reflects most specific ceair.login.token and refreshes a stale pre-set token header
        let ceURL = URL(string: "https://www.ceair.com/portal/v3/member/searchUser")!
        let ceCred = AirlineAuthSessionCredential(
            issuerName: "中国东方航空",
            cookies: [
                StoredHTTPCookie(name: "ceair.login.token", value: "fresh-www", domain: "www.ceair.com", path: "/"),
                StoredHTTPCookie(name: "ceair.login.token", value: "stale-root", domain: ".ceair.com", path: "/"),
            ]
        )
        #expect(ceCred.cookieHeader(for: ceURL).contains("ceair.login.token=fresh-www"))
        var ceReq = URLRequest(url: ceURL)
        ceReq.setValue("old-captured-token", forHTTPHeaderField: "token")
        ChinaEasternMileageAdapter().decorateRequest(
            &ceReq,
            endpoint: AirlineCapturedEndpoint(urlString: ceURL.absoluteString, method: "POST"),
            credential: ceCred
        )
        #expect(ceReq.value(forHTTPHeaderField: "token") == "fresh-www")

        // Redirect from host A (with Cookie) to host B (no matching cookies) must clear inherited Cookie header
        let ffpHost = "ffp.airchina.com.cn"
        let ssoHost = "login.airchina.com.cn"
        let seenSSOCookies = OSAllocatedUnfairLock(initialState: [String?]())

        ReliabilityURLProtocol.register(host: ffpHost) { req in
            if req.url?.path == "/app/index/member/" {
                return (302, ["Location": "/app/login/member"], Data())
            }
            return (302, ["Location": "https://login.airchina.com.cn/oauth2/authorize?client_id=ffp"], Data())
        }
        ReliabilityURLProtocol.register(host: ssoHost) { req in
            let cookieVal = req.value(forHTTPHeaderField: "Cookie")
            seenSSOCookies.withLock { $0.append(cookieVal) }
            return (302, ["Location": "https://login.airchina.com.cn/zh-CN/?client_id=ffp"], Data())
        }
        defer {
            ReliabilityURLProtocol.unregister(host: ffpHost)
            ReliabilityURLProtocol.unregister(host: ssoHost)
        }

        // Only ffp.airchina.com.cn has a cookie; login.airchina.com.cn has NONE.
        let redirectCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [
                StoredHTTPCookie(name: "ffp_id_v1", value: "only-for-ffp", domain: "ffp.airchina.com.cn")
            ],
            endpoints: [
                AirlineCapturedEndpoint(urlString: "https://ffp.airchina.com.cn/app/index/member/", method: "GET")
            ]
        )
        _ = await AirlineMileageAPIClient.refreshDirectly(
            credential: redirectCred,
            session: ReliabilityURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        let captured = seenSSOCookies.withLock { $0 }
        #expect(!captured.isEmpty)
        #expect(captured.allSatisfy { $0 == nil })
    }

    // MARK: - 7. AirlineSilentReauthState Improvements

    @Test("AirlineSilentReauthState survives slow SPA renders, defers pre-submit errors until submit while catching CAPTCHAs immediately, and rejects anonymous portal returns")
    func silentReauthStateMachineReliability() {
        // 7A. Slow SPA hydration (10+ waitingForForm ticks on non-login start URL) never exhausts autofill
        var spaState = AirlineSilentReauthState()
        for _ in 0..<12 {
            let pageAct = spaState.evaluatePageState(.pending, canonicalIssuer: "中国东方航空")
            #expect(pageAct == .continuePolling)
            let fillAct = spaState.evaluateAutoFillStep(.waitingForForm, canonicalIssuer: "中国东方航空")
            #expect(fillAct == .continuePolling)
        }
        #expect(spaState.spaWaitingTicks == 12)
        #expect(spaState.manualRequiredStreak == 0)
        #expect(spaState.hasSubmittedForm == false)
        #expect(spaState.evaluateAutoFillStep(.openedLoginEntry, canonicalIssuer: "中国东方航空") == .continuePolling)
        #expect(spaState.evaluateAutoFillStep(.submitted, canonicalIssuer: "中国东方航空") == .continuePolling)
        #expect(spaState.hasSubmittedForm == true)

        // 7B. Pre-submit errors wait until autofill submits, while post-submit errors and pre-submit CAPTCHAs surface immediately
        var preErrState = AirlineSilentReauthState()
        #expect(
            preErrState.evaluatePageState(.error("请阅读并同意用户协议"), canonicalIssuer: "中国南方航空")
                == .continuePolling
        )
        #expect(preErrState.evaluateAutoFillStep(.submitted, canonicalIssuer: "中国南方航空") == .continuePolling)
        #expect(
            preErrState.evaluatePageState(.error("密码输入错误"), canonicalIssuer: "中国南方航空")
                == .invalidCredentials(message: "密码输入错误")
        )
        var preCaptchaState = AirlineSilentReauthState()
        if case .needsInteractiveVerification = preCaptchaState.evaluatePageState(.captcha, canonicalIssuer: "中国东方航空") {
            // expected
        } else {
            Issue.record("Expected pre-submit CAPTCHA to require interactive verification")
        }

        // 7C. Pre-submit SMS tab allows switching to password tab, while SMS-only form hands off immediately
        var smsSwitchState = AirlineSilentReauthState()
        #expect(smsSwitchState.evaluatePageState(.smsCode, canonicalIssuer: "中国南方航空") == .continuePolling)
        #expect(smsSwitchState.evaluateAutoFillStep(.switchedToPasswordTab, canonicalIssuer: "中国南方航空") == .continuePolling)
        #expect(smsSwitchState.sawSMSPromptBeforeSubmit == false)

        var smsOnlyState = AirlineSilentReauthState()
        #expect(smsOnlyState.evaluatePageState(.smsCode, canonicalIssuer: "四川航空") == .continuePolling)
        if case .needsInteractiveVerification = smsOnlyState.evaluateAutoFillStep(.manualRequired, canonicalIssuer: "四川航空") {
            // expected
        } else {
            Issue.record("Expected SMS-only form to hand off immediately on manualRequired")
        }

        // 7D. returnedToPortal with anonymous cookie and liveSnapshot == nil must NOT accept immediately
        var anonState = AirlineSilentReauthState()
        anonState.observeNavigation(currentURLString: "https://login.airchina.com.cn/zh-CN/", onLoginURL: true)
        #expect(anonState.shouldExtractCandidate(
            currentURLString: "https://ffp.airchina.com.cn/",
            onLoginURL: false,
            isLoading: false,
            hasLivePreviewData: false
        ) == true)
        let anonCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "acw_tc", value: "anon", domain: ".airchina.com.cn")]
        )
        #expect(anonState.evaluateExtracted(credential: anonCred, liveSnapshot: nil) == .verifyViaDirectAPI)
        anonState.notePortalVerificationFailed()
        // Before form submit, failed anonymous verification clears sawLoginURL so autofill can proceed cleanly
        #expect(anonState.sawLoginURL == false)

        // Contrast: authenticated liveSnapshot accepts immediately
        var authState = AirlineSilentReauthState()
        let liveSnap = ParsedMileageSnapshot(issuerName: "中国国航", availableBalance: 38_404)
        #expect(authState.evaluateExtracted(credential: anonCred, liveSnapshot: liveSnap) == .acceptImmediately)
    }

    // MARK: - 8. AirlineMileageRefreshService Concurrency & Post-Live-Snapshot Guards

    @Test("keepAliveAccount and markSessionNeedsReauth never clobber a newer credential or live snapshot, and post-live-snapshot replay preserves session state")
    func refreshServiceGuardsAgainstStaleOverwrites() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let credStore = ReliabilityCredentialStore()

        _ = try wallet.createOrUpdateConnectedAirlineAccount(
            entitlementId: "ca-race-test",
            issuer: "中国国航",
            programName: "凤凰知音"
        )

        let t0 = Date(timeIntervalSince1970: 1_798_500_000)
        let t1 = t0.addingTimeInterval(30)
        let t2 = t0.addingTimeInterval(60)

        let oldCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "old-session", domain: "ffp.airchina.com.cn")],
            capturedAt: t0
        )
        try credStore.save(oldCred, entitlementId: "ca-race-test")

        // 8A. While keepAliveAccount is in flight, a newer login saves a fresh credential -> stale .expired must NOT flip sessionNeedsReauth or overwrite Keychain
        let racingExpiredClient = AsyncScriptedAirlineClient(
            onKeepAlive: { cred in
                let newerCred = AirlineAuthSessionCredential(
                    issuerName: "中国国航",
                    cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "brand-new-session", domain: "ffp.airchina.com.cn")],
                    capturedAt: t1
                )
                try? credStore.save(newerCred, entitlementId: "ca-race-test")
                return (.expired, cred)
            }
        )
        let raceSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: racingExpiredClient,
            credentialStore: credStore
        )
        let kaOutcome1 = try await raceSvc.keepAliveAccount(entitlementId: "ca-race-test", now: t1)
        #expect(kaOutcome1 == .skipped)
        #expect(try wallet.fetchEntitlement(id: "ca-race-test")?.airlineMetadata.sessionNeedsReauth == false)
        #expect(credStore.load(entitlementId: "ca-race-test")?.cookies.first?.value == "brand-new-session")

        // 8A-2. While keepAliveAccount is in flight, a newer credential lands and old keepAlive returns .alive with stale rolled cookies -> must NOT overwrite newer Keychain credential
        let t1b = t1.addingTimeInterval(5)
        let racingAliveClient = AsyncScriptedAirlineClient(
            onKeepAlive: { cred in
                let evenNewerCred = AirlineAuthSessionCredential(
                    issuerName: "中国国航",
                    cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "latest-login-cookie", domain: "ffp.airchina.com.cn")],
                    capturedAt: t1b
                )
                try? credStore.save(evenNewerCred, entitlementId: "ca-race-test")
                var staleRolled = cred
                staleRolled.cookies = [StoredHTTPCookie(name: "ffp_id_v1", value: "stale-keepalive-cookie", domain: "ffp.airchina.com.cn")]
                return (.alive, staleRolled)
            }
        )
        let aliveRaceSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: racingAliveClient,
            credentialStore: credStore
        )
        let kaOutcomeAliveRace = try await aliveRaceSvc.keepAliveAccount(entitlementId: "ca-race-test", now: t1b)
        #expect(kaOutcomeAliveRace == .skipped)
        #expect(credStore.load(entitlementId: "ca-race-test")?.cookies.first?.value == "latest-login-cookie")

        // 8B. While keepAliveAccount is in flight, a newer live snapshot is applied (same credential timestamp) -> stale .expired must NOT flip sessionNeedsReauth
        let snapshotRaceClient = AsyncScriptedAirlineClient(
            onKeepAlive: { cred in
                let freshSvc = AirlineMileageRefreshService(
                    walletRepository: wallet,
                    client: AsyncScriptedAirlineClient(),
                    credentialStore: credStore
                )
                try? freshSvc.applySnapshot(
                    ParsedMileageSnapshot(issuerName: "中国国航", availableBalance: 41_000, expiryBatchesVerified: true),
                    entitlementId: "ca-race-test",
                    now: t2
                )
                return (.expired, cred)
            }
        )
        let snapshotRaceSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: snapshotRaceClient,
            credentialStore: credStore
        )
        let kaOutcome2 = try await snapshotRaceSvc.keepAliveAccount(entitlementId: "ca-race-test", now: t2)
        #expect(kaOutcome2 == .skipped)
        let afterSnapRace = try #require(try wallet.fetchEntitlement(id: "ca-race-test"))
        #expect(afterSnapRace.airlineMetadata.sessionNeedsReauth == false)

        // 8C. Post-live-snapshot replay with markNeedsReauthOnAuthFailure: false keeps sessionNeedsReauth == false on auth failure
        let replayFailClient = AsyncScriptedAirlineClient(
            onRefresh: { cred in (.tokenExpired(reason: "WAF replay rejected"), cred) }
        )
        let replaySvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: replayFailClient,
            credentialStore: credStore
        )
        let (replayOutcome, _) = try await replaySvc.refreshAccount(
            entitlementId: "ca-race-test",
            persistCredential: true,
            markNeedsReauthOnAuthFailure: false,
            now: t2.addingTimeInterval(5)
        )
        if case .tokenExpired = replayOutcome {} else { Issue.record("Expected .tokenExpired") }
        #expect(try wallet.fetchEntitlement(id: "ca-race-test")?.airlineMetadata.sessionNeedsReauth == false)

        // 8D. Public markSessionNeedsReauth respects expectedCredentialCapturedAt and expectedLastRefreshedAt
        let currentRefreshedAt = afterSnapRace.airlineMetadata.lastRefreshedAt
        let skippedOldCred = try replaySvc.markSessionNeedsReauth(
            entitlementId: "ca-race-test",
            expectedCredentialCapturedAt: t0, // older than t1 stored in Keychain
            now: t2.addingTimeInterval(10)
        )
        #expect(skippedOldCred == false)
        #expect(try wallet.fetchEntitlement(id: "ca-race-test")?.airlineMetadata.sessionNeedsReauth == false)

        let skippedOldSnap = try replaySvc.markSessionNeedsReauth(
            entitlementId: "ca-race-test",
            expectedLastRefreshedAt: ISO8601Timestamp.string(from: t0), // older than t2
            now: t2.addingTimeInterval(10)
        )
        #expect(skippedOldSnap == false)
        #expect(try wallet.fetchEntitlement(id: "ca-race-test")?.airlineMetadata.sessionNeedsReauth == false)

        let appliedCurrent = try replaySvc.markSessionNeedsReauth(
            entitlementId: "ca-race-test",
            expectedCredentialCapturedAt: t1b,
            expectedLastRefreshedAt: currentRefreshedAt,
            now: t2.addingTimeInterval(15)
        )
        #expect(appliedCurrent == true)
        #expect(try wallet.fetchEntitlement(id: "ca-race-test")?.airlineMetadata.sessionNeedsReauth == true)
    }
}
