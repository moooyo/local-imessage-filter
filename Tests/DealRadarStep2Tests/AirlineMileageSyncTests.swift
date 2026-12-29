import DealRadarCore
import DealRadarMacEngine
import Foundation
import os
import Testing
#if canImport(WebKit)
import WebKit
#endif

private final class InMemoryAirlineCredentialStore: AirlineCredentialStore, @unchecked Sendable {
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

private struct ScriptedAirlineClient: AirlineMileageDirectClient {
    let handler: @Sendable (AirlineAuthSessionCredential) -> (AirlineDirectAPIRefreshOutcome, AirlineAuthSessionCredential)

    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        handler(credential)
    }
}

private final class StubAirlineURLProtocol: URLProtocol, @unchecked Sendable {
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
        cfg.protocolClasses = [StubAirlineURLProtocol.self]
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

@Suite("Airline Mileage Adapters, Direct API Client, WebScraper & Refresh Service", .serialized)
struct AirlineMileageSyncTests {
    private let refDate = CivilDate(year: 2026, month: 12, day: 15).date(in: "Asia/Shanghai", hour: 10, minute: 0)!

    // MARK: - 1. All 8 Airline Adapters

    @Test("Air China adapter parses LoginInfo, preserves profile-only payload, rejects error codes, and provides defaultEndpoints")
    func testAirChinaAdapter() {
        let adapter = AirChinaMileageAdapter()
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "JSESSIONID", value: "abc", domain: ".airchina.com.cn")]
        )
        #expect(adapter.defaultEndpoints(for: cred).count == 3)
        #expect(!adapter.defaultEndpoints(for: cred).contains { $0.urlString == AirChinaMileageAdapter.loginInfoURL })

        let loginInfoJSON = """
        {"code":"0","body":{"mileageBlance":"88500","mileageExpiring":"1200","memberNumber":"CA1234567890","yuanEMemberLabel":1,"qualifyingSegments":"24"}}
        """
        let snap = AirlineMileageAPIClient.parseResponsePayload(loginInfoJSON, for: "中国国航", referenceDate: refDate)
        #expect(snap.availableBalance == 88_500)
        #expect(snap.qualifyingSegments == 24)
        #expect(snap.tierName == "终身白金卡")
        #expect(snap.memberNumber == "CA1234567890")
        #expect(snap.expiringBatches.count == 1)
        #expect(snap.expiringBatches[0].milesAmount == 1_200)

        // Profile-only response without numeric balance preserves full member number and translates "Normal" -> "普通卡".
        let profileOnly = #"{"code":"0","body":{"memberNumber":"0099112233","memberGrade":"Gold"}}"#
        let profileSnap = AirlineMileageAPIClient.parseResponsePayload(profileOnly, for: "中国国航", referenceDate: refDate)
        #expect(profileSnap.tierName == "金卡")
        #expect(profileSnap.memberNumber == "0099112233")

        let normalGrade = #"{"code":"0","body":{"memberNumber":"CA0012345532","memberGrade":"Normal","mileageBlance":"38404"}}"#
        let normalSnap = AirlineMileageAPIClient.parseResponsePayload(normalGrade, for: "中国国航", referenceDate: refDate)
        #expect(normalSnap.tierName == "普通卡")
        #expect(normalSnap.memberNumber == "CA0012345532")
        #expect(normalSnap.availableBalance == 38_404)

        // Empty preFailureList marks expiryBatchesVerified == true.
        let emptyPreFailure = #"{"code":"0","body":{"preFailureList":[]}}"#
        let emptySnap = AirlineMileageAPIClient.parseResponsePayload(emptyPreFailure, for: "中国国航", referenceDate: refDate)
        #expect(emptySnap.expiryBatchesVerified == true)
        #expect(emptySnap.expiringBatches.isEmpty)

        // Business error payload must NOT fall back to generic parser.
        let errorPayload = #"{"code":"5001","body":{"balance":999999}}"#
        let errSnap = AirlineMileageAPIClient.parseResponsePayload(errorPayload, for: "中国国航", referenceDate: refDate)
        #expect(errSnap.availableBalance == nil)
        #expect(adapter.isAuthExpiredResponse(statusCode: 200, finalURL: nil, bodyText: #"cb({"isLogin":false})"#))
    }

    @Test("China Eastern adapter parses remainConumsePoint, excludes BUYPNT, avoids OLD double count, and rejects business errors")
    func testChinaEasternAdapter() {
        let adapter = ChinaEasternMileageAdapter()
        let payload = """
        {
          "resultCode": "A200",
          "data": {
            "ffpNo": "622200001234",
            "ucPoint": 18,
            "upPoint": 26500,
            "accountSummaryRes": {
              "remainConumsePoint": 45200,
              "tierCode": "PLT",
              "pointDetails": [
                {"pointFlag": "OLD", "pointType": "AIR", "pointExpiryDate": "2027-03-31", "points": 3000}
              ],
              "pointSummaryDetails": [
                {"pointFlag": "OLD", "pointType": "AIR", "pointExpiryDate": "2027-03-31", "points": 3000},
                {"pointFlag": "NEW", "pointType": "AIR", "pointExpiryDate": "2029-12-31", "points": 42200},
                {"pointFlag": "NEW", "pointType": "BUYPNT", "pointExpiryDate": "2099-12-31", "points": 5000}
              ]
            }
          }
        }
        """
        let snap = AirlineMileageAPIClient.parseResponsePayload(payload, for: "东航", referenceDate: refDate)
        #expect(snap.availableBalance == 45_200)
        #expect(snap.qualifyingSegments == 18)
        #expect(snap.qualifyingMiles == 26_500)
        #expect(snap.tierName == "白金卡")
        #expect(snap.memberNumber == "622200001234")
        #expect(snap.expiryBatchesVerified == true)
        #expect(snap.expiringBatches.count == 2)
        #expect(snap.expiringBatches[0].milesAmount == 3_000)
        #expect(snap.expiringBatches[1].milesAmount == 42_200)

        let errorPayload = #"{"resultCode":"A500","data":{"availablePoint":88888}}"#
        let errSnap = AirlineMileageAPIClient.parseResponsePayload(errorPayload, for: "中国东方航空", referenceDate: refDate)
        #expect(errSnap.availableBalance == nil)
        #expect(adapter.isAuthExpiredResponse(statusCode: 200, finalURL: nil, bodyText: #"{"resultCode":"A401"}"#))
        #expect(adapter.isAuthExpiredResponse(statusCode: 200, finalURL: nil, bodyText: #"{"resultCode":"A500","bizCode":"A5001003","resultMsg":"认证失败"}"#))

        // Verify required Nuxt gateway headers (`Site: zh_MEMBER`, `language`, `languagecode`, `Origin`, `blackbox`),
        // synthetic Authorization stripping on `/mumember/`, and `ceair.login.token` reflection on `/portal/v3/`.
        let sanitized = AirlineMileageAPIClient.sanitizeCapturedHeaders([
            "Site": "zh_MEMBER",
            "language": "zh",
            "languagecode": "zh",
            "currencyCode": "CNY"
        ])
        #expect(sanitized["Site"] == "zh_MEMBER")
        #expect(sanitized["language"] == "zh")
        #expect(sanitized["languagecode"] == "zh")
        #expect(sanitized["currencyCode"] == "CNY")

        let ceCred = AirlineAuthSessionCredential(
            issuerName: "中国东方航空",
            cookies: [
                StoredHTTPCookie(name: "com.ceair.cesso", value: "cesso-1", domain: ".ceair.com"),
                StoredHTTPCookie(name: "ceair.login.token", value: "tok-999", domain: ".ceair.com")
            ],
            authHeaders: ["blackbox": "fm-blackbox-xyz", "Authorization": "Bearer synthetic-jwt"]
        )
        let mumemberEP = AirlineCapturedEndpoint(urlString: ChinaEasternMileageAdapter.accountSummaryURL, method: "POST")
        var mumemberReq = URLRequest(url: URL(string: ChinaEasternMileageAdapter.accountSummaryURL)!)
        mumemberReq.setValue("Bearer synthetic-jwt", forHTTPHeaderField: "Authorization")
        adapter.decorateRequest(&mumemberReq, endpoint: mumemberEP, credential: ceCred)
        #expect(mumemberReq.value(forHTTPHeaderField: "Site") == "zh_MEMBER")
        #expect(mumemberReq.value(forHTTPHeaderField: "language") == "zh")
        #expect(mumemberReq.value(forHTTPHeaderField: "languagecode") == "zh")
        #expect(mumemberReq.value(forHTTPHeaderField: "Origin") == "https://www.ceair.com")
        #expect(mumemberReq.value(forHTTPHeaderField: "blackbox") == "fm-blackbox-xyz")
        #expect(mumemberReq.value(forHTTPHeaderField: "Authorization") == nil)

        let portalURL = URL(string: "https://www.ceair.com/portal/v3/member/newCheckToken")!
        let portalEP = AirlineCapturedEndpoint(urlString: portalURL.absoluteString, method: "POST")
        var portalReq = URLRequest(url: portalURL)
        adapter.decorateRequest(&portalReq, endpoint: portalEP, credential: ceCred)
        #expect(portalReq.value(forHTTPHeaderField: "token") == "tok-999")
        #expect(portalReq.value(forHTTPHeaderField: "languageCode") == "zh")
        #expect(portalReq.value(forHTTPHeaderField: "currencyCode") == "CNY")

        // Verify `document.cookie` fallback and `fmOptData` -> `blackbox` extraction in `AirlineWebScraper`.
        let mergedCookies = AirlineWebScraper.mergeDocumentCookies(
            "com.ceair.cesso=sso-abc; ceair.login.token=tok-def; existing=old",
            defaultDomain: ".ceair.com",
            into: [StoredHTTPCookie(name: "existing", value: "keep-httponly", domain: "www.ceair.com", isHTTPOnly: true)]
        )
        #expect(mergedCookies.contains { $0.name == "com.ceair.cesso" && $0.value == "sso-abc" })
        #expect(mergedCookies.contains { $0.name == "ceair.login.token" && $0.value == "tok-def" })
        #expect(mergedCookies.first(where: { $0.name == "existing" })?.value == "keep-httponly")

        let assembled = AirlineWebScraper.assembleCredential(
            issuerName: "中国东方航空",
            finalURL: "https://www.ceair.com/easternmiles/zh/integralDetails.html",
            storedCookies: mergedCookies,
            storageTokens: ["fmOptData": "tongdun-device-token-12345"],
            capturedRequests: [],
            referenceDate: refDate
        )
        #expect(assembled.credential?.authHeaders["blackbox"] == "tongdun-device-token-12345")
    }

    @Test("China Southern adapter reflects SKYPEARL-CSRF cookie, parses empty periodDataList as verified, and detects code 11")
    func testChinaSouthernAdapter() {
        let adapter = ChinaSouthernMileageAdapter()
        let cred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [
                StoredHTTPCookie(name: "cs1246643sso", value: "tok", domain: ".csair.com"),
                StoredHTTPCookie(name: "SKYPEARL-CSRF", value: "csrf-xyz", domain: "skypearl.csair.com")
            ]
        )
        let endpoints = adapter.defaultEndpoints(for: cred)
        #expect(endpoints.count == 2)
        var req = URLRequest(url: URL(string: ChinaSouthernMileageAdapter.topURL)!)
        adapter.decorateRequest(&req, endpoint: endpoints[0], credential: cred)
        #expect(req.value(forHTTPHeaderField: "SKYPEARL-CSRF") == "csrf-xyz")

        let topJSON = """
        {"code":"00","data":{"memberNo":"CZ00112299","tierType":"JK","memberAccrualInfo":{"usefulMileage":63000,"currentUpgradeSegment":32.5,"currentUpgradeMileage":51000}}}
        """
        let topSnap = AirlineMileageAPIClient.parseResponsePayload(topJSON, for: "中国南方航空", referenceDate: refDate)
        #expect(topSnap.availableBalance == 63_000)
        #expect(topSnap.qualifyingSegments == 32.5)
        #expect(topSnap.qualifyingMiles == 51_000)
        #expect(topSnap.tierName == "金卡")

        let emptyExpiry = #"{"code":"00","data":{"periodDataList":[]}}"#
        let emptySnap = AirlineMileageAPIClient.parseResponsePayload(emptyExpiry, for: "中国南方航空", referenceDate: refDate)
        #expect(emptySnap.expiryBatchesVerified == true)
        #expect(emptySnap.expiringBatches.isEmpty)

        #expect(adapter.isAuthExpiredResponse(statusCode: 200, finalURL: nil, bodyText: #"{"code":"11","msg":"unlogin"}"#))
        let errSnap = AirlineMileageAPIClient.parseResponsePayload(#"{"code":"99","data":{"usefulMileage":1000}}"#, for: "中国南方航空", referenceDate: refDate)
        #expect(errSnap.availableBalance == nil)

        // Unauthenticated `b2c.csair.com/portal/main/user/checkLogin` (`success: false, points: 0.0`) must be rejected
        // as auth-expired and MUST NEVER fall back to generic JSON parsing with bogus `availableBalance == 0`.
        let unauthCheckLogin = #"{"success":false,"data":{"isRefresh":false,"isNewMember":false,"points":0.0,"isCheckPassword":false}}"#
        #expect(adapter.isAuthExpiredResponse(
            statusCode: 200,
            finalURL: URL(string: "https://b2c.csair.com/portal/main/user/checkLogin"),
            bodyText: unauthCheckLogin
        ))
        let checkLoginSnap = AirlineMileageAPIClient.parseResponsePayload(
            unauthCheckLogin,
            for: "中国南方航空",
            endpointURL: URL(string: "https://b2c.csair.com/portal/main/user/checkLogin"),
            referenceDate: refDate
        )
        #expect(checkLoginSnap.availableBalance == nil)
        #expect(!checkLoginSnap.hasUsefulData)
        // Generic `AirlineJSONParser` also rejects explicit `success: false` payloads globally.
        let genericSnap = AirlineJSONParser.parseJSONBlobs([unauthCheckLogin], defaultIssuer: "自定义航司", referenceDate: refDate)
        #expect(genericSnap.availableBalance == nil)
    }

    @Test("Juneyao, Hainan, Xiamen, Cathay (cross-endpoint rolling expiry), and ANA adapters parse accurately without false fallback")
    func testRemainingFiveAdapters() {
        // 4. Juneyao Air
        let hoJSON = #"{"code":"SUCCESS","data":{"usablePoint":1280,"freezePoint":500,"expiringRecords":[]}}"#
        let hoSnap = AirlineMileageAPIClient.parseResponsePayload(hoJSON, for: "吉祥航空", referenceDate: refDate)
        #expect(hoSnap.availableBalance == 1_280)
        #expect(hoSnap.expiryBatchesVerified == true)
        #expect(hoSnap.expiringBatches.isEmpty)
        let hoErr = AirlineMileageAPIClient.parseResponsePayload(#"{"code":"BIZ_ERR","data":{"usablePoint":9999}}"#, for: "吉祥航空", referenceDate: refDate)
        #expect(hoErr.availableBalance == nil)

        // 5. Hainan Airlines (JSON-encoded string inside `member`)
        let huJSON = #"{"state":1,"member":"{\"CID\":\"99887766\",\"grade\":\"金鹏金卡\",\"points\":\"21500\",\"expDate\":\"2028-06-30\"}"}"#
        let huSnap = AirlineMileageAPIClient.parseResponsePayload(huJSON, for: "海南航空", referenceDate: refDate)
        #expect(huSnap.availableBalance == 21_500)
        #expect(huSnap.tierName == "金鹏金卡")
        #expect(huSnap.memberNumber == "99887766")
        #expect(huSnap.expiringBatches.count == 1)
        #expect(huSnap.expiringBatches[0].milesAmount == 21_500)
        let huExpired = AirlineMileageAPIClient.parseResponsePayload(#"{"state":0,"data":{"points":99999}}"#, for: "海南航空", referenceDate: refDate)
        #expect(huExpired.availableBalance == nil)

        // 6. Xiamen Air (empty `queryPointValidDateList` must NOT fall back and must mark verified)
        let mfEmpty = #"{"code":0,"result":[]}"#
        let mfEmptySnap = AirlineMileageAPIClient.parseResponsePayload(mfEmpty, for: "厦门航空", referenceDate: refDate)
        #expect(mfEmptySnap.availableBalance == nil)
        #expect(mfEmptySnap.expiryBatchesVerified == true)
        #expect(mfEmptySnap.expiringBatches.isEmpty)

        let mfList = #"{"code":0,"result":[{"validDate":"2027-05-31","balance":4200}]}"#
        let mfListSnap = AirlineMileageAPIClient.parseResponsePayload(mfList, for: "厦门航空", referenceDate: refDate)
        #expect(mfListSnap.availableBalance == nil) // Must not confuse row balance with total balance!
        #expect(mfListSnap.expiringBatches.count == 1)
        #expect(mfListSnap.expiringBatches[0].milesAmount == 4_200)

        // 7. Cathay Pacific: cross-endpoint rolling expiry merges `activityBucketInfo.expiryDate` with `memberProfile.asiaMiles`
        let cxProfile = #"{"data":{"profile":{"asiaMiles":95000,"clubPoints":620,"qualifyingSectors":16,"membershipNumber":"1765432100","tierCode":"GO"}}}"#
        let cxDetails = #"{"data":{"awardMilesExpiryInfo":{},"activityBucketInfo":{"expiryDate":"2028-04-30"}}}"#
        let cxSnap1 = AirlineMileageAPIClient.parseResponsePayload(cxProfile, for: "国泰航空", referenceDate: refDate)
        #expect(cxSnap1.availableBalance == 95_000)
        #expect(cxSnap1.expiringBatches.isEmpty)
        let cxSnap2 = AirlineMileageAPIClient.parseResponsePayload(cxDetails, for: "国泰航空", referenceDate: refDate)
        #expect(cxSnap2.rollingExpiryDate != nil)
        #expect(cxSnap2.expiryBatchesVerified == true)
        let cxMerged = AirlineWebScraper.previewSnapshot(
            from: [
                CapturedAirlineWebRequest(url: "https://www.cathaypacific.com/mpo/memberProfile", responseText: cxProfile),
                CapturedAirlineWebRequest(url: "https://www.cathaypacific.com/mpo/milesDetails", responseText: cxDetails),
            ],
            issuerName: "国泰航空",
            referenceDate: refDate
        )
        #expect(cxMerged?.availableBalance == 95_000)
        #expect(cxMerged?.qualifyingMiles == 620)
        #expect(cxMerged?.tierName == "金卡")
        #expect(cxMerged?.expiringBatches.count == 1)
        #expect(cxMerged?.expiringBatches[0].milesAmount == 95_000)

        // 8. ANA
        let anaAdapter = ANAMileageAdapter()
        let anaCred = AirlineAuthSessionCredential(
            issuerName: "全日空",
            cookies: [StoredHTTPCookie(name: "amc_sid", value: "tok", domain: ".ana.co.jp")]
        )
        #expect(anaAdapter.defaultEndpoints(for: anaCred).count == 1)
        let anaJSON = #"{"loginStatus":"1","data":{"member":{"mileBalance":54000,"premiumPoints":82000,"flightCount":40,"amcNumber":"3900112233","serviceStatus":"DIA","expiringMilesList":[{"expireMonth":"2027-08","expireMiles":6500}]}}}"#
        let anaSnap = AirlineMileageAPIClient.parseResponsePayload(anaJSON, for: "全日空", referenceDate: refDate)
        #expect(anaSnap.availableBalance == 54_000)
        #expect(anaSnap.qualifyingMiles == 82_000)
        #expect(anaSnap.qualifyingSegments == 40)
        #expect(anaSnap.tierName == "钻石卡")
        #expect(anaSnap.expiringBatches.count == 1)
        #expect(anaSnap.expiringBatches[0].milesAmount == 6_500)
        let anaLoggedOut = AirlineMileageAPIClient.parseResponsePayload(#"{"loginStatus":"3","data":{"member":{"mileBalance":99999}}}"#, for: "全日空", referenceDate: refDate)
        #expect(anaLoggedOut.availableBalance == nil)
        #expect(anaAdapter.isAuthExpiredResponse(statusCode: 200, finalURL: nil, bodyText: #"{"loginStatus":"3"}"#))
    }

    // MARK: - 2. Direct API Client (Multi-Endpoint Auth Guard, Rolling Cookies & Redirect Handling)

    @Test("AirlineMileageAPIClient captures rolling Set-Cookie, blocks login redirects, and never swallows partial auth failure")
    func testDirectAPIClientBehavior() async {
        let session = StubAirlineURLProtocol.makeSession()
        let host = "skypearl.csair.com"
        defer { StubAirlineURLProtocol.unregister(host: host) }

        // Scenario A: Success across both endpoints + rolling Set-Cookie captured
        StubAirlineURLProtocol.register(host: host) { req in
            let path = req.url?.path ?? ""
            if path.contains("/common/top") {
                let body = #"{"code":"00","data":{"memberNo":"CZ00001234","tierType":"JK","memberAccrualInfo":{"usefulMileage":48000}}}"#
                return (200, ["Set-Cookie": "SKYPEARL-CSRF=fresh-csrf-2; Path=/; Secure"], Data(body.utf8))
            }
            let body = #"{"code":"00","data":{"periodDataList":[{"periodEndDate":"2027-06-30","expiringAmount":2500}]}}"#
            return (200, [:], Data(body.utf8))
        }

        let cred = AirlineAuthSessionCredential(
            issuerName: "中国南方航空",
            cookies: [
                StoredHTTPCookie(name: "cs1246643sso", value: "session-1", domain: ".csair.com"),
                StoredHTTPCookie(name: "SKYPEARL-CSRF", value: "old-csrf-1", domain: "skypearl.csair.com")
            ]
        )
        let (okOutcome, updatedCred) = await AirlineMileageAPIClient.refreshDirectly(credential: cred, session: session, timeoutSeconds: 5)
        if case .success(let snap, let count, _) = okOutcome {
            #expect(count == 2)
            #expect(snap.availableBalance == 48_000)
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiryBatchesVerified == true)
        } else {
            Issue.record("Expected .success, got \(okOutcome)")
        }
        #expect(updatedCred.lastDirectRefreshAt != nil)
        #expect(updatedCred.cookies.contains { $0.name == "SKYPEARL-CSRF" && $0.value == "fresh-csrf-2" })
        #expect(!AirlineMileageAPIClient.isDueForScheduledRefresh(credential: updatedCred, intervalHours: 12))

        // Scenario B: Balance returns 200 but expiry endpoint returns 401 -> must report .tokenExpired, not swallow!
        StubAirlineURLProtocol.register(host: host) { req in
            if (req.url?.path ?? "").contains("/common/top") {
                let body = #"{"code":"00","data":{"memberAccrualInfo":{"usefulMileage":48000}}}"#
                return (200, [:], Data(body.utf8))
            }
            return (401, [:], Data(#"{"code":"11"}"#.utf8))
        }
        let (partialOutcome, _) = await AirlineMileageAPIClient.refreshDirectly(credential: cred, session: session, timeoutSeconds: 5)
        if case .tokenExpired = partialOutcome {
            // expected
        } else {
            Issue.record("Expected .tokenExpired on partial auth failure, got \(partialOutcome)")
        }

        // Scenario C: 302 redirect to login page is stopped and reported as .tokenExpired
        StubAirlineURLProtocol.register(host: host) { _ in
            (302, ["Location": "https://skypearl.csair.com/skypearl/login.html"], Data())
        }
        let (redirectOutcome, _) = await AirlineMileageAPIClient.refreshDirectly(credential: cred, session: session, timeoutSeconds: 5)
        if case .tokenExpired = redirectOutcome {
            // expected
        } else {
            Issue.record("Expected .tokenExpired on login redirect, got \(redirectOutcome)")
        }
    }

    // MARK: - 3. WebScraper Isolation, JSON XHR Hook & Credential Assembly

    @Test("AirlineWebScraper isolates dataStores per entitlementId, hooks responseType json, and avoids stale or non-JWT auth headers")
    @MainActor
    func testWebScraperCaptureAndAssembly() {
        let script = AirlineWebScraper.passiveCaptureUserScriptSource(for: "中国东方航空")
        #expect(script.contains("this.responseType === 'json'"))
        #expect(script.contains(AirlineWebScraper.captureMessageHandlerName))

        let dsA = AirlineWebScraper.dataStore(for: "中国国航", entitlementId: "ent-A")
        let dsB = AirlineWebScraper.dataStore(for: "中国国航", entitlementId: "ent-B")
        #expect(dsA.identifier != dsB.identifier)

        // Non-JWT analytics token in localStorage must NOT be turned into `Authorization: Bearer`.
        let stalePrior = AirlineAuthSessionCredential(
            issuerName: "中国东方航空",
            cookies: [StoredHTTPCookie(name: "ceair.login.token", value: "expired", domain: ".ceair.com")],
            authHeaders: ["Authorization": "Bearer expired-old-token"],
            endpoints: [
                AirlineCapturedEndpoint(
                    urlString: "https://www.ceair.com/mumember/api/memberApi/member/retrieveAccountSummary",
                    method: "POST",
                    extraHeaders: ["Authorization": "Bearer expired-old-token", "Referer": "https://www.ceair.com/easternmiles/zh/index.html"]
                )
            ]
        )

        let freshCapture = CapturedAirlineWebRequest(
            url: ChinaEasternMileageAdapter.accountSummaryURL,
            method: "POST",
            headers: ["Content-Type": "application/json"],
            body: "{}",
            responseText: #"{"resultCode":"A200","data":{"accountSummaryRes":{"remainConumsePoint":31000,"pointDetails":[]}}}"#
        )
        let (cred1, preview1) = AirlineWebScraper.assembleCredential(
            issuerName: "中国东方航空",
            finalURL: "https://www.ceair.com/easternmiles/zh/integralDetails.html",
            storedCookies: [StoredHTTPCookie(name: "ceair.login.token", value: "fresh-cookie", domain: ".ceair.com")],
            storageTokens: ["token": "random-non-jwt-fingerprint-123456"],
            capturedRequests: [freshCapture],
            existingCredential: stalePrior,
            referenceDate: refDate
        )
        #expect(cred1 != nil)
        #expect(cred1?.authHeaders["Authorization"] == nil)
        // Preserved old endpoint must have stale Authorization stripped.
        let preservedOld = cred1?.endpoints.first { $0.urlString.contains("retrieveAccountSummary") }
        #expect(preservedOld?.extraHeaders["Authorization"] == nil)
        #expect(preview1?.availableBalance == 31_000)

        // Genuine 3-segment JWT IS synthesized when no Authorization header was seen on traffic.
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let (cred2, _) = AirlineWebScraper.assembleCredential(
            issuerName: "国泰航空",
            finalURL: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
            storedCookies: [StoredHTTPCookie(name: "cx_session", value: "ok", domain: ".cathaypacific.com")],
            storageTokens: ["access_token": jwt],
            capturedRequests: [],
            referenceDate: refDate
        )
        #expect(cred2?.authHeaders["Authorization"] == "Bearer \(jwt)")
    }

    // MARK: - 4. Refresh Service Persistence, Empty-Batch Clearing & Reauth Boundaries

    @Test("AirlineMileageRefreshService persists updated cookies, clears stale expiry batches on verified empty list, and sets timeZone")
    func testRefreshServicePersistenceAndEmptyBatchClear() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let credStore = InMemoryAirlineCredentialStore()

        let ent = EntitlementRecord(
            id: "air-ana",
            family: .pointsMilesAccount,
            issuer: "全日空",
            title: "ANA Mileage Club",
            valueDisplay: "10000 里程",
            buckets: [
                EntitlementBucket(
                    label: "旧到期批次",
                    quantity: ScaledQuantity(minorUnits: 500_000, unit: .miles),
                    expiresAt: CivilDate(year: 2027, month: 1, day: 31)
                )
            ]
        )
        _ = try wallet.grantEntitlements([ent])

        // Simulate prior manual calibration that left redeemableBatchesPendingVerification == true
        let base = try #require(try wallet.fetchEntitlement(id: "air-ana"))
        _ = try wallet.recordBalanceCheckpoint(
            entitlementId: "air-ana",
            checkpoint: EntitlementLogEntry(
                kind: .calibration,
                deltaMinorUnits: 900_000,
                unit: .miles,
                origin: .manualMac
            ),
            basedOn: base
        )
        #expect(try wallet.fetchEntitlement(id: "air-ana")?.airlineMetadata.redeemableBatchesPendingVerification == true)

        // Never-logged-in account without stored credential returns .needsWebLogin WITHOUT setting sessionNeedsReauth.
        let noopClient = ScriptedAirlineClient { cred in (.failed("should not run"), cred) }
        let noCredSvc = AirlineMileageRefreshService(walletRepository: wallet, client: noopClient, credentialStore: credStore)
        let (noCredOutcome, _) = try await noCredSvc.refreshAccount(entitlementId: "air-ana")
        if case .needsWebLogin = noCredOutcome {} else { Issue.record("Expected .needsWebLogin") }
        #expect(try wallet.fetchEntitlement(id: "air-ana")?.airlineMetadata.sessionNeedsReauth == false)

        // Now save credential and return authoritative empty expiry batch list + rolling cookie.
        let initialCred = AirlineAuthSessionCredential(
            issuerName: "全日空",
            cookies: [StoredHTTPCookie(name: "sid", value: "v1", domain: ".ana.co.jp")]
        )
        try credStore.save(initialCred, entitlementId: "air-ana")

        let successClient = ScriptedAirlineClient { cred in
            var next = cred
            next.cookies = [StoredHTTPCookie(name: "sid", value: "v2-rolled", domain: ".ana.co.jp")]
            next.lastDirectRefreshAt = Date()
            let snap = ParsedMileageSnapshot(
                issuerName: "全日空",
                programName: "ANA Mileage Club",
                tierName: "白金卡",
                memberNumber: "3900114321",
                availableBalance: 22_000,
                qualifyingSegments: 20,
                qualifyingMiles: 55_000,
                expiringBatches: [],
                expiryBatchesVerified: true
            )
            return (.success(snapshot: snap, endpointCount: 1, elapsedMs: 95), next)
        }
        let svc = AirlineMileageRefreshService(walletRepository: wallet, client: successClient, credentialStore: credStore)
        let (outcome, _) = try await svc.refreshAccount(entitlementId: "air-ana")
        if case .success = outcome {} else { Issue.record("Expected .success, got \(outcome)") }

        // Rolling cookie persisted back to credentialStore!
        let persisted = try #require(credStore.load(entitlementId: "air-ana"))
        #expect(persisted.cookies.first?.value == "v2-rolled")
        #expect(persisted.lastDirectRefreshAt != nil)

        // Old stale expiry bucket cleared and pending verification flag lifted!
        let refreshed = try #require(try wallet.fetchEntitlement(id: "air-ana"))
        #expect(refreshed.buckets.isEmpty)
        #expect(refreshed.airlineMetadata.redeemableBatchesPendingVerification == false)
        #expect(refreshed.airlineMetadata.accountTimeZone == "Asia/Tokyo")
        #expect(BalanceCalculator.remainingBalance(from: refreshed.logs)?.minorUnits == 2_200_000)

        // Subsequent token expiry marks sessionNeedsReauth while preserving balance.
        let expiredClient = ScriptedAirlineClient { cred in (.tokenExpired(reason: "expired"), cred) }
        let expSvc = AirlineMileageRefreshService(walletRepository: wallet, client: expiredClient, credentialStore: credStore)
        _ = try await expSvc.refreshAccount(entitlementId: "air-ana")
        let stale = try #require(try wallet.fetchEntitlement(id: "air-ana"))
        #expect(stale.airlineMetadata.sessionNeedsReauth == true)
        #expect(BalanceCalculator.remainingBalance(from: stale.logs)?.minorUnits == 2_200_000)
    }

    @Test("All registered airlines in IssuerRegistry have valid HTTPS presets and domain/auth adapters (including Shenzhen, Sichuan, and Spring)")
    func testAllRegisteredAirlinesHavePresetsAndAdapters() throws {
        let registeredAirlines = IssuerRegistry.allIssuers.filter { $0.domain == .airline }
        #expect(registeredAirlines.count == 11)
        for issuer in registeredAirlines {
            let preset = try #require(AirlineMileageCatalog.preset(for: issuer.canonicalName))
            #expect(preset.portalURL?.scheme == "https")
            #expect(preset.mileagePageURL?.scheme == "https")
            #expect(!preset.programName.isEmpty)
            #expect(!preset.apiMatchHints.isEmpty)

            let adapter = AirlineMileageAdapterRegistry.adapter(for: issuer.canonicalName)
            #expect(adapter.issuerName == issuer.canonicalName)
            #expect(!adapter.allowedRootDomains.isEmpty)
        }

        // Shenzhen Airlines allows both `shenzhenair.com` and shared PhoenixMiles `airchina.com.cn`,
        // delegates PhoenixMiles payloads with Shenzhen branding, and catches `/szffp-web/login/intercept`.
        let szAdapter = AirlineMileageAdapterRegistry.adapter(for: "深航")
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://sf.shenzhenair.com/szffp-web/mileageOverview/goMileOverview")!, for: "深圳航空"))
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://ffp.airchina.com.cn/apigateway/user/jsonapi/LoginInfo")!, for: "深圳航空"))
        #expect(szAdapter.isAuthExpiredResponse(
            statusCode: 200,
            finalURL: URL(string: "https://sf.shenzhenair.com/szffp-web/login/intercept?url=/memberManage/memberOverview"),
            bodyText: ""
        ))
        let szPhoenixSnap = AirlineMileageAPIClient.parseResponsePayload(
            #"{"code":"0","body":{"mileageBlance":"16800","memberNumber":"ZH00112244","memberGrade":"Silver"}}"#,
            for: "深圳航空",
            endpointURL: URL(string: "https://ffp.airchina.com.cn/apigateway/user/jsonapi/LoginInfo"),
            referenceDate: refDate
        )
        #expect(szPhoenixSnap.issuerName == "深圳航空")
        #expect(szPhoenixSnap.programName == "凤凰知音·深航")
        #expect(szPhoenixSnap.availableBalance == 16_800)
        #expect(szPhoenixSnap.tierName == "银卡")

        // Sichuan Airlines allows `sichuanair.com` + `scal.com.cn` and flags `homeRedirect.do` / `login.do`.
        let scAdapter = AirlineMileageAdapterRegistry.adapter(for: "金熊猫俱乐部")
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://flights.sichuanair.com/3uair/ibe/common/mileageInfo.do")!, for: "四川航空"))
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://ffp.scal.com.cn/api/member")!, for: "四川航空"))
        #expect(scAdapter.isAuthExpiredResponse(
            statusCode: 200,
            finalURL: URL(string: "https://flights.sichuanair.com/3uair/ibe/common/homeRedirect.do"),
            bodyText: ""
        ))

        // Spring Airlines allows `ch.com` + `springairlines.com` and flags `passport.ch.com`.
        let spAdapter = AirlineMileageAdapterRegistry.adapter(for: "绿翼会员")
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://account.ch.com/springPass-management")!, for: "春秋航空"))
        #expect(AirlineMileageAPIClient.isAllowedAirlineURL(URL(string: "https://gds-openapi.springairlines.com/member/points")!, for: "春秋航空"))
        #expect(spAdapter.isAuthExpiredResponse(
            statusCode: 200,
            finalURL: URL(string: "https://passport.ch.com/zh_cn/Login/NormalPC"),
            bodyText: ""
        ))
        #expect(AirlineMileageCatalog.preset(for: "中国国航")?.expiryPolicyBadgeText == "按批次到期 · 36 个月")
        #expect(AirlineMileageCatalog.preset(for: "中国东方航空")?.expiryPolicyBadgeText == "滚动有效 · 36 个月")
        #expect(AirlineMileageCatalog.preset(for: "海南航空")?.expiryPolicyBadgeText == "滚动有效 · 24 个月")
        #expect(AirlineMileageCatalog.preset(for: "国泰航空")?.expiryPolicyBadgeText == "滚动有效 · 18 个月")
        for preset in AirlineMileageCatalog.presets {
            #expect(!preset.keepAliveTip.isEmpty)
            #expect(!preset.expiryPolicyBadgeText.isEmpty)
        }
    }

    @Test("HTTP-to-HTTPS redirect upgrade preserves allowed airline paths and rejects untrusted hosts")
    func upgradesHTTPToHTTPSOnlyForAllowedAirlineHosts() async {
        // Air China OAuth callback redirects to http://ffp.airchina.com.cn/ — must upgrade to https://.
        let airChinaRoot = URL(string: "http://ffp.airchina.com.cn/")!
        #expect(
            AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(airChinaRoot, for: "中国国航")?.absoluteString
                == "https://ffp.airchina.com.cn/"
        )

        let explicitPort80 = URL(string: "http://ffp.airchina.com.cn:80/app/index/member/mileage?tab=1")!
        #expect(
            AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(explicitPort80, for: "中国国航")?.absoluteString
                == "https://ffp.airchina.com.cn/app/index/member/mileage?tab=1"
        )

        // Already-HTTPS URLs need no rewrite.
        let alreadyHTTPS = URL(string: "https://ffp.airchina.com.cn/app/index/member/")!
        #expect(AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(alreadyHTTPS, for: "中国国航") == nil)

        // Unrelated domains must never be upgraded or followed.
        let untrusted = URL(string: "http://evil.example.com/callback")!
        #expect(AirlineMileageAPIClient.upgradingHTTPToHTTPSIfAllowed(untrusted, for: "中国国航") == nil)

        // Verify direct URLSession client also upgrades a 302 https -> http same-origin redirect on Air China.
        let host = "ffp.airchina.com.cn"
        let seenSchemes = OSAllocatedUnfairLock(initialState: [String]())
        StubAirlineURLProtocol.register(host: host) { request in
            let scheme = request.url?.scheme ?? ""
            seenSchemes.withLock { $0.append(scheme) }
            if request.url?.path == "/app/index/member/mileage" {
                return (
                    302,
                    ["Location": "http://ffp.airchina.com.cn/apigateway/user/jsonapi/LoginInfo"],
                    Data()
                )
            }
            let payload = #"{"code":"0","body":{"mileageBlance":"25000","memberNumber":"CA99887766","memberGrade":"Gold"}}"#
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
        defer { StubAirlineURLProtocol.unregister(host: host) }

        let cred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "SESSION", value: "tok", domain: "ffp.airchina.com.cn")],
            endpoints: [
                AirlineCapturedEndpoint(
                    urlString: "https://ffp.airchina.com.cn/app/index/member/mileage",
                    method: "GET"
                )
            ]
        )
        let (outcome, _) = await AirlineMileageAPIClient.refreshDirectly(
            credential: cred,
            session: StubAirlineURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        let schemes = seenSchemes.withLock { $0 }
        #expect(!schemes.isEmpty)
        #expect(schemes.allSatisfy { $0 == "https" })
        if case .success(let snapshot, _, _) = outcome {
            #expect(snapshot.availableBalance == 25_000)
            #expect(snapshot.tierName == "金卡")
        } else {
            Issue.record("Expected upgraded HTTPS redirect to succeed, got \(outcome)")
        }
    }

    @Test("Air China HTML member center & pre-failure pages extract qualifying miles, segments, full member number, and reject login HTML")
    func airChinaParsesMemberCenterHTMLAndMergesWithLoginInfo() async {
        let adapter = AirChinaMileageAdapter()
        let memberCenterHTML = """
        <!DOCTYPE html>
        <html><body>
          <aside><ul><li>预失效里程查询</li></ul></aside>
          <div class="title">个人中心</div>
          <div class="profile">
            <span class="badge">普通卡</span>
            <div>可用里程余额 <span>38,404</span></div>
            <div>未来三个月到期里程 <span>0</span></div>
          </div>
          <div class="circles">
            <div class="circle"><div>里程数</div><div><span>3.9</span><span>%</span></div><div>1,561 / 40,000</div></div>
            <div class="circle"><div>航段数</div><div><span>4.0</span><span>%</span></div><div>1.00 / 25.00</div></div>
            <p>您再飞行 38,439公里定级里程或者 24.00个定级航段，就可在
              <select><option>2026-12</option><option>2027-01</option><option>2027-02</option><option>2027-03</option></select>
              升级为银卡</p>
            <p>中国国航终身白金卡里程：2,165</p>
          </div>
        </body></html>
        """
        let htmlResult = adapter.parseHTMLResponse(
            memberCenterHTML,
            from: URL(string: AirChinaMileageAdapter.memberCenterURL),
            referenceDate: refDate
        )
        if case .parsed(let snap) = htmlResult {
            #expect(snap.availableBalance == 38_404)
            #expect(snap.qualifyingMiles == 1_561)
            #expect(snap.qualifyingMilesTarget == 40_000)
            #expect(snap.qualifyingSegments == 1.0)
            #expect(snap.qualifyingSegmentsTarget == 25.0)
            #expect(snap.lifetimeQualifyingMiles == 2_165)
            #expect(snap.tierName == "普通卡")
            #expect(snap.expiryBatchesVerified == true)
            #expect(snap.expiringBatches.isEmpty)
        } else {
            Issue.record("Expected Air China member center HTML to parse, got \(htmlResult)")
        }

        let preFailureHTML = """
        <!DOCTYPE html>
        <html><body>
          <h2>预失效里程查询</h2>
          <table>
            <tr><td>2027-03</td><td>1,250</td></tr>
            <tr><td>2027-04</td><td>600</td></tr>
          </table>
        </body></html>
        """
        if case .parsed(let preSnap) = adapter.parseHTMLResponse(
            preFailureHTML,
            from: URL(string: AirChinaMileageAdapter.preFailureURL),
            referenceDate: refDate
        ) {
            #expect(preSnap.expiryBatchesVerified == true)
            #expect(preSnap.expiringBatches.count == 2)
            #expect(preSnap.expiringBatches[0].milesAmount == 1_250)
            #expect(preSnap.expiringBatches[1].milesAmount == 600)
        } else {
            Issue.record("Expected Air China pre-failure HTML to parse")
        }

        // Unauthenticated login HTML must stay `.unrecognized` so auth expiry detection triggers.
        let loginHTML = #"<!DOCTYPE html><html><body><form action="/app/login/member">请登录凤凰知音</form></body></html>"#
        if case .unrecognized = adapter.parseHTMLResponse(loginHTML, from: URL(string: AirChinaMileageAdapter.memberCenterURL), referenceDate: refDate) {
            // expected
        } else {
            Issue.record("Expected login HTML to return .unrecognized")
        }

        // Live WebView credential assembly merges LoginInfo JSON (full memberNumber + Normal -> 普通卡) with rendered DOM HTML.
        let loginInfoBody = #"{"code":"0","body":{"mileageBlance":"38404","memberNumber":"CA0012345532","memberGrade":"Normal"}}"#
        let assembled = AirlineWebScraper.assembleCredential(
            issuerName: "中国国航",
            finalURL: AirChinaMileageAdapter.memberCenterURL,
            storedCookies: [StoredHTTPCookie(name: "JSESSIONID", value: "live", domain: "ffp.airchina.com.cn")],
            capturedRequests: [
                CapturedAirlineWebRequest(
                    url: AirChinaMileageAdapter.loginInfoURL,
                    method: "POST",
                    body: "data=%7B%22body%22%3A%7B%7D%7D",
                    responseText: loginInfoBody
                )
            ],
            pageHTML: memberCenterHTML,
            referenceDate: refDate
        )
        #expect(assembled.credential != nil)
        #expect(assembled.liveSnapshot?.memberNumber == "CA0012345532")
        #expect(assembled.liveSnapshot?.tierName == "普通卡")
        #expect(assembled.liveSnapshot?.availableBalance == 38_404)
        #expect(assembled.liveSnapshot?.qualifyingMiles == 1_561)
        #expect(assembled.liveSnapshot?.qualifyingSegments == 1.0)
        #expect(assembled.liveSnapshot?.expiryBatchesVerified == true)

        // Direct URLSession background refresh also merges LoginInfo JSON + member center HTML seamlessly.
        let host = "ffp.airchina.com.cn"
        StubAirlineURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/app/index/member/", "/app/index/member":
                return (200, ["Content-Type": "text/html; charset=utf-8"], Data(memberCenterHTML.utf8))
            case "/app/mileage/member/queryMileagePreFailure":
                return (200, ["Content-Type": "text/html; charset=utf-8"], Data("<!DOCTYPE html><html><body><h2>预失效里程查询</h2><p>暂无数据</p></body></html>".utf8))
            case "/apigateway/user/jsonapi/LoginInfo":
                return (200, ["Content-Type": "application/json"], Data(loginInfoBody.utf8))
            default:
                return (200, ["Content-Type": "application/javascript"], Data(#"callback({"isLogin":true,"login":true})"#.utf8))
            }
        }
        defer { StubAirlineURLProtocol.unregister(host: host) }

        let (outcome, _) = await AirlineMileageAPIClient.refreshDirectly(
            credential: assembled.credential!,
            session: StubAirlineURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        if case .success(let synced, _, _) = outcome {
            #expect(synced.memberNumber == "CA0012345532")
            #expect(synced.tierName == "普通卡")
            #expect(synced.availableBalance == 38_404)
            #expect(synced.qualifyingMiles == 1_561)
            #expect(synced.qualifyingMilesTarget == 40_000)
            #expect(synced.qualifyingSegments == 1.0)
            #expect(synced.qualifyingSegmentsTarget == 25.0)
            #expect(synced.lifetimeQualifyingMiles == 2_165)
            #expect(synced.expiryBatchesVerified == true)
        } else {
            Issue.record("Expected Air China direct background refresh to succeed, got \(outcome)")
        }
    }

    @Test("Air China silent OAuth2 SSO renewal succeeds without login prompt, interactive login stops, and expired cookies never overwrite Keychain")
    func airChinaSilentSSORenewalKeepAliveAndCookiePreservation() async throws {
        let ffpHost = "ffp.airchina.com.cn"
        let ssoHost = "login.airchina.com.cn"
        let memberHTML = """
        <!DOCTYPE html><html><body>
          <div class="title">个人中心</div>
          <span class="badge">普通卡</span>
          <div>可用里程余额 <span>38,404</span></div>
          <div>未来三个月到期里程 <span>0</span></div>
          <div>里程数 3.9% 1,561 / 40,000</div>
          <div>航段数 4.0% 1.00 / 25.00</div>
        </body></html>
        """

        // Scenario 1: `ffp_id_v1=expired` triggers silent OAuth2 handshake -> mints `ffp_id_v1=fresh-2` -> retry succeeds!
        StubAirlineURLProtocol.register(host: ffpHost) { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            let isFresh = cookie.contains("ffp_id_v1=fresh-2")
            switch request.url?.path {
            case "/app/index/member/", "/app/index/member":
                if isFresh {
                    return (200, ["Content-Type": "text/html; charset=utf-8"], Data(memberHTML.utf8))
                }
                return (303, ["Location": "/app/login/member"], Data())
            case "/app/login/member":
                return (
                    302,
                    ["Location": "https://login.airchina.com.cn/oauth2/authorize?client_id=ffp_jfpt&response_type=code"],
                    Data()
                )
            case "/app/login/member/callback":
                return (
                    302,
                    [
                        "Location": "http://ffp.airchina.com.cn/",
                        "Set-Cookie": "ffp_id_v1=fresh-2; Path=/; HttpOnly"
                    ],
                    Data()
                )
            case "/app/mileage/member/queryMileagePreFailure":
                if isFresh {
                    return (200, ["Content-Type": "text/html; charset=utf-8"], Data("<!DOCTYPE html><html><body><h2>预失效里程查询</h2><p>暂无数据</p></body></html>".utf8))
                }
                return (303, ["Location": "/app/login/member"], Data())
            case "/app/memberInfo":
                if isFresh {
                    return (200, ["Content-Type": "application/json"], Data(#"{"isLogin":true}"#.utf8))
                }
                return (
                    200,
                    [
                        "Content-Type": "application/json",
                        "Set-Cookie": "access_token=; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:10 GMT; Domain=airchina.com.cn; Path=/"
                    ],
                    Data(#"{"isLogin":false}"#.utf8)
                )
            default:
                return (200, ["Content-Type": "text/html; charset=utf-8"], Data("<!DOCTYPE html><html><body>Home</body></html>".utf8))
            }
        }
        StubAirlineURLProtocol.register(host: ssoHost) { request in
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            if cookie.contains("SESSION=sso-alive") {
                return (
                    302,
                    ["Location": "https://ffp.airchina.com.cn/app/login/member/callback?code=abc123"],
                    Data()
                )
            }
            return (302, ["Location": "https://login.airchina.com.cn/zh-CN/?client_id=ffp_jfpt"], Data())
        }
        defer {
            StubAirlineURLProtocol.unregister(host: ffpHost)
            StubAirlineURLProtocol.unregister(host: ssoHost)
        }

        let aliveSSOCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [
                StoredHTTPCookie(name: "ffp_id_v1", value: "expired", domain: "ffp.airchina.com.cn", isSecure: false),
                StoredHTTPCookie(name: "access_token", value: "old-access", domain: ".airchina.com.cn", isSecure: false),
                StoredHTTPCookie(name: "SESSION", value: "sso-alive", domain: "login.airchina.com.cn", isSecure: true)
            ]
        )

        // Direct refresh silently completes OAuth2 renewal, retries with `ffp_id_v1=fresh-2`, and extracts all fields!
        let (refreshOutcome, renewedCred) = await AirlineMileageAPIClient.refreshDirectly(
            credential: aliveSSOCred,
            session: StubAirlineURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        if case .success(let snap, _, _) = refreshOutcome {
            #expect(snap.availableBalance == 38_404)
            #expect(snap.qualifyingMiles == 1_561)
            #expect(snap.qualifyingSegments == 1.0)
            #expect(snap.tierName == "普通卡")
        } else {
            Issue.record("Expected silent OAuth2 SSO renewal to succeed, got \(refreshOutcome)")
        }
        #expect(renewedCred.cookies.contains { $0.name == "ffp_id_v1" && $0.value == "fresh-2" })

        // Keep-alive also silently renews expired `ffp_id_v1` via OAuth2 when SSO is alive.
        let (kaRenewOutcome, kaRenewedCred) = await AirlineMileageAPIClient.pingKeepAlive(
            credential: aliveSSOCred,
            session: StubAirlineURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        #expect(kaRenewOutcome == .alive)
        #expect(kaRenewedCred.cookies.contains { $0.name == "ffp_id_v1" && $0.value == "fresh-2" })

        // Scenario 2: Both `ffp_id_v1` and SSO `SESSION` expired -> stops at interactive login page,
        // returns `.tokenExpired`, and NEVER overwrites saved Keychain cookies with `Max-Age=0` deletion headers!
        let deadSSOCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [
                StoredHTTPCookie(name: "ffp_id_v1", value: "expired", domain: "ffp.airchina.com.cn", isSecure: false),
                StoredHTTPCookie(name: "access_token", value: "preserved-token", domain: ".airchina.com.cn", isSecure: false),
                StoredHTTPCookie(name: "SESSION", value: "sso-dead", domain: "login.airchina.com.cn", isSecure: true)
            ]
        )
        let (expiredOutcome, returnedCred) = await AirlineMileageAPIClient.refreshDirectly(
            credential: deadSSOCred,
            session: StubAirlineURLProtocol.makeSession(),
            timeoutSeconds: 5
        )
        if case .tokenExpired = expiredOutcome {} else {
            Issue.record("Expected .tokenExpired when SSO session is dead, got \(expiredOutcome)")
        }
        #expect(returnedCred.cookies.contains { $0.name == "access_token" && $0.value == "preserved-token" })

        // Keep-alive reports `.expired` and `AirlineMileageRefreshService.keepAliveAccount` marks `sessionNeedsReauth`
        // without corrupting the Keychain entry.
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let credStore = InMemoryAirlineCredentialStore()
        _ = try wallet.grantEntitlements([
            EntitlementRecord(
                id: "air-ca-ka",
                family: .pointsMilesAccount,
                issuer: "中国国航",
                title: "凤凰知音会员账户",
                valueDisplay: "38404 里程"
            )
        ])
        try credStore.save(deadSSOCred, entitlementId: "air-ca-ka")
        let sessionClient = LiveStubKeepAliveClient(session: StubAirlineURLProtocol.makeSession())
        let svc = AirlineMileageRefreshService(walletRepository: wallet, client: sessionClient, credentialStore: credStore)
        let kaDead = try await svc.keepAliveAccount(entitlementId: "air-ca-ka")
        #expect(kaDead == .expired)
        #expect(try wallet.fetchEntitlement(id: "air-ca-ka")?.airlineMetadata.sessionNeedsReauth == true)
        #expect(credStore.load(entitlementId: "air-ca-ka")?.cookies.contains { $0.name == "access_token" && $0.value == "preserved-token" } == true)
    }

    @Test("AirlineWebLoginAutomator safely escapes credentials, parses DOM states, and extracts airline SMS OTP codes")
    func airlineWebLoginAutomatorAndSMSOTPExtraction() {
        // Script safely JSON-encodes special characters (quotes, backslashes, newlines).
        let script = AirlineWebLoginAutomator.makeAutoFillScript(
            issuerName: "中国国航",
            username: "13800138000",
            password: #"P@ss"word\123"#
        )
        #expect(script.contains(#"const USERNAME = "13800138000";"#))
        #expect(script.contains(#"const PASSWORD = "P@ss\"word\\123";"#))

        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(#"{"status":"submitted"}"#) == .submitted)
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(#"{"status":"switched_to_password_tab"}"#) == .switchedToPasswordTab)
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(#"{"status":"manual_required"}"#) == .manualRequired)
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(nil) == .waitingForForm)

        #expect(AirlineWebLoginAutomator.parsePageState(#"{"state":"captcha"}"#) == .captcha)
        #expect(AirlineWebLoginAutomator.parsePageState(#"{"state":"sms_code"}"#) == .smsCode)
        #expect(AirlineWebLoginAutomator.parsePageState(#"{"state":"error","message":"登录名或密码错误"}"#) == .error("登录名或密码错误"))
        #expect(AirlineWebLoginAutomator.parsePageState(#"{"state":"pending"}"#) == .pending)

        // Airline SMS OTP extraction matches target airline and ignores unrelated bank/other airline SMS.
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国国航】您的凤凰知音登录验证码为 482910，5分钟内有效，请勿泄露。",
                sender: "95583",
                issuerName: "中国国航"
            ) == "482910"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【东方航空】您正在登录东方万里行，验证码：619042（3分钟有效）。",
                sender: "95530",
                issuerName: "中国东方航空"
            ) == "619042"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【招商银行】您正在登录手机银行，验证码 998811，请勿告知他人。",
                sender: "95555",
                issuerName: "中国国航"
            ) == nil
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国国航】您有 38,404 公里可用里程，欢迎乘坐国航航班。",
                sender: "95583",
                issuerName: "中国国航"
            ) == nil
        )
    }

    @Test("All 11 registered airlines declare valid native XMLDocument XPath specs that compile cleanly and extract real DOM fixtures")
    func allAirlinesExactXPathSpecsCompileAndParse() throws {
        // 1. Every registered airline preset must declare an exact XPath spec and EVERY XPath expression must compile in libxml2.
        let sampleDoc = try #require(AirlineHTMLDocument(html: "<html><body><table><tr><th>到期</th><th>里程</th></tr><tr><td>2027-06-30</td><td>100</td></tr></table></body></html>"))
        for preset in AirlineMileageCatalog.presets {
            let adapter = AirlineMileageAdapterRegistry.adapter(for: preset.issuerName)
            let spec = try #require(adapter.htmlXPathSpec, "Missing htmlXPathSpec for \(preset.issuerName)")
            #expect(!spec.balanceXPaths.isEmpty, "Empty balanceXPaths for \(preset.issuerName)")
            for xpath in spec.allXPathExpressions {
                _ = try sampleDoc.strictNodes(forXPath: xpath)
            }
        }

        // 2. Air China: inline `<span class="red">银卡</span>` inside upgrade hint is excluded, homepage Handlebars selectors work,
        //    and 3-column pre-failure table + redacted DOM summary work cleanly.
        let airChina = AirChinaMileageAdapter()
        let acUpgradeHintHTML = """
        <html><body>
          <div class="profile"><span class="badge">普通卡</span><div>可用里程余额 <span>38,404</span></div></div>
          <p>您再飞行 38,439公里定级里程，就可升级为<span class="red">银卡</span></p>
          <p>中国国航终身白金卡里程：<span>白金卡</span></p>
        </body></html>
        """
        if case .parsed(let snap) = airChina.parseHTMLResponse(acUpgradeHintHTML, from: URL(string: AirChinaMileageAdapter.memberCenterURL), referenceDate: refDate) {
            #expect(snap.availableBalance == 38_404)
            #expect(snap.tierName == "普通卡")
        } else {
            Issue.record("Expected Air China XPath parse to succeed")
        }

        let acHomeTemplateHTML = """
        <html><body>
          <span class="crmMemberId">CA00126521125532</span>
          <div class="mileage">里程余额<br><span class="balance">38,404</span><br><span class="expire org">500</span></div>
        </body></html>
        """
        if case .parsed(let snap) = airChina.parseHTMLResponse(acHomeTemplateHTML, from: URL(string: "https://ffp.airchina.com.cn/"), referenceDate: refDate) {
            #expect(snap.availableBalance == 38_404)
            #expect(snap.memberNumber == "CA00126521125532")
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 500)
        } else {
            Issue.record("Expected Air China Handlebars DOM XPath parse to succeed")
        }

        let acThreeColTable = """
        <html><body>
          <h2>预失效里程查询</h2>
          <table id="preFailTbl" class="grid">
            <thead><tr><th>序号</th><th>失效月份</th><th>预失效里程</th></tr></thead>
            <tbody><tr><td>1</td><td>2027年05月</td><td>2,400 公里</td></tr></tbody>
          </table>
        </body></html>
        """
        if case .parsed(let snap) = airChina.parseHTMLResponse(acThreeColTable, from: URL(string: AirChinaMileageAdapter.preFailureURL), referenceDate: refDate) {
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 2_400)
        } else {
            Issue.record("Expected Air China 3-column pre-failure table XPath parse to succeed")
        }
        let diagDoc = try #require(AirlineHTMLDocument(html: acThreeColTable))
        let domSummary = diagDoc.redactedStructureSummary().joined(separator: "\n")
        #expect(domSummary.contains("table[0] id=preFailTbl class=grid dataRows=1"))
        #expect(!domSummary.contains("2,400"))

        // 3. China Southern: production `component.js` & `mileage.js` exact XPaths.
        let csair = ChinaSouthernMileageAdapter()
        let csairHTML = """
        <html><body>
          <div class="header-mileage-leftDiv"><p>62,800</p><span title="奖励里程">奖励里程</span></div>
          <div class="header-mileage-leftDiv"><p>18,500</p><span title="本年度定级里程">本年度定级里程</span></div>
          <div class="header-mileage-leftDiv"><p>12</p><span title="本年度定级航段">本年度定级航段</span></div>
          <div><p class="label">卡号</p><span class="value">123456789012</span></div>
          <div><p class="label">卡类型</p><span class="value">金卡</span></div>
          <table>
            <tr>
              <th class="table-th th-title th-periodEndDate">到期日期</th>
              <th class="table-th th-title th-expiringAmount">本月到期里程</th>
              <th class="table-th th-title th-expiryAmountCumulative">截止本月</th>
              <th class="table-th th-title th-cumulativeAmount">累计</th>
              <th class="table-th th-title th-reason">免过期原因</th>
            </tr>
            <tr><td>2027-06-30</td><td>4,500</td><td>4,500</td><td>0</td><td>正常批次</td></tr>
          </table>
        </body></html>
        """
        if case .parsed(let snap) = csair.parseHTMLResponse(csairHTML, from: URL(string: "https://skypearl.csair.com/skypearl/mileage.html"), referenceDate: refDate) {
            #expect(snap.availableBalance == 62_800)
            #expect(snap.qualifyingMiles == 18_500)
            #expect(snap.qualifyingSegments == 12)
            #expect(snap.memberNumber == "123456789012")
            #expect(snap.tierName == "金卡")
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 4_500)
        } else {
            Issue.record("Expected China Southern XPath parse to succeed")
        }

        // 4. Hainan Airlines: production `#m_kylc`, `#m_card`, `#m_grade`, `#jfyxq` exact IDs.
        let hainan = HainanAirMileageAdapter()
        let hainanHTML = """
        <html><body>
          <span id="m_card">8000123456</span>
          <span id="m_grade">金卡</span>
          <span id="m_kylc">51,200</span>
          <span id="jfyxq">2028-09-30</span>
        </body></html>
        """
        if case .parsed(let snap) = hainan.parseHTMLResponse(hainanHTML, from: URL(string: "https://ffp.hnair.com/FFPClub/cn/home/index.html"), referenceDate: refDate) {
            #expect(snap.availableBalance == 51_200)
            #expect(snap.memberNumber == "8000123456")
            #expect(snap.tierName == "金卡")
            #expect(snap.expiryBatchesVerified == true)
            #expect(snap.expiringBatches.count == 1)
            #expect(snap.expiringBatches[0].milesAmount == 51_200)
        } else {
            Issue.record("Expected Hainan XPath parse to succeed")
        }

        // 5. Spring Airlines: production `#J_jifen` + icon-only `<i class="gm" id="J_UserGrade"></i>` attribute XPath.
        let spring = SpringAirMileageAdapter()
        let springHTML = """
        <html><body>
          <i class="gm" id="J_UserGrade"></i>
          <div class="user-integral"><div><h2 id="J_jifen_title">绿翼积分</h2><p id="J_jifen">8,320</p></div></div>
        </body></html>
        """
        if case .parsed(let snap) = spring.parseHTMLResponse(springHTML, from: URL(string: "https://account.ch.com/CN/MemberRights/NewIndex"), referenceDate: refDate) {
            #expect(snap.availableBalance == 8_320)
            #expect(snap.tierName == "金卡")
        } else {
            Issue.record("Expected Spring Airlines XPath parse to succeed")
        }

        // 6. Remaining airlines (Eastern, Juneyao, Xiamen, Cathay, ANA, Shenzhen szffp-web, Sichuan mileageInfo.do).
        let remainingCases: [(any AirlineMileageAdapter, String, String, Double, String, Double?)] = [
            (
                ChinaEasternMileageAdapter(),
                "https://www.ceair.com/easternmiles/zh/integralDetails.html",
                "<html><body><dl><dt>可用积分</dt><dd>24,600</dd><dt>定级里程</dt><dd>9,200</dd><dt>定级次数</dt><dd>6</dd><dt>会员卡号</dt><dd>600012345678</dd></dl><span>银卡</span></body></html>",
                24_600, "银卡", 9_200
            ),
            (
                JuneyaoAirMileageAdapter(),
                "https://www.juneyaoair.com/personalCenter/integral/integralDetail",
                "<html><body><div><span>可用积分</span><span>3,450</span></div><div><span>定级航段</span><span>8</span></div><span>金卡</span></body></html>",
                3_450, "金卡", nil
            ),
            (
                XiamenAirMileageAdapter(),
                "https://ffp.xiamenair.com/scoreDetail",
                "<html><body><div><span>可用积分</span><span>19,800</span></div><div><span>本年定级积分</span><span>5,500</span></div><span>白金卡</span></body></html>",
                19_800, "白金卡", 5_500
            ),
            (
                CathayPacificMileageAdapter(),
                "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
                "<html><body><div><span>亚洲万里通里数</span><span>88,000 Asia Miles</span></div><div><span>会籍积分</span><span>420</span></div><div><span>里数有效期</span><span>2028-03-31</span></div><span>金卡</span></body></html>",
                88_000, "金卡", 420
            ),
            (
                ANAMileageAdapter(),
                "https://www.ana.co.jp/zh/cn/amc/",
                "<html><body><div><span>Mile Balance</span><span>45,000 miles</span></div><div><span>Premium Points</span><span>32,000</span></div><span>Platinum</span></body></html>",
                45_000, "白金卡", 32_000
            ),
            (
                ShenzhenAirMileageAdapter(),
                ShenzhenAirMileageAdapter.memberOverviewURL,
                "<html><body><table><tr><th>可用里程</th><td>21,300 公里</td></tr><tr><th>定级里程</th><td>4,100</td></tr><tr><th>知音卡号</th><td>CA0099887766</td></tr></table><span>银卡</span></body></html>",
                21_300, "银卡", 4_100
            ),
            (
                SichuanAirMileageAdapter(),
                SichuanAirMileageAdapter.mileageInfoURL,
                "<html><body><table><tr><th>当前可用里程</th><td>16,700 公里</td></tr><tr><th>定级里程</th><td>3,800</td></tr><tr><th>金熊猫卡号</th><td>3U88776655</td></tr></table><span>金卡</span></body></html>",
                16_700, "金卡", 3_800
            ),
        ]
        for (adapter, urlStr, html, expectedBalance, expectedTier, expectedQM) in remainingCases {
            if case .parsed(let snap) = adapter.parseHTMLResponse(html, from: URL(string: urlStr), referenceDate: refDate) {
                #expect(snap.availableBalance == expectedBalance, "Balance mismatch for \(adapter.issuerName)")
                #expect(snap.tierName == expectedTier, "Tier mismatch for \(adapter.issuerName)")
                if let expectedQM {
                    #expect(snap.qualifyingMiles == expectedQM, "Qualifying miles mismatch for \(adapter.issuerName)")
                }
            } else {
                Issue.record("Expected XPath parse to succeed for \(adapter.issuerName)")
            }
        }
    }

    @Test("WalletRepository.recordAirlineRefresh and calibration keep entitlements.valueDisplay synchronized with miles balance")
    func airlineRefreshAndCalibrationSyncValueDisplay() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = WalletRepository(container: db)
        let (_, created) = try repo.createOrUpdateConnectedAirlineAccount(
            entitlementId: "ac-value-display-test",
            issuer: "中国国航",
            programName: "凤凰知音",
            memberNumber: "126521125532",
            eliteTier: "普通卡"
        )
        #expect(created.valueDisplay == "未刷新")

        let refreshed = try repo.recordAirlineRefresh(
            basedOn: created,
            verifiedMetadata: created.airlineMetadata,
            redeemableBatches: [],
            availableMiles: ScaledQuantity(minorUnits: 3_840_400, unit: .miles),
            now: "2026-12-28T13:00:00.000Z"
        )
        #expect(refreshed.valueDisplay == "38404里程")

        let calibrated = try repo.recordBalanceCheckpoint(
            entitlementId: refreshed.id,
            checkpoint: EntitlementLogEntry(
                kind: .calibration,
                deltaMinorUnits: 3_900_000,
                unit: .miles,
                effectiveAt: "2026-12-28T13:01:00.000Z",
                origin: .manualMac,
                createdAt: "2026-12-28T13:01:00.000Z"
            ),
            basedOn: refreshed,
            now: "2026-12-28T13:01:00.000Z"
        )
        #expect(calibrated.valueDisplay == "39000里程")

        let calLog = calibrated.logs.last(where: { $0.kind == .calibration && $0.deletedAt == nil })
        let calLogId = try #require(calLog?.id)
        let undone = try repo.softDeleteEntitlementLog(
            entitlementId: calibrated.id,
            logId: calLogId,
            now: "2026-12-28T13:02:00.000Z"
        )
        #expect(undone.valueDisplay == "38404里程")

        // Verify AirlineMileageRefreshService persists qualifying targets and lifetime platinum miles.
        let svc = AirlineMileageRefreshService(
            walletRepository: repo,
            client: ScriptedAirlineClient { cred in (.failed("unused"), cred) },
            credentialStore: InMemoryAirlineCredentialStore()
        )
        try svc.applySnapshot(
            ParsedMileageSnapshot(
                issuerName: "中国国航",
                programName: "凤凰知音",
                tierName: "普通卡",
                memberNumber: "126521125532",
                availableBalance: 38_404,
                qualifyingSegments: 1.0,
                qualifyingSegmentsTarget: 25.0,
                qualifyingMiles: 1_561,
                qualifyingMilesTarget: 40_000,
                lifetimeQualifyingMiles: 2_165,
                expiryBatchesVerified: true
            ),
            entitlementId: created.id,
            now: Date(timeIntervalSince1970: 1_798_463_000)
        )
        let persisted = try #require(try repo.fetchEntitlement(id: created.id))
        #expect(persisted.airlineMetadata.qualifyingMilesTarget?.minorUnits == 4_000_000)
        #expect(persisted.airlineMetadata.qualifyingSegmentsTarget?.minorUnits == 2_500)
        #expect(persisted.airlineMetadata.lifetimeQualifyingMiles?.minorUnits == 216_500)
        #expect(persisted.airlineMetadata.memberNumber == "126521125532")

        // A later masked snapshot (`1265****5532`) must NEVER overwrite an already-saved full unmasked member number.
        try svc.applySnapshot(
            ParsedMileageSnapshot(
                issuerName: "中国国航",
                memberNumber: "1265****5532",
                availableBalance: 38_404,
                expiryBatchesVerified: true
            ),
            entitlementId: created.id,
            now: Date(timeIntervalSince1970: 1_798_463_100)
        )
        let afterMasked = try #require(try repo.fetchEntitlement(id: created.id))
        #expect(afterMasked.airlineMetadata.memberNumber == "126521125532")
    }

    #if canImport(WebKit)
    @MainActor
    @Test("AirlineWebLoginAutomator drives real DOM login structures for Hainan, Shenzhen, Spring, China Eastern, and China Southern in WKWebView")
    func loginAutomatorHandlesFiveAirlineRealLoginDOMs() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 700))

        func loadAndWait(_ html: String) async {
            webView.loadHTMLString(html, baseURL: URL(string: "https://example.test/"))
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                if !webView.isLoading {
                    let ready = (try? await webView.evaluateJavaScript("document.readyState") as? String) ?? ""
                    if ready == "complete" { break }
                }
            }
        }

        // 1. Hainan Airlines: site search input `#search_pt` ignored, hidden `#login_pwd` revealed via `#login_pwd_p`,
        //    image captcha trigger `#validCode_h` clicked, credentials pre-filled, returns `.captchaRequired`.
        await loadAndWait("""
        <html><body>
          <input name="search_pt" id="search_pt" type="text" value="请输入关键字" class="input_search" style="width:160px;height:30px;">
          <div id="login_div_st">
            <ul>
              <li><input name="userName" id="userName" type="text" value="卡号/身份证/手机/邮箱" style="width:180px;height:30px;"></li>
              <li>
                <input id="login_pwd_p" type="text" value="密码" style="width:180px;height:30px;"
                       onfocus="this.style.display='none';document.getElementById('login_pwd').style.display='inline-block';">
                <input name="login_pwd" type="password" id="login_pwd" style="display:none;width:180px;height:30px;">
              </li>
              <li>
                <input name="validCode" id="validCode" type="text" value="验证码" style="width:90px;height:30px;">
                <a id="validCode_h" href="javascript:void(0)" style="display:inline-block;width:80px;height:24px;"
                   onclick="window.__codeTriggered=true;document.getElementById('rc').style.display='inline-block';">获取验证码</a>
                <img id="rc" style="display:none;width:80px;height:39px;">
              </li>
            </ul>
            <a id="ctl_signIn" href="javascript:void(0)" style="display:inline-block;width:120px;height:34px;">登录</a>
          </div>
        </body></html>
        """)
        let hnRaw = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "海南航空", username: "8000123456", password: "SecretPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(hnRaw) == .captchaRequired)
        let hnSearch = try await webView.evaluateJavaScript("document.getElementById('search_pt').value") as? String
        let hnUser = try await webView.evaluateJavaScript("document.getElementById('userName').value") as? String
        let hnPass = try await webView.evaluateJavaScript("document.getElementById('login_pwd').value") as? String
        let hnTriggered = try await webView.evaluateJavaScript("!!window.__codeTriggered") as? Bool
        #expect(hnSearch == "请输入关键字")
        #expect(hnUser == "8000123456")
        #expect(hnPass == "SecretPassword1")
        #expect(hnTriggered == true)

        // 2. Shenzhen Airlines: default SMS tab -> switches to `账号密码登录` -> fills `#loginName`/`#pwd` -> clicks `input[type="button"]#loginButton`.
        await loadAndWait("""
        <html><body>
          <span id="tabSms" style="display:inline-block;width:110px;height:30px;">手机验证码登录</span>
          <span id="tabPwd" style="display:inline-block;width:110px;height:30px;"
                onclick="document.getElementById('smsForm').style.display='none';document.getElementById('pwdForm').style.display='block';">账号密码登录</span>
          <form id="smsForm">
            <input id="loginMobile" type="text" placeholder="手机号" style="width:180px;height:30px;">
            <input type="button" id="loginMcodeButton" value="登 录" style="width:100px;height:30px;" onclick="window.__clicked='sms'">
          </form>
          <form id="pwdForm" style="display:none;">
            <input id="loginName" type="text" placeholder="手机号/凤凰知音卡号/身份证号" style="width:180px;height:30px;">
            <input id="pwd" type="password" placeholder="请输入账户密码" style="width:180px;height:30px;">
            <label><input type="checkbox" id="remember"> 记住账号</label>
            <input type="button" id="loginButton" value="登 录" style="width:100px;height:30px;" onclick="window.__clicked='pwd'">
          </form>
        </body></html>
        """)
        let szStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "深圳航空", username: "13900139000", password: "SzPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(szStep1) == .switchedToPasswordTab)
        let szStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "深圳航空", username: "13900139000", password: "SzPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(szStep2) == .waitingForForm)
        let szStep3 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "深圳航空", username: "13900139000", password: "SzPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(szStep3) == .submitted)
        let szClicked = try await webView.evaluateJavaScript("window.__clicked") as? String
        #expect(szClicked == "pwd")

        // 3. Spring Airlines: `<label id="J_AccPwdLogin">账号密码登录</label>` switches form, ticks `#isAgreeSpringUserRule`, clicks `#account-submit`.
        await loadAndWait("""
        <html><body>
          <div id="J_SMSValidCodeLogin">
            <input name="phoneNumberInput" type="text" style="width:180px;height:30px;">
            <label id="J_AccPwdLogin" style="display:inline-block;width:120px;height:28px;"
                   onclick="document.getElementById('J_SMSValidCodeLogin').style.display='none';document.getElementById('pwdBox').style.display='block';">账号密码登录</label>
          </div>
          <div id="pwdBox" data-target-name="account-login" style="display:none;">
            <input name="UserNameInput" type="text" style="width:180px;height:30px;">
            <input name="PasswordInput" type="password" style="width:180px;height:30px;">
            <label><input type="checkbox" id="isAgreeSpringUserRule"> 我已阅读并同意春秋航空的用户服务协议</label>
            <div class="row new-login-btn" style="width:120px;height:34px;" onclick="window.__springWrapperClicked=true;">
              <a id="account-submit" class="btn" href="javascript:void(0)" style="display:inline-block;width:100px;height:30px;"
                 onclick="event.stopPropagation();window.__springSubmitted=document.getElementById('isAgreeSpringUserRule').checked;">登录</a>
            </div>
          </div>
        </body></html>
        """)
        let spStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "春秋航空", username: "13800138000", password: "SpringPass1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(spStep1) == .switchedToPasswordTab)
        let spStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "春秋航空", username: "13800138000", password: "SpringPass1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(spStep2) == .waitingForForm)
        let spStep3 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "春秋航空", username: "13800138000", password: "SpringPass1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(spStep3) == .submitted)
        let spAgreed = try await webView.evaluateJavaScript("!!window.__springSubmitted && !window.__springWrapperClicked") as? Bool
        #expect(spAgreed == true)

        // 4. China Eastern: portal homepage top-bar `<label id="loginBtn">登录</label>` click returns `.openedLoginEntry`,
        //    real SSO `.privay-check` custom checkbox + `<div class="global-login-btn">立即登录</div>` submit, and AliyunCaptcha popup returns `.captcha`.
        await loadAndWait("""
        <html><body>
          <header><label id="loginBtn" style="display:inline-block;width:80px;height:28px;"
                     onclick="window.__ceLoginClicked=true;">登录</label></header>
          <div id="aliyunCaptcha-window-popup" style="display:none;width:300px;height:220px;">滑动验证</div>
        </body></html>
        """)
        let ceEntry = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国东方航空", username: "6000123456", password: "CePassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(ceEntry) == .openedLoginEntry)
        let ceClicked = try await webView.evaluateJavaScript("!!window.__ceLoginClicked") as? Bool
        #expect(ceClicked == true)
        _ = try await webView.evaluateJavaScript("document.getElementById('aliyunCaptcha-window-popup').style.display='block';")
        let ceState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(ceState) == .captcha)

        await loadAndWait("""
        <html><body>
          <div class="global-form-item-box">
            <input type="text" placeholder="手机号/证件号/邮箱/12位会员卡号" style="width:240px;height:34px;">
            <input type="password" placeholder="请输入8-15位长度密码" style="width:240px;height:34px;">
            <div class="privay-box">
              <span class="privay-check" style="display:inline-block;width:16px;height:16px;"
                    onclick="window.__cePrivClicked=true;this.classList.add('checked');"></span>
              <p>已同意 <span>隐私政策</span></p>
            </div>
            <div class="global-form-item-box">
              <div class="global-login-btn" style="width:240px;height:40px;"
                   onclick="window.__ceSubmitted=!!window.__cePrivClicked;">立即登录</div>
            </div>
          </div>
        </body></html>
        """)
        let ceSSO1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国东方航空", username: "6000123456", password: "CePassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(ceSSO1) == .waitingForForm)
        let ceSSO2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国东方航空", username: "6000123456", password: "CePassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(ceSSO2) == .submitted)
        let ceSSOSubmitted = try await webView.evaluateJavaScript("!!window.__ceSubmitted") as? Bool
        #expect(ceSSOSubmitted == true)

        // 5. China Southern: same-origin `<iframe id="login-home-iframe" class="ifream">` defaults to `#tab-dynamic` ("动态密码登录")
        //    -> switches to `#tab-member` ("会员登录", ignoring "动态密码登录") -> fills credentials + ticks Element Plus `el-checkbox`
        //    -> waits while `is-disabled` clears asynchronously -> submits on next tick!
        await loadAndWait("""
        <html><body>
          <iframe class="ifream" id="login-home-iframe" style="width:600px;height:460px;"
            srcdoc="<html><body>
              <div id='tab-dynamic' class='el-tabs__item is-top is-active' style='display:inline-block;width:120px;height:32px;' onclick='window.parent.__csWrongTab=true'>动态密码登录</div>
              <div id='tab-member' class='el-tabs__item is-top' style='display:inline-block;width:120px;height:32px;' onclick='this.classList.add(&quot;is-active&quot;);document.getElementById(&quot;tab-dynamic&quot;).classList.remove(&quot;is-active&quot;);document.getElementById(&quot;dynBox&quot;).style.display=&quot;none&quot;;document.getElementById(&quot;memBox&quot;).style.display=&quot;block&quot;;'>会员登录</div>
              <div id='dynBox'><input type='text' placeholder='请输入手机号码' style='width:180px;height:30px;'><input type='text' placeholder='请输入动态密码' style='width:180px;height:30px;'></div>
              <form id='memBox' style='display:none;'>
                <input id='u' type='text' placeholder='国内手机号/邮箱/会员号/证件号' style='width:180px;height:30px;'>
                <input id='p' type='password' placeholder='密码' style='width:180px;height:30px;'>
                <label class='el-checkbox' style='display:inline-block;width:220px;height:24px;' onclick='const cb=document.getElementById(&quot;cb&quot;);cb.checked=true;setTimeout(()=>{const b=document.getElementById(&quot;csBtn&quot;);b.disabled=false;b.classList.remove(&quot;is-disabled&quot;);},20);'>
                  <input id='cb' type='checkbox' style='opacity:0;'><span>已阅读并同意 《隐私通知》</span>
                </label>
                <button id='csBtn' type='button' disabled class='el-button is-disabled login-form__login-btn' style='width:120px;height:34px;' onclick='window.parent.__csSubmitted=document.getElementById(&quot;u&quot;).value'>登录</button>
              </form>
            </body></html>">
          </iframe>
        </body></html>
        """)
        try? await Task.sleep(for: .milliseconds(150))
        let csStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国南方航空", username: "123456789012", password: "CsPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(csStep1) == .switchedToPasswordTab)
        let csWrongTab = try await webView.evaluateJavaScript("!!window.__csWrongTab") as? Bool
        #expect(csWrongTab == false)

        let csStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国南方航空", username: "123456789012", password: "CsPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(csStep2) == .waitingForForm)

        try? await Task.sleep(for: .milliseconds(80))
        let csStep3 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国南方航空", username: "123456789012", password: "CsPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(csStep3) == .submitted)
        let csUser = try await webView.evaluateJavaScript("window.__csSubmitted") as? String
        #expect(csUser == "123456789012")

        // 6. Juneyao Air (`passport.juneyaoair.com`): ignores header `.h-logo a` ("会员登录") and clicks `<button id="accountLoginBtn" class="submitBtn">登录</button>`.
        await loadAndWait("""
        <html><body>
          <div class="header"><div class="h-logo"><a href="/" style="display:inline-block;width:120px;height:36px;" onclick="window.__jyClicked='logo'"><span>会员登录</span></a></div></div>
          <div class="m-body">
            <input id="accountName" type="text" placeholder="国内手机号/邮箱地址/会员卡号" style="width:220px;height:34px;">
            <input id="pwd" type="password" placeholder="6-16位账号密码" style="width:220px;height:34px;">
            <button id="accountLoginBtn" class="submitBtn" type="button" style="width:220px;height:38px;" onclick="window.__jyClicked='submitBtn'">登录</button>
          </div>
        </body></html>
        """)
        let jyStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "吉祥航空", username: "13800138000", password: "JyPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(jyStep1) == .waitingForForm)
        let jyStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "吉祥航空", username: "13800138000", password: "JyPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(jyStep2) == .submitted)
        let jyClicked = try await webView.evaluateJavaScript("window.__jyClicked") as? String
        #expect(jyClicked == "submitBtn")

        // 7. China Southern post-submit modals inside same-origin iframe: `.double-verify` -> `.smsCode`,
        //    `.risk-question-pop` -> `.captcha`, and Element Plus `.el-message__content` -> `.error`.
        await loadAndWait("""
        <html><body>
          <iframe class="ifream" id="csModalFrame" style="width:600px;height:420px;"
            srcdoc="<html><body><div class='double-verify' style='width:320px;height:200px;'><div class='double-verify__title'>安全验证</div></div></body></html>">
          </iframe>
        </body></html>
        """)
        try? await Task.sleep(for: .milliseconds(120))
        let csDoubleVerify = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(csDoubleVerify) == .smsCode)

        await loadAndWait("""
        <html><body>
          <iframe class="ifream" id="csErrFrame" style="width:600px;height:420px;"
            srcdoc="<html><body><div class='el-alert el-alert--error login-form--error' style='width:300px;height:36px;'>抱歉，您输入的用户名或者密码有误!</div></body></html>">
          </iframe>
        </body></html>
        """)
        try? await Task.sleep(for: .milliseconds(120))
        let csErrState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(csErrState) == .error("抱歉，您输入的用户名或者密码有误!"))

        await loadAndWait("""
        <html><body>
          <iframe class="ifream" id="csVcodeFrame" style="width:600px;height:420px;"
            srcdoc="<html><body><div class='login-form__refresh-icon' style='width:24px;height:24px;'>↻</div></body></html>">
          </iframe>
        </body></html>
        """)
        try? await Task.sleep(for: .milliseconds(120))
        let csVcodeState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(csVcodeState) == .captcha)

        // 8. Air China CSS-module Preact SSO (`login.airchina.com.cn`): commits inputs & hashed-class `保持登录状态`/`我已同意`
        //    asynchronously via microtask (tick 1 -> `.waitingForForm`), then clicks `<div style="cursor:pointer">登录</div>`
        //    on tick 2 (`.submitted`) once Preact state is flushed; also detects hashed-class error leaves & fixed MFA overlays.
        await loadAndWait("""
        <html><body>
          <div>
            <input id="acUser" type="text" placeholder="手机号/身份证/邮箱/凤凰知音卡号" class="NxMPp5k1aOTnATRUIV6o" style="width:260px;height:36px;"
                   oninput="const v=this.value;Promise.resolve().then(()=>{window.__acUser=v;});">
            <input id="acPass" type="password" placeholder="密码" class="NxMPp5k1aOTnATRUIV6o" style="width:260px;height:36px;"
                   oninput="const v=this.value;Promise.resolve().then(()=>{window.__acPass=v;});">
            <div style="display:inline-block;" onclick="const t=this.querySelector('.tick');Promise.resolve().then(()=>{window.__acKeep=true;t.style.display='block';});">
              <div style="display:inline-block;width:14px;height:14px;"><div class="tick" style="display:none;"></div></div>保持登录状态
            </div>
            <div style="display:inline-block;" onclick="const t=this.querySelector('.tick');Promise.resolve().then(()=>{window.__acAgree=true;t.style.display='block';});">
              <div style="display:inline-block;width:14px;height:14px;"><div class="tick" style="display:none;"></div></div>我已同意
            </div>
            <div class="GVMkbk1_1riOMoJ2R7Qg" style="cursor:pointer;width:360px;height:48px;"
                 onclick="window.__acSubmitted=(window.__acUser==='13800138000' && window.__acPass==='AcPassword1' && !!window.__acKeep && !!window.__acAgree);">登录</div>
            <div id="acErr" class="_976gxZqeqKgMs3evdOs" style="display:none;width:280px;height:24px;">密码与登录名不匹配，请重新输入</div>
            <div id="acMfa" class="H9k2xPq" style="display:none;position:fixed;left:40px;top:40px;width:320px;height:200px;">
              <input type="text" placeholder="请输入验证码" style="width:180px;height:32px;">
            </div>
          </div>
        </body></html>
        """)
        let acStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国国航", username: "13800138000", password: "AcPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(acStep1) == .waitingForForm)
        let acPremature = try await webView.evaluateJavaScript("!!window.__acSubmitted") as? Bool
        #expect(acPremature == false)

        try? await Task.sleep(for: .milliseconds(40))
        let acStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "中国国航", username: "13800138000", password: "AcPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(acStep2) == .submitted)
        let acSubmitted = try await webView.evaluateJavaScript("!!window.__acSubmitted") as? Bool
        #expect(acSubmitted == true)

        _ = try await webView.evaluateJavaScript("document.getElementById('acErr').style.display='block';")
        let acErrState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(acErrState) == .error("密码与登录名不匹配，请重新输入"))

        _ = try await webView.evaluateJavaScript("document.getElementById('acErr').style.display='none';document.getElementById('acMfa').style.display='block';")
        let acMfaState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(acMfaState) == .smsCode)

        // 9. XiamenAir `.alert-msg` password-error phrasing (`密码输入错误，剩余3次机会`) and Shumei captcha overlay.
        await loadAndWait("""
        <html><body>
          <div id="xmErr" class="alert-msg" style="width:290px;height:30px;">密码输入错误，剩余3次机会</div>
          <div id="xmSm" class="sm-pop-inner" style="display:none;width:300px;height:200px;">滑动拼图验证</div>
        </body></html>
        """)
        let xmErrState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(xmErrState) == .error("密码输入错误，剩余3次机会"))
        _ = try await webView.evaluateJavaScript("document.getElementById('xmErr').style.display='none';document.getElementById('xmSm').style.display='block';")
        let xmSmState = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(xmSmState) == .captcha)

        // 10. Sichuan Airlines SMS-only `login.do`: hands off with `.manualRequired` without clicking `#SMSCodeLoginBtn`.
        await loadAndWait("""
        <html><body>
          <input id="checkMobileNum" name="checkMobileNum" type="text" placeholder="手机号" style="width:200px;height:34px;">
          <input id="checkcode" name="checkcode" type="text" placeholder="短信验证码" style="width:140px;height:34px;">
          <a id="SMSCodeLoginBtn" class="btn btn-form" style="display:inline-block;width:120px;height:36px;"
             onclick="window.__scSmsClicked=true;">登录</a>
        </body></html>
        """)
        let scStep = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "四川航空", username: "13800138000", password: "ScPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(scStep) == .manualRequired)
        let scSmsClicked = try await webView.evaluateJavaScript("!!window.__scSmsClicked") as? Bool
        #expect(scSmsClicked == false)

        // 11. ANA (`www.ana.co.jp/zh/cn/`): clicks top-bar `.asw-header-login__button` -> ignores `promotionCode` -> fills
        //     `#member_no`/`#member_password` + ticks `#persistent_flag` -> clicks modal `<a id="login">登录</a>`.
        await loadAndWait("""
        <html><body>
          <div class="asw-header-login">
            <a href="javascript:void(0);" class="asw-header-login__button" style="display:inline-block;width:60px;height:28px;"
               onclick="document.getElementById('anaModal').style.display='block';">登录</a>
          </div>
          <input id="be-promo" name="promotionCode" type="text" placeholder="输入促销代码" style="width:200px;height:30px;">
          <div id="anaModal" style="display:none;">
            <form>
              <input id="member_no" name="member_no" type="text" placeholder="例）1234567890" style="width:240px;height:34px;">
              <input id="member_password" name="member_password" type="password" placeholder="例）Abc123456" style="width:240px;height:34px;">
              <label><input id="persistent_flag" name="persistent_flag" type="checkbox"> 保持登录状态</label>
              <a id="login" href="javascript:void(0);" style="display:inline-block;width:120px;height:36px;"
                 onclick="window.__anaSubmitted=(document.getElementById('member_no').value==='1234567890' && document.getElementById('be-promo').value==='');">登录</a>
            </form>
          </div>
        </body></html>
        """)
        let anaStep1 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "全日空", username: "1234567890", password: "AnaPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(anaStep1) == .openedLoginEntry)
        let anaStep2 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "全日空", username: "1234567890", password: "AnaPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(anaStep2) == .waitingForForm)
        let anaStep3 = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "全日空", username: "1234567890", password: "AnaPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(anaStep3) == .submitted)
        let anaSubmitted = try await webView.evaluateJavaScript("!!window.__anaSubmitted") as? Bool
        #expect(anaSubmitted == true)

        // 12. Cathay Pacific identifier-first sign-in page: ignores non-clickable `<div>登录</div>` page heading and
        //     returns `.manualRequired` cleanly instead of looping `.openedLoginEntry`.
        await loadAndWait("""
        <html><body>
          <div class="masterSignIn__title" style="width:120px;height:36px;">登录</div>
          <input id="mobileCountryCode" type="text" placeholder="+86" style="width:80px;height:34px;">
          <input name="mobile" type="tel" style="width:200px;height:34px;">
          <button type="button" style="width:160px;height:36px;">继续</button>
        </body></html>
        """)
        let cxStep = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeAutoFillScript(issuerName: "国泰航空", username: "1234567890", password: "CxPassword1")
        ) as? String
        #expect(AirlineWebLoginAutomator.parseAutoFillStepResult(cxStep) == .manualRequired)
    }
    #endif
}

private struct LiveStubKeepAliveClient: AirlineMileageDirectClient {
    let session: URLSession

    func refresh(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineDirectAPIRefreshOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await AirlineMileageAPIClient.refreshDirectly(credential: credential, session: session, timeoutSeconds: timeoutSeconds)
    }

    func keepAlive(
        credential: AirlineAuthSessionCredential,
        timeoutSeconds: TimeInterval
    ) async -> (outcome: AirlineSessionKeepAliveOutcome, updatedCredential: AirlineAuthSessionCredential) {
        await AirlineMileageAPIClient.pingKeepAlive(credential: credential, session: session, timeoutSeconds: timeoutSeconds)
    }
}
