import AppKit
import Testing
@testable import Gateway

/// Records requests and replies with a canned response, or runs `onRequest`
/// to simulate another tool touching the token file mid-refresh.
final class FakeOIDC: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }

    let status: Int
    let body: [String: Any]
    let error: Error?
    let onRequest: (@Sendable () -> Void)?

    init(status: Int = 200, body: [String: Any] = [:], error: Error? = nil, onRequest: (@Sendable () -> Void)? = nil) {
        self.status = status
        self.body = body
        self.error = error
        self.onRequest = onRequest
    }

    var transport: SSOTokenRefresher.Transport {
        { request in
            self.lock.withLock { self._requests.append(request) }
            self.onRequest?()
            if let error = self.error { throw error }
            let data = try JSONSerialization.data(withJSONObject: self.body)
            let response = HTTPURLResponse(url: request.url!, statusCode: self.status, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }
    }
}

struct SSOTokenRefresherTests {
    let session = "example-session"
    let now = ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z")!
    let dir: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sso-refresher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    @discardableResult
    func writeToken(expiresIn: TimeInterval, registrationExpiresIn: TimeInterval = 86_400 * 30,
                    refreshToken: String = "fake-refresh-1") throws -> URL {
        let token: [String: Any] = [
            "startUrl": "https://example.awsapps.com/start",
            "region": "eu-west-1",
            "accessToken": "fake-access-1",
            "expiresAt": iso(now.addingTimeInterval(expiresIn)),
            "clientId": "fake-client-id",
            "clientSecret": "fake-client-secret",
            "registrationExpiresAt": iso(now.addingTimeInterval(registrationExpiresIn)),
            "refreshToken": refreshToken,
        ]
        let file = SSOTokenRefresher(cacheDirectory: dir).tokenFile(forSession: session)
        try JSONSerialization.data(withJSONObject: token).write(to: file)
        return file
    }

    func readToken(_ file: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    }

    @Test func tokenFileUsesSessionNameHash() {
        let file = SSOTokenRefresher(cacheDirectory: dir).tokenFile(forSession: "my-sso")
        // printf %s my-sso | shasum
        #expect(file.lastPathComponent == "0ad374308c5a4e22f723adf10145eafad7c4031c.json")
    }

    @Test func sessionIsLiveWithUnexpiredTokenAndRefreshToken() throws {
        try writeToken(expiresIn: 30 * 60)
        #expect(SSOTokenRefresher(cacheDirectory: dir).isSessionLive(sessionName: session, now: now))
    }

    @Test func sessionIsNotLiveOnceTokenExpired() throws {
        try writeToken(expiresIn: -60)
        #expect(!SSOTokenRefresher(cacheDirectory: dir).isSessionLive(sessionName: session, now: now))
    }

    @Test func sessionIsNotLiveWithoutRefreshToken() throws {
        try writeToken(expiresIn: 30 * 60, refreshToken: "")
        #expect(!SSOTokenRefresher(cacheDirectory: dir).isSessionLive(sessionName: session, now: now))
    }

    @Test func sessionIsNotLiveWithoutTokenFile() {
        #expect(!SSOTokenRefresher(cacheDirectory: dir).isSessionLive(sessionName: session, now: now))
    }

    @Test func leavesTokenAloneOutsideRefreshWindow() async throws {
        try writeToken(expiresIn: 45 * 60)
        let oidc = FakeOIDC()
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        #expect(outcome == .fresh)
        #expect(oidc.requests.isEmpty)
    }

