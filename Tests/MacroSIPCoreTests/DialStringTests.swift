import Testing
@testable import MacroSIPCore

@Suite struct DialStringTests {
    func account(_ t: TransportKind = .udp, prefix: String? = nil) -> AccountConfig {
        AccountConfig(displayName: "A", username: "1001", domain: "sip.example.com", transport: t, dialingPrefix: prefix)
    }

    struct Case: Sendable { let input: String; let uri: String?; let display: String? }

    static let cases: [Case] = [
        .init(input: "100", uri: "sip:100@sip.example.com", display: "100"),
        .init(input: "+7 (495) 123-45-67", uri: "sip:+74951234567@sip.example.com", display: "+74951234567"),
        .init(input: "*72", uri: "sip:*72@sip.example.com", display: "*72"),
        .init(input: "sip:bob@host", uri: "sip:bob@host", display: "bob"),
        .init(input: "sips:bob@host:5061", uri: "sips:bob@host:5061", display: "bob"),
        .init(input: "SIP:Upper@Host", uri: "SIP:Upper@Host", display: "Upper"),
        .init(input: "tel:+1-555-0100", uri: "sip:+15550100@sip.example.com", display: "+15550100"),
        .init(input: "bob@host", uri: "sip:bob@host", display: "bob"),
        .init(input: "  100  ", uri: "sip:100@sip.example.com", display: "100"),
        .init(input: "", uri: nil, display: nil),
        .init(input: "abc", uri: nil, display: nil),
    ]

    @Test(arguments: cases) func udp(_ c: Case) {
        let r = DialString.parse(c.input, account: account())
        #expect(r?.uri == c.uri)
        #expect(r?.display == c.display)
    }

    @Test func tcpAddsTransport() {
        #expect(DialString.parse("100", account: account(.tcp))?.uri == "sip:100@sip.example.com;transport=tcp")
        #expect(DialString.parse("bob@host", account: account(.tcp))?.uri == "sip:bob@host;transport=tcp")
    }

    @Test func tlsAddsTransport() {
        #expect(DialString.parse("100", account: account(.tls))?.uri == "sip:100@sip.example.com;transport=tls")
    }

    @Test func existingTransportNotDuplicated() {
        let r = DialString.parse("sip:bob@host;transport=udp", account: account(.tls))
        #expect(r?.uri == "sip:bob@host;transport=udp")
        #expect(r?.display == "bob")
    }

    @Test func dialingPrefixReplacesPlusForTrunkExitAndKeepsCleanDisplay() {
        let acct = account(.tls, prefix: "00")
        // Plain > 3 digits gets the prefix; display keeps the unprefixed normalized number.
        let local = DialString.parse("375 (29) 123-45-67", account: acct)
        #expect(local?.uri == "sip:00375291234567@sip.example.com;transport=tls")
        #expect(local?.display == "375291234567")

        // Leading "+" is replaced when the prefix does not start with "+".
        let intl = DialString.parse("+375 (29) 123-45-67", account: acct)
        #expect(intl?.uri == "sip:00375291234567@sip.example.com;transport=tls")
        #expect(intl?.display == "+375291234567")

        let tel = DialString.parse("tel:+1-555-0100", account: acct)
        #expect(tel?.uri == "sip:0015550100@sip.example.com;transport=tls")
        #expect(tel?.display == "+15550100")

        // Short extensions (<= 3 digits), */# feature codes, and explicit SIP addresses are untouched.
        #expect(DialString.parse("101", account: acct)?.uri == "sip:101@sip.example.com;transport=tls")
        #expect(DialString.parse("+123", account: acct)?.uri == "sip:+123@sip.example.com;transport=tls")
        #expect(DialString.parse("*97", account: acct)?.uri == "sip:*97@sip.example.com;transport=tls")
        #expect(DialString.parse("*72101", account: acct)?.uri == "sip:*72101@sip.example.com;transport=tls")
        #expect(DialString.parse("#31#5551234", account: acct)?.uri == "sip:%2331%235551234@sip.example.com;transport=tls")
        #expect(DialString.parse("sip:5551234@other.example", account: acct)?.uri == "sip:5551234@other.example;transport=tls")
        #expect(DialString.parse("5551234@other.example", account: acct)?.uri == "sip:5551234@other.example;transport=tls")

        // Opt-out (presence/BLF, pickup, voicemail) skips the prefix even for 4+ digit extensions.
        let unprefixed = DialString.parse("1001", account: acct, applyPrefix: false)
        #expect(unprefixed?.uri == "sip:1001@sip.example.com;transport=tls")
        #expect(unprefixed?.display == "1001")
    }

    @Test func countryCodePrefixPreservesExistingE164AndHashIsEscaped() {
        let plusAcct = account(prefix: "+375")
        #expect(DialString.parse("29 123-45-67", account: plusAcct) == DialString(uri: "sip:+375291234567@sip.example.com", display: "291234567"))
        // Already E.164 (starts with "+"): kept as is, even for another country code.
        #expect(DialString.parse("+375 29 123-45-67", account: plusAcct) == DialString(uri: "sip:+375291234567@sip.example.com", display: "+375291234567"))
        #expect(DialString.parse("+48 500 111 222", account: plusAcct) == DialString(uri: "sip:+48500111222@sip.example.com", display: "+48500111222"))

        // Outside-line prefix "9" still prefixes a 7-digit local number starting with 9.
        let trunk9 = account(prefix: "9")
        #expect(DialString.parse("912-3456", account: trunk9) == DialString(uri: "sip:99123456@sip.example.com", display: "9123456"))

        // CLIR / tech prefix containing "#" is percent-escaped in the Request-URI.
        let clir = account(prefix: "*31#")
        #expect(DialString.parse("+375291234567", account: clir) == DialString(uri: "sip:*31%23375291234567@sip.example.com", display: "+375291234567"))

        // Unsafe characters in a hand-edited config are rejected and never injected into the URI.
        var bad = account()
        bad.dialingPrefix = "1@evil.example;"
        #expect(!AccountConfig.isValidDialingPrefix("1@evil.example;"))
        #expect(bad.cleanDialingPrefix == nil)
        #expect(DialString.parse("5551234", account: bad)?.uri == "sip:5551234@sip.example.com")
    }
}
