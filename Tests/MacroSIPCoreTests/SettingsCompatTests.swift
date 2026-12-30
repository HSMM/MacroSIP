import Foundation
import Testing
@testable import MacroSIPCore

@Suite("Settings and log compatibility")
struct SettingsCompatTests {
    /// Consolidated backward-compatibility and round-trip matrix for AppSettings, GeneralSettings,
    /// AudioSettings, RecordingSettings, NetworkSettings, and CallOptions across historical JSON shapes.
    @Test func appSettingsLegacyDefaultsAndRoundTrip() throws {
        let oldGeneral = try JSONDecoder().decode(
            GeneralSettings.self,
            from: Data(#"{"launchAtLogin":true,"handleURLSchemes":true,"askBeforeCallingFromURL":true,"keepRunningInMenuBar":true,"showDockIcon":false,"doNotDisturb":true}"#.utf8)
        )
        #expect(oldGeneral.launchAtLogin && oldGeneral.doNotDisturb && !oldGeneral.showDockIcon)
        #expect(oldGeneral.presenceStatus == .available && oldGeneral.doNotDisturbUntil == nil)
        #expect(!oldGeneral.bringToFrontOnIncoming && !oldGeneral.messagesEnabled && !oldGeneral.debugMode)
        let wrongMessages = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"messagesEnabled":"yes"}"#.utf8))
        #expect(!wrongMessages.messagesEnabled)

        let minimalApp = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"callLogLimit":50}"#.utf8))
        #expect(minimalApp.callLogLimit == 50)
        #expect(minimalApp.codecOptions.opusFEC && !minimalApp.codecOptions.opusDTX)
        #expect(minimalApp.callOptions == CallOptions())
        #expect(!minimalApp.general.messagesEnabled && !minimalApp.general.debugMode)
        #expect(minimalApp.audio.holdMusic == .builtIn && minimalApp.audio.soundEvents == SoundEventSettings())
        #expect(!minimalApp.recording.noticeTone && minimalApp.recording.noticeToneIntervalSeconds == 15)

