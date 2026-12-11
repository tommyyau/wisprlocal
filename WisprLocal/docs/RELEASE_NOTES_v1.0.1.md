<!-- Release notes for v1.0.1 (source only: there is no prebuilt download or GitHub release). -->

**WisprLocal 1.0.1: faster paste, plus the cleanup and microphone work since 1.0.**

This update to [1.0](RELEASE_NOTES_v1.0.md) is led by a paste-speed fix, and it also carries other changes made since 1.0. It is still source code only. Build it from source as described in [INSTALL.md](INSTALL.md).

## What changed

- **Faster paste.** When on-device AI was on (it is an opt-in setting), cleanup used to run on almost every dictation and could hold up paste by up to 2 seconds. It now runs only when the rule-based text is under 50 words and contains a self-correction cue, such as a repeated phrase or "I mean", "or rather", "no wait" or "scratch that". Everything else goes straight from the rules to paste.
- **No wait on a stale Globe flag.** Paste used to wait for modifier keys to be released. A stale Globe (Fn) flag from the session-level key state could make it wait the full 1.5 seconds. Fn now counts only from the hardware state or the app's own Globe state.
- **No wait for auto-send Shift.** If Shift is the only modifier held for auto-send, paste goes ahead at once. Globe, Control and Option still get the existing wait.
- **New diagnostics.** History entries now record the app build, how long paste waited for modifiers, and, for waits of 100 ms or more, which source reported which modifier (flag names only, never dictated text).
- **Latency report.** `swift run WisprLocalReplay --latency-report [path]` prints weekly latency and cleanup numbers from your local history. Only aggregates are printed.

## Also in 1.0.1

These changes were made after 1.0 was published. The [changelog](../../CHANGELOG.md) has the detail.

- **Cleanup levels.** Verbatim, Light (the default) and Medium local cleanup, with shared deletion protection so negations and vocabulary are kept.
- **Cleanup projection.** The model's cleanup is now aligned back to your original words. Each deletion is checked, and unsafe ones are restored.
- **Noise reduction stays warm.** Background noise reduction now follows the same readiness settings as the microphone.
- **Faster recording start.** The recording indicator shows on key-down. Releasing within 1 second of key-down, before the first real audio of a cold start, discards the recording quietly.
- **Microphone readiness.** Readiness after dictation is now 30 seconds.
- **Secure Input help.** The app names the app that holds macOS Secure Input.
- **Comma fix.** Spoken "comma" no longer produces doubled commas.

## What is not proven

The paste-delay fix has unit and pipeline tests. Its effect in real use has not been measured yet, and a stale session Globe flag as the cause of the 1.5 second waits is not confirmed. The new latency report is how we plan to measure it, over enough real dictations.

Dictation, hotkey, microphone and paste behaviour still need manual testing, and the two-Mac test of Remote Macs (Beta) is still pending. The numbers in the [1.0 notes](RELEASE_NOTES_v1.0.md) were measured on 1.0 and have not been repeated for 1.0.1.

## Tests

1005 tests in 173 suites passed on 2026-12-11. The tests that need sockets, and the opt-in tests, are skipped. See `scripts/test_inventory.sh` for the live count and [TEST_REPORT.md](TEST_REPORT.md) for the detail.

Full changelog: [CHANGELOG.md](https://github.com/tommyyau/wisprlocal/blob/main/CHANGELOG.md)
