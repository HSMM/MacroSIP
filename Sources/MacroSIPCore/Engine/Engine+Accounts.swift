internal import CPJSUA
import Foundation

extension Engine {
    /// Adds the account to pjsua and registers it when `cfg.registers`. Atomic: if the
    /// account cannot be added or its registration cannot be started, nothing remains.
    public func addAccount(_ cfg: AccountConfig, password: String) throws {
        try requireStarted()
        guard accounts[cfg.id] == nil else {
            throw EngineError.invalidArgument("account \(cfg.id.raw) is already added")
        }
        let (family, lookupStarted) = try decideFamily(cfg)
        let settings = try accountSettings(cfg, password: password, family: family)
        var index = PJ.invalidID
        try AccountMapping.withPJConfig(settings) { p in
            // Never register inside pjsua_acc_add: the callbacks need the index mapping first.
            p.pointee.register_on_acc_add = 0
            try PJ.check(pjsua_acc_add(p, cfg.isDefaultOutgoing ? 1 : 0, &index), "pjsua_acc_add")
        }
        accounts[cfg.id] = AccountEntry(index: index, config: cfg, password: password, family: family,
                                        wantsRegistration: cfg.registers)
        logFamily(cfg, family)
        bridge.setAccount(index, cfg.id, registrationInterval: cfg.registrationInterval,
                          proxy: SignallingSource.proxy(cfg.outboundProxy, transport: cfg.transport))
        bridge.setWantsRegistration(index, cfg.registers)
        bridge.setRegistration(cfg.id, .unregistered, force: true)
        warnIfUnverifiedTLS(cfg)
        // pjsua starts accounts offline; the first PUBLISH (after registering) says available.
        if cfg.publishPresence {
            do { try applyPresence(.available, index: index) } catch { PJ.warn(error, "initial presence") }
        }
        guard cfg.registers else { return }
        if lookupStarted {
            // The family depends on a lookup that is running: the first REGISTER waits for it
            // (`reconcileFamilies`, at most `lookupWait`), so it goes out over the right family.
            accounts[cfg.id]?.registerDeadline = .now + Engine.lookupWait
            bridge.setRegistration(cfg.id, .registering)
            return
        }
        do {
            try applyRegistration(cfg.id, true)
        } catch {
            PJ.warn(pjsua_acc_del(index), "remove account after failed registration start")
            bridge.removeAccount(index)
            accounts[cfg.id] = nil
            throw error
        }
    }

