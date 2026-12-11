import Testing
import Foundation
@testable import WisprLocalCore

/// Audio fake for the warm-mic controller: records enter/leave calls and the stop intent.
@MainActor final class WarmAudioSpy: AudioCapturing {
    var onLevel: ((Float) -> Void)?
    var onMaxDurationReached: (() -> Void)?
    var warm = false, enters = 0, leaves = 0, failEnter = false
    let sink = SampleSink(maxSamples: 1_000_000)
    var vpEnabled = false
    var vpRequested: [Bool] = []
    var vpActive = false
    var captureVoiceProcessingActive: Bool? { vpActive }
    var keepWarmAfterStop = false
    func start() throws {}
    func stop(tail: Duration) async -> [Float] { if !keepWarmAfterStop { warm = false }; return [] }
    func cancel() {}
    func enterWarm() throws {
        if failEnter { throw AudioError.startFailed("test") }
        vpRequested.append(vpEnabled); vpActive = vpEnabled
        enters += 1; warm = true; sink.enableRing()
    }
    func leaveWarm() { leaves += 1; warm = false; vpActive = false; sink.disableRing() }
    var isWarm: Bool { warm }
    var hasWarmAudio: Bool { warm && sink.hasWarmAudio }
}

@Suite struct PreRollTests {
    static func ramp(_ n: Int, from: Int = 0) -> [Float] { (from..<(from + n)).map { Float($0) } }

    @Test func ringKeepsNewestInOrderAcrossWraparound() {
        var r = PreRollRing(capacity: 8000)
        r.write(Self.ramp(5000))
        r.write(Self.ramp(6000, from: 5000))       // total 11,000 → wraps
        #expect(r.count == 8000)
        #expect(r.last(4800) == Self.ramp(4800, from: 6200))
        #expect(r.last(99_999) == Self.ramp(8000, from: 3000))
        r.write(Self.ramp(20_000, from: 11_000))   // longer than capacity in one write
        #expect(r.last(3) == [30_997, 30_998, 30_999])
    }

    @Test func zeroAndFreeReleasesEverything() {
        var r = PreRollRing(capacity: 100)
        r.write(Self.ramp(100, from: 1))
        r.zeroAndFree()
        #expect(!r.isAllocated && r.count == 0 && r.last(100).isEmpty)
        r.write(Self.ramp(10))                     // a freed ring ignores writes
        #expect(r.last(10).isEmpty)
    }

    @Test func constants() {
        #expect(MicWarmPolicy.samples(MicWarmPolicy.preRoll) == 4800)       // 300 ms @ 16 kHz
        #expect(MicWarmPolicy.samples(MicWarmPolicy.ringDuration) == 8000)  // 500 ms
        #expect(MicWarmPolicy.window == 30)
    }

    /// The prepend: exactly the 300 ms before key-down, oldest first, then live audio, no gap.
    @Test func warmStartPrependsLast300msInOrder() {
        let sink = SampleSink(maxSamples: 1_000_000)
        sink.enableRing()
        let before = Self.ramp(10_000)                 // 625 ms of "room" audio while warm
        before.withUnsafeBufferPointer { _ = sink.append($0) }
        #expect(sink.begin(preRoll: 4800) == 4800)
        let live = Self.ramp(1600, from: 10_000)
        live.withUnsafeBufferPointer { _ = sink.append($0) }
        let got = sink.end()
        #expect(got.count == 4800 + 1600)
        #expect(Array(got.prefix(4800)) == Self.ramp(4800, from: 5200))
        #expect(Array(got.suffix(1600)) == live)
        #expect(zip(got, got.dropFirst()).allSatisfy { $1 == $0 + 1 }, "continuous, in sample order")
    }

    @Test func coldStartPrependsNothing() {
        let sink = SampleSink(maxSamples: 1_000_000)
        Self.ramp(8000).withUnsafeBufferPointer { _ = sink.append($0) }  // not warm: dropped
        #expect(sink.begin(preRoll: 4800) == 0)
        #expect(sink.end().isEmpty)
    }

    @Test func disableRingZeroesAndFrees() {
        let sink = SampleSink(maxSamples: 1_000_000)
        sink.enableRing()
        [Float](repeating: 0.4242, count: 8000).withUnsafeBufferPointer { _ = sink.append($0) }
        #expect(sink.ringSnapshotForTesting().count == 8000)
        sink.disableRing()
        #expect(!sink.ringEnabled && sink.ringSnapshotForTesting().isEmpty)
        #expect(sink.begin(preRoll: 4800) == 0, "nothing left to prepend")
    }
}

@MainActor @Suite struct WarmMicControllerTests {
    final class Clock { var t = Date(timeIntervalSince1970: 1_000_000) }