    @Test func refreshesOutsideTheWindowWhenForced() async throws {
        try writeToken(expiresIn: 45 * 60)
        let oidc = FakeOIDC(body: ["accessToken": "fake-access-2", "expiresIn": 3600])
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now, force: true)
        #expect(outcome == .refreshed(expiresAt: now.addingTimeInterval(3600)))
        #expect(oidc.requests.count == 1)
    }

    @Test func refreshesInsideWindowAndWritesBackInPlace() async throws {
        let file = try writeToken(expiresIn: 10 * 60)
        let oidc = FakeOIDC(body: ["accessToken": "fake-access-2", "expiresIn": 3600,
                                   "refreshToken": "fake-refresh-2", "tokenType": "Bearer"])
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)

        #expect(outcome == .refreshed(expiresAt: now.addingTimeInterval(3600)))

        let request = try #require(oidc.requests.first)
        #expect(request.url?.absoluteString == "https://oidc.eu-west-1.amazonaws.com/token")
        #expect(request.httpMethod == "POST")
        let sent = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: String]
        #expect(sent == ["clientId": "fake-client-id", "clientSecret": "fake-client-secret",
                         "grantType": "refresh_token", "refreshToken": "fake-refresh-1"])

        let token = try readToken(file)
        #expect(token["accessToken"] as? String == "fake-access-2")
        #expect(token["refreshToken"] as? String == "fake-refresh-2")
        #expect(token["expiresAt"] as? String == "2026-01-01T13:00:00Z")
        // Fields the CLI and SDKs need are preserved.
        #expect(token["clientId"] as? String == "fake-client-id")
        #expect(token["startUrl"] as? String == "https://example.awsapps.com/start")
        #expect(token["registrationExpiresAt"] != nil)

        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    @Test func refreshesExpiredToken() async throws {
        try writeToken(expiresIn: -2 * 3600)
        let oidc = FakeOIDC(body: ["accessToken": "fake-access-2", "expiresIn": 3600])
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        #expect(outcome == .refreshed(expiresAt: now.addingTimeInterval(3600)))
    }

    @Test func keepsRefreshTokenWhenServerDoesNotRotateIt() async throws {
        let file = try writeToken(expiresIn: 5 * 60)
        let oidc = FakeOIDC(body: ["accessToken": "fake-access-2", "expiresIn": 3600])
        _ = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        #expect(try readToken(file)["refreshToken"] as? String == "fake-refresh-1")
    }

    @Test func invalidGrantNeedsLogin() async throws {
        let file = try writeToken(expiresIn: 5 * 60)
        let oidc = FakeOIDC(status: 400, body: ["error": "invalid_grant", "error_description": "Invalid refresh token provided"])
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        guard case .needsLogin = outcome else { Issue.record("expected needsLogin, got \(outcome)"); return }
        #expect(try readToken(file)["accessToken"] as? String == "fake-access-1")
    }

    @Test func invalidGrantAfterAnotherToolRotatedTokenIsNotALoginPrompt() async throws {
        let file = try writeToken(expiresIn: 5 * 60)
        let dir = self.dir, session = self.session, now = self.now
        // Simulates the CLI refreshing between our read and our request.
        let oidc = FakeOIDC(status: 400, body: ["error": "invalid_grant"], onRequest: {
            var token = try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            token["refreshToken"] = "fake-refresh-from-cli"
            token["accessToken"] = "fake-access-from-cli"
            token["expiresAt"] = ISO8601DateFormatter().string(from: now.addingTimeInterval(3600))
            try! JSONSerialization.data(withJSONObject: token).write(to: SSOTokenRefresher(cacheDirectory: dir).tokenFile(forSession: session))
        })
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        #expect(outcome == .alreadyRefreshed)
        #expect(try readToken(file)["accessToken"] as? String == "fake-access-from-cli")
    }

    @Test func expiredRegistrationNeedsLoginWithoutCallingOIDC() async throws {
        try writeToken(expiresIn: 5 * 60, registrationExpiresIn: -60)
        let oidc = FakeOIDC()
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        guard case .needsLogin = outcome else { Issue.record("expected needsLogin, got \(outcome)"); return }
        #expect(oidc.requests.isEmpty)
    }

    @Test func missingTokenFileNeedsLogin() async throws {
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: FakeOIDC().transport)
            .refreshIfNeeded(sessionName: session, now: now)
        guard case .needsLogin = outcome else { Issue.record("expected needsLogin, got \(outcome)"); return }
    }

    @Test func networkErrorIsTransientAndLeavesFileUntouched() async throws {
        let file = try writeToken(expiresIn: 5 * 60)
        let before = try Data(contentsOf: file)
        let oidc = FakeOIDC(error: URLError(.notConnectedToInternet))
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        guard case .failed = outcome else { Issue.record("expected failed, got \(outcome)"); return }
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func serverErrorIsTransient() async throws {
        try writeToken(expiresIn: 5 * 60)
        let oidc = FakeOIDC(status: 500, body: ["error": "InternalServerException"])
        let outcome = await SSOTokenRefresher(cacheDirectory: dir, transport: oidc.transport)
            .refreshIfNeeded(sessionName: session, now: now)
        guard case .failed = outcome else { Issue.record("expected failed, got \(outcome)"); return }
    }
}