    /// `password == nil` keeps the current one. The new configuration is always applied;
    /// a failing un-REGISTER of the old one is only logged. Re-registers when `cfg.registers`.
    /// IP family (docs/ENGINE.md "IPv6"): another server is configured over its own family at once (no
    /// binding of this account there to remove); a changed IP protocol for the same server becomes a
    /// desired family that `reconcileFamilies` moves the account to; anything else keeps the family,
    /// including one Auto fell back to. A family without a transport for the account's kind throws
    /// `.transportUnavailable`.
    public func updateAccount(_ cfg: AccountConfig, password: String?) throws {
        try requireStarted()
        guard var entry = accounts[cfg.id] else { throw EngineError.unknownAccount(cfg.id) }
        let pw = password ?? entry.password
        let old = entry.config
        let serverChanged = old.registrarURI != cfg.registrarURI || old.outboundProxy != cfg.outboundProxy
            || old.transport != cfg.transport
        let protocolChanged = old.ipProtocol != cfg.ipProtocol
        var family = entry.family
        var lookupStarted = false
        entry.generation &+= 1
        if serverChanged || protocolChanged {
            entry.familySticky = false
            entry.familyFallbackTried = false
            entry.fallbackWaitsForLookup = false
            let decided = try decideFamily(cfg, provisional: serverChanged ? nil : entry.family)
            guard transports.id(for: cfg, family: decided.family) != nil else {
                throw EngineError.transportUnavailable(cfg.transport, ipv6: decided.family == .ipv6)
            }
            lookupStarted = decided.lookupStarted
            if serverChanged && !accountHasCalls(entry.index) {
                family = decided.family
                entry.desired = nil
            } else {
                entry.desired = decided.family == entry.family ? nil
                    : FamilyDesire(family: decided.family, reason: "settings changed", generation: entry.generation)
            }
        } else {
            entry.desired?.generation = entry.generation
        }
        let settings = try accountSettings(cfg, password: pw, family: family)
        let familyChanged = family != entry.family
        // New settings start a new series of attempts.
        cancelRegistrationRetry(cfg.id)
        bridge.resetRetryAttempts(cfg.id)
        // The registrar holds a binding on this server (a move must un-REGISTER it).
        let hadBinding = !serverChanged && hasBinding(entry)
        entry.wantsRegistration = cfg.registers
        accounts[cfg.id]?.wantsRegistration = cfg.registers
        bridge.setWantsRegistration(entry.index, cfg.registers)
        if !cfg.registers && bridge.registration(of: cfg.id) != .unregistered {
            do {
                try applyRegistration(cfg.id, false)
            } catch {
                PJ.warn(error, "unregister before modifying account")
            }
        }
        try AccountMapping.withPJConfig(settings) { p in
            // We decide about (re-)registration below, not pjsua_acc_modify.
            p.pointee.disable_reg_on_modify = 1
            try PJ.check(pjsua_acc_modify(entry.index, p), "pjsua_acc_modify")
        }
        cpjsua_acc_set_sdp_nat_rewrite(entry.index, settings.sdpNATRewrite ? 1 : 0)   // not copied by modify
        // New credentials (among others) make pjsua drop the registration session without un-REGISTER.
        let sessionDropped = dropPendingIfSessionGone(entry)
        if familyChanged { cpjsua_acc_end_mwi_after_move(entry.index) }
        if cfg.isDefaultOutgoing {
            PJ.warn(pjsua_acc_set_default(entry.index), "set default account")
        }
        if familyChanged || protocolChanged { logFamily(cfg, entry.desired?.family ?? family) }
        entry.config = cfg
        entry.password = pw
        entry.family = family
        entry.moveUnregisterSent = nil
        entry.registerDeadline = nil
        accounts[cfg.id] = entry
        bridge.setAccount(entry.index, cfg.id, registrationInterval: cfg.registrationInterval,
                          proxy: SignallingSource.proxy(cfg.outboundProxy, transport: cfg.transport),
                          generation: entry.generation)
        // Another server: trust its INVITEs only after it accepted a REGISTER.
        if serverChanged || familyChanged { bridge.setRegistrarSource(entry.index, nil) }
        warnIfUnverifiedTLS(cfg)
        // Switching publishing off makes pjsua un-PUBLISH and go offline; switching it back
        // on must not publish "offline": re-apply the last status.
        if cfg.publishPresence {
            do { try applyPresence(entry.presence, index: entry.index) } catch { PJ.warn(error, "presence") }
        }
        // A SUBSCRIBE that failed with the old settings would wait 300 s for pjsua's retry; on another
        // transport every subscription is made anew.
        if familyChanged { resubscribePresence(accountIndex: entry.index) }
        refreshPresenceSubscriptions(accountIndex: entry.index)
        guard cfg.registers else { return }
        if hadBinding && sessionDropped {
            // The binding is still at the registrar: renew it where the account is, so a move can
            // un-REGISTER it before it registers on the other family.
            try applyRegistration(cfg.id, true)
        } else if lookupStarted {
            accounts[cfg.id]?.registerDeadline = .now + Engine.lookupWait
            if !hasBinding(entry) { bridge.setRegistration(cfg.id, .registering) }
        } else if entry.desired != nil && !accountHasCalls(entry.index) {
            // The reconciler un-REGISTERs the binding on this family and registers on the other one.
            reconcileFamilies()
        } else {
            try applyRegistration(cfg.id, true)
        }
    }

    /// Hangs up the account's calls, unregisters and deletes it.
    public func removeAccount(_ id: AccountID) throws {
        try requireStarted()
        guard let entry = accounts[id] else { throw EngineError.unknownAccount(id) }
        for slot in CallSnapshot.allSlots() {
            if let snap = CallSnapshot.read(slot), snap.accIndex == entry.index, snap.state != .disconnected {
                PJ.warn(pjsua_call_hangup(slot, 0, nil, nil), "hang up call \(slot) of removed account")
            }
        }
        try PJ.check(pjsua_acc_del(entry.index), "pjsua_acc_del")
        accounts[id] = nil
        cancelRegistrationRetry(id)
        bridge.removeAccount(entry.index)
    }

    /// Switching off never fails because of the registration's own state: nothing to
    /// unregister counts as done, and a REGISTER in flight is unregistered once it completes.
    public func setRegistered(_ id: AccountID, _ on: Bool) throws {
        try requireStarted()
        guard let entry = accounts[id] else { throw EngineError.unknownAccount(id) }
        accounts[id]?.wantsRegistration = on
        bridge.setWantsRegistration(entry.index, on)
        if on { bridge.resetRetryAttempts(id) }     // explicit request: a fresh series
        if !on && bridge.registration(of: id) == .unregistered && bridge.pendingRegistration(id) == nil {
            cancelRegistrationRetry(id)
            return
        }
        try applyRegistration(id, on)
    }