    func make(keep: Bool = true, always: Bool = false, vp: Bool = false) -> (WarmMicController, WarmAudioSpy, Clock, (secure: Box, conflict: Box)) {
        let a = WarmAudioSpy(), c = Clock(), s = Box(), k = Box()
        a.vpEnabled = vp
        let ctl = WarmMicController(audio: a, keepReady: { keep }, alwaysReady: { always },
                                    voiceProcessingOn: { vp }, now: { c.t }, isSecureInputActive: { s.on }, isConflictActive: { k.on })
        return (ctl, a, c, (s, k))
    }
    final class Box { var on = false }

    @Test func voiceProcessingUsesReadinessWindowAndExpires() {
        let (w, a, c, _) = make(vp: true)
        w.start()
        #expect(!w.isWarm && a.keepWarmAfterStop)
        w.dictationFinished()
        #expect(w.isWarm && a.warm && w.secondsLeft == 30)
        #expect(a.vpRequested == [true] && a.vpActive)
        c.t += 30; w.tick()
        #expect(!w.isWarm && !a.warm && w.lastDrop == .expired)
        #expect(!a.vpActive)
    }

    @Test func warmVoiceProcessingPrependsAndDropsMemoryOnlyAudio() {
        let (w, a, _, _) = make(vp: true)
        w.dictationFinished()
        #expect(a.captureVoiceProcessingActive == true)
        let before = PreRollTests.ramp(10_000, from: 1)
        before.withUnsafeBufferPointer { _ = a.sink.append($0) }
        #expect(a.sink.beginRecording(engineRunning: a.isWarm))
        let live = PreRollTests.ramp(1600, from: 10_001)
        live.withUnsafeBufferPointer { _ = a.sink.append($0) }
        #expect(a.sink.end() == Array(before.suffix(4800)) + live)
        w.stopNow()
        #expect(!a.sink.ringEnabled && a.sink.ringSnapshotForTesting().isEmpty)
    }

    @Test func voiceProcessingAlwaysReadyRearmsAfterPrivacyBlock() {
        let (w, a, _, _) = make(always: true, vp: true)
        w.start()
        #expect(w.isWarm && a.keepWarmAfterStop)
        w.block(.screenLocked)
        #expect(!w.isWarm && !a.keepWarmAfterStop)
        w.clear(.screenLocked)
        #expect(w.mode == .always && a.warm)
    }

    @Test func voiceProcessingDoesNotOverrideReadinessOff() {
        let (w, a, _, _) = make(keep: false, vp: true)
        w.start(); w.dictationFinished()
        #expect(!w.isWarm && !a.keepWarmAfterStop && a.enters == 0)
    }

    @Test func defaultLaunchDoesNotArmWindow() {
        let (w, a, _, _) = make()
        w.start()
        #expect(a.enters == 0 && !w.isWarm && a.keepWarmAfterStop)
    }

    @Test func secureInputBeforeFirstTickPreventsAlwaysReadyStartup() {
        let (w, a, _, probes) = make(always: true, vp: true)
        probes.secure.on = true
        w.start()
        #expect(!a.warm && a.enters == 0 && !a.keepWarmAfterStop)
        probes.secure.on = false
        w.tick()
        #expect(w.mode == .always && a.warm && a.keepWarmAfterStop)
    }

    @Test func secureInputDuringCompletionDropsAnExistingWarmRingBeforePolling() {
        let (w, a, _, probes) = make(always: true, vp: true)
        w.start()
        probes.secure.on = true
        w.dictationFinished()
        #expect(!w.isWarm && !a.warm && !a.keepWarmAfterStop)
        #expect(w.lastDrop == .secureInput && w.blockers.contains(.secureInput))
        probes.secure.on = false
        w.tick()
        #expect(w.mode == .always && a.warm)
    }

    @Test func secureInputBeforeNextTickPreventsPostDictationWarmup() {
        let (w, a, _, probes) = make(vp: true)
        probes.secure.on = true
        w.dictationFinished()
        #expect(a.enters == 0 && !a.warm && !a.keepWarmAfterStop)
        probes.secure.on = false
        w.tick() // A recorded privacy blocker stays latched until its clear is observed.
        w.dictationFinished()
        #expect(a.enters == 1 && a.warm && a.keepWarmAfterStop)
    }

    @Test func windowAfterDictationThenExpiryStopsEngine() {
        let (w, a, c, _) = make()
        #expect(a.keepWarmAfterStop, "recorder stays running after a stop while allowed")
        w.dictationFinished()
        #expect(w.mode == .window(until: c.t.addingTimeInterval(30)) && a.warm && a.enters == 1)
        c.t += 18; w.tick()
        w.dictationFinished()                          // dictation inside the window resets it
        #expect(w.mode == .window(until: c.t.addingTimeInterval(30)))
        c.t += 29; w.tick()
        #expect(w.isWarm && a.warm && w.secondsLeft == 1)
        c.t += 1; w.tick()
        #expect(w.mode == .off && !a.warm && a.leaves == 1 && w.lastDrop == .expired)
    }