struct SSOLoginArgumentsTests {
    @Test func signsInThroughTheSSOSessionWhenThereIsOne() {
        #expect(SessionManager.ssoLoginArguments(profileName: "dev-admin", sessionName: "corp")
                == ["sso", "login", "--sso-session", "corp"])
    }

    @Test func fallsBackToTheProfileForLegacyConfig() {
        #expect(SessionManager.ssoLoginArguments(profileName: "dev-admin", sessionName: nil)
                == ["sso", "login", "--profile", "dev-admin"])
    }
}

struct TokenStatusTests {
    let now = Date(timeIntervalSince1970: 1_767_268_800)

    func session(cliExpiresIn: TimeInterval? = 10 * 3600, ssoExpiresIn: TimeInterval?,
                 status: ProfileSessionStatus = .active) -> ProfileSession {
        ProfileSession(profileName: "dev-admin",
                       roleCredExpiryDate: cliExpiresIn.map { now.addingTimeInterval($0) },
                       ssoTokenExpiryDate: ssoExpiresIn.map { now.addingTimeInterval($0) },
                       status: status)
    }

    @Test func showsMinutesLeft() {
        let state = session(ssoExpiresIn: 42 * 60 + 30).ssoState(now: now)
        #expect(state == .valid(minutesLeft: 42))
        #expect(state?.compact == "42m")
        #expect(state?.detail == "Valid, 42m left")
    }

    @Test func showsHoursAndMinutesLeft() {
        let state = session(ssoExpiresIn: 65 * 60).ssoState(now: now)
        #expect(state?.compact == "1h 5m")
        #expect(TokenState.valid(minutesLeft: 600).compact == "10h")
        #expect(state?.detail == "Valid, 1h 5m left")
    }

    @Test func showsUnderAMinute() {
        #expect(session(ssoExpiresIn: 30).ssoState(now: now)?.compact == "<1m")
    }

    @Test func ssoTokenExpiresWhileRoleCredentialsStillRun() {
        let session = session(ssoExpiresIn: -60)
        #expect(session.cliState(now: now) == .valid(minutesLeft: 600))
        #expect(session.ssoState(now: now) == .expired)
        #expect(session.ssoState(now: now)?.compact == "expired")
        #expect(session.ssoState(now: now)?.detail == "Expired")
    }

    @Test func showsSignInWhenRefreshFailed() {
        let state = session(ssoExpiresIn: 30 * 60, status: .reauthRequired).ssoState(now: now)
        #expect(state == .cantRefresh)
        #expect(state?.compact == "sign in")
        #expect(state?.detail == "Can't refresh, sign in again")
    }

    @Test func showsSignInWhenTheSessionIsDead() {
        var session = session(ssoExpiresIn: 30 * 60)
        session.ssoSessionAlive = false
        #expect(session.ssoState(now: now) == .cantRefresh)
    }

    @Test func noSSOStateWithoutAnSSOToken() {
        #expect(session(ssoExpiresIn: nil).ssoState(now: now) == nil)
    }

    @Test func cliCredentialsExpire() {
        #expect(session(cliExpiresIn: -1, ssoExpiresIn: 30 * 60).cliState(now: now) == .expired)
        #expect(session(cliExpiresIn: nil, ssoExpiresIn: 30 * 60, status: .expired).cliState(now: now) == .expired)
    }

    @Test func nothingIsKnownWhileConnecting() {
        let session = session(cliExpiresIn: nil, ssoExpiresIn: nil, status: .connecting)
        #expect(session.cliState(now: now) == nil)
        #expect(session.ssoState(now: now) == nil)
        #expect(session.health(now: now) == .unknown)
    }

    // The status dot is the worse of the two.

    @Test func healthyWhenBothAreValid() {
        #expect(session(ssoExpiresIn: 30 * 60).health(now: now) == .healthy)
    }

    @Test func degradedWhenOnlyTheSSOTokenExpired() {
        #expect(session(ssoExpiresIn: -60).health(now: now) == .degraded)
    }

