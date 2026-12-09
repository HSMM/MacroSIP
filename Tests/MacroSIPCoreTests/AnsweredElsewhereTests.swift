import Testing
@testable import MacroSIPCore

@Suite("Calls answered elsewhere (CANCEL with Reason, RFC 3326)")
struct AnsweredElsewhereTests {
    @Test(arguments: [
        #"SIP;cause=200;text="Call completed elsewhere""#,      // Asterisk
        "SIP;cause=200",
        "sip ; cause = 200",
        #"SIP;text="Call completed elsewhere";cause=200"#,
        #"Q.850;cause=16;text="Normal call clearing", SIP;cause=200;text="Call completed elsewhere""#,
        #"SIP;cause=200;text="Answered, elsewhere""#,           // comma inside the quoted text
    ])
    func answeredElsewhere(_ header: String) {
        #expect(SIPReason.answeredElsewhere(header))
    }

    @Test(arguments: [
        "",
        "SIP;cause=487",
        #"Q.850;cause=200"#,                                     // a Q.850 cause, not a SIP status
        #"Q.850;cause=16;text="Normal call clearing""#,
        #"SIP;text="cause=200""#,                                // only inside the text
        "SIP",
        "SIP;cause=abc",
    ])
    func notAnsweredElsewhere(_ header: String) {
        #expect(!SIPReason.answeredElsewhere(header))
    }

    @Test func noHeader() {
        #expect(!SIPReason.answeredElsewhere(nil))
    }

    @Test func callEndsWithAnsweredElsewhereReason() {
        func snap(_ state: InviteState, status: Int, text: String) -> CallSnapshot {
            CallSnapshot(slot: 1, accIndex: 0, isOutgoing: false, state: state, lastStatus: status,
                         lastStatusText: text, remoteInfo: "<sip:1@x>", sipCallID: "c", mediaStatus: .none,
                         confSlot: -1, connectDuration: 0, serial: 9, codec: nil, isSecure: false)
        }
        var rec = CallRecord(serial: 9, accountID: .unknown, direction: .incoming, announced: true)
        // A plain CANCEL (caller hung up) stays a 487.
        #expect(EngineBridge.makeInfo(snap(.disconnected, status: 487, text: "Request Terminated"), rec).state
                == .disconnected(code: 487, reason: "Request Terminated"))
        rec.answeredElsewhere = true
        #expect(Engine.answeredElsewhereReason == "answered elsewhere")
        #expect(EngineBridge.makeInfo(snap(.disconnected, status: 487, text: "Request Terminated"), rec).state
                == .disconnected(code: 487, reason: Engine.answeredElsewhereReason))
        // Only the end of the call carries it.
        #expect(EngineBridge.makeInfo(snap(.early, status: 180, text: "Ringing"), rec).state == .incoming)
    }
}