    @Test(arguments: [WarmMicController.Reason.screenLocked, .sleep, .userSwitched, .conflict, .secureInput, .quit], [false, true])
    func everyPrivacyTriggerDropsImmediately(_ r: WarmMicController.Reason, vp: Bool) {
        let (w, a, _, _) = make(vp: vp)
        w.dictationFinished()
        [Float](repeating: 0.31337, count: 8000).withUnsafeBufferPointer { _ = a.sink.append($0) }
        #expect(a.sink.ringSnapshotForTesting().count == 8000)
        w.block(r)
        #expect(!a.sink.ringEnabled && a.sink.ringSnapshotForTesting().isEmpty)
        #expect(w.mode == .off && !a.warm && a.leaves == 1)
        #expect(!a.keepWarmAfterStop, "a blocked mic never stays on after the next stop")
        w.dictationFinished()
        #expect(w.mode == .off && a.enters == 1, "no re-arm while \(r) holds")
        w.clear(r)
        w.dictationFinished()
        #expect(w.isWarm, "re-arms after \(r) clears")
    }

    @Test func secureInputAndConflictArePolled() {
        let (w, a, _, probes) = make()
        w.dictationFinished()
        probes.secure.on = true; w.tick()
        #expect(w.mode == .off && !a.warm && w.lastDrop == .secureInput)
        probes.secure.on = false; w.tick()
        w.dictationFinished(); #expect(w.isWarm)
        probes.conflict.on = true; w.tick()
        #expect(w.mode == .off && w.lastDrop == .conflict)
    }

    @Test func alwaysReadyStaysOnAndRearmsAfterUnlock() {
        let (w, a, _, _) = make(keep: false, always: true)
        w.start()
        #expect(w.mode == .always && a.warm)
        w.block(.screenLocked)
        #expect(w.mode == .off && !a.warm)
        w.clear(.screenLocked)
        #expect(w.mode == .always && a.warm)
        w.stopNow()
        #expect(w.mode == .off && !a.warm && w.lastDrop == .userStopped)
    }

    @Test func offSettingsNeverWarm() {
        let (w, a, _, _) = make(keep: false, always: false)
        #expect(!a.keepWarmAfterStop)
        w.dictationFinished(); w.start()
        #expect(w.mode == .off && a.enters == 0)
    }

    @Test func orphanWarmEngineGetsAWindowOrStops() {
        let (w, a, c, _) = make()
        a.warm = true                                   // e.g. a cancelled tap left it running
        w.tick()
        #expect(w.mode == .window(until: c.t.addingTimeInterval(30)))
    }

    @Test(arguments: [false, true])
    func releasedWarmEngineDropsControllerAndMenu(always: Bool) {
        let (w, a, _, _) = make(always: always)
        if always { w.start() } else { w.dictationFinished() }
        #expect(w.isWarm && a.enters == 1)
        a.warm = false  // recorder releases after default input changes to Bluetooth
        w.tick()
        #expect(w.mode == .off && !w.isWarm && w.secondsLeft == 0 && w.lastDrop == .failed)
        #expect(a.leaves == 1 && a.enters == 1 && !a.warm)
        w.tick()
        #expect(a.enters == 1 && a.leaves == 1, "Later ticks must not re-arm or repeatedly drop")
        // AppController maps .off to a nil micReady menu snapshot.
        let ready: MenuSnapshot.MicReady? = switch w.mode {
        case .off: nil
        case .always: .always
        case .window: .window(secondsLeft: w.secondsLeft)
        }
        let snapshot = MenuSnapshot(micReady: ready)
        #expect(ready == nil && MenuBarIconState.resolve(snapshot) == .idle)
        #expect(MenuAttention.resolve(snapshot)?.action != .stopMic)
    }

    @Test func failedStartIsReported() {
        let (w, a, _, _) = make()
        a.failEnter = true
        w.dictationFinished()
        #expect(w.mode == .off && w.lastDrop == .failed)
    }

    @Test(arguments: [false, true]) func warmRecorderRefusalDropsWarmAsFailed(always: Bool) {
        let (w, a, _, _) = make(always: always)
        // Device or engine refusal must drop the readiness state.
        a.failEnter = true
        if always { w.start() } else { w.dictationFinished() }
        #expect(w.mode == .off && w.lastDrop == .failed && w.secondsLeft == 0)
        #expect(!a.warm && a.enters == 0 && a.leaves == 1)
    }
}

