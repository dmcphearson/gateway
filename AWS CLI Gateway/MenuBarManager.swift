import SwiftUI
import Cocoa
import CommonCrypto
import UserNotifications

// MARK: - Floating Panel (replaces NSMenu for full interactivity)

class StatusBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onClose: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
    }

    override func resignKey() {
        super.resignKey()
        close()
        onClose?()
    }
}

// MARK: - SwiftUI Content View

struct StatusBarContentView: View {
    @ObservedObject var viewModel: StatusBarViewModel
    @State private var showDisconnected = false
    @State private var expandedProfile: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            Text("AWS Profiles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 6)

            // Connected profiles
            ForEach(viewModel.connectedProfiles, id: \.name) { profile in
                ConnectedProfileRow(
                    profile: profile,
                    isExpanded: expandedProfile == profile.name,
                    onTap: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            expandedProfile = expandedProfile == profile.name ? nil : profile.name
                        }
                    },
                    refreshing: viewModel.refreshing,
                    onRefresh: { kind in viewModel.refreshCredential(kind, for: profile.name) },
                    onFullRefresh: { viewModel.fullRefreshProfile(profile.name) },
                    onDisconnect: { viewModel.disconnectProfile(profile.name) }
                )
            }

            // Disconnected profiles toggle
            if !viewModel.disconnectedProfiles.isEmpty {
                Divider().padding(.horizontal, 10).padding(.vertical, 4)

                Button(action: { withAnimation(.easeInOut(duration: 0.15)) { showDisconnected.toggle() } }) {
                    HStack(spacing: 4) {
                        Image(systemName: showDisconnected ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .medium))
                        Text("\(viewModel.disconnectedProfiles.count) more profile\(viewModel.disconnectedProfiles.count == 1 ? "" : "s")")
                            .font(.system(size: 11))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)

                if showDisconnected {
                    ForEach(viewModel.disconnectedProfiles, id: \.name) { profile in
                        DisconnectedProfileRow(
                            profile: profile,
                            onConnect: { viewModel.connectProfile(profile.name) }
                        )
                    }
                }
            }

            Divider().padding(.horizontal, 10).padding(.vertical, 4)

            // Actions
            if !viewModel.connectedProfiles.isEmpty {
                MenuActionButton(title: "Open AWS Console", icon: "globe") {
                    viewModel.openConsole()
                }
                MenuActionButton(title: "Sign Out of All Sessions", icon: "rectangle.portrait.and.arrow.right") {
                    viewModel.disconnectAll()
                }
                Divider().padding(.horizontal, 10).padding(.vertical, 4)
            }

            MenuActionButton(title: "Settings...", icon: "gear") {
                viewModel.openSettings()
            }
            MenuActionButton(title: "Quit", icon: "power") {
                NSApp.terminate(nil)
            }
            .padding(.bottom, 8)
        }
        .frame(width: 340)
        .background(VisualEffectView())
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct ConnectedProfileRow: View {
    let profile: ProfileDisplayInfo
    let isExpanded: Bool
    let onTap: () -> Void
    var refreshing: Set<CredentialRefresh> = []
    var onRefresh: (TokenKind) -> Void = { _ in }
    let onFullRefresh: () -> Void
    let onDisconnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact row
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)

                Text(profile.name)
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if let cli = profile.cli {
                    TokenChip(kind: .cli, state: cli)
                }
                if let sso = profile.sso {
                    TokenChip(kind: .sso, state: sso)
                }

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture { onTap() }

            // Expanded detail
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let account = profile.accountId, let role = profile.roleName {
                        DetailRow(label: "Account", value: account)
                        DetailRow(label: "Role", value: role)
                    }
                    if let region = profile.region {
                        DetailRow(label: "Region", value: region)
                    }
                    if let expires = profile.expiresAtLocal {
                        DetailRow(label: "Expires", value: expires)
                    }
                    if let cli = profile.cli {
                        TokenDetailRow(kind: .cli, state: cli,
                                       isRefreshing: refreshing.contains(.init(profileName: profile.name, kind: .cli)),
                                       onRefresh: { onRefresh(.cli) })
                    }
                    if let sso = profile.sso {
                        TokenDetailRow(kind: .sso, state: sso,
                                       isRefreshing: refreshing.contains(.init(profileName: profile.name, kind: .sso)),
                                       onRefresh: { onRefresh(.sso) })
                    }

                    HStack(spacing: 8) {
                        Spacer()
                        // In the yellow reauth state, the refresh button becomes
                        // a prominent "Sign In" — onFullRefresh already runs the
                        // browser login + re-mint flow.
                        Button(action: onFullRefresh) {
                            HStack(spacing: 4) {
                                Image(systemName: profile.status == .reauthRequired ? "person.badge.key" : "arrow.clockwise")
                                    .font(.system(size: 10))
                                Text(profile.status == .reauthRequired ? "Sign In" : "Full Refresh")
                                    .font(.system(size: 11))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(profile.status == .reauthRequired ? .yellow : nil)

                        Button(action: onDisconnect) {
                            HStack(spacing: 4) {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 10))
                                Text("Disconnect")
                                    .font(.system(size: 11))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var statusColor: Color {
        switch profile.health {
        case .healthy: return .green
        case .degraded: return .yellow
        case .down: return .red
        case .unknown: return .gray
        }
    }
}

extension TokenState {
    var color: Color {
        switch self {
        case .valid: return .green
        case .expired: return .red
        case .cantRefresh: return .yellow
        }
    }
}

/// One credential's state in the collapsed row, such as "CLI 52m".
struct TokenChip: View {
    let kind: TokenKind
    let state: TokenState

    var body: some View {
        Text("\(kind.shortLabel) \(state.compact)")
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(state.color.opacity(0.20))
            .cornerRadius(4)
            .help("\(kind.detailLabel): \(state.detail)")
    }
}

/// One credential in the expanded detail, with its own Refresh.
struct TokenDetailRow: View {
    let kind: TokenKind
    let state: TokenState
    let isRefreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.color)
                .frame(width: 6, height: 6)

            VStack(alignment: .leading, spacing: 1) {
                Text(kind.detailLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                Text(state.detail)
                    .font(.system(size: 11))
            }
            .lineLimit(1)
            .fixedSize()

            Spacer(minLength: 4)

            Button(action: onRefresh) {
                HStack(spacing: 4) {
                    if isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                    }
                    Text("Refresh")
                        .font(.system(size: 11))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isRefreshing)
            .help(kind == .cli ? "Mint new role credentials for the AWS CLI"
                               : "Refresh the SSO token that Terraform and the SDKs read")
        }
    }
}

struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 75, alignment: .trailing)
            Text(value)
                .font(.system(size: 11))
                .foregroundColor(.primary)
        }
    }
}

struct DisconnectedProfileRow: View {
    let profile: ProfileDisplayInfo
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.gray)
                .frame(width: 8, height: 8)

            Text(profile.name)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer()

            if profile.signedIn {
                Text("Signed in")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .help("Signed in to AWS SSO; connecting won't open a browser")
            }

            Button(action: onConnect) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

struct MenuActionButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(isHovered ? Color.primary.opacity(0.1) : Color.clear)
            .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .onHover { hovering in isHovered = hovering }
        .padding(.horizontal, 4)
    }
}

struct VisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - View Model

/// A Refresh in progress for one credential of one profile.
struct CredentialRefresh: Hashable {
    let profileName: String
    let kind: TokenKind
}

struct ProfileDisplayInfo {
    let name: String
    var status: ProfileSessionStatus
    var cli: TokenState?
    var sso: TokenState?
    var health: SessionHealth = .unknown
    var accountId: String?
    var roleName: String?
    var region: String?
    var expiresAtLocal: String?
    /// Not connected, but on a live SSO session, so connecting skips the browser.
    var signedIn: Bool = false
}

@MainActor
class StatusBarViewModel: ObservableObject {
    @Published var connectedProfiles: [ProfileDisplayInfo] = []
    @Published var disconnectedProfiles: [ProfileDisplayInfo] = []
    @Published var refreshing: Set<CredentialRefresh> = []
    var signedInProfiles: Set<String> = []