    @Test func degradedWhenOnlyTheCLICredentialsExpired() {
        #expect(session(cliExpiresIn: -60, ssoExpiresIn: 30 * 60, status: .expired).health(now: now) == .degraded)
    }

    @Test func degradedWhenTheSSOTokenCannotRefresh() {
        #expect(session(ssoExpiresIn: 30 * 60, status: .reauthRequired).health(now: now) == .degraded)
    }

    @Test func downWhenBothExpired() {
        #expect(session(cliExpiresIn: -60, ssoExpiresIn: -60, status: .expired).health(now: now) == .down)
    }

    @Test func downWhenCLIExpiredAndSSOCannotRefresh() {
        #expect(SessionHealth.combine(cli: .expired, sso: .cantRefresh) == .down)
    }

    @Test func withoutAnSSOTokenTheCLICredentialsDecide() {
        #expect(session(ssoExpiresIn: nil).health(now: now) == .healthy)
        #expect(session(cliExpiresIn: -60, ssoExpiresIn: nil, status: .expired).health(now: now) == .down)
    }
}

struct ExpiryWarningTests {
    let now = Date(timeIntervalSince1970: 1_767_268_800)

    @Test func levelsFollowTheThresholds() {
        #expect(ExpiryWarningLevel(remaining: 301) == nil)
        #expect(ExpiryWarningLevel(remaining: 300) == .warning)
        #expect(ExpiryWarningLevel(remaining: 61) == .warning)
        #expect(ExpiryWarningLevel(remaining: 60) == .critical)
        #expect(ExpiryWarningLevel(remaining: 0) == .expired)
        #expect(ExpiryWarningLevel(remaining: -30) == .expired)
    }

    @Test func eachLevelFiresOncePerExpiry() {
        var tracker = ExpiryWarningTracker()
        let expiry = now.addingTimeInterval(240)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now) == .warning)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now.addingTimeInterval(1)) == nil)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now.addingTimeInterval(200)) == .critical)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now.addingTimeInterval(201)) == nil)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now.addingTimeInterval(240)) == .expired)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now.addingTimeInterval(900)) == nil)
    }

    @Test func nothingIsDueOutsideTheWarningWindow() {
        var tracker = ExpiryWarningTracker()
        #expect(tracker.due(key: "cli|dev", expiry: now.addingTimeInterval(3600), now: now) == nil)
    }

    @Test func aRefreshedCredentialWarnsAgainForItsNewExpiry() {
        var tracker = ExpiryWarningTracker()
        #expect(tracker.due(key: "cli|dev", expiry: now.addingTimeInterval(-5), now: now) == .expired)
        let renewed = now.addingTimeInterval(3600)
        #expect(tracker.due(key: "cli|dev", expiry: renewed, now: now) == nil)
        #expect(tracker.due(key: "cli|dev", expiry: renewed, now: renewed.addingTimeInterval(-120)) == .warning)
    }

    @Test func credentialsAreTrackedSeparately() {
        var tracker = ExpiryWarningTracker()
        let expiry = now.addingTimeInterval(120)
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now) == .warning)
        #expect(tracker.due(key: "sso|1", expiry: expiry, now: now) == .warning)
        tracker.forget(key: "cli|dev")
        #expect(tracker.due(key: "cli|dev", expiry: expiry, now: now) == .warning)
        #expect(tracker.due(key: "sso|1", expiry: expiry, now: now) == nil)
    }

    @Test func cliNotificationsNameTheCLICredentials() {
        #expect(ExpiryWarningLevel.warning.message(kind: .cli, profileName: "dev", remaining: 240)
                == "CLI credentials for 'dev' expire in 4 minutes.")
        #expect(ExpiryWarningLevel.critical.message(kind: .cli, profileName: "dev", remaining: 45)
                == "CLI credentials for 'dev' expire in 45 seconds!")
        #expect(ExpiryWarningLevel.expired.message(kind: .cli, profileName: "dev", remaining: 0)
                == "CLI credentials for 'dev' have expired. Refresh to continue.")
    }

    @Test func ssoNotificationsNameTheSSOToken() {
        #expect(ExpiryWarningLevel.warning.message(kind: .sso, profileName: "dev", remaining: 90)
                == "SSO token for 'dev' expires in 1 minute.")
        #expect(ExpiryWarningLevel.critical.message(kind: .sso, profileName: "dev", remaining: 45)
                == "SSO token for 'dev' expires in 45 seconds!")
        #expect(ExpiryWarningLevel.expired.message(kind: .sso, profileName: "dev", remaining: -3)
                == "SSO token for 'dev' has expired. Refresh to continue.")
    }
}