    public func registrationState(of id: AccountID) -> RegistrationState {
        bridge.registration(of: id)
    }

    // MARK: internals

    func accountSettings(_ cfg: AccountConfig, password: String, family: IPFamily) throws -> PJAccountSettings {
        let settings = try AccountMapping.settings(for: cfg, password: password, network: network,
                                                   transports: transports, bindAddress: bindAddress, family: family)
        // pjsua_acc_add does not validate reg_uri; a bad one would only fail later.
        try verifyURI(settings.idURI, "account URI")
        try verifyURI(settings.regURI, "registrar")
        for proxy in settings.proxies { try verifyURI(proxy, "outbound proxy") }
        return settings
    }

    private func verifyURI(_ uri: String, _ what: String) throws {
        guard pjsua_verify_sip_url(uri) == PJ.success else {
            throw EngineError.invalidArgument("\(what) \"\(uri)\" is not a valid SIP URI")
        }
    }

    private func warnIfUnverifiedTLS(_ cfg: AccountConfig) {
        guard cfg.transport == .tls, !cfg.verifyTLSCertificate else { return }
        let text = "account \(cfg.uri): TLS server certificate verification is OFF (user setting)"
        bridge.engineLogger.notice("\(text, privacy: .public)")
        emit(.log(level: 2, "engine: \(text)"))
    }

    /// One pjsua_acc_set_registration with PJSIP's busy/no-registration cases handled.
    /// `retrying`: a backoff retry; a synchronous failure is left to the caller (it becomes
    /// the next `.reconnecting` attempt instead of `.failed`).
    func applyRegistration(_ id: AccountID, _ on: Bool, retrying: Bool = false) throws {
        guard let entry = accounts[id] else { throw EngineError.unknownAccount(id) }
        cancelRegistrationRetry(id)          // this request supersedes a scheduled retry
        if !on { bridge.resetRetryAttempts(id) }
        // Avoid calling pjsua_acc_set_registration while a REGISTER transaction is already in
        // flight (which logs PJSIP_EBUSY). Double-check after recording pendingRegistration so a
        // transaction finishing on a PJSIP thread cannot leave the request stranded or duplicated.
        if cpjsua_acc_reg_busy(entry.index) != 0 {
            bridge.setPendingRegistration(id, on)
            if cpjsua_acc_reg_busy(entry.index) != 0 {
                showPendingRegistration(id, on)
                return
            }
            if bridge.takePendingRegistration(id) == nil { return }
        }
        let before = bridge.registration(of: id)
        let status = pjsua_acc_set_registration(entry.index, on ? 1 : 0)
        if on, status != PJ.success, case .reconnecting = bridge.registration(of: id),
           bridge.registration(of: id) != before {
            // The REGISTER could not even be sent (no network: DNS or sendto fails at once)
            // and pjsua already reported it through on_reg_state2, which classified it as
            // temporary and scheduled the retry. Not an error of this call: the account stays.
            bridge.setPendingRegistration(id, nil)
            return
        }
        if status == PJ.success {
            bridge.setPendingRegistration(id, nil)   // the latest request wins
            if !on { bridge.setRegistration(id, .unregistered) }
            return
        }
        if status == cpjsua_err_sip_busy() || status == cpjsua_err_pj_busy() {
            // A REGISTER transaction started between the busy check and the call; repeat the
            // request when it completes (pjOnRegState2). Show the intent now.
            bridge.setPendingRegistration(id, on)
            showPendingRegistration(id, on)
            return
        }
        if !on && status == cpjsua_err_invalid_op() {
            // No registration to remove: PJSIP drops it after a failed REGISTER. The
            // auto-retry timer was cancelled by the same call.
            bridge.setPendingRegistration(id, nil)
            bridge.setRegistration(id, .unregistered)
            return
        }
        if on && !retrying {
            bridge.setRegistration(id, .failed(code: 0, reason: PJ.errorText(status)))
        }
        throw PJ.error(status, on ? "register" : "unregister")
    }

    private func showPendingRegistration(_ id: AccountID, _ on: Bool) {
        if on {
            bridge.showRegistering(id)
        } else {
            bridge.setRegistration(id, .unregistered)
        }
    }

    /// Called (asynchronously) when the transaction that made PJSIP answer EBUSY completed.
    func applyPendingRegistration(_ id: AccountID, _ on: Bool) {
        guard isStarted, PJ.registerThread(), accounts[id] != nil else { return }
        do {
            try applyRegistration(id, on)
        } catch {
            PJ.warn(error, on ? "register (deferred)" : "unregister (deferred)")
        }
    }
}