/// Cold vs warm HUD cue (the pill's "starting" dot).
@MainActor @Suite(.timeLimit(.minutes(1))) struct RecordingCueTests {
    @Test func coldStartShowsStartingUntilAudioFlows() async {
        let (e, p) = await makeEnv()
        e.audio.warmStart = false
        e.audio.emitsCaptureOnImmediateStart = false
        p.handle(.startRecording)
        #expect(p.recordingCue == .starting)
        e.audio.onLevel?(0)                             // muted start-up frames
        #expect(p.recordingCue == .starting)
        e.audio.onLevel?(8 * 1.0 / 32_767 / 18)         // a ±1 LSB blip in a 341-sample buffer
        #expect(p.recordingCue == .starting, "a start-up blip is not audio flowing")
        e.audio.onLevel?(0.12)                          // first real audio
        #expect(p.recordingCue == .live)
        p.handle(.cancelRecording)
    }

    @Test func runningEngineWithZeroRingShowsStarting() async {
        let audio = WarmAudioSpy()
        try? audio.enterWarm()
        [Float](repeating: 0, count: 8000).withUnsafeBufferPointer { _ = audio.sink.append($0) }
        #expect(audio.isWarm && !audio.hasWarmAudio)
        #expect(!audio.sink.beginRecording(engineRunning: true))
        let (e, p) = await makeEnv(audio: audio)
        p.handle(.startRecording)
        #expect(p.recordingCue == .starting)
        audio.onLevel?(0.12)
        #expect(p.recordingCue == .live)
        p.handle(.cancelRecording)
        audio.leaveWarm()
        #expect(e.history.entries.isEmpty)
    }

    @Test func warmStartShowsLiveImmediately() async {
        let (e, p) = await makeEnv()
        e.audio.warmStart = true
        let gate = HangGate(); e.audio.startGate = gate
        defer { gate.release() }
        p.handle(.startRecording)
        #expect(p.recordingCue == .live)
        e.audio.onLevel?(0)
        #expect(p.recordingCue == .live)
        e.audio.onLevel?(0.12)
        #expect(p.recordingCue == .live)
        #expect(!e.audio.startCompleted && e.audio.startCompletion != nil)
        gate.release()
        await waitForTest("warm start gate completion") { e.audio.startCompleted }
        p.handle(.cancelRecording)
    }
}

/// PRIVACY (STRUCTURAL): the pre-roll ring never reaches disk, history, debug recordings or logs.
@Suite struct PreRollPrivacyTests {
    static var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
    }

    /// Ring symbols appear only in the two audio files, and those files touch no persistence API.
    @Test func ringIsConfinedToAudioCode() throws {
        let allowed: Set<String> = ["PreRoll.swift", "AudioRecorder.swift"]
        let ringSymbols = ["PreRollRing", "enableRing", "disableRing", "ringSnapshotForTesting", "ring?."]
        let banned = ["FileManager", "write(to", "UserDefaults", "HistoryStore", "HistoryEntry", "DebugRecordingStore",
                      "JSONEncoder", "Codable", "NSPasteboard", "createFile", "FileHandle"]
        let e = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)!
        var checked = 0
        for case let f as URL in e where f.pathExtension == "swift" {
            let text = try String(contentsOf: f, encoding: .utf8)
            if allowed.contains(f.lastPathComponent) {
                checked += 1
                for b in banned { #expect(!text.contains(b), "\(f.lastPathComponent) uses \(b)") }
                for line in text.components(separatedBy: "\n") where line.contains("Log.") {
                    #expect(!line.lowercased().contains("ring") && !line.contains("samples"), "log line near the ring: \(line)")
                }
            } else {
                for sym in ringSymbols { #expect(!text.contains(sym), "\(f.lastPathComponent) references \(sym)") }
            }
        }
        #expect(checked == 2)
    }

    /// Runtime spy: a warm period with no dictation leaves nothing in history or debug recordings,
    /// and the marker audio is gone after the drop.
    @Test(arguments: [false, true]) @MainActor func warmPeriodWithoutDictationPersistsNothing(vp: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prespy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let debug = DebugRecordingStore(directory: dir, isEnabled: { true })
        let audio = WarmAudioSpy(); audio.vpEnabled = vp
        let warm = WarmMicController(audio: audio, keepReady: { true }, alwaysReady: { false }, voiceProcessingOn: { vp })
        let (e, p) = await makeEnv(debugRecordings: debug, audio: audio)
        warm.dictationFinished()
        let sink = audio.sink
        let marker = [Float](repeating: 0.31337, count: 8000)
        marker.withUnsafeBufferPointer { _ = sink.append($0) }
        // A lone tap (start + cancel) and an expiry: the ring is never read.
        p.handle(.startRecording); p.handle(.cancelRecording)
        warm.stopNow()
        await p.flushDebugRecordings()
        #expect(e.history.entries.isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty)
        #expect(!sink.ringSnapshotForTesting().contains(0.31337))
    }
}
