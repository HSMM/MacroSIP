internal import CPJSUA
import Foundation

extension Engine {
    public func makeCall(to dial: DialString, from account: AccountID, callerName: String = "") throws -> CallID {
        try requireStarted()
        guard let entry = accounts[account] else { throw EngineError.unknownAccount(account) }
        guard Int(cpjsua_active_call_count()) < Engine.maxConcurrentCalls else {
            throw EngineError.tooManyCalls(limit: Engine.maxConcurrentCalls)
        }
        let name = callerName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            throw EngineError.invalidArgument("Invalid character in caller display name")
        }
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let localURI = name.isEmpty ? "" : "\"\(escaped)\" <\(entry.config.uri)>"
        let cleanDisplay = dial.display.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? dial.display
        let serial = bridge.allocateSerial(dialedNumber: cleanDisplay)
        var slot = PJ.invalidID
        do {
            try PJ.check(cpjsua_call_make(entry.index, dial.uri, localURI, serial, &slot), "call \(dial.uri)")
        } catch {
            bridge.clearOutgoingNumber(serial)
            throw error
        }
        return CallID(raw: slot, serial: serial)
    }

    public func answer(_ id: CallID) throws {
        let slot = try liveSlot(id)
        try PJ.check(cpjsua_call_answer(slot, 200), "answer")
        reconcileTones()
    }

    public func reject(_ id: CallID, code: Int = 486) throws {
        guard (300...699).contains(code) else { throw EngineError.invalidArgument("reject code \(code)") }
        let slot = try liveSlot(id)
        try PJ.check(pjsua_call_hangup(slot, UInt32(code), nil, nil), "reject")
        reconcileTones()
    }

    public func hangup(_ id: CallID) throws {
        let slot = try liveSlot(id)
        try PJ.check(pjsua_call_hangup(slot, 0, nil, nil), "hangup")
        reconcileTones()
    }

    public func hangupAll() {
        guard isStarted, PJ.registerThread() else { return }
        pjsua_call_hangup_all()
        reconcileTones()
    }

    /// Local hold (re-INVITE sendonly) or resume (re-INVITE with PJSUA_CALL_UNHOLD).
    /// Holding one call does not resume another; the UI decides.
    /// A request that meets a re-INVITE still in flight (a quick hold -> resume, or the
    /// remote's re-INVITE) does not fail: it is remembered (the latest one wins) and sent
    /// once that transaction is over. `isOnHold` shows the request at once; `.callChanged`
    /// follows the media state until the last request is applied.
    public func setHold(_ id: CallID, _ on: Bool) throws {
        let slot = try liveSlot(id)
        pendingHolds[id] = nil
        let status = requestHold(slot, on)
        if status != PJ.success {
            guard isInviteBusy(status, slot) else { throw PJ.error(status, on ? "hold" : "unhold") }
            pendingHolds[id] = PendingHold(on: on, since: Date())
            emit(.log(level: 4, "engine: call \(id): \(on ? "hold" : "resume") waits for the re-INVITE in progress"))
            scheduleHoldRetry()
        }
        try updateRecord(id) { $0.localHold = on }
    }

    /// Disconnects (or reconnects) the microphone from the call's conference port.
    public func setMute(_ id: CallID, _ on: Bool) throws {
        _ = try liveSlot(id)
        try updateRecord(id) { $0.isMuted = on }
    }

    /// Sends digits with `CallOptions.dtmfMethod` (read on every call): `.automatic` = RFC 2833
    /// telephone-events, SIP INFO when the remote did not offer telephone-event; `.rfc2833` =
    /// RFC 2833 or `.unsupported`; `.sipINFO` = one INFO per digit; `.inband` = DTMF tones
    /// (100 ms on, 50 ms off) mixed into what the call sends. At most 32 digits may wait.
    public func sendDTMF(_ id: CallID, _ digits: String) throws {
        let allowed = Set("0123456789*#ABCDabcd")
        guard !digits.isEmpty, digits.allSatisfy({ allowed.contains($0) }) else {
            throw EngineError.invalidArgument("DTMF digits \"\(digits)\"")
        }
        let slot = try liveSlot(id)
        let method = callOptions.dtmfMethod
        let mode: Int32
        switch method {
        case .inband:
            try sendInbandDTMF(id, slot: slot, digits)
            return
        case .automatic: mode = CPJSUA_DTMF_AUTO
        case .rfc2833: mode = CPJSUA_DTMF_RFC2833
        case .sipINFO: mode = CPJSUA_DTMF_SIP_INFO
        }
        var usedInfo: Int32 = 0
        let status = cpjsua_call_send_dtmf2(slot, digits, mode, &usedInfo)
        if method == .rfc2833 && status == cpjsua_err_no_rfc2833() {
            throw EngineError.unsupported("RFC 2833 DTMF: the remote did not offer telephone-event")
        }
        try PJ.check(status, "DTMF")
        if usedInfo != 0 && method == .automatic {
            bridge.engineLogger.info("call \(slot): DTMF sent with SIP INFO (no RFC 2833 at remote)")
        }
    }

    public func blindTransfer(_ id: CallID, to dial: DialString) throws {
        let slot = try liveSlot(id)
        let arena = CStringArena()
        var dest = arena.pj(dial.uri)
        try withExtendedLifetime(arena) {
            try PJ.check(pjsua_call_xfer(slot, &dest, nil), "transfer to \(dial.uri)")
        }
    }

    /// REFER with Replaces: the party on `id` is connected to the party on `other`.
    public func attendedTransfer(_ id: CallID, replacing other: CallID) throws {
        let slot = try liveSlot(id)
        let otherSlot = try liveSlot(other)
        try PJ.check(pjsua_call_xfer_replaces(slot, otherSlot, UInt32(PJSUA_XFER_NO_REQUIRE_REPLACES), nil),
                     "attended transfer")
    }

    /// Every live, known call (disconnected ones excluded), in pjsua slot order (not by age).
    public func calls() -> [CallInfo] {
        guard isStarted, PJ.registerThread() else { return [] }
        return CallSnapshot.allSlots().compactMap { slot in
            guard let snap = CallSnapshot.read(slot), snap.state != .disconnected else { return nil }
            return bridge.updateCall(snap, mode: .updateOnly)?.0
        }
    }

    /// RTP counters of the call's audio stream.
    public func mediaStats(_ id: CallID) throws -> CallMediaStats {
        let slot = try liveSlot(id)
        var st = cpjsua_rtp_stat()
        try PJ.check(cpjsua_call_rtp_stat(slot, &st), "stream statistics")
        return CallMediaStats(
            rxPackets: Int(st.rx_packets),
            txPackets: Int(st.tx_packets),
            rxLost: Int(st.rx_lost),
            rxJitterMs: Double(st.rx_jitter_usec_mean) / 1000,
            rttMs: Double(st.rtt_usec_mean) / 1000
        )
    }

    // MARK: internals

    /// Validates that `id` still names the same live call and returns its pjsua slot.
    func liveSlot(_ id: CallID) throws -> pjsua_call_id {
        try requireStarted()
        guard id.raw >= 0, id.raw < Int32(pjsua_call_get_max_count()),
              pjsua_call_is_active(id.raw) != 0,
              let snap = CallSnapshot.read(id.raw),
              (bridge.record(id.raw)?.serial ?? snap.serial) == id.serial
        else { throw EngineError.noSuchCall(id) }
        return id.raw
    }

    /// Changes the call's record and announces it. Never creates a record: if the call
    /// ended meanwhile, nothing is emitted and `.noSuchCall` is thrown. Rewires the
    /// conference bridge unless `reconcile` is false (the caller does it once at the end).
    func updateRecord(_ id: CallID, reconcile: Bool = true,
                      _ change: @escaping @Sendable (inout CallRecord) -> Void) throws {
        guard let snap = CallSnapshot.read(id.raw), snap.serial == id.serial,
              bridge.updateCall(snap, mode: .updateOnly, mutate: change, event: { info, rec in
                  rec.announced ? .callChanged(info) : nil
              }) != nil
        else { throw EngineError.noSuchCall(id) }
        if reconcile { reconcileMedia() }
    }

    // Follow-up work scheduled by the callbacks (asynchronously, see EngineBridge).

    func handleCallStateChanged() {
        reconcileTones()
        finishEndedCalls()
        retryPendingHolds()
    }

    func handleMediaStateChanged(_ slot: pjsua_call_id) {
        reconcileMedia()
        reconcileTones()
        retryPendingHolds()
    }

    // MARK: deferred hold / resume

    struct PendingHold {
        var on: Bool
        var since: Date
    }

    /// How long a deferred hold/resume keeps waiting for the transaction in flight
    /// (an unanswered re-INVITE times out after 32 s).
    static let pendingHoldTimeout: TimeInterval = 40

    func requestHold(_ slot: pjsua_call_id, _ on: Bool) -> pj_status_t {
        on ? pjsua_call_set_hold2(slot, 0, nil) : cpjsua_call_unhold(slot)
    }

    /// PJSIP refuses a re-INVITE while another INVITE transaction (ours or the remote's) or
    /// a media change is in progress: PJ_EINVALIDOP from pjsip_inv_reinvite, sometimes
    /// PJSIP_EBUSY / PJSIP_ESESSIONSTATE. Only a confirmed call can be waited for.
    func isInviteBusy(_ status: pj_status_t, _ slot: pjsua_call_id) -> Bool {
        guard status == cpjsua_err_invalid_op() || status == cpjsua_err_sip_busy()
                || status == cpjsua_err_pj_busy() || status == cpjsua_err_session_state() else { return false }
        return CallSnapshot.read(slot)?.state == .confirmed
    }

    /// Sends the remembered hold/resume requests whose call is free again. Every request is
    /// sent as asked (even when the media already looks right: a re-INVITE of ours may still
    /// be on its way and would flip it), so a hold -> resume -> hold ends held.
    func retryPendingHolds() {
        guard isStarted, !pendingHolds.isEmpty, PJ.registerThread() else { return }
        for (id, pending) in pendingHolds {
            guard let slot = try? liveSlot(id) else {
                pendingHolds[id] = nil          // the call ended
                continue
            }
            let status = requestHold(slot, pending.on)
            if status == PJ.success {
                pendingHolds[id] = nil
                _ = try? updateRecord(id) { $0.localHold = pending.on }
            } else if !isInviteBusy(status, slot) || Date().timeIntervalSince(pending.since) > Engine.pendingHoldTimeout {
                pendingHolds[id] = nil
                PJ.warn(status, "call \(id): deferred \(pending.on ? "hold" : "resume")")
                // Show what the media really is instead of the request that could not be sent.
                let held = CallSnapshot.read(slot)?.mediaStatus == .localHold
                _ = try? updateRecord(id) { $0.localHold = held }
            }
        }
        if !pendingHolds.isEmpty { scheduleHoldRetry() }
    }

    /// Fallback when no callback follows (e.g. the transaction in flight failed): retry
    /// every 250 ms while anything is pending.
    func scheduleHoldRetry() {
        guard !holdRetryScheduled else { return }
        holdRetryScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.holdRetryFired()
        }
    }

    private func holdRetryFired() {
        holdRetryScheduled = false
        retryPendingHolds()
    }

    func handleTransferSucceeded(_ id: CallID) {
        guard let slot = try? liveSlot(id) else { return }
        PJ.warn(pjsua_call_hangup(slot, 0, nil, nil), "hang up transferred call \(slot)")
    }
}
