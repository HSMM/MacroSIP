import SwiftUI
import MacroSIPCore

/// Common frame of screens 1 to 5 and 10: account row, number row, tabs, body, status bar. Content size 340 by 520.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                mainColumn
                if model.quickKeyPanel == .bottom {
                    QuickKeysPanel(placement: .dock)
                        .transition(Motion.drawerTransition(edge: .bottom, reduceMotion: reduceMotion))
                }
            }
            .frame(width: 340)
            if model.quickKeyPanel == .right {
                QuickKeysPanel(placement: .side).frame(height: 520)
                    .transition(Motion.drawerTransition(edge: .trailing, reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.standard(reduceMotion), value: model.quickKeyPanel)
        .sheet(item: $model.mainEditor) { request in
            AccountEditorSheet(accountID: request.accountID, compact: true)
        }
        .onChange(of: model.tab) { _, tab in
            if tab == .callLog { model.markLogSeen() }
            model.updateMessageReadState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if (note.object as? NSWindow) === model.mainWindow { model.updateMessageReadState() }
        }
        .onAppear { model.openSettingsAction = { openSettings() } }
    }

    /// The common frame: 340 by 520 pt.
    private var mainColumn: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                AccountRow()
                NumberRow()
            }
            .zIndex(2)
            // Three tabs, equal widths, 12.5 pt; with Messages on there are four, sized by label at 12 pt (SCREENS.md 14).
            Group {
                if model.messagesEnabled {
                    SegmentedTabs(
                        items: [
                            .init(value: MainTab.dialpad, title: L.tabsDialpad),
                            .init(value: MainTab.contacts, title: L.tabsContacts),
                            .init(value: MainTab.callLog, title: L.tabsCallLog, badge: model.missedUnseen),
                            .init(value: MainTab.messages, title: L.tabsMessages, badge: model.messagesUnread, badgeLimit: 99),
                        ],
                        selection: $model.tab, fontSize: 12, widths: .byLabel)
                } else {
                    SegmentedTabs(
                        items: [
                            .init(value: MainTab.dialpad, title: L.tabsDialpad),
                            .init(value: MainTab.contacts, title: L.tabsContacts),
                            .init(value: MainTab.callLog, title: L.tabsCallLog, badge: model.missedUnseen),
                        ],
                        selection: $model.tab)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            Divider()
            tabBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.content)
                .zIndex(0)
                .animation(Motion.quick(reduceMotion), value: model.tab)
            Divider()
            StatusBar()
        }
        .frame(width: 340, height: 520)
        .overlay(alignment: .bottom) {
            BannerView()
                .padding(.bottom, 32)
                .animation(Motion.standard(reduceMotion), value: model.banner?.id)
        }
    }

    @ViewBuilder
    private var tabBody: some View {
        switch model.messagesEnabled || model.tab != .messages ? model.tab : .dialpad {      // Messages off: the dial pad
        case .dialpad:
            ZStack {
                if !model.hasAccounts {
                    FirstLaunchView()
                        .transition(.opacity)
                } else if model.hasCallActivity {
                    CallPanelView()
                        .transition(Motion.panelTransition(reduceMotion))
                } else {
                    DialpadView()
                        .transition(Motion.panelTransition(reduceMotion))
                }
            }
            .animation(Motion.standard(reduceMotion), value: model.hasCallActivity)
            .animation(Motion.standard(reduceMotion), value: model.hasAccounts)
        case .contacts:
            VStack(spacing: 0) {
                CallSummaryBar()
                ContactsView()
            }
        case .callLog:
            VStack(spacing: 0) {
                CallSummaryBar()
                CallLogView()
            }
        case .messages:
            VStack(spacing: 0) {
                CallSummaryBar()
                MessagesTab()
            }
        }
    }
}