    weak var manager: MenuBarManager?

    func refresh() {
        let connected = ProfileHistoryManager.shared.getConnectedProfiles()
        let connectedNames = Set(connected.map { $0.originalName })
        let allProfiles = ConfigManager.shared.getProfiles()

        connectedProfiles = connected.map { info in
            let session = SessionManager.shared.activeSessions[info.originalName]
            let awsProfile = allProfiles.first(where: { $0.name == info.originalName })
            let ssoProfile = awsProfile as? SSOProfile

            var expiresLocal: String?
            if let expiry = session?.roleCredExpiryDate {
                let fmt = DateFormatter()
                fmt.dateStyle = .none
                fmt.timeStyle = .short
                fmt.timeZone = .current
                let timePart = fmt.string(from: expiry)
                if Calendar.current.isDateInToday(expiry) {
                    expiresLocal = "Today at \(timePart)"
                } else if Calendar.current.isDateInTomorrow(expiry) {
                    expiresLocal = "Tomorrow at \(timePart)"
                } else {
                    let dayFmt = DateFormatter()
                    dayFmt.dateFormat = "MMM d"
                    expiresLocal = "\(dayFmt.string(from: expiry)) at \(timePart)"
                }
            }

            return ProfileDisplayInfo(
                name: info.originalName,
                status: session?.status ?? .connecting,
                cli: session?.cliState(),
                sso: session?.ssoState(),
                health: session?.health() ?? .unknown,
                accountId: ssoProfile?.accountId,
                roleName: ssoProfile?.roleName,
                region: ssoProfile?.region,
                expiresAtLocal: expiresLocal
            )
        }

        disconnectedProfiles = allProfiles
            .filter { !connectedNames.contains($0.name) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map { ProfileDisplayInfo(name: $0.name, status: .expired,
                                      signedIn: signedInProfiles.contains($0.name)) }
    }

    /// Refreshes one credential of a profile. Either falls back to the
    /// sign-in flow when it can't be refreshed silently.
    func refreshCredential(_ kind: TokenKind, for name: String) {
        let key = CredentialRefresh(profileName: name, kind: kind)
        guard refreshing.insert(key).inserted else { return }
        Task {
            let failure = await Self.refresh(kind, for: name)
            refreshing.remove(key)
            refresh()
            if let failure {
                manager?.showError("Refresh Failed", message: failure)
            }
        }
    }

    /// Nil on success, else the message to show.
    private static func refresh(_ kind: TokenKind, for name: String) async -> String? {
        let sessions = SessionManager.shared
        switch kind {
        case .cli:
            if await sessions.refreshCLICredentials(for: name) { return nil }
        case .sso:
            switch await sessions.refreshSSOTokenNow(for: name) {
            case .refreshed, .alreadyRefreshed, .fresh:
                return nil
            case .failed(let reason):
                // A network or server error; signing in again wouldn't help.
                return "Could not refresh the SSO token for \(name): \(reason)"
            case .needsLogin, nil:
                break
            }
        }
        if await sessions.refreshSSOSession(for: name) { return nil }
        return "Could not refresh \(kind == .cli ? "the CLI credentials" : "the SSO token") for \(name). Try Full Refresh to sign in again."
    }

    func fullRefreshProfile(_ name: String) {
        Task {
            // Delete existing role cred cache for this profile
            if let cacheFile = SessionManager.shared.activeSessions[name]?.cacheFileName {
                let homeDir = FileManager.default.homeDirectoryForCurrentUser
                let cachePath = homeDir.appendingPathComponent(".aws/cli/cache/\(cacheFile)")
                try? FileManager.default.removeItem(at: cachePath)
            }

            // Re-login (opens browser, gets fresh SSO token + refresh token)
            let loginArgs = SessionManager.ssoLoginArguments(
                profileName: name, sessionName: SessionManager.shared.ssoSessionName(for: name))
            _ = try? await CommandRunner.shared.runCommand("aws", args: loginArgs)
            try? await Task.sleep(nanoseconds: 1_000_000_000)

            // Force new role credentials into the cache
            _ = try? await CommandRunner.shared.runCommand("aws", args: ["sts", "get-caller-identity", "--profile", name])
            try? await Task.sleep(nanoseconds: 500_000_000)

            await MainActor.run {
                SessionManager.shared.startMonitoring(for: name)
                refresh()
            }
        }
    }

    func disconnectProfile(_ name: String) {
        Task {
            // Stop tracking only. `aws sso logout` ignores --profile and signs out every session.
            SessionManager.shared.cleanDisconnect(for: name)
            ProfileHistoryManager.shared.dismissProfile(name)
            await MainActor.run {
                if manager?.activeProfile == name {
                    manager?.activeProfile = ProfileHistoryManager.shared.getConnectedProfileOriginalName()
                }
                refresh()
                manager?.adoptExistingSessions()
            }
        }
    }

    func connectProfile(_ name: String) {
        guard ProfileHistoryManager.shared.canConnectProfile() else {
            Task { @MainActor in
                manager?.showError("Connection Limit", message: "Maximum \(ProfileHistoryManager.maxConcurrentProfiles) concurrent profiles reached.")
            }
            return
        }
        manager?.connectProfileByName(name)
    }

    func disconnectAll() {
        manager?.disconnectAllProfiles()
    }

    func openConsole() {
        manager?.openConsole()
    }

    func openSettings() {
        manager?.openSettings()
    }
}

// MARK: - MenuBarManager

@MainActor
class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    private var statusItem: NSStatusItem?
    private var panel: StatusBarPanel?
    private let viewModel = StatusBarViewModel()

