# Roadmap

Versions are `YY.MINOR.PATCH` (see [ADR 0010](adr/0010-versioning.md)); the first release is 26.0.0.

## 26.0 (released 2026-10-14)

Shipped in `26.0.0`:

Accounts and network:

- Accounts: several at once, UDP/TCP/TLS with certificate verification, SRTP, STUN, ICE, outgoing-only accounts, per-account on/off in the account pop-up; search and a status summary for many accounts.
- Account editor: only name, server, username, password and Enabled visible; everything else under a collapsed Advanced group.
- Network pane: RTP port range, rport, DNS SRV with a custom nameserver.
- Network resilience: immediate re-registration on network change, wake and reconnect with backoff; calls survive an IP change through a re-INVITE; "No network" and "Reconnecting…" states in the status bar and the call panel.

Calls:

- Up to four calls, hold (with music for the caller: built-in melody, your own file, or off), mute, DTMF (RFC 2833 with SIP INFO fallback), blind and attended transfer, local conference; merge that includes held calls.
- Call recording to M4A (mono, or stereo with you on the left and the caller on the right); playback from the call log; an optional notice tone every N seconds that both sides hear.
- Auto-answer with `Call-Info: answer-after` from your own PBX.
- Call options: single-call mode (a second incoming call gets 486 Busy while you are on a call), or call waiting with a short tone in the earpiece, or the window only (one three-way setting).
- DTMF method: automatic (RFC 2833, then SIP INFO), RFC 2833 only, SIP INFO only, in-band.
- Bring the main window to the front on an incoming call (switch).
- Deny incoming: everyone, callers not in Contacts, anonymous callers.
- Do Not Disturb, also timed (30 min, 1 h, until tomorrow 9:00).

Audio and codecs:

- Call-quality indicator from RTCP (loss, jitter, RTT, MOS estimate) with a "poor connection" notice.
- Speaker and microphone volume per call; ringtone volume.
- Opus packet-loss correction (FEC) and silence suppression (DTX) switches.
- Automatic switch to a headset when it is connected, and back when it is removed; USB headset buttons (answer, hang up, mute, redial) with indicator lights.
- Audio test (tone on the chosen speaker, microphone meter); sound events for connected and ended calls, dial pad keys, new voicemail and errors.
- System voice processing (noise suppression, automatic gain) through VoiceProcessingIO with the default devices; a chosen non-default device uses the built-in echo canceller.
- Codecs: Opus, G.722, G.711 and, off until turned on, G.722.1, GSM, iLBC, Speex. No G.729.

Contacts, presence and the directory:

