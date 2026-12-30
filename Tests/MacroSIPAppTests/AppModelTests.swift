import Foundation
import Testing
@testable import MacroSIPCore
@testable import MacroSIPApp

@MainActor
private struct AppTestHarness {
    let model: AppModel
    let mock: MockEngine
    let dir: URL
    private let suiteName: String
    private let suite: UserDefaults

    init(
        configureSettings: (inout AppSettings) -> Void = { _ in },
        accounts: [(AccountConfig, String)] = []
    ) throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrosip-app-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        suiteName = "com.hsmm.macrosip.tests.\(UUID().uuidString)"
        suite = try #require(UserDefaults(suiteName: suiteName))
        suite.removePersistentDomain(forName: suiteName)

        var initialSettings = AppSettings.default
        configureSettings(&initialSettings)
        try SettingsStore(directory: dir).save(initialSettings)

        let vault = PasswordVault(inMemory: true)
        let accountStore = AccountStore(directory: dir)
        for (cfg, pw) in accounts {
            try accountStore.upsert(cfg)
            try vault.set(pw, for: cfg.id)
        }

        mock = MockEngine()
        var launch = LaunchOptions()
        launch.mockEngine = true
        launch.dataDirectory = dir
        model = AppModel(launch: launch, engine: mock, prefs: suite, vault: vault, headlessTest: true)
    }

    func start() async {
        model.startEventLoop()
        await model.startEngineAndAccounts()
    }

    func tearDown() async {
        model.eventTask?.cancel()
        model.dndTask?.cancel()
        model.qualityTask?.cancel()
        model.callOptionsTask?.cancel()
        model.bannerTask?.cancel()
        for task in model.autoAnswerTasks.values { task.cancel() }
        await mock.stop()
        suite.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: dir)
    }
}

@MainActor
private func waitApp(timeout: Double = 3, _ predicate: @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await predicate() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await predicate()
}

@Suite("AppModel, AccountList, DirectoryMerge, and MockEngine")
@MainActor
struct AppModelTests {
    @Test func accountListFilteringOrderingAndFallbackSelection() async throws {
        #expect(!AccountList.needsSearch(7) && AccountList.needsSearch(8))

        let zEnabled = AccountConfig(displayName: "Zürich SIP", username: "2001", domain: "ch.example.com",
                                     registrar: "reg.ch.example.com", enabled: true, isDefaultOutgoing: false)
        let aEnabled = AccountConfig(displayName: "Alpha Office", username: "1001", domain: "office.example.com",
                                     enabled: true, isDefaultOutgoing: true)
        let bDisabled = AccountConfig(displayName: "Backup Trunk", username: "9001", domain: "trunk.example.com",
                                      enabled: false, isDefaultOutgoing: false)

        #expect(AccountList.matches(zEnabled, query: "  zurich "))
        #expect(AccountList.matches(zEnabled, query: "2001@CH.example"))
        #expect(AccountList.matches(zEnabled, query: "reg.ch"))
        #expect(!AccountList.matches(zEnabled, query: "trunk"))
        #expect(AccountList.matches(zEnabled, query: "   "))

        let ordered = AccountList.popupOrder([bDisabled, zEnabled, aEnabled])
        #expect(ordered.map(\.id) == [aEnabled.id, zEnabled.id, bDisabled.id])

        let h = try AppTestHarness(accounts: [(zEnabled, "pw1"), (aEnabled, "pw2"), (bDisabled, "pw3")])
        let loadedDefault = try #require(h.model.accounts.first { $0.isDefaultOutgoing })
        #expect(h.model.defaultAccount?.id == loadedDefault.id)
        #expect(h.model.effectiveAccount?.id == loadedDefault.id)

        // Explicit picker selection overrides default while enabled, and falls back if disabled.
        h.model.selectedAccountID = zEnabled.id
        #expect(h.model.effectiveAccount?.id == zEnabled.id)
        h.model.selectedAccountID = bDisabled.id
        #expect(h.model.effectiveAccount?.id == loadedDefault.id)

        // Contact preference wins over picker when enabled, and falls back when pointing to a disabled account.
        var contact = Contact(name: "Client", number: "+375291112233")
        contact.preferredAccountID = zEnabled.id
        h.model.selectedAccountID = loadedDefault.id
        #expect(h.model.accountForDial(contact: contact)?.id == zEnabled.id)
        contact.preferredAccountID = bDisabled.id
        #expect(h.model.accountForDial(contact: contact)?.id == loadedDefault.id)
        #expect(h.model.accountForDial(explicit: zEnabled.id, contact: contact)?.id == zEnabled.id)

        await h.tearDown()
    }