        let oldRecording = try JSONDecoder().decode(RecordingSettings.self, from: Data(#"{"recordAllCalls":true}"#.utf8))
        #expect(oldRecording.recordAllCalls && oldRecording.layout == .mono)
        #expect(try JSONDecoder().decode(RecordingSettings.self, from: Data(#"{"noticeTone":true,"noticeToneIntervalSeconds":3}"#.utf8)).noticeToneIntervalSeconds == 5)
        #expect(try JSONDecoder().decode(RecordingSettings.self, from: Data(#"{"noticeToneIntervalSeconds":100}"#.utf8)).noticeToneIntervalSeconds == 60)
        #expect(RecordingSettings(noticeToneIntervalSeconds: 0).noticeToneIntervalSeconds == 5)

        let oldAudio = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"inputDeviceName":"USB Headset","ringtone":{"builtIn":{}}}"#.utf8))
        #expect(oldAudio.inputDeviceName == "USB Headset")
        #expect(oldAudio.ringtoneVolume == 1 && oldAudio.callSpeakerVolume == 1 && oldAudio.callMicrophoneVolume == 1 && oldAudio.followNewDevices)
        let clampedAudio = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"ringtoneVolume":7,"callSpeakerVolume":-3,"callMicrophoneVolume":1.5}"#.utf8))
        #expect(clampedAudio.ringtoneVolume == 1 && clampedAudio.callSpeakerVolume == 0 && clampedAudio.callMicrophoneVolume == 1.5)
        let unknownAudio = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"holdMusic":{"stream":{"_0":"x"}},"soundEvents":"yes"}"#.utf8))
        #expect(unknownAudio.holdMusic == .builtIn && unknownAudio.soundEvents == SoundEventSettings())
        let before26_3Sounds = try JSONDecoder().decode(SoundEventSettings.self, from: Data(#"{"callEvents":true,"voicemail":true}"#.utf8))
        #expect(before26_3Sounds.callEvents && before26_3Sounds.voicemail && !before26_3Sounds.message)

        try withTempDir { dir in
            let store = SettingsStore(directory: dir)
            #expect(store.load() == .default)
            var s = AppSettings.default
            #expect(s.callLogLimit == 1000 && s.general.keepRunningInMenuBar)
            s.general.language = "ru"
            s.general.presenceStatus = .away
            s.general.doNotDisturb = true
            s.general.doNotDisturbUntil = Date(timeIntervalSince1970: 1_800_000_000)
            s.general.bringToFrontOnIncoming = true
            s.general.messagesEnabled = true
            s.general.debugMode = true
            s.audio.inputDeviceName = "Mic"
            s.audio.ringtone = .file(URL(fileURLWithPath: "/tmp/r.wav"))
            s.audio.holdMusic = .off
            s.audio.soundEvents = SoundEventSettings(callEvents: true, keyPress: false, voicemail: true, error: true, message: true)
            s.audio.callSpeakerVolume = 1.4
            s.audio.followNewDevices = false
            s.recording.layout = .stereoSplit
            s.recording.noticeTone = true
            s.recording.noticeToneIntervalSeconds = 30
            s.codecOptions = CodecOptions(opusFEC: false, opusDTX: true)
            s.enabledCodecs.remove("PCMA/8000/1")
            try store.save(s)
            #expect(store.load() == s)
        }
    }

    @Test func networkAndCallOptionsCompatAndRoundTrip() throws {
        let oldNet = #"{"stunServer":"stun.example.com:3478","localPort":5070,"keepAliveSeconds":20,"useICE":true,"echoCancellation":false}"#
        let n = try JSONDecoder().decode(NetworkSettings.self, from: Data(oldNet.utf8))
        #expect(n.stunServer == "stun.example.com:3478" && n.localPort == 5070 && n.keepAliveSeconds == 20)
        #expect(n.useICE && !n.echoCancellation && n.rtpPortStart == 4000 && n.rtpPortCount == 1000)
        #expect(n.useRport && !n.dnsSRV && n.nameserver == nil)
        let noStun = try JSONDecoder().decode(NetworkSettings.self, from: Data(#"{"localPort":0}"#.utf8))
        #expect(noStun.stunServer == nil && noStun.keepAliveSeconds == 15 && noStun.echoCancellation)
        var net = NetworkSettings(rtpPortStart: 20000, rtpPortCount: 200, useRport: false, dnsSRV: true, nameserver: "10.0.0.1")
        net.stunServer = nil
        #expect(try JSONDecoder().decode(NetworkSettings.self, from: JSONEncoder().encode(net)) == net)

        #expect(try JSONDecoder().decode(CallOptions.self, from: Data("{}".utf8))
                == CallOptions(incomingWhileOnCall: .callWaiting, dtmfMethod: .automatic, doNotDisturb: false))
        let unknownOpts = try JSONDecoder().decode(
            CallOptions.self,
            from: Data(#"{"incomingWhileOnCall":"later","dtmfMethod":"inband","denyIncoming":"robots","doNotDisturb":true}"#.utf8)
        )
        #expect(unknownOpts == CallOptions(incomingWhileOnCall: .callWaiting, dtmfMethod: .inband, doNotDisturb: true, denyIncoming: .nobody))

        let opts = CallOptions(incomingWhileOnCall: .busy, dtmfMethod: .sipINFO, denyIncoming: .anonymous, knownNumbers: ["101"])
        let json = String(decoding: try JSONEncoder().encode(opts), as: UTF8.self)
        #expect(json.contains("\"denyIncoming\":\"anonymous\"") && !json.contains("knownNumbers") && !json.contains("101"))
        let decodedOpts = try JSONDecoder().decode(CallOptions.self, from: Data(json.utf8))
        #expect(decodedOpts.incomingWhileOnCall == .busy && decodedOpts.dtmfMethod == .sipINFO)
        #expect(decodedOpts.denyIncoming == .anonymous && decodedOpts.knownNumbers.isEmpty)
    }

    @Test func accountConfigLegacyDefaultsAndRoundTrip() throws {
        let legacy = #"{"id":{"raw":"00000000-0000-0000-0000-000000000001"},"displayName":"Office","username":"1001","domain":"pbx.example.com","transport":"udp","srtp":"disabled","enabled":true,"registerWithServer":true,"isDefaultOutgoing":true,"registrationInterval":300,"publishPresence":false}"#
        let old = try JSONDecoder().decode(AccountConfig.self, from: Data(legacy.utf8))
        #expect(old.verifyTLSCertificate && old.ipProtocol == .auto && old.mwi && old.voicemailNumber == nil && old.dialingPrefix == nil)

        var dict = try #require(JSONSerialization.jsonObject(with: Data(legacy.utf8)) as? [String: Any])
        dict["ipProtocol"] = "ipv5"
        dict["dialingPrefix"] = "1@evil.example"
        let sanitized = try JSONDecoder().decode(AccountConfig.self, from: JSONSerialization.data(withJSONObject: dict))
        #expect(sanitized.ipProtocol == .auto && sanitized.dialingPrefix == nil)

        let cfg = AccountConfig(displayName: "Office", username: "1001", domain: "pbx.example.com",
                                verifyTLSCertificate: false, mwi: false, voicemailNumber: "*97",
                                ipProtocol: .ipv6, dialingPrefix: " 00 ")
        #expect(cfg.dialingPrefix == "00" && cfg.cleanDialingPrefix == "00")
        let roundTrip = try JSONDecoder().decode(AccountConfig.self, from: JSONEncoder().encode(cfg))
        #expect(roundTrip == cfg && !roundTrip.verifyTLSCertificate && roundTrip.ipProtocol == .ipv6)
        #expect(!roundTrip.mwi && roundTrip.voicemailNumber == "*97" && roundTrip.dialingPrefix == "00")
    }

    /// Older files have one built-in ringtone (`{"builtIn":{}}`): it is Classic. The melody is stored inside
    /// `builtIn`, so older builds still read `builtIn` (and `file` keeps its old shape); an unknown melody is
    /// Classic and a broken value leaves the rest of the audio settings alone.
    @Test func ringtoneChoiceDecodesOldAndNewShapes() throws {
        func audio(_ ringtone: String) throws -> AudioSettings {
            try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"inputDeviceName":"Mic","ringtone":\#(ringtone)}"#.utf8))
        }
        #expect(try audio(#"{"builtIn":{}}"#).ringtone == .builtIn(.classic))
        #expect(try audio(#"{"builtIn":{"melody":"soft"}}"#).ringtone == .builtIn(.soft))
        #expect(try audio(#"{"builtIn":{"melody":"chimes"}}"#).ringtone == .builtIn(.classic))
        #expect(try audio(#"{"file":{"_0":"file:\/\/\/tmp\/r.m4a"}}"#).ringtone == .file(URL(fileURLWithPath: "/tmp/r.m4a")))
        let broken = try audio(#"{"file":{"_0":42}}"#)
        #expect(broken.ringtone == .builtIn(.classic) && broken.inputDeviceName == "Mic")
        #expect(try audio(#""classic""#).ringtone == .builtIn(.classic))
        #expect(try JSONDecoder().decode(AudioSettings.self, from: Data("{}".utf8)).ringtone == .builtIn(.classic))
        #expect(AudioSettings().ringtone == .builtIn(.classic) && RingtoneChoice.default == .builtIn(.classic))

        for choice in [RingtoneChoice.builtIn(.digital), .builtIn(.classic), .file(URL(fileURLWithPath: "/tmp/r.aiff"))] {
            var s = AppSettings()
            s.audio.ringtone = choice
            let data = try JSONEncoder().encode(s)
            #expect(try JSONDecoder().decode(AppSettings.self, from: data).audio.ringtone == choice)
        }
        let digital = try JSONEncoder().encode(RingtoneChoice.builtIn(.digital))
        #expect(String(decoding: digital, as: UTF8.self) == #"{"builtIn":{"melody":"digital"}}"#)

        enum OldChoice: Codable, Equatable { case builtIn, file(URL) }
        #expect(try JSONDecoder().decode(OldChoice.self, from: digital) == .builtIn)
        let file = try JSONEncoder().encode(RingtoneChoice.file(URL(fileURLWithPath: "/tmp/r.aiff")))
        #expect(try JSONDecoder().decode(OldChoice.self, from: file) == .file(URL(fileURLWithPath: "/tmp/r.aiff")))
    }

    @Test func callLogEntryLegacyFieldsAndRecordingLinks() throws {
        let url = URL(fileURLWithPath: "/tmp/2026-10-10 14.52 Alesia (in).m4a")
        let entry = CallLogEntry(direction: .missed, remoteNumber: "100", accountID: AccountID(),
                                 note: "Rejected: call limit", recordingURL: url)
        let data = try JSONEncoder().encode(entry)
        let full = try JSONDecoder().decode(CallLogEntry.self, from: data)
        #expect(full.note == "Rejected: call limit" && full.recordingURL == url)

        var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj["note"] = nil
        obj["recordingURL"] = nil
        let stripped = try JSONDecoder().decode(CallLogEntry.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(stripped.note == nil && stripped.recordingURL == nil)

        try withTempDir { dir in
            let store = CallLogStore(directory: dir)
            let saved = try store.append(CallLogEntry(direction: .outgoing, remoteNumber: "1", accountID: AccountID()))
            try store.setRecording(url, for: saved.id)
            #expect(store.all().first?.recordingURL == url)
            try store.setRecording(nil, for: saved.id)
            #expect(store.all().first?.recordingURL == nil)
        }
    }

    @Test func recordingFileNamesParseAndMatchEntries() throws {
        let tz = TimeZone(identifier: "Europe/Moscow")!
        let date = Date(timeIntervalSince1970: 1_791_643_920)
        let name = RecordingFileName.make(date: date, remote: "Alesia Kazlouskaya", direction: .outgoing, timeZone: tz)
        let p = try #require(RecordingFileName.parse(name, timeZone: tz))
        #expect(p.remote == "Alesia Kazlouskaya" && p.direction == .outgoing && abs(p.date.timeIntervalSince(date)) < 60)
        let secondParsed = try #require(RecordingFileName.parse("2026-10-10 14.52 Bob (in) 2.m4a", timeZone: tz))
        #expect(secondParsed.remote == "Bob" && secondParsed.direction == .incoming)
        #expect(RecordingFileName.parse("notes.m4a") == nil && RecordingFileName.parse("2026-10-10 14.52 Bob.m4a") == nil)

        let localTZ = TimeZone.current
        let start = Date(timeIntervalSince1970: 1_791_643_800)
        let entry = CallLogEntry(direction: .incoming, remoteNumber: "102", remoteDisplayName: "Alesia", accountID: AccountID(),
                                 startedAt: start, duration: 240)
        func file(_ offset: TimeInterval, _ remote: String, _ dir: CallDirection) -> URL {
            URL(fileURLWithPath: "/r/" + RecordingFileName.make(date: start.addingTimeInterval(offset), remote: remote, direction: dir, timeZone: localTZ))
        }
        let right = file(60, "Alesia", .incoming)
        let files = [file(60, "Alesia", .outgoing), file(600, "Alesia", .incoming), file(30, "Someone", .incoming), right]
        #expect(RecordingFileName.Index(files: files, timeZone: localTZ).match(entry, name: "Alesia") == right)
        #expect(RecordingFileName.Index(files: [files[0], files[1]], timeZone: localTZ).match(entry, name: "Alesia") == nil)
        #expect(RecordingFileName.Index(files: [files[2]], timeZone: localTZ).match(entry, name: "Alesia") == nil)

        let second = CallLogEntry(direction: .incoming, remoteNumber: "102", remoteDisplayName: "Alesia", accountID: AccountID(),
                                  startedAt: start.addingTimeInterval(60), duration: 120)
        let early = file(0, "Alesia", .incoming)
        let both = RecordingFileName.Index(files: [early, right], timeZone: localTZ)
            .assign([(entry, "Alesia"), (second, "Alesia")])
        #expect(both[entry.id] == early && both[second.id] == right)
        let missed = CallLogEntry(direction: .missed, remoteNumber: "102", accountID: AccountID(), startedAt: start)
        #expect(RecordingFileName.Index(files: [file(0, "Alesia", .incoming)], timeZone: localTZ).match(missed, name: "Alesia") != nil)
    }
}