- Contact card: photo, favorite, first and last name, organization, several numbers with labels and a default, email, notes; Favorites section first in Contacts; sort by first or last name; call log matches any number; macOS Contacts import fills the card.
- Presence: watch contacts (Asterisk "on the phone" shown as busy) and publish your own status.
- Directory of users: LDAP, a URL (CSV/JSON), Google Contacts (OAuth sign-in; the build needs the owner's Google Cloud client id) and the macOS Contacts app; suggestions in the number field after 2 characters; incoming callers looked up by number (1 s limit); search-only or import into Contacts per source.
- Quick keys: up to 12 speed-dial/BLF keys in a side panel (right) or docked at the bottom, off by default; types Call, DTMF, Blind transfer, Attended transfer, Add to conference and the smart Call/… variants; BLF dots from the presence subscription; a click on a ringing key dials the pickup code plus the number; ⌘1–⌘9; configured in Settings › Quick keys.
- Call log, `sip:`/`sips:`/`tel:` links, menu bar icon, incoming-call window and notifications.
- Voicemail indicator (MWI) per account with a badge in the status bar and a one-click call to the voicemail number.

App:

- Interface in English and Russian, launch at login, log file with rotation, diagnostics export.
- In-app updates (Sparkle 2, EdDSA-signed appcast on the `gh-pages` branch; release candidates on the beta channel).
- Universal build: one app and one DMG for Apple Silicon and Intel Macs; PJSIP, OpenSSL and Opus built for both architectures from pinned sources.
- Distribution: DMG on GitHub Releases, Homebrew cask (`brew install --cask hsmm/tap/macrosip`), CI on every push.

`26.0.1` (2026-10-14): the interface ships in English and Russian only; the other localizations of 26.0.0 are removed.

`26.0.2` (2026-11-02): fixes from the first weeks of use. Quitting no longer crashes (IOHIDManager assertion in the headset-button controller); a REGISTER that met a REGISTER in flight is no longer sent twice, so retries after a timeout back off as designed instead of hitting PJSIP_EBUSY every time; hanging up a call that just ended shows no error; the log file follows `--log-level` (debug lines only at level 4), skips PJSIP's "Ports connection already exists", drops the false "destroy tone port (PJ_EGONE)" warning and writes REGISTER retries and listener restarts at debug after the first attempts; release builds compile with Swift 6.3.

## 26.1 (released 2026-11-03)

- Global hotkeys: answer, hang up and mute from any app (Carbon `RegisterEventHotKey`, no permission needed); off by default, ⌃⌥A / ⌃⌥H / ⌃⌥M offered when switched on, each changeable or clearable in Settings › Calls; a combination the system refuses is reported next to its field; another app using the same keys can receive the press too, macOS gives no way to detect that.
- Import from MicroSIP: accounts and contacts from `MicroSIP.ini` and `Contacts.xml` (Settings › Accounts › Import from MicroSIP…) with a preview before anything is written; accounts come in switched off and ask for their password (MicroSIP's cannot be read).
- Debug mode and diagnostics archive (Settings › General › Advanced › Troubleshooting): a Debug mode switch raises the log level to 4 for the log file and PJSIP at once, no restart, and stays on until switched off (an explicit `--log-level` / `MACROSIP_LOG_LEVEL` wins and the switch says so); Create Archive… saves a ZIP with the log files, the diagnostics report and up to 5 recent MacroSIP crash reports. Passwords, digest responses, nonces and similar secrets are removed from the copies in the archive; phone numbers and server addresses stay.

`26.1.1` (2026-11-04): after launch or a Contact change behind NAT, an account could show as registered with no binding on the server, so incoming calls did not arrive until the next refresh ([#3](https://github.com/HSMM/MacroSIP/issues/3)). The account now registers again when the answer leaves out its Contact.

## 26.2 (released 2026-11-04)

- Accounts on a server addressed by a private IP address (an office PBX at 10.x, 172.16-31.x, 192.168.x or a 100.64-127.x VPN address, on the LAN or over a VPN) no longer use STUN: the first REGISTER carries the Mac's own address instead of the public one, so the server does not have to repair the Contact, and incoming calls also reach a server that does not rewrite it.
- Stereo recording: one writer fills both files from the same bridge frames, so the local and the far side no longer drift apart (20 ms at hold/resume, up to 220 ms when one side fell silent, with two separate recorders); with the recording notice on, a held call no longer grows the files with silence.
- Updates are checked at launch as well as once a day; the status bar with no accounts shows only the gear, without the "Settings… ⌘," link; settings panes scroll clear of the toolbar.
- Diagnostics archive without AppleDouble (`._*`) entries; the log's start line reports the effective PJSIP level and marks debug mode.
- Screenshots of the hotkeys, MicroSIP import and troubleshooting screens in the READMEs; the import sheet shows paths with `~`.
- Engine: the thread is registered on entry to the echo-canceller switch (a test-only abort on a slow runner).

## 26.3 (released 2026-11-05)

- Text messages over SIP `MESSAGE` ([#5](https://github.com/HSMM/MacroSIP/issues/5)): send and receive `text/plain` (UTF-8, Cyrillic included), a Messages tab with conversations kept between launches, unread counts and macOS notifications, delivery status per message (a 2xx means the SIP server or peer accepted the message, not that a phone received it) and retry; SMS forwarded by Asterisk `chan_dongle` arrive as ordinary messages. Not in the first version: group chat, attachments, typing indicators, end-to-end encryption, SMS concatenation.
- Messages are off until switched on in Settings › General ([#8](https://github.com/HSMM/MacroSIP/issues/8)): with the switch off there is no Messages tab, no Send Message item, no notification and no sound, and incoming `MESSAGE` requests are dropped with a log line.
- The ringtone chosen in Settings › Audio reaches the engine ([#7](https://github.com/HSMM/MacroSIP/issues/7)): Classic, Digital and Soft are three different melodies, a custom AIFF, M4A or MP3 file is converted to WAV once and reused, a file that cannot be read keeps the previous choice and says why, and the preview plays the real choice at the chosen volume.

`26.3.1` (2026-11-09): IPv6 ([#11](https://github.com/HSMM/MacroSIP/issues/11)). SIP over UDP, TCP and TLS and the audio over IPv6 next to IPv4, for a server given by an IPv6 address or by a host name with AAAA records; an account at `[2001:db8::1]` no longer retries forever. Account editor › Advanced › IP protocol: Auto (an IP address picks its own protocol, a host name follows the order macOS returns and falls back to the other protocol at once when the server does not answer; decided again after a network change; the move removes the old registration first and never happens during a call), IPv4 only, IPv6 only. IPv6 accounts use no STUN; ICE gathers IPv6 candidates with a PJSIP patch (pjsua bound its IPv6 ICE socket to "0", which macOS cannot bind; `scripts/pjsip-patches/`). Tested on loopback only; a real IPv6 PBX and network are not verified.

`26.3.2` (2026-12-01): no crash at launch on macOS 27 ([#14](https://github.com/HSMM/MacroSIP/issues/14)). The headset buttons registered their HID callback on a device macOS 27 had already activated, which stopped the app on every start; input values now come through the HID manager.

`26.3.3` (2026-12-14): USB headset buttons deliver presses again by giving each matched device its own `IOHIDDevice` and deduplicating devices ([#18](https://github.com/HSMM/MacroSIP/pull/18)); presence and BLF reread buddy state after a PJSUA mutex timeout instead of dropping updates ([#20](https://github.com/HSMM/MacroSIP/pull/20)); outgoing SIP `From` headers include the account's Display Name ([#17](https://github.com/HSMM/MacroSIP/pull/17)); READMEs note the Input Monitoring prompt for Consumer Control headsets ([#22](https://github.com/HSMM/MacroSIP/issues/22), [#23](https://github.com/HSMM/MacroSIP/pull/23)); `selftest-call.sh` uses `/usr/bin/nc` when GNU netcat is first in `PATH` ([#21](https://github.com/HSMM/MacroSIP/pull/21)); repeated missing-audio-device warnings are deduplicated in the log ([#24](https://github.com/HSMM/MacroSIP/issues/24)).

## 26.4 (released 2026-12-14)

- SIP-TLS 1.3 and post-quantum key exchange (`X25519MLKEM768`, [#16](https://github.com/HSMM/MacroSIP/issues/16), [#25](https://github.com/HSMM/MacroSIP/issues/25)).
- Guard busy `REGISTER` sessions against `PJSIP_EBUSY` on retry and network changes, and report HID LED report status cleanly ([#27](https://github.com/HSMM/MacroSIP/issues/27)).

`26.4.1` (2026-12-14): calls answered on another device are not marked as missed (RFC 3326 `Reason: SIP;cause=200`, [#19](https://github.com/HSMM/MacroSIP/pull/19), [#26](https://github.com/HSMM/MacroSIP/issues/26)).

`26.4.2` (2026-12-14): UI animations ([#13](https://github.com/HSMM/MacroSIP/issues/13)) — tactile press feedback, smooth state, panel and disclosure transitions, active-call and reconnecting pulse indicators, incoming-call animations, and full Reduce Motion support.

`26.4.3` (2026-12-25): ringing, event sounds and audio previews play on the output device alone while macOS microphone permission is undetermined, so an incoming call rings without a permission prompt, `CANCEL` stops it at once, and the prompt appears only on Answer ([#28](https://github.com/HSMM/MacroSIP/pull/28)); TLS tests stop the `openssl s_server` output handler cleanly at EOF ([#29](https://github.com/HSMM/MacroSIP/pull/29)).

## Later

- Developer ID signing and notarization, so the first launch needs no workaround (when the signing identity is available).
- Video calls.
- Unix port ([#10](https://github.com/HSMM/MacroSIP/issues/10)).

Issues and feature requests: https://github.com/HSMM/MacroSIP/issues