    @Test func directoryMergeRespectsOwnershipAndDeduplicatesByNormalizedNumber() {
        let sourceA = UUID()
        let prefAcct = AccountID()

        var userCard = Contact(firstName: "Alesia", lastName: "User",
                               numbers: [PhoneNumber(label: .mobile, value: "+375 29 111-22-33", isDefault: true)])
        userCard.notes = "VIP"
        userCard.isFavorite = true
        userCard.preferredAccountID = prefAcct

        var ownedCard = Contact(firstName: "Old", lastName: "Name",
                                organization: "Old Dept",
                                numbers: [PhoneNumber(label: .work, value: "2214", isDefault: true)],
                                email: "old@example.com")
        ownedCard.importedFrom = sourceA
        ownedCard.notes = "Keep my note"
        ownedCard.isFavorite = true

        let incomingForUser = Contact(firstName: "Directory", lastName: "Override",
                                      organization: "Engineering",
                                      numbers: [
                                          PhoneNumber(label: .mobile, value: "+375 (29) 111-22-33", isDefault: true),
                                          PhoneNumber(label: .work, value: "102", isDefault: false),
                                      ],
                                      email: "alesia@example.com")
        let incomingForOwned = Contact(firstName: "Andrei", lastName: "Kavaliou",
                                       organization: "Platform",
                                       numbers: [PhoneNumber(label: .work, value: "2214", isDefault: true)],
                                       email: "andrei@example.com")
        let dup1 = Contact(firstName: "Pavel", lastName: "One",
                           numbers: [PhoneNumber(label: .work, value: "+375 (29) 777-88-99", isDefault: true)])
        let dup2 = Contact(firstName: "Pavel", lastName: "Two",
                           numbers: [
                               PhoneNumber(label: .work, value: "+375-29-777-88-99", isDefault: true),
                               PhoneNumber(label: .other, value: "305", isDefault: false),
                           ],
                           email: "pavel@example.com")
        let numberless = Contact(firstName: "Nobody", lastName: "Empty", numbers: [])

        let res = DirectoryMerge.merge(
            [incomingForUser, incomingForOwned, dup1, dup2, numberless],
            into: [userCard, ownedCard],
            source: sourceA
        )

        #expect(res.added == 1 && res.updated == 2 && res.imported == 3 && res.changed.count == 3)

        // User-owned card keeps user's name, notes, favorite, and preferredAccountID, but gains blanks + new number.
        let mergedUser = res.changed.first { $0.id == userCard.id }
        #expect(mergedUser?.firstName == "Alesia" && mergedUser?.lastName == "User")
        #expect(mergedUser?.organization == "Engineering" && mergedUser?.email == "alesia@example.com")
        #expect(mergedUser?.numbers.map(\.value) == ["+375 29 111-22-33", "102"])
        #expect(mergedUser?.notes == "VIP" && mergedUser?.isFavorite == true && mergedUser?.preferredAccountID == prefAcct)

        // Source-owned card updates name, org, and email from directory while keeping notes & favorite.
        let mergedOwned = res.changed.first { $0.id == ownedCard.id }
        #expect(mergedOwned?.firstName == "Andrei" && mergedOwned?.lastName == "Kavaliou")
        #expect(mergedOwned?.organization == "Platform" && mergedOwned?.email == "andrei@example.com")
        #expect(mergedOwned?.notes == "Keep my note" && mergedOwned?.isFavorite == true)

        // Two directory entries sharing a normalized number collapse into one card owned by `sourceA`.
        let mergedNew = res.changed.first { $0.id != userCard.id && $0.id != ownedCard.id }
        #expect(mergedNew?.importedFrom == sourceA)
        #expect(mergedNew?.firstName == "Pavel" && mergedNew?.lastName == "Two")
        #expect(mergedNew?.email == "pavel@example.com")
        #expect(mergedNew?.numbers.count == 2)
    }

