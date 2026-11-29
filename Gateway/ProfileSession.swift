import Foundation

struct ProfileSession {
    let profileName: String
    var roleCredExpiryDate: Date?
    var ssoTokenExpiryDate: Date?
    var lastHealthCheck: Date?
    var status: ProfileSessionStatus
    var cacheFileName: String?

    /// Whether the underlying SSO session (refresh token) is still alive.
    /// Set to false when a health check fails with an auth/expiry error so the
    /// UI stops showing a green countdown for a session that can no longer renew.
    var ssoSessionAlive: Bool = true

    /// The roleCredExpiryDate value we last ran a forced-refresh probe against.
    /// Used to ensure the T-60min probe fires only once per credential window
    /// rather than every timer tick during the final hour.
    var probedCredExpiry: Date?

    /// The SSO token is not going to renew by itself: the last refresh failed,
    /// or the token has no refresh token. Expiry warnings for it wait on this,
    /// so a token the app is about to refresh silently doesn't raise one.
    var ssoTokenWontRenew: Bool = false

    /// Role credentials reflect the permission set duration (actual usable session).
    /// The SSO access token (60min) auto-refreshes via refresh token — don't use it
    /// as the countdown. Fall back to SSO token only if role creds aren't available.
    ///
    /// Returns nil once the SSO session is known to be dead (a health check failed
    /// or the token has no refresh token), so the countdown zeroes and the status
    /// goes expired instead of optimistically ticking down a session that can no
    /// longer renew.
    var effectiveExpiry: Date? {
        guard ssoSessionAlive else { return nil }
        if let role = roleCredExpiryDate {
            return role
        }
        return ssoTokenExpiryDate
    }

    /// State of the role credentials the AWS CLI uses. Nil while connecting.
    func cliState(now: Date = Date()) -> TokenState? {
        if status == .connecting { return nil }
        return TokenState(expiry: roleCredExpiryDate, now: now)
    }

    /// State of the SSO access token that SDK tools (Terraform) use, which
    /// can lapse while the role credentials still run. Nil while connecting
    /// and for a profile with no SSO token.
    func ssoState(now: Date = Date()) -> TokenState? {
        if status == .connecting { return nil }
        if status == .reauthRequired || !ssoSessionAlive { return .cantRefresh }
        guard let expiry = ssoTokenExpiryDate else { return nil }
        return TokenState(expiry: expiry, now: now)
    }

    /// The worse of the two credentials, for the status dot.
    func health(now: Date = Date()) -> SessionHealth {
        SessionHealth.combine(cli: cliState(now: now), sso: ssoState(now: now))
    }
}

enum ProfileSessionStatus: Equatable {
    case connecting
    case active
    /// Role credentials are still valid (countdown > 0) but the last forced
    /// refresh failed — the SSO session can no longer auto-renew, so the user
    /// must browser-reauth before the role creds expire. Shown as yellow.
    case reauthRequired
    case expired
    case error(String)

    static func == (lhs: ProfileSessionStatus, rhs: ProfileSessionStatus) -> Bool {
        switch (lhs, rhs) {
        case (.connecting, .connecting), (.active, .active),
             (.reauthRequired, .reauthRequired), (.expired, .expired):
            return true
        case let (.error(a), .error(b)):
            return a == b
        default:
            return false
        }
    }
}

/// The two credentials behind a connected profile, which expire and refresh
/// independently.
enum TokenKind: String, Sendable {
    /// Role credentials in ~/.aws/cli/cache, used by the AWS CLI.
    case cli
    /// SSO access token in ~/.aws/sso/cache, read by Terraform and the SDKs.
    case sso

    var shortLabel: String { self == .cli ? "CLI" : "SSO" }
    var detailLabel: String { self == .cli ? "CLI credentials (aws)" : "SSO token (Terraform, SDKs)" }
}

/// Whole minutes rather than seconds, so a row redraws once a minute.
enum TokenState: Equatable {
    case valid(minutesLeft: Int)
    case expired
    /// The sign-in session can no longer renew it; the person has to sign in.
    case cantRefresh

    init(expiry: Date?, now: Date) {
        guard let expiry, expiry > now else { self = .expired; return }
        self = .valid(minutesLeft: Int(expiry.timeIntervalSince(now)) / 60)
    }

    var isValid: Bool {
        if case .valid = self { return true }
        return false
    }