    // Notification cooldown
    private var lastNotificationSent: [String: Date] = [:]
    private let notificationCooldown: TimeInterval = 60

    fileprivate(set) var activeProfile: String? {
        didSet {
            guard !isRestoringSessions else { return }
            Task { @MainActor in
                if let profile = activeProfile {
                    SessionManager.shared.startMonitoring(for: profile)
                    ProfileHistoryManager.shared.setConnectedProfile(profile)
                } else if ProfileHistoryManager.shared.getConnectedProfiles().isEmpty {
                    SessionManager.shared.cleanDisconnect()
                }
                viewModel.refresh()
            }
        }
    }
    private var isRestoringSessions = false

    private override init() {
        super.init()
        viewModel.manager = self
    }

    // MARK: - Setup

    func setup() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

            // A named autosave gives the item a persisted slot in the menu bar.
            // Without it macOS recomputes a position on every layout pass and can
            // park the item outside the visible bounds of the display.
            statusItem?.autosaveName = "AWSCLIGatewayStatusItem"
            statusItem?.isVisible = true

            if let button = statusItem?.button {
                if let image = Self.statusIcon() {
                    button.image = image
                } else {
                    // Never leave the button empty — a variableLength item with no
                    // image collapses to zero width and becomes unclickable.
                    button.title = "AWS"
                    print("[Gateway] Error: cloud-lock image failed to load, using text fallback")
                }
                button.action = #selector(togglePanel)
                button.target = self
            } else {
                print("[Gateway] Error: status item button unavailable")
            }

            // No NSMenu — we use a panel instead
            statusItem?.menu = nil

            setupNotifications()
            restoreActiveSessions()
            adoptExistingSessions()
            viewModel.refresh()
            updateStatusIcon()