@MainActor
struct StatusIconTests {
    @Test func drawsAtTheAssetsFullSize() throws {
        let icon = try #require(MenuBarManager.statusIcon())
        #expect(icon.size == NSSize(width: 24, height: 24))
        #expect(icon.isTemplate)
    }
}

struct SessionAdoptionTests {
    typealias Candidate = SessionAdoption.Candidate

    @Test func connectsLiveProfilesWithRoleCredentials() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "dev", sessionLive: true, hasRoleCredentials: true)],
            connected: [], limit: 5)
        #expect(plan.connect == ["dev"])
        #expect(plan.signedIn.isEmpty)
    }

    @Test func marksLiveProfilesWithoutRoleCredentialsSignedIn() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "prod", sessionLive: true, hasRoleCredentials: false)],
            connected: [], limit: 5)
        #expect(plan.connect.isEmpty)
        #expect(plan.signedIn == ["prod"])
    }

    @Test func ignoresProfilesWithoutALiveSession() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "old", sessionLive: false, hasRoleCredentials: true)],
            connected: [], limit: 5)
        #expect(plan == SessionAdoption.Plan())
    }

    @Test func leavesConnectedProfilesAloneAndCountsThemAgainstTheLimit() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "a", sessionLive: true, hasRoleCredentials: true),
             Candidate(name: "b", sessionLive: true, hasRoleCredentials: true),
             Candidate(name: "c", sessionLive: true, hasRoleCredentials: true)],
            connected: ["a"], limit: 2)
        #expect(plan.connect == ["b"])
        #expect(plan.signedIn == ["c"])
    }

    @Test func overflowPastTheLimitIsSignedIn() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "a", sessionLive: true, hasRoleCredentials: true),
             Candidate(name: "b", sessionLive: true, hasRoleCredentials: true)],
            connected: [], limit: 1)
        #expect(plan.connect == ["a"])
        #expect(plan.signedIn == ["b"])
    }

    @Test func dismissedProfilesAreSignedInNotConnected() {
        let plan = SessionAdoption.plan(
            [Candidate(name: "dev", sessionLive: true, hasRoleCredentials: true, dismissed: true)],
            connected: [], limit: 5)
        #expect(plan.connect.isEmpty)
        #expect(plan.signedIn == ["dev"])
    }
}

struct ProfileHistoryTests {
    typealias ProfileInfo = ProfileHistoryManager.ProfileInfo

    @Test func decodesHistoryWrittenBeforeDismissal() throws {
        let json = #"[{"originalName":"dev","id":"1","profileType":"sso","isConnected":true}]"#
        let profiles = try JSONDecoder().decode([ProfileInfo].self, from: Data(json.utf8))
        #expect(profiles.first?.isConnected == true)
        #expect(profiles.first?.isDismissed == false)
    }

    @Test func dismissalSurvivesSaveAndLoad() throws {
        var info = ProfileInfo(originalName: "dev")
        info.isDismissed = true
        let data = try JSONEncoder().encode([info])
        let profiles = try JSONDecoder().decode([ProfileInfo].self, from: data)
        #expect(profiles.first?.isDismissed == true)
    }
}

struct AppVersionTests {
    let info: [String: Any] = ["CFBundleShortVersionString": "1.0.6", "CFBundleVersion": "6"]

    @Test func showsVersionAndBuild() {
        #expect(AppVersion.label(info: info, isDebug: false) == "Gateway 1.0.6 (6)")
    }

    @Test func marksDebugBuilds() {
        #expect(AppVersion.label(info: info, isDebug: true) == "Gateway 1.0.6 (6) Debug")
    }

    @Test func fallsBackWhenTheBundleHasNoVersion() {
        #expect(AppVersion.label(info: nil, isDebug: false) == "Gateway (unknown version)")
    }
}