    /// For the collapsed row: "52m", "1h 5m", "10h", "expired", "sign in".
    var compact: String {
        switch self {
        case .valid(let minutes):
            if minutes < 1 { return "<1m" }
            if minutes < 60 { return "\(minutes)m" }
            return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
        case .expired: return "expired"
        case .cantRefresh: return "sign in"
        }
    }

    /// For the expanded detail.
    var detail: String {
        switch self {
        case .valid(let minutes):
            return minutes >= 60 ? "Valid, \(minutes / 60)h \(minutes % 60)m left" : "Valid, \(minutes)m left"
        case .expired: return "Expired"
        case .cantRefresh: return "Can't refresh, sign in again"
        }
    }
}

enum SessionHealth: Equatable {
    /// Still connecting.
    case unknown
    /// Both credentials valid: green.
    case healthy
    /// One expired or can't refresh: yellow.
    case degraded
    /// Both expired or can't refresh: red.
    case down

    static func combine(cli: TokenState?, sso: TokenState?) -> SessionHealth {
        guard let cli else { return .unknown }
        guard let sso else { return cli.isValid ? .healthy : .down }
        switch (cli.isValid, sso.isValid) {
        case (true, true): return .healthy
        case (false, false): return .down
        default: return .degraded
        }
    }
}

/// How close a credential is to expiring, for notifications.
enum ExpiryWarningLevel: Int, Comparable {
    case warning, critical, expired

    static let warningThreshold: TimeInterval = 5 * 60
    static let criticalThreshold: TimeInterval = 60

    init?(remaining: TimeInterval) {
        if remaining <= 0 {
            self = .expired
        } else if remaining <= Self.criticalThreshold {
            self = .critical
        } else if remaining <= Self.warningThreshold {
            self = .warning
        } else {
            return nil
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Notification text naming the credential that is expiring.
    func message(kind: TokenKind, profileName: String, remaining: TimeInterval) -> String {
        let subject = kind == .cli ? "CLI credentials for '\(profileName)'" : "SSO token for '\(profileName)'"
        let plural = kind == .cli
        switch self {
        case .expired:
            return "\(subject) \(plural ? "have" : "has") expired. Refresh to continue."
        case .critical:
            return "\(subject) \(plural ? "expire" : "expires") in \(max(1, Int(remaining))) seconds!"
        case .warning:
            let minutes = max(1, Int(remaining / 60))
            return "\(subject) \(plural ? "expire" : "expires") in \(minutes) minute\(minutes == 1 ? "" : "s")."
        }
    }
}

/// Lets each warning level fire once per expiry date, so the one-second
/// session timer doesn't repeat a notification.
struct ExpiryWarningTracker {
    private var sent: [String: (expiry: Date, level: ExpiryWarningLevel)] = [:]

    /// The level to notify at now, or nil when there is nothing new to say.
    mutating func due(key: String, expiry: Date, now: Date) -> ExpiryWarningLevel? {
        guard let level = ExpiryWarningLevel(remaining: expiry.timeIntervalSince(now)) else {
            sent[key] = nil
            return nil
        }
        if let last = sent[key], last.expiry == expiry, last.level >= level { return nil }
        sent[key] = (expiry, level)
        return level
    }

    mutating func forget(key: String) {
        sent[key] = nil
    }

    /// Drops entries for credentials that expired more than a day ago.
    mutating func prune(now: Date) {
        sent = sent.filter { now.timeIntervalSince($0.value.expiry) < 86_400 }
    }
}

/// Decides which profiles signed in outside Gateway (a terminal `aws sso login`)
/// to bring online. Only profiles with cached role credentials are connected,
/// since one SSO session covers every profile on it; the rest are only marked
/// signed in so connecting them skips the browser.
enum SessionAdoption {
    struct Candidate: Equatable {
        let name: String
        let sessionLive: Bool
        let hasRoleCredentials: Bool
        /// Disconnected in Gateway by the person; shown as signed in, never auto-connected.
        var dismissed: Bool = false
    }

    struct Plan: Equatable {
        var connect: [String] = []
        var signedIn: Set<String> = []
    }

    static func plan(_ candidates: [Candidate], connected: Set<String>, limit: Int) -> Plan {
        var plan = Plan()
        var slots = max(0, limit - connected.count)
        for candidate in candidates where candidate.sessionLive && !connected.contains(candidate.name) {
            if candidate.hasRoleCredentials && !candidate.dismissed && slots > 0 {
                plan.connect.append(candidate.name)
                slots -= 1
            } else {
                plan.signedIn.insert(candidate.name)
            }
        }
        return plan
    }
}
