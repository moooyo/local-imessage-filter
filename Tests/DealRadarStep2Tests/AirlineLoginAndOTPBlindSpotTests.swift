import DealRadarCore
import DealRadarMacEngine
import Foundation
import os
import SQLite3
import Testing
#if canImport(WebKit)
import WebKit
#endif

private final class BlindSpotCredentialStore: AirlineCredentialStore, @unchecked Sendable {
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

private struct BlindSpotScriptedClient: AirlineMileageDirectClient {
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

@Suite("Airline Login, Session & OTP Blind Spot Regressions", .serialized)
struct AirlineLoginAndOTPBlindSpotTests {
    private let refDate = CivilDate(year: 2026, month: 12, day: 30).date(in: "Asia/Shanghai", hour: 10, minute: 0)!

    // MARK: - 1. Credential Resurrection Guard (Explicit Credential Loaded From Store)

    @Test("refreshAccount and keepAliveAccount with explicitCredential never resurrect deleted Keychain credentials or mutate DB")
    func explicitCredentialDoesNotResurrectAfterInFlightDeletion() async throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let credStore = BlindSpotCredentialStore()
        let entId = "ca-delete-race"

        _ = try wallet.createOrUpdateConnectedAirlineAccount(
            entitlementId: entId,
            issuer: "中国国航",
            programName: "凤凰知音"
        )

        let storedCred = AirlineAuthSessionCredential(
            issuerName: "中国国航",
            cookies: [StoredHTTPCookie(name: "ffp_id_v1", value: "session-1", domain: "ffp.airchina.com.cn")],
            capturedAt: refDate
        )
        try credStore.save(storedCred, entitlementId: entId)

        // 1A. Production MacEngineRuntime path: caller loads `explicitCredential` from store, then user clears session mid-request.
        let refreshSuccessRaceClient = BlindSpotScriptedClient(
            onRefresh: { cred in
                credStore.delete(entitlementId: entId)
                var rolled = cred
                rolled.cookies = [StoredHTTPCookie(name: "ffp_id_v1", value: "resurrected-cookie", domain: "ffp.airchina.com.cn")]
                let snap = ParsedMileageSnapshot(
                    issuerName: "中国国航",
                    availableBalance: 99_999,
                    expiryBatchesVerified: true
                )
                return (.success(snapshot: snap, endpointCount: 1, elapsedMs: 50), rolled)
            }
        )
        let refreshSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: refreshSuccessRaceClient,
            credentialStore: credStore
        )
        let (_, returnedCred) = try await refreshSvc.refreshAccount(
            entitlementId: entId,
            credential: storedCred,
            persistCredential: true,
            now: refDate.addingTimeInterval(5)
        )
        #expect(credStore.load(entitlementId: entId) == nil)
        #expect(returnedCred == nil)
        let afterSuccessRace = try #require(try wallet.fetchEntitlement(id: entId))
        #expect(afterSuccessRace.airlineMetadata.lastRefreshedAt == nil)
        #expect(BalanceCalculator.remainingBalance(from: afterSuccessRace.logs) == nil)

        // 1B. Same race on `.tokenExpired` must NOT flip `sessionNeedsReauth`.
        try credStore.save(storedCred, entitlementId: entId)
        let refreshExpiredRaceClient = BlindSpotScriptedClient(
            onRefresh: { cred in
                credStore.delete(entitlementId: entId)
                return (.tokenExpired(reason: "401"), cred)
            }
        )
        let refreshExpSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: refreshExpiredRaceClient,
            credentialStore: credStore
        )
        _ = try await refreshExpSvc.refreshAccount(
            entitlementId: entId,
            credential: storedCred,
            persistCredential: true,
            now: refDate.addingTimeInterval(10)
        )
        #expect(credStore.load(entitlementId: entId) == nil)
        #expect(try wallet.fetchEntitlement(id: entId)?.airlineMetadata.sessionNeedsReauth == false)