struct BannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let banner = model.banner {
            HStack(spacing: 6) {
                Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .foregroundStyle(banner.isError ? Theme.orange : Theme.blue)
                Text(banner.text).font(.system(size: 11.5)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { model.banner = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel(L.commonDone)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.separator))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .padding(.horizontal, 10)
            .transition(Motion.bannerTransition(edge: .bottom, reduceMotion: reduceMotion))
            .accessibilityElement(children: .combine)
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Local private var anchor = MenuAnchor()

    /// The summary of many accounts opens the account pop-up (upward: the bar is at the window's bottom).
    private func openAccountMenu() {
        guard let view = anchor.view else { return }
        DispatchQueue.main.async {
            let popup = AccountPopupMenu(model: model)
            withExtendedLifetime(popup) { popup.show(from: view, above: true) }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if model.enabledAccounts.isEmpty {
                HStack(spacing: 5) {
                    StatusDot(kind: .off, size: 7)
                    Text(model.accounts.isEmpty ? L.statusNoAccounts : L.statusNoneEnabled)
                }
                Spacer(minLength: 0)
            } else if !model.networkOnline {
                HStack(spacing: 5) {
                    Image(systemName: "wifi.slash").font(.system(size: 10))
                    Text(L.statusNoNetwork)
                }
                Spacer(minLength: 0)
            } else if model.enabledAccounts.count > 3 {
                let shown = model.enabledAccounts
                let s = model.registrationSummary
                Button { openAccountMenu() } label: {
                    HStack(spacing: 5) {
                        StatusDot(kind: s.failed > 0 ? .failed : (s.online == s.total ? .registered : .registering), size: 7)
                        Text(L.statusSummary(s.online, s.total, failed: s.failed))
                            .foregroundStyle(s.failed > 0 ? Theme.red : Theme.label2)
                    }
                    .background(MenuAnchorView(anchor: anchor))
                }
                .buttonStyle(.plain)
                .help(shown.map { "\($0.displayName): \(statusText($0))" }.joined(separator: "\n"))
                Spacer(minLength: 0)
            } else {
                ForEach(model.enabledAccounts) { account in
                    Button { model.openSettings(tab: .accounts, account: account.id) } label: {
                        HStack(spacing: 5) {
                            StatusDot(kind: model.dot(for: account), size: 7)
                            if let reason = model.registration[account.id]?.shortReason, account.registerWithServer {
                                Text(L.statusAccountFailed(account.displayName, reason)).foregroundStyle(Theme.red)
                            } else if account.registerWithServer, let retry = model.registration[account.id]?.retry {
                                let since = model.registrationTimes[account.id] ?? Date()
                                TickingText { now in
                                    let left = Int((retry.nextRetryIn - now.timeIntervalSince(since)).rounded(.up))
                                    return left > 0 ? L.statusAccountRetry(account.displayName, left) : L.statusAccountRetrying(account.displayName)
                                }
                                .foregroundStyle(Theme.orange)
                            } else {
                                Text(account.displayName)
                            }
                        }
                        .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(statusText(account))
                }
                Spacer(minLength: 0)
            }
            if model.voicemailWaiting {
                // Envelope badge: new voicemail on any account (SCREENS.md frame status bar); click calls the voicemail number.
                let count = model.voicemailNewCount
                Button { model.callVoicemailFromBadge() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "envelope.fill").font(.system(size: 10))
                        if count > 0 { Text(L.number(Double(count))).monospacedDigit() }
                    }
                    .foregroundStyle(Theme.blue)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(model.voicemailAccounts.isEmpty)
                .help("\(L.menuVoicemail): \(L.voicemailNewCount(count))")
                .accessibilityLabel("\(L.menuVoicemail): \(L.voicemailNewCount(count))")
            }
            Button { model.toggleQuickKeysPanel() } label: {
                Image(systemName: "square.grid.3x3").font(.system(size: 11))
                    .foregroundStyle(model.quickKeyPanel == .off ? Theme.label2 : Theme.blue)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help(model.quickKeyPanel == .off ? L.quickKeysShow : L.quickKeysHide)
            .accessibilityLabel(model.quickKeyPanel == .off ? L.quickKeysShow : L.quickKeysHide)
            // Settings, always one click away (same as MacroSIP › Settings…, ⌘,).
            Button { model.openSettings() } label: {
                Image(systemName: "gearshape").font(.system(size: 11))
                    .foregroundStyle(Theme.label2)
                    .frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .help(L.menuSettings)
            .accessibilityLabel(L.menuSettings)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(Theme.label2)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .lineLimit(1)
    }

    private func statusText(_ account: AccountConfig) -> String {
        guard account.enabled else { return L.accountsDisabled }
        guard account.registerWithServer else { return L.accountsOutgoingOnly }
        switch model.registration[account.id] ?? .unregistered {
        case .registered: return L.accountsRegistered
        case .failed: return model.registration[account.id]?.fullReason ?? ""
        case let .reconnecting(_, _, error): return "\(L.statusReconnecting) \(error)"
        default: return L.statusRegistering
        }
    }
}