            // Live session updates — only update time strings, not full rebuild
            SessionManager.shared.onSessionsUpdated = { [weak self] sessions in
                Task { @MainActor in
                    guard let self = self else { return }
                    var changed = false
                    for i in self.viewModel.connectedProfiles.indices {
                        let name = self.viewModel.connectedProfiles[i].name
                        if let session = sessions[name] {
                            let shown = self.viewModel.connectedProfiles[i]
                            let cli = session.cliState(), sso = session.ssoState()
                            if shown.cli != cli || shown.sso != sso || shown.status != session.status {
                                self.viewModel.connectedProfiles[i].cli = cli
                                self.viewModel.connectedProfiles[i].sso = sso
                                self.viewModel.connectedProfiles[i].health = SessionHealth.combine(cli: cli, sso: sso)
                                self.viewModel.connectedProfiles[i].status = session.status
                                changed = true
                            }
                        }
                    }
                    if changed {
                        self.viewModel.objectWillChange.send()
                    }
                    self.updateStatusIcon()

                    // Notify (once, with cooldown) for any profile that just
                    // entered the yellow reauth-required state.
                    for (name, session) in sessions where session.status == .reauthRequired {
                        self.handleReauthRequired(profileName: name)
                    }
                }
            }

            SessionManager.shared.onTokenExpirationWarning = { [weak self] profileName, kind, level, remaining in
                Task { @MainActor in
                    self?.handleTokenExpirationWarning(profileName: profileName, kind: kind, level: level, remaining: remaining)
                }
            }
        }
    }

    @objc private func togglePanel() {
        if let panel = panel, panel.isVisible {
            panel.close()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        adoptExistingSessions()

        // Clean up any stale panel
        panel?.close()
        panel = nil

        guard let button = statusItem?.button, let buttonWindow = button.window else { return }

        viewModel.refresh()

        let contentView = StatusBarContentView(viewModel: viewModel)
        let hostingView = NSHostingView(rootView: contentView)
        hostingView.frame.size = hostingView.fittingSize

        let panelRect = NSRect(x: 0, y: 0, width: hostingView.fittingSize.width, height: hostingView.fittingSize.height)
        let newPanel = StatusBarPanel(contentRect: panelRect)
        newPanel.contentView = hostingView
        newPanel.onClose = { [weak self] in
            self?.panel = nil
        }

        // Position below the status bar item, clamped to the screen so the panel
        // stays reachable even when the item sits near an edge of the display.
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)
        var panelX = screenRect.midX - panelRect.width / 2
        var panelY = screenRect.minY - panelRect.height - 4

        if let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame {
            let margin: CGFloat = 8
            let maxX = max(visible.minX + margin, visible.maxX - panelRect.width - margin)
            panelX = min(max(panelX, visible.minX + margin), maxX)
            panelY = max(panelY, visible.minY + margin)
        }

        newPanel.setFrameOrigin(NSPoint(x: panelX, y: panelY))

        newPanel.makeKeyAndOrderFront(nil)
        self.panel = newPanel
    }

    // MARK: - Session Restore

    @MainActor
    private func restoreActiveSessions() {
        isRestoringSessions = true
        defer { isRestoringSessions = false }

        // Restore profiles connected via the app (persisted in profile_history.json);
        // adoptExistingSessions handles ones signed in elsewhere. Reconcile against
        // disk: a previously-connected profile whose token is now gone gets marked
        // disconnected.
        let previouslyConnected = ProfileHistoryManager.shared.getConnectedProfiles()
        var restoredCount = 0

        for info in previouslyConnected {
            let profileName = info.originalName

            guard restoredCount < ProfileHistoryManager.maxConcurrentProfiles else {
                ProfileHistoryManager.shared.setProfileDisconnected(profileName)
                continue
            }

            if hasValidSessionOnDisk(for: profileName) {
                if activeProfile == nil { activeProfile = profileName }
                SessionManager.shared.startMonitoring(for: profileName)
                restoredCount += 1
            } else {
                // Token was logged out / expired while the app was closed.
                ProfileHistoryManager.shared.setProfileDisconnected(profileName)
            }
        }
    }

    /// Brings online SSO profiles signed in outside Gateway, such as with a
    /// terminal `aws sso login`, and marks the others on a live session as
    /// signed in. Runs at launch and on panel open, not on a timer.
    func adoptExistingSessions() {
        // Unit tests run inside the app; never act on the real ~/.aws there.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }

        let ssoProfiles = ConfigManager.shared.getProfiles().filter { $0 is SSOProfile }.map(\.name)
        let connected = Set(ProfileHistoryManager.shared.getConnectedProfiles().map(\.originalName))
        let dismissed = ProfileHistoryManager.shared.getDismissedProfileNames()

        let sessionManager = SessionManager.shared

        Task.detached { [weak self] in
            var candidates: [SessionAdoption.Candidate] = []
            for name in ssoProfiles where !connected.contains(name) {
                let live = sessionManager.hasLiveSSOSession(for: name)
                let roleCredentials = live ? await sessionManager.hasRoleCredentials(for: name) : false
                candidates.append(.init(name: name, sessionLive: live, hasRoleCredentials: roleCredentials,
                                        dismissed: dismissed.contains(name)))
            }
            let plan = SessionAdoption.plan(candidates, connected: connected,
                                            limit: ProfileHistoryManager.maxConcurrentProfiles)
            await self?.applyAdoption(plan)
        }
    }

    private func applyAdoption(_ plan: SessionAdoption.Plan) {
        for name in plan.connect {
            print("[Gateway] Adopting session signed in outside the app: \(name)")
            ProfileHistoryManager.shared.trackProfile(name)
            ProfileHistoryManager.shared.setConnectedProfile(name)
            SessionManager.shared.startMonitoring(for: name)
            if activeProfile == nil {
                isRestoringSessions = true
                activeProfile = name
                isRestoringSessions = false
            }
        }
        viewModel.signedInProfiles = plan.signedIn
        viewModel.refresh()
        updateStatusIcon()
    }

    /// Whether a profile has a usable SSO session on disk: a non-expired access
    /// token, or a token file that still carries a refresh token (renewable).
    @MainActor
    private func hasValidSessionOnDisk(for profileName: String) -> Bool {
        if let ssoExpiry = SSOTokenManager.shared.getSSOTokenExpiry(forProfile: profileName),
           ssoExpiry > Date() {
            return true
        }

        guard let sessionName = ConfigManager.shared.getSSOSessionName(for: profileName) else {
            return false
        }
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let ssoCachePath = homeDir.appendingPathComponent(".aws/sso/cache")
        let data = Data(sessionName.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest) }
        let hash = digest.map { String(format: "%02hhx", $0) }.joined()

        let tokenFile = ssoCachePath.appendingPathComponent("\(hash).json")
        if let fileData = try? Data(contentsOf: tokenFile),
           let json = try? JSONSerialization.jsonObject(with: fileData) as? [String: Any],
           json["refreshToken"] != nil {
            return true
        }
        return false
    }

    func hasActiveSession() -> Bool {
        return activeProfile != nil
    }

    func cleanup() {
        NotificationCenter.default.removeObserver(self)
        panel?.close()
        statusItem = nil
    }

    // MARK: - Status Icon

    /// The menu bar icon, as a template so macOS tints it for light and dark menu bars.
    static func statusIcon() -> NSImage? {
        guard let image = NSImage(named: "cloud-lock") else { return nil }
        image.isTemplate = true
        return image
    }

    private var statusDotView: NSView?

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        guard let baseImage = Self.statusIcon() else { return }

        let sessions = SessionManager.shared.activeSessions
        let health = sessions.values.map { $0.health() }

        button.image = baseImage

        statusDotView?.removeFromSuperview()
        statusDotView = nil

        if sessions.isEmpty { return }

        // The worst profile wins: red (both credentials gone) > yellow (one) > green.
        let dotColor: NSColor
        if health.contains(.down) {
            dotColor = .systemRed
        } else if health.contains(.degraded) {
            dotColor = .systemYellow
        } else if health.contains(.healthy) {
            dotColor = .systemGreen
        } else {
            dotColor = .systemGray
        }
        let dotDiameter: CGFloat = 6

        let dot = NSView(frame: NSRect(
            x: button.bounds.width - dotDiameter - 1,
            y: 1,
            width: dotDiameter,
            height: dotDiameter
        ))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = dotColor.cgColor
        dot.layer?.cornerRadius = dotDiameter / 2
        button.addSubview(dot)
        statusDotView = dot
    }

    // MARK: - Notifications

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProfilesUpdated),
            name: Notification.Name(Constants.Notifications.profilesUpdated),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProfileConnected(_:)),
            name: Notification.Name(Constants.Notifications.profileConnected),
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSessionExpired(_:)),
            name: Notification.Name(Constants.Notifications.sessionExpired),
            object: nil
        )
    }

    // MARK: - Actions (called by ViewModel)

    func connectProfileByName(_ name: String) {
        let profiles = ConfigManager.shared.getProfiles()
        guard let profile = profiles.first(where: { $0.name == name }) else { return }

        Task {
            do {
                var signInProfile: String?
                if let iamProfile = profile as? IAMProfile {
                    signInProfile = (profiles.first(where: { $0.name == iamProfile.sourceProfile }) as? SSOProfile)?.name
                } else if profile is SSOProfile {
                    signInProfile = profile.name
                }

                // A live SSO session mints role credentials without a browser;
                // sign in only when there isn't one, or it turns out to be dead.
                var signedIn = false
                if let signInProfile, !SessionManager.shared.hasLiveSSOSession(for: signInProfile) {
                    _ = try await CommandRunner.shared.runCommand("aws", args: ["sso", "login", "--profile", signInProfile])
                    signedIn = true
                }

                do {
                    _ = try await CommandRunner.shared.runCommand("aws", args: ["sts", "get-caller-identity", "--profile", profile.name])
                } catch where signInProfile != nil && !signedIn {
                    _ = try await CommandRunner.shared.runCommand("aws", args: ["sso", "login", "--profile", signInProfile!])
                    _ = try await CommandRunner.shared.runCommand("aws", args: ["sts", "get-caller-identity", "--profile", profile.name])
                }
                try await Task.sleep(nanoseconds: 200_000_000)

                await MainActor.run {
                    self.activeProfile = profile.name
                    ProfileHistoryManager.shared.setConnectedProfile(profile.name)
                    self.viewModel.refresh()
                }

                NotificationCenter.default.post(
                    name: Notification.Name(Constants.Notifications.profileConnected),
                    object: nil,
                    userInfo: [Constants.NotificationKeys.profile: profile]
                )
            } catch {
                await MainActor.run {
                    self.showError("Login Failed", message: error.localizedDescription)
                }
            }
        }
    }

    func disconnectAllProfiles() {
        guard let profile = activeProfile else { return }
        Task {
            SessionManager.shared.cleanDisconnect()
            _ = try? await CommandRunner.shared.runCommand("aws", args: ["sso", "logout", "--profile", profile])
            ProfileHistoryManager.shared.clearConnectedProfile()
            await MainActor.run {
                self.activeProfile = nil
                self.viewModel.signedInProfiles = []
                self.viewModel.refresh()
                self.updateStatusIcon()
            }
        }
    }

    func openConsole() {
        guard let activeProfile = activeProfile else { return }
        if let ssoStartUrl = ConfigManager.shared.getSSOStartUrl(for: activeProfile),
           let url = URL(string: ssoStartUrl) {
            NSWorkspace.shared.open(url)
        }
    }

    func openSettings() {
        panel?.close()
        WindowManager.shared.showSettingsWindow()
    }

    func refreshCurrentSession() {
        guard let activeProfile = self.activeProfile else { return }
        refreshSession(for: activeProfile)
    }

    /// Reauths a specific profile (used by the per-profile notification action
    /// and the yellow-state "Sign In" button). refreshSSOSession tries a silent
    /// refresh first and falls back to the browser login when the refresh token
    /// is dead, then restarts monitoring on success.
    func refreshSession(for profileName: String) {
        Task {
            let success = await SessionManager.shared.refreshSSOSession(for: profileName)
            if !success {
                await MainActor.run {
                    showError("Session Refresh Failed",
                             message: "Unable to refresh your SSO session automatically. Please run 'aws sso login --profile \(profileName)' in Terminal.")
                }
            }
        }
    }

    // MARK: - Notification Handlers

    @MainActor
    @objc private func handleProfilesUpdated() {
        viewModel.refresh()
    }

    @MainActor
    @objc private func handleProfileConnected(_ notification: Notification) {
        if let profile = notification.userInfo?[Constants.NotificationKeys.profile] as? AWSProfile {
            activeProfile = profile.name
            ProfileHistoryManager.shared.setConnectedProfile(profile.name)
            updateStatusIcon()
        }
    }

    @MainActor
    @objc private func handleSessionExpired(_ notification: Notification) {
        if let profileName = notification.userInfo?[Constants.NotificationKeys.profileName] as? String {
            ProfileHistoryManager.shared.setProfileDisconnected(profileName)
            if activeProfile == profileName {
                activeProfile = ProfileHistoryManager.shared.getConnectedProfileOriginalName()
            }
        } else {
            ProfileHistoryManager.shared.clearConnectedProfile()
            activeProfile = nil
        }
        viewModel.refresh()
        updateStatusIcon()
    }

    // MARK: - Token Expiration Handling

    private func handleTokenExpirationWarning(profileName: String, kind: TokenKind, level: ExpiryWarningLevel, remaining: TimeInterval) {
        let key = "\(profileName)-\(kind.rawValue)-\(level)"
        if let lastSent = lastNotificationSent[key],
           Date().timeIntervalSince(lastSent) < notificationCooldown {
            return
        }
        lastNotificationSent[key] = Date()
        showExpiryNotification(profileName: profileName, kind: kind, level: level, remaining: remaining)
    }

    /// Fires once (per cooldown) when a profile enters the yellow reauth state:
    /// role creds are still valid but the SSO refresh token can no longer renew
    /// them, so the user should sign in again before the creds run out.
    private func handleReauthRequired(profileName: String) {
        let key = "\(profileName)-reauth"
        if let lastSent = lastNotificationSent[key],
           Date().timeIntervalSince(lastSent) < notificationCooldown {
            return
        }
        lastNotificationSent[key] = Date()
        showReauthRequiredNotification(profileName: profileName)
    }

    private func showReauthRequiredNotification(profileName: String) {
        let content = UNMutableNotificationContent()
        content.title = "Gateway"
        content.body = "AWS session for '\(profileName)' can't auto-renew — sign in again within the hour to stay connected."
        content.sound = .default

        let signInAction = UNNotificationAction(identifier: "refresh-action", title: "Sign In", options: [.foreground])
        let remindLaterAction = UNNotificationAction(identifier: "remind-later-action", title: "Remind Later", options: [])
        let category = UNNotificationCategory(identifier: "token-expiring", actions: [signInAction, remindLaterAction], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
        content.categoryIdentifier = "token-expiring"
        content.userInfo = ["profileName": profileName]

        let request = UNNotificationRequest(identifier: "token-reauth-\(profileName)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func showExpiryNotification(profileName: String, kind: TokenKind, level: ExpiryWarningLevel, remaining: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = "Gateway"
        content.body = level.message(kind: kind, profileName: profileName, remaining: remaining)
        content.sound = level == .critical ? .defaultCritical : .default

        let expired = level == .expired
        let refreshAction = UNNotificationAction(identifier: "refresh-action", title: expired ? "Refresh Session" : "Refresh Now", options: [.foreground])
        let dismissAction = expired
            ? UNNotificationAction(identifier: "ignore-action", title: "Ignore", options: [])
            : UNNotificationAction(identifier: "remind-later-action", title: "Remind Later", options: [])
        let categoryId = expired ? "token-expired" : "token-expiring"
        let category = UNNotificationCategory(identifier: categoryId, actions: [refreshAction, dismissAction], intentIdentifiers: [])
        UNUserNotificationCenter.current().setNotificationCategories([category])
        content.categoryIdentifier = categoryId
        content.userInfo = ["profileName": profileName]

        let request = UNNotificationRequest(identifier: "\(categoryId)-\(profileName)-\(kind.rawValue)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // MARK: - Helpers

    @MainActor
    func showError(_ title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