        // 1C. `keepAliveAccount` with `explicitCredential` deleted mid-flight must return `.skipped` and neither resurrect cookies nor mark reauth.
        try credStore.save(storedCred, entitlementId: entId)
        let kaAliveRaceClient = BlindSpotScriptedClient(
            onKeepAlive: { cred in
                credStore.delete(entitlementId: entId)
                var rolled = cred
                rolled.cookies = [StoredHTTPCookie(name: "ffp_id_v1", value: "zombie-keepalive", domain: "ffp.airchina.com.cn")]
                return (.alive, rolled)
            }
        )
        let kaAliveSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: kaAliveRaceClient,
            credentialStore: credStore
        )
        let kaAliveOutcome = try await kaAliveSvc.keepAliveAccount(
            entitlementId: entId,
            credential: storedCred,
            now: refDate.addingTimeInterval(15)
        )
        #expect(kaAliveOutcome == .skipped)
        #expect(credStore.load(entitlementId: entId) == nil)

        try credStore.save(storedCred, entitlementId: entId)
        let kaExpiredRaceClient = BlindSpotScriptedClient(
            onKeepAlive: { cred in
                credStore.delete(entitlementId: entId)
                return (.expired, cred)
            }
        )
        let kaExpSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: kaExpiredRaceClient,
            credentialStore: credStore
        )
        let kaExpOutcome = try await kaExpSvc.keepAliveAccount(
            entitlementId: entId,
            credential: storedCred,
            now: refDate.addingTimeInterval(20)
        )
        #expect(kaExpOutcome == .skipped)
        #expect(try wallet.fetchEntitlement(id: entId)?.airlineMetadata.sessionNeedsReauth == false)

        // 1D. Control case: pure unit test passing `explicitCredential` into an empty store still persists and applies snapshot.
        let emptyStore = BlindSpotCredentialStore()
        let directSuccessClient = BlindSpotScriptedClient(
            onRefresh: { cred in
                let snap = ParsedMileageSnapshot(
                    issuerName: "中国国航",
                    availableBalance: 12_345,
                    expiryBatchesVerified: true
                )
                return (.success(snapshot: snap, endpointCount: 1, elapsedMs: 25), cred)
            }
        )
        let unitSvc = AirlineMileageRefreshService(
            walletRepository: wallet,
            client: directSuccessClient,
            credentialStore: emptyStore
        )
        let (unitOutcome, unitCred) = try await unitSvc.refreshAccount(
            entitlementId: entId,
            credential: storedCred,
            now: refDate.addingTimeInterval(30)
        )
        if case .success = unitOutcome {} else { Issue.record("Expected .success for empty-store explicit credential") }
        #expect(unitCred != nil)
        #expect(emptyStore.load(entitlementId: entId) != nil)
        let updatedEnt = try #require(try wallet.fetchEntitlement(id: entId))
        #expect(BalanceCalculator.remainingBalance(from: updatedEnt.logs)?.minorUnits == 1_234_500)
    }

    // MARK: - 2. WebScraper Auth Header Filtering, Case-Insensitive Dedup & Document Cookie Overwrite

    @Test("assembleCredential ignores headers from auth-expired XHRs, preserves JWT fallback, and deduplicates headers case-insensitively")
    func assembleCredentialFiltersExpiredHeadersAndDeduplicatesCaseInsensitively() {
        let validJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

        // 2A. Expired pre-login XHR must NOT pollute mergedAuthHeaders or block localStorage JWT synthesis.
        let expiredPreLogin = CapturedAirlineWebRequest(
            url: "https://www.cathaypacific.com/mpo/memberProfile",
            method: "GET",
            headers: [
                "Authorization": "Bearer expired-prelogin-token",
                "X-Auth-Token": "stale-x-auth"
            ],
            responseText: #"{"errors":[{"code":"401","message":"Session expired"}]}"#
        )
        let validNoAuthHeader = CapturedAirlineWebRequest(
            url: "https://www.cathaypacific.com/mpo/memberProfile",
            method: "GET",
            headers: ["Content-Type": "application/json"],
            responseText: #"{"data":{"profile":{"asiaMiles":88000,"membershipNumber":"1765432100","tierCode":"GO"}}}"#
        )
        let (credFromJWT, snapFromJWT) = AirlineWebScraper.assembleCredential(
            issuerName: "国泰航空",
            finalURL: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
            storedCookies: [StoredHTTPCookie(name: "cx_sid", value: "live", domain: ".cathaypacific.com")],
            storageTokens: ["access_token": validJWT],
            capturedRequests: [expiredPreLogin, validNoAuthHeader],
            referenceDate: refDate
        )
        #expect(credFromJWT?.authHeaders["Authorization"] == "Bearer \(validJWT)")
        #expect(credFromJWT?.authHeaders["X-Auth-Token"] == nil)
        #expect(snapFromJWT?.availableBalance == 88_000)

        // 2B. Valid requests with mixed-case header names deduplicate case-insensitively keeping the latest value.
        let olderValid = CapturedAirlineWebRequest(
            url: "https://www.cathaypacific.com/mpo/memberProfile",
            method: "GET",
            headers: [
                "Authorization": "Bearer older-valid-token",
                "X-Access-Token": "old-tok"
            ],
            responseText: #"{"data":{"profile":{"asiaMiles":88000}}}"#
        )
        let newerValid = CapturedAirlineWebRequest(
            url: "https://www.cathaypacific.com/mpo/milesDetails",
            method: "GET",
            headers: [
                "authorization": "Bearer latest-valid-token",
                "x-access-token": "latest-tok"
            ],
            responseText: #"{"data":{"awardMilesExpiryInfo":[],"activityBucketInfo":{"expiryDate":"2028-04-30"}}}"#
        )
        let (dedupedCred, _) = AirlineWebScraper.assembleCredential(
            issuerName: "国泰航空",
            finalURL: "https://www.cathaypacific.com/cx/sc_CN/membership/my-account/account-overview.html",
            storedCookies: [StoredHTTPCookie(name: "cx_sid", value: "live", domain: ".cathaypacific.com")],
            capturedRequests: [olderValid, newerValid],
            referenceDate: refDate
        )
        let authEntries = (dedupedCred?.authHeaders ?? [:]).filter { $0.key.lowercased() == "authorization" }
        #expect(authEntries.count == 1)
        #expect(authEntries.values.first == "Bearer latest-valid-token")
        let tokenEntries = (dedupedCred?.authHeaders ?? [:]).filter { $0.key.lowercased() == "x-access-token" }
        #expect(tokenEntries.count == 1)
        #expect(tokenEntries.values.first == "latest-tok")
    }

    @Test("mergeDocumentCookies overwrites stale non-HttpOnly cookies on matching domains while preserving HttpOnly and unrelated hosts")
    func mergeDocumentCookiesOverwritesStaleNonHTTPOnlyValues() {
        let existing: [StoredHTTPCookie] = [
            StoredHTTPCookie(
                name: "ceair.login.token",
                value: "stale-old-token",
                domain: "www.ceair.com",
                path: "/",
                expiresDate: refDate.addingTimeInterval(-60),
                isSecure: true,
                isHTTPOnly: false
            ),
            StoredHTTPCookie(
                name: "SKYPEARL-CSRF",
                value: "stale-root-csrf",
                domain: ".ceair.com",
                isHTTPOnly: false
            ),
            StoredHTTPCookie(
                name: "session_http_only",
                value: "keep-httponly",
                domain: "www.ceair.com",
                isHTTPOnly: true
            ),
            StoredHTTPCookie(
                name: "ceair.login.token",
                value: "sso-subdomain-token",
                domain: "login.ceair.com",
                isHTTPOnly: false
            ),
        ]

        let merged = AirlineWebScraper.mergeDocumentCookies(
            "ceair.login.token=fresh-login-token; SKYPEARL-CSRF=fresh-csrf; session_http_only=js-shadow; brand_new=val1",
            defaultDomain: ".ceair.com",
            pageHost: "www.ceair.com",
            into: existing,
            now: refDate
        )

        let wwwToken = merged.first { $0.name == "ceair.login.token" && $0.domain == "www.ceair.com" }
        #expect(wwwToken?.value == "fresh-login-token")
        #expect(wwwToken?.expiresDate == nil)

        let csrf = merged.first { $0.name == "SKYPEARL-CSRF" && $0.domain == ".ceair.com" }
        #expect(csrf?.value == "fresh-csrf")

        let httpOnly = merged.first { $0.name == "session_http_only" && $0.domain == "www.ceair.com" }
        #expect(httpOnly?.value == "keep-httponly")

        let loginSubdomainToken = merged.first { $0.name == "ceair.login.token" && $0.domain == "login.ceair.com" }
        #expect(loginSubdomainToken?.value == "sso-subdomain-token")

        let brandNew = merged.first { $0.name == "brand_new" }
        #expect(brandNew?.value == "val1")
        #expect(brandNew?.domain == ".ceair.com")
    }

    // MARK: - 3. SMS OTP Extraction Regressions (ANA Word Boundary, 动态密码, English Templates, Hotline Exclusion)

    @Test("extractVerificationCode isolates ANA keyword, supports 动态密码 and English templates, and excludes hotlines")
    func smsOTPExtractionHandlesBlindSpots() {
        // 3A. ANA isolated-word matching: reject substring false positives (`management`, `Canada`, `Hana`, `Analytics`).
        let anaFalsePositives = [
            ("Asset Management", "Your verification code is 748291. Valid for 10 minutes."),
            ("Bank of Canada", "Your OTP: 748291 for online banking."),
            ("Hana Bank", "Hana Bank security code is 748291."),
            ("Google Analytics", "Your Google Analytics verification code is 748291."),
            ("BananaPay", "BananaPay OTP: 748291"),
        ]
        for (sender, body) in anaFalsePositives {
            #expect(
                AirlineWebLoginAutomator.extractVerificationCode(
                    fromSMS: body,
                    sender: sender,
                    issuerName: "全日空"
                ) == nil,
                "Unexpected ANA match for sender=\(sender)"
            )
        }

        // 3B. ANA genuine matches + English templates (`Your verification code is ...`, `code is ...`, `OTP: ...`).
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "Your verification code is 748291. Valid for 10 minutes.",
                sender: "ANA",
                issuerName: "全日空"
            ) == "748291"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "[All Nippon Airways] Your login code is 748291.",
                sender: "AllNippon",
                issuerName: "全日空"
            ) == "748291"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "ANA Mileage Club OTP: 748291",
                sender: "10690000",
                issuerName: "全日空"
            ) == "748291"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "AMC verification code is 650128.",
                sender: "AMC",
                issuerName: "全日空"
            ) == "650128"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【全日空】您的验证码为 839201，10分钟内有效。",
                sender: "10690000",
                issuerName: "全日空"
            ) == "839201"
        )
        // Non-OTP promo code must remain nil.
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "ANA Promo: Your promo code is 202600 for 10% off.",
                sender: "ANA",
                issuerName: "全日空"
            ) == nil
        )

        // 3C. `动态密码` support (e.g. China Southern).
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国南方航空】您的动态密码为384920，5分钟内有效，请勿泄露。客服95539。",
                sender: "95539",
                issuerName: "中国南方航空"
            ) == "384920"
        )

        // 3D. Customer-service hotline exclusion & keyword proximity prioritization.
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国国航】客服95583：您的本次验证码（5分钟内有效）：618294",
                sender: "95583",
                issuerName: "中国国航"
            ) == "618294"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【海南航空】客服热线95339，致电400123或800999，本次验证码：772018",
                sender: "95339",
                issuerName: "海南航空"
            ) == "772018"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国国航】电话12345转人工，您的本次登录验证码（3分钟有效）：583920",
                sender: "95583",
                issuerName: "中国国航"
            ) == "583920"
        )
        #expect(
            AirlineWebLoginAutomator.extractVerificationCode(
                fromSMS: "【中国国航】您的验证码已失效，如有疑问请致电客服95583。",
                sender: "95583",
                issuerName: "中国国航"
            ) == nil
        )
    }

    // MARK: - 4. WKWebView DOM Tests (inspectPageStateScript Static Labels & makeFillSMSCodeScript Exclusions)

    #if canImport(WebKit)
    @MainActor
    @Test("inspectPageStateScript ignores static agreement/helper leaf labels while matching real semantic error/toast/alert nodes")
    func inspectPageStateDistinguishesStaticLabelsFromRealErrors() async throws {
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

        // Static agreement checkbox labels and input helper copy in regular leaf/tip nodes must return `.pending`.
        await loadAndWait("""
        <html><body>
          <form>
            <input type="text" placeholder="手机号" style="width:200px;height:32px;">
            <div class="input-tip" style="width:260px;height:20px;">请输入正确的11位手机号或会员卡号</div>
            <input type="password" placeholder="密码" style="width:200px;height:32px;">
            <div class="agreement-row" style="width:300px;height:24px;">
              <input type="checkbox">
              <span style="display:inline-block;width:240px;height:20px;">请阅读并同意《用户协议与隐私条款》</span>
            </div>
            <p style="width:260px;height:20px;">请先阅读并勾选相关协议后再登录</p>
          </form>
        </body></html>
        """)
        let staticRaw = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(staticRaw) == .pending)

        // Same agreement/input validation text inside a real semantic alert/toast/error element DOES return `.error`.
        await loadAndWait("""
        <html><body>
          <div role="alert" style="width:280px;height:32px;">请阅读并同意用户服务协议</div>
        </body></html>
        """)
        let roleAlertRaw = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(roleAlertRaw) == .error("请阅读并同意用户服务协议"))

        await loadAndWait("""
        <html><body>
          <div class="el-message" style="width:280px;height:36px;">
            <p class="el-message__content" style="width:240px;height:24px;">请输入正确的手机号码</p>
          </div>
        </body></html>
        """)
        let elMsgRaw = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(elMsgRaw) == .error("请输入正确的手机号码"))

        await loadAndWait("""
        <html><body>
          <div class="toast-warning" style="width:260px;height:32px;">请勾选隐私保护协议</div>
        </body></html>
        """)
        let toastRaw = try await webView.evaluateJavaScript(AirlineWebLoginAutomator.inspectPageStateScript) as? String
        #expect(AirlineWebLoginAutomator.parsePageState(toastRaw) == .error("请勾选隐私保护协议"))
    }

    @MainActor
    @Test("makeFillSMSCodeScript excludes disabled/readOnly, country/dial codes (+86), and graphical CAPTCHA inputs")
    func makeFillSMSCodeScriptNeverOverwritesCountryCodeOrCaptcha() async throws {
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

        // Case A: Page has country/dial/area/nation/intl codes, `+852` input, graphical CAPTCHA boxes, disabled & readOnly OTP boxes, PLUS a real SMS input.
        await loadAndWait("""
        <html><body>
          <input id="countryCode" name="countryCode" type="text" value="+86" style="width:70px;height:30px;">
          <input id="areaCode" name="areaCode" type="text" value="86" style="width:70px;height:30px;">
          <input id="dialCode" name="dialCode" type="text" placeholder="+86" style="width:70px;height:30px;">
          <input id="nationCode" name="nationCode" type="text" value="CN" style="width:70px;height:30px;">
          <input id="intlCode" name="intlCode" type="text" value="0086" style="width:70px;height:30px;">
          <input id="plusGeneric" name="code" type="text" value="+852" style="width:70px;height:30px;">
          <input id="captcha" name="captcha" type="text" placeholder="请输入验证码" style="width:120px;height:30px;">
          <input id="picCode" name="picCode" type="text" placeholder="验证码" style="width:120px;height:30px;">
          <input id="imgCode" name="imgCode" type="text" placeholder="请输入验证码" style="width:120px;height:30px;">
          <input id="verifyImg" name="verifyImg" type="text" placeholder="验证码" style="width:120px;height:30px;">
          <input id="disabledSms" name="smsCode" type="text" placeholder="短信验证码" disabled style="width:120px;height:30px;">
          <input id="readonlySms" name="smsCode" type="text" placeholder="短信验证码" readonly style="width:120px;height:30px;">
          <input id="realSms" name="smsCode" type="text" placeholder="请输入短信验证码" style="width:140px;height:30px;">
        </body></html>
        """)

        let ok = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeFillSMSCodeScript(code: "618294")
        ) as? Bool
        #expect(ok == true)
        #expect((try await webView.evaluateJavaScript("document.getElementById('realSms').value") as? String) == "618294")
        #expect((try await webView.evaluateJavaScript("document.getElementById('countryCode').value") as? String) == "+86")
        #expect((try await webView.evaluateJavaScript("document.getElementById('areaCode').value") as? String) == "86")
        #expect((try await webView.evaluateJavaScript("document.getElementById('dialCode').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('nationCode').value") as? String) == "CN")
        #expect((try await webView.evaluateJavaScript("document.getElementById('intlCode').value") as? String) == "0086")
        #expect((try await webView.evaluateJavaScript("document.getElementById('plusGeneric').value") as? String) == "+852")
        #expect((try await webView.evaluateJavaScript("document.getElementById('captcha').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('picCode').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('imgCode').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('verifyImg').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('disabledSms').value") as? String) == "")
        #expect((try await webView.evaluateJavaScript("document.getElementById('readonlySms').value") as? String) == "")

        // Case B: When NO eligible SMS input exists, returns false and never mutates country code or CAPTCHA box.
        await loadAndWait("""
        <html><body>
          <input id="countryCode" name="countryCode" type="text" value="+86" style="width:70px;height:30px;">
          <input id="captcha" name="captcha" type="text" placeholder="验证码" style="width:120px;height:30px;">
          <input id="disabledSms" name="smsCode" type="text" placeholder="短信验证码" disabled style="width:120px;height:30px;">
        </body></html>
        """)
        let noTarget = try await webView.evaluateJavaScript(
            AirlineWebLoginAutomator.makeFillSMSCodeScript(code: "618294")
        ) as? Bool
        #expect(noTarget == false)
        #expect((try await webView.evaluateJavaScript("document.getElementById('countryCode').value") as? String) == "+86")
        #expect((try await webView.evaluateJavaScript("document.getElementById('captcha').value") as? String) == "")
    }
    #endif

    // MARK: - 5. MessagesAdapter.latestAirlineVerificationCode (`since`, Tapbacks, LIMIT 80)

    @Test("MessagesAdapter.latestAirlineVerificationCode respects since cutoff, skips tapbacks, and scans past 12 rows")
    func messagesAdapterOTPQueryRespectsSinceTapbacksAndLimit() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("airline-otp-chatdb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let chatDBURL = tmpDir.appendingPathComponent("chat.db")
        let libDB = try DatabaseContainer(inMemory: true)
        let sourceRepo = SourceRepository(container: libDB)
        let attachmentStore = try AttachmentStore(libraryRoot: tmpDir.appendingPathComponent("attachments"))

        var db: OpaquePointer?
        #expect(sqlite3_open(chatDBURL.path, &db) == SQLITE_OK)
        let rawDB = try #require(db)
        defer { sqlite3_close(rawDB) }

        func exec(_ sql: String) {
            var errMsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(rawDB, sql, nil, nil, &errMsg)
            if rc != SQLITE_OK {
                let msg = errMsg.map { String(cString: $0) } ?? "rc=\(rc)"
                sqlite3_free(errMsg)
                Issue.record("SQLite error: \(msg)")
            }
        }

        exec("""
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (
            ROWID INTEGER PRIMARY KEY,
            guid TEXT,
            handle_id INTEGER,
            text TEXT,
            attributedBody BLOB,
            date INTEGER,
            is_from_me INTEGER,
            associated_message_type INTEGER DEFAULT 0
        );
        INSERT INTO handle (ROWID, id) VALUES (1, '95583'), (2, '+8613800138000');
        """)

        let now = refDate
        let challengeStartedAt = now.addingTimeInterval(-30)
        func appleNano(_ date: Date) -> Int64 {
            Int64(date.timeIntervalSinceReferenceDate * 1_000_000_000.0)
        }

        // Row 1: Stale Air China OTP received BEFORE `challengeStartedAt`.
        exec("""
        INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type)
        VALUES (1, 'g-old', 1, '【中国国航】您的本次验证码：111111', \(appleNano(challengeStartedAt.addingTimeInterval(-10))), 0, 0);
        """)

        // Row 2: Fresh Air China OTP received AFTER `challengeStartedAt`.
        exec("""
        INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type)
        VALUES (2, 'g-fresh', 1, '【中国国航】客服95583：您的本次验证码（5分钟内有效）：618294', \(appleNano(challengeStartedAt.addingTimeInterval(5))), 0, 0);
        """)

        // Rows 3..27: 25 inbound tapback rows + 20 unrelated inbound messages (total 45 newer rows — well beyond old LIMIT 12).
        var nextRowID = 3
        for idx in 0..<25 {
            let ts = appleNano(challengeStartedAt.addingTimeInterval(Double(6 + idx)))
            exec("""
            INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type)
            VALUES (\(nextRowID), 'g-tap-\(idx)', 2, 'Liked a message', \(ts), 0, 2000);
            """)
            nextRowID += 1
        }
        for idx in 0..<20 {
            let ts = appleNano(challengeStartedAt.addingTimeInterval(Double(10 + idx)))
            exec("""
            INSERT INTO message (ROWID, guid, handle_id, text, date, is_from_me, associated_message_type)
            VALUES (\(nextRowID), 'g-chat-\(idx)', 2, 'Group chat message \(idx)', \(ts), 0, 0);
            """)
            nextRowID += 1
        }

        let adapter = MessagesAdapter(
            chatDBURL: chatDBURL,
            sourceRepository: sourceRepo,
            attachmentStore: attachmentStore
        )

        // Finds `618294` past 25 tapbacks and 20 newer chat rows when `since == challengeStartedAt`.
        let match = adapter.latestAirlineVerificationCode(
            forIssuer: "中国国航",
            withinSeconds: 180,
            since: challengeStartedAt,
            now: now
        )
        #expect(match?.code == "618294")

        // Rejects `618294` when `since` is later than the fresh SMS timestamp (no stale OTP leak after reset/resubmit).
        let rejected = adapter.latestAirlineVerificationCode(
            forIssuer: "中国国航",
            withinSeconds: 180,
            since: challengeStartedAt.addingTimeInterval(8),
            now: now
        )
        #expect(rejected == nil)

        // Default `since == nil` preserves existing callers and returns the latest matching OTP.
        let defaultSinceMatch = adapter.latestAirlineVerificationCode(
            forIssuer: "中国国航",
            withinSeconds: 180,
            now: now
        )
        #expect(defaultSinceMatch?.code == "618294")
    }

    // MARK: - 6. AirlineWebLoginSheetPolicy (Modal/QR Auto-Save, SMS Freshness Clearing & Extraction Failure Fallback)

    @Test("AirlineWebLoginSheetPolicy supports modal/QR auto-save, clears stale/expired SMS codes, and never silently resets native login")
    func loginSheetPolicyCoversAllBlindSpots() {
        // 6A. Modal/QR re-login on `/home` portal with live captured data auto-saves even when `!sawLoginPage && !userInitiatedSubmission`.
        #expect(
            AirlineWebLoginSheetPolicy.shouldScheduleAutoSave(
                isNativeFormMode: false,
                userInitiatedSubmission: false,
                sawLoginPage: false,
                isOnLoginOrAuthURL: false,
                urlString: "https://www.ana.co.jp/zh/cn/amc/",
                lastAutoSaveAttemptURL: nil,
                fromCapturedData: true
            ) == true
        )
        // Initial unauthenticated `/home` page finish without captured data does NOT auto-save.
        #expect(
            AirlineWebLoginSheetPolicy.shouldScheduleAutoSave(
                isNativeFormMode: false,
                userInitiatedSubmission: false,
                sawLoginPage: false,
                isOnLoginOrAuthURL: false,
                urlString: "https://www.ana.co.jp/zh/cn/amc/",
                lastAutoSaveAttemptURL: nil,
                fromCapturedData: false
            ) == false
        )
        // Pre-warmed WebView behind `.nativeForm` before user clicks submit still does NOT auto-save.
        #expect(
            AirlineWebLoginSheetPolicy.shouldScheduleAutoSave(
                isNativeFormMode: true,
                userInitiatedSubmission: false,
                sawLoginPage: false,
                isOnLoginOrAuthURL: false,
                urlString: "https://www.ana.co.jp/zh/cn/amc/",
                lastAutoSaveAttemptURL: nil,
                fromCapturedData: true
            ) == false
        )
        // Auth/login URLs never trigger auto-save even with captured data.
        #expect(
            AirlineWebLoginSheetPolicy.shouldScheduleAutoSave(
                isNativeFormMode: false,
                userInitiatedSubmission: true,
                sawLoginPage: true,
                isOnLoginOrAuthURL: true,
                urlString: "https://login.airchina.com.cn/zh-CN/",
                lastAutoSaveAttemptURL: nil,
                fromCapturedData: true
            ) == false
        )

        // 6B. SMS OTP freshness filter ignores pre-challenge SMS and clears banner on expiry (`nil`).
        let challengeAt = refDate
        let staleMatch = AirlineSMSVerificationCodeMatch(
            code: "111111",
            sender: "95583",
            receivedAt: challengeAt.addingTimeInterval(-1)
        )
        let freshMatch = AirlineSMSVerificationCodeMatch(
            code: "618294",
            sender: "95583",
            receivedAt: challengeAt.addingTimeInterval(3)
        )
        #expect(
            AirlineWebLoginSheetPolicy.resolveDetectedSMSCode(
                polledMatch: staleMatch,
                challengeStartedAt: challengeAt
            ) == nil
        )
        #expect(
            AirlineWebLoginSheetPolicy.resolveDetectedSMSCode(
                polledMatch: freshMatch,
                challengeStartedAt: challengeAt
            ) == freshMatch
        )
        #expect(
            AirlineWebLoginSheetPolicy.resolveDetectedSMSCode(
                polledMatch: nil,
                challengeStartedAt: challengeAt
            ) == nil
        )

        // 6C. Native login post-redirect extraction failures always produce an interactive fallback plan instead of silent reset.
        #expect(
            AirlineWebLoginSheetPolicy.interactiveFallbackAfterNativeExtractionFailure(
                outcome: .succeeded,
                canonicalIssuer: "中国国航"
            ) == nil
        )
        let failureCases: [AirlineWebLoginSheetPolicy.NativeExtractionOutcome] = [
            .missingCredential,
            .missingEndpoints,
            .authRequired("会话尚未生效"),
            .failed("网络超时"),
            .skipped,
        ]
        for failure in failureCases {
            let plan = AirlineWebLoginSheetPolicy.interactiveFallbackAfterNativeExtractionFailure(
                outcome: failure,
                canonicalIssuer: "中国国航"
            )
            #expect(plan != nil)
            #expect(plan?.hint.isEmpty == false)
            if failure != .missingEndpoints {
                #expect(plan?.isErrorStatus == true)
                #expect(plan?.statusMessage?.isEmpty == false)
            }
        }
    }
}