    @Test func launchOptionsParsesFlagsEnvironmentAndClampsLogLevel() {
        let envOnly = LaunchOptions.parse(["MacroSIP"], environment: ["MACROSIP_LOG_LEVEL": "5"])
        #expect(envOnly.logLevel == 5 && envOnly.logLevelIsExplicit && !envOnly.mockEngine)

        let cliWins = LaunchOptions.parse(
            ["MacroSIP", "--mock-engine", "--data-dir", "/tmp/msip-data", "--log-level", "99"],
            environment: ["MACROSIP_LOG_LEVEL": "1"]
        )
        #expect(cliWins.mockEngine)
        #expect(cliWins.dataDirectory?.path == "/tmp/msip-data")
        #expect(cliWins.logLevel == 6 && cliWins.logLevelIsExplicit)

        let clampedLow = LaunchOptions.parse(["MacroSIP", "--log-level", "-4"])
        #expect(clampedLow.logLevel == 0 && clampedLow.logLevelIsExplicit)
    }

    @Test func dialingPrefixAppliesToCallsTransfersConferenceAndMessagesButExcludesPresencePickupAndVoicemail() async throws {
        let office = AccountConfig(
            displayName: "Office",
            username: "1001",
            domain: "pbx.example.com",
            enabled: true,
            isDefaultOutgoing: true,
            voicemailNumber: "5500",
            dialingPrefix: "00"
        )
        let blfKey = QuickKey(name: "Reception", number: "1005", type: .conference, blf: true)
        let confKey = QuickKey(name: "Lead", number: "2005", type: .conference, blf: false)

        let h = try AppTestHarness(
            configureSettings: { s in
                s.general.messagesEnabled = true
                s.quickKeys = QuickKeysSettings(show: .right, pickupCode: "*8", keys: [blfKey, confKey])
            },
            accounts: [(office, "pw")]
        )
        await h.start()

        // 1. Contact presence watch and BLF quick-key watch must NOT apply dialingPrefix.
        var watched = Contact(name: "Partner", number: "+375291112233")
        watched.subscribePresence = true
        h.model.saveContact(watched)
        #expect(await waitApp {
            let subs = await h.mock.subscribedPresenceURIs
            return subs.contains("sip:+375291112233@pbx.example.com")
                && subs.contains("sip:1005@pbx.example.com")
        })
        let subs = await h.mock.subscribedPresenceURIs
        #expect(!subs.contains { $0.contains("00375") || $0.contains("001005") }, "presence URIs must be unprefixed: \(subs)")

        // 2. Ringing BLF quick-key Call Pickup (*8 + ext) and Voicemail must NOT apply dialingPrefix.
        h.model.handle(.buddyPresence(contactURI: "sip:1005@pbx.example.com", .ringing, note: "Ringing"))
        #expect(h.model.quickKeyState(blfKey) == .ringing)
        h.model.pressQuickKey(blfKey)
        #expect(await waitApp { await h.mock.dialedCalls.count == 1 })
        let pickupDial = try #require(await h.mock.dialedCalls.last)
        #expect(pickupDial.uri == "sip:*81005@pbx.example.com")
        h.model.hangup(pickupDial.id)
        #expect(await waitApp { h.model.calls.isEmpty })
        h.model.handle(.buddyPresence(contactURI: "sip:1005@pbx.example.com", .available, note: nil))

        h.model.callVoicemail(for: office.id)
        #expect(await waitApp { await h.mock.dialedCalls.count == 2 })
        let vmDial = try #require(await h.mock.dialedCalls.last)
        #expect(vmDial.uri == "sip:5500@pbx.example.com" && vmDial.display == "5500")
        h.model.hangup(vmDial.id)
        #expect(await waitApp { h.model.calls.isEmpty })

        // 3. Outgoing call + blind transfer + Call Log + Redial/Call-Back: prefixed on wire, clean in UI/log.
        h.model.placeCall(to: "+375291112233")
        #expect(await waitApp { await h.mock.dialedCalls.count == 3 && !h.model.calls.isEmpty })
        let outDial = try #require(await h.mock.dialedCalls.last)
        #expect(outDial.uri == "sip:00375291112233@pbx.example.com" && outDial.display == "+375291112233")
        #expect(h.model.calls.first?.remote.number == "+375291112233")

        let liveCall = try #require(h.model.calls.first)
        h.model.blindTransfer(liveCall, to: "297778899")
        #expect(await waitApp { await h.mock.blindTransfers.count == 1 })
        let xfer = try #require(await h.mock.blindTransfers.last)
        #expect(xfer.uri == "sip:00297778899@pbx.example.com" && xfer.display == "297778899")
        #expect(await waitApp { h.model.calls.isEmpty })

        let logged = try #require(h.model.callLog.first { $0.remoteNumber == "+375291112233" })
        #expect(h.model.lastDialedNumber == "+375291112233")

        // Redial from empty dial field & callBack from Call Log must prefix ONCE (never 0000375...).
        h.model.dialText = ""
        h.model.placeCallFromField()
        #expect(await waitApp { await h.mock.dialedCalls.count == 4 && !h.model.calls.isEmpty })
        let redial = try #require(await h.mock.dialedCalls.last)
        #expect(redial.uri == "sip:00375291112233@pbx.example.com" && redial.display == "+375291112233")
        h.model.hangup(redial.id)
        #expect(await waitApp { h.model.calls.isEmpty })

        h.model.callBack(logged)
        #expect(await waitApp { await h.mock.dialedCalls.count == 5 && !h.model.calls.isEmpty })
        let callback = try #require(await h.mock.dialedCalls.last)
        #expect(callback.uri == "sip:00375291112233@pbx.example.com" && callback.display == "+375291112233")
        h.model.hangup(callback.id)
        #expect(await waitApp { h.model.calls.isEmpty })

        // 4. Conference quick-key dial during an established call applies dialingPrefix.
        await h.mock.simulateIncoming(name: "Caller", number: "101", account: office.id)
        #expect(await waitApp { h.model.incomingCall != nil })
        let incoming = try #require(h.model.incomingCall)
        h.model.answer(incoming.id)
        #expect(await waitApp { h.model.activeCall?.isEstablished == true })
        h.model.pressQuickKey(confKey)
        #expect(await waitApp { await h.mock.dialedCalls.count == 6 })
        let confDial = try #require(await h.mock.dialedCalls.last)
        #expect(confDial.uri == "sip:002005@pbx.example.com" && confDial.display == "2005")
        await h.mock.hangupAll()
        #expect(await waitApp { h.model.calls.isEmpty })

        // 5. Outgoing SIP MESSAGE (`sendNew` and `send`) sends prefixed URI while keeping clean conversation number.
        let convID = try #require(h.model.sendNew(text: "Hello", to: "+375291112233", name: nil))
        #expect(await waitApp { await h.mock.sentMessageURIs.count == 1 })
        let msg1 = try #require(await h.mock.sentMessageURIs.first)
        #expect(msg1.uri == "sip:00375291112233@pbx.example.com" && msg1.display == "+375291112233")
        let conv = try #require(h.model.conversation(convID))
        #expect(conv.remoteNumber == "+375291112233" && conv.remoteURI == "sip:+375291112233@pbx.example.com")

        #expect(h.model.send(text: "Follow-up", in: convID))
        #expect(await waitApp { await h.mock.sentMessageURIs.count == 2 })
        let msg2 = try #require(await h.mock.sentMessageURIs.last)
        #expect(msg2.uri == "sip:00375291112233@pbx.example.com" && msg2.display == "+375291112233")

        await h.tearDown()
    }

    @Test func urlHandlingTimedDNDAutoAnswerAndStaleRecordingCleanup() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let earlyMorning = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 2, minute: 15))!
        let afternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 14, minute: 15))!
        #expect(AppModel.dndEnd(of: .untilTomorrowMorning, from: earlyMorning, calendar: cal)
                == cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 9, minute: 0)))
        #expect(AppModel.dndEnd(of: .untilTomorrowMorning, from: afternoon, calendar: cal)
                == cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 0)))

        let office = AccountConfig(displayName: "Office", username: "1001", domain: "pbx.example.com",
                                   enabled: true, isDefaultOutgoing: true)
        let recFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("macrosip-rec-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: recFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: recFolder) }

        let h = try AppTestHarness(
            configureSettings: { s in
                // Expired timed DND stored from an earlier run must turn off on `restoreDND()`.
                s.general.doNotDisturb = true
                s.general.doNotDisturbUntil = Date().addingTimeInterval(-60)
                s.recording.folder = recFolder
                s.autoAnswer = AutoAnswerSettings(mode: .all, delaySeconds: 4)
            },
            accounts: [(office, "pw")]
        )
        h.model.restoreDND()
        #expect(!h.model.doNotDisturb && h.model.doNotDisturbUntil == nil)

        h.model.setDND(.minutes(30))
        #expect(h.model.doNotDisturb && (h.model.dndRemainingMinutes() ?? 0) >= 29)
        h.model.setDND(.off)
        #expect(!h.model.doNotDisturb)

        // Stale recording cleanup: removes `.partial.m4a` in recordings folder while preserving finished `.m4a`.
        let partial = recFolder.appendingPathComponent(".2026-12-30.partial.m4a")
        let finished = recFolder.appendingPathComponent("2026-12-30 10.00 Caller (in).m4a")
        try Data("part".utf8).write(to: partial)
        try Data("done".utf8).write(to: finished)
        h.model.cleanUpStaleRecordings()
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(FileManager.default.fileExists(atPath: finished.path))

        await h.start()

        // URL handling: `.fillOnly` populates dialText without placing a call; `.callImmediately` dials.
        h.model.linkOpenMode = .fillOnly
        h.model.handleURL(URL(string: "tel:+375%2029%20111-22-33")!)
        #expect(h.model.dialText == "+375 29 111-22-33")
        #expect(await h.mock.dialedCalls.isEmpty)

        h.model.linkOpenMode = .callImmediately
        h.model.handleURL(URL(string: "sip:302@pbx.example.com")!)
        #expect(await waitApp { await h.mock.dialedCalls.count == 1 })
        let urlCall = try #require(await h.mock.dialedCalls.last)
        #expect(urlCall.uri == "sip:302@pbx.example.com")
        h.model.hangup(urlCall.id)
        #expect(await waitApp { h.model.calls.isEmpty })

        // Auto-answer countdown arms on incoming call and clears cleanly on manual cancel.
        await h.mock.simulateIncoming(name: "Alice", number: "102", account: office.id)
        #expect(await waitApp { h.model.incomingCall != nil })
        let ringing = try #require(h.model.incomingCall)
        #expect(h.model.autoAnswer[ringing.id] != nil)
        h.model.cancelAutoAnswer(ringing.id)
        #expect(h.model.autoAnswer[ringing.id] == nil && h.model.incomingCall?.id == ringing.id)
        h.model.decline(ringing.id)
        #expect(await waitApp { h.model.calls.isEmpty })

        await h.tearDown()
    }
}
