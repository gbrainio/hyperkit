import AVFoundation
import AudioToolbox
import Foundation
import Speech
import WebKit
import os
#if os(iOS)
import UIKit
#endif

/// Speech to text for a page (protocol: "Dictation"). The page asks through
/// `window.shellDictation` and hears back through `shell:dictation` window
/// events; the words are heard on the device, by the system's own speech
/// models (`SpeechAnalyzer`), and never leave it.
///
/// One session runs at a time in the whole app: there is one microphone.
/// A screen that starts one ends any other screen's first. There is one
/// session for the whole app, and it follows the person, not the screen:
/// covering a screen or putting it aside does not end it. A page on any
/// screen can ask after it or stop it, and a page that takes it
/// (`claim`) hears its words from then on, while the page that had them is
/// told (`handoff`) and keeps what it heard. A screen coming back into view
/// is told (`shown`) so its page may take it. A session ends when a page
/// asks, and when the system takes the microphone away.
@MainActor
public final class ShellDictation: ShellExtension {
    public static let kind = "dictation"
    /// What happened to the microphone, for Console (subsystem Hyperkit).
    nonisolated static let log = Logger(subsystem: "Hyperkit", category: "dictation")
    /// The session running, whichever screen it is on. Held here, not by
    /// its screen, so it outlives a screen that is put aside.
    static var active: ShellDictation?

    /// The page the session's words go to: this screen's, until another
    /// page claims it.
    private weak var webView: WKWebView?
    /// This screen's own page.
    private weak var screenPage: WKWebView?
    var state: State = .idle
    /// Bumped by every start and end: work of a session that has ended
    /// (a model download, a result still arriving) finds it changed and
    /// says nothing.
    private var generation = 0
    private var audio: AVAudioEngine?
    private var pump: AudioPump?
    private var analyzer: SpeechAnalyzer?
    private var results: Task<Void, Never>?
    var finalText = ""
    private var volatileText = ""
    private var engineName: String?
    private var localeID: String?
    private var lastLevel: CFAbsoluteTime = 0
    /// The input the session hears through (`ShellMicrophones`), and what
    /// the input needs to be opened again on another one mid-session.
    private(set) var hearing: String?
    private var target: AVAudioFormat?
    private var feed: AsyncStream<AnalyzerInput>.Continuation?
    private var engineChanged: NSObjectProtocol?
    private var reopening = false
    /// Checks the microphone is still delivering while a session runs: an
    /// engine the system stops (its audio session reconfigured by a page's
    /// own sound, a route change) can go quiet without saying so.
    private var watchdog: Timer?
    /// A session that hears no words for this long ends itself (`end`
    /// reason `silence`): a microphone left on in a pocket or behind another
    /// app does not listen to an empty room for ever. Words, anyone's, keep
    /// it going; a fan or a hum does not. Zero: never.
    static let defaultSilence: Double = 180
    private var silenceLimit: Double = ShellDictation.defaultSilence
    /// The page's `silence` (seconds), or the default; never below zero.
    nonisolated static func silence(from message: [String: Any]) -> Double {
        (message["silence"] as? NSNumber).map { max(0, $0.doubleValue) } ?? defaultSilence
    }
    private var lastWords = CFAbsoluteTimeGetCurrent()
    #if os(iOS)
    private var interruption: NSObjectProtocol?
    private var mediaReset: NSObjectProtocol?
    #endif

    /// Whether this app can offer dictation: it says why it uses the
    /// microphone (`NSMicrophoneUsageDescription`), without which the system
    /// ends an app that asks. No setting: an app that explains the
    /// microphone gets dictation. A Mac app also needs the
    /// `com.apple.security.device.audio-input` entitlement to be heard.
    nonisolated static let supported = available(in: .main)

    public nonisolated static func available(in bundle: Bundle) -> Bool {
        bundle.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    }

    enum State: String { case idle, preparing, downloading, listening, stopping }

    /// While the app is in the background the page's process is
    /// suspended, so what it would be told waits here: the newest
    /// transcript (each says the whole of what was heard), and every state,
    /// error and end. Levels are dropped; nobody is watching.
    private(set) var held: [[String: Any]]?
    #if os(iOS)
    private var watchers: [NSObjectProtocol] = []
    #endif

    public init(page webView: WKWebView) {
        self.webView = webView
        self.screenPage = webView
        Self.watchSleep()
        ShellMicrophones.register(webView)
        ShellMicrophones.onChange = { ShellDictation.active?.inputsChanged() }
        #if os(iOS)
        let center = NotificationCenter.default
        watchers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.awayChanged(true) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.awayChanged(false) }
            },
        ]
        #endif
    }

    deinit {
        #if os(iOS)
        for watcher in watchers { NotificationCenter.default.removeObserver(watcher) }
        #endif
    }

    /// The device put to sleep: a phone locked, a Mac's screen asleep or
    /// locked, or the Mac asleep. Nobody is there to dictate, so the
    /// session stops, keeping what was said until then: what the room says
    /// after is not the person's message. (Going to another app is not
    /// this: listening goes on.)
    private static var sleepWatchers: [NSObjectProtocol]?
    private static func watchSleep() {
        guard sleepWatchers == nil else { return }
        let asleep: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                guard let session = ShellDictation.active, session.state != .idle else { return }
                log.notice("device asleep: stopping")
                Task { await session.stop(reason: "asleep") }
            }
        }
        #if os(iOS)
        // Sent as a phone with a passcode locks; with none, iOS says
        // nothing, and listening goes on.
        sleepWatchers = [NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main, using: asleep)]
        #elseif os(macOS)
        let workspace = NSWorkspace.shared.notificationCenter
        sleepWatchers = [
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main, using: asleep),
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: asleep),
            workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: asleep),
            DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: asleep),
        ]
        #else
        sleepWatchers = []
        #endif
    }

    /// The app went to the background or came back. A session goes on
    /// (with the `audio` background mode, iOS keeps the microphone open and
    /// the app running); the page hears what it missed when it is back.
    func awayChanged(_ away: Bool) {
        if away {
            if held == nil { held = [] }
            return
        }
        guard let waiting = held else { return }
        held = nil
        for body in waiting { send(body) }
    }

    // MARK: The page's requests

    /// One `{kind: "dictation", op, id?, locale?}` message from the page.
    public func receive(_ dict: [String: Any]) {
        let id = dict["id"] as? Int
        // The session is the app's: stop and cancel reach it from any page.
        let session = Self.active ?? self
        switch dict["op"] as? String {
        case "status": Task { await status(id: id, locale: dict["locale"] as? String) }
        case "start":
            silenceLimit = Self.silence(from: dict)
            start(locale: dict["locale"] as? String, vocabulary: dict["vocabulary"] as? [String] ?? [])
        case "stop": Task { await session.stop(reason: "stopped") }
        case "cancel": session.cancel(reason: "cancelled")
        // Taken for this screen's own page, even when the session this
        // object holds is hearing into another screen's.
        case "claim": Self.active?.claim(by: screenPage)
        case "inputs":
            var body = ShellMicrophones.describe(using: Self.active?.hearing)
            body["type"] = "inputs"
            if let id { body["id"] = id }
            Self.post(body, to: screenPage)
        case "select":
            ShellMicrophones.pin(dict["input"] as? String)
            Self.active?.inputsChanged()
            ShellMicrophones.changed()
        case "meter": ShellMicrophones.meter(dict["on"] as? Bool ?? true, for: screenPage)
        default: break
        }
    }

    /// A page takes the running session: its words go to it from now on.
    /// The page that had them hears `handoff` (and keeps what it heard);
    /// the one that takes it hears `claimed`, with what the session has
    /// heard so far, which was the other page's.
    func claim(by page: WKWebView?) {
        guard state != .idle, let page else { return }
        if let old = webView, old !== page {
            Self.post(["type": "handoff"], to: old)
            // Still listening, now here: the light tick, heard without
            // looking. The app plays it, as it does the start and the end:
            // a page's own sound mid-session can take the microphone.
            #if os(iOS)
            if state == .listening { Self.cueSwitch() }
            #endif
        }
        webView = page
        var body: [String: Any] = ["type": "claimed", "state": state.rawValue, "final": finalText, "volatile": volatileText]
        if let engineName { body["engine"] = engineName }
        send(body)
    }

    /// This screen's page came back into view: it hears whether a session
    /// is running, wherever it is, so it may take it.
    public func shown() {
        Self.post(["type": "shown", "state": (Self.active?.state ?? state).rawValue], to: screenPage)
    }

    /// What the page can expect before it asks: whether the microphone may
    /// be used, and which engine would hear which language.
    private func status(id: Int?, locale: String?) async {
        // The answer goes to the page that asked: this screen's, even when
        // the session this object holds hears into another.
        let page = screenPage
        // A session running answers at once: what a page wants then is
        // whether one runs, and a look at the speech models (seconds, on a
        // Mac) asked by every page while one hears starved it.
        if let running = Self.active, running.state != .idle {
            var body: [String: Any] = [
                "type": "status", "permission": Self.permission, "available": true,
                "state": running.state.rawValue, "installed": true,
            ]
            if let id { body["id"] = id }
            if let engine = running.engineName { body["engine"] = engine }
            if let locale = running.localeID { body["locale"] = locale }
            Self.post(body, to: page)
            return
        }
        let wanted = locale.map(Locale.init(identifier:)) ?? Locale.current
        let pick = await Self.module(for: wanted)
        var body: [String: Any] = [
            "type": "status",
            "permission": Self.permission,
            "available": pick != nil,
            // The app's session, whichever screen started it.
            "state": (Self.active?.state ?? state).rawValue,
        ]
        if let id { body["id"] = id }
        if let pick {
            body["engine"] = pick.engine
            body["locale"] = pick.locale.identifier(.bcp47)
            body["installed"] = await AssetInventory.status(forModules: [pick.module]) == .installed
        }
        Self.post(body, to: page)
    }

    private static var permission: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: "granted"
        case .denied: "denied"
        default: "undetermined"
        }
    }

    // MARK: A session

    private func start(locale: String?, vocabulary: [String]) {
        // Listening already, for any screen: a start from this page brings
        // it here rather than refusing (a press on a page that was handed
        // away from is "listen here", and its answer must reach it).
        if let running = Self.active, running.state == .listening {
            running.claim(by: screenPage)
            return
        }
        // A session that never got as far as listening (stuck preparing,
        // or still stopping) gives way to a fresh one: a press is the person
        // asking for the microphone now.
        if let other = Self.active, other !== self { other.cancel(reason: "taken") }
        if state != .idle { cancel(reason: "restarted") }
        guard state == .idle else {
            send(["type": "error", "code": "busy", "message": "Dictation is already running."])
            return
        }
        if let other = Self.active, other !== self { other.cancel(reason: "taken") }
        Self.active = self
        generation += 1
        let run = generation
        finalText = ""
        volatileText = ""
        set(.preparing)
        Task { await begin(run, locale: locale, vocabulary: vocabulary) }
    }

    private func begin(_ run: Int, locale: String?, vocabulary: [String]) async {
        guard await AVAudioApplication.requestRecordPermission() else {
            return fail(run, "denied", "The microphone is turned off for this app in Settings.")
        }
        guard run == generation else { return }
        let wanted = locale.map(Locale.init(identifier:)) ?? Locale.current
        guard let pick = await Self.module(for: wanted) else {
            return fail(run, "unavailable", "Dictation is not available for \(wanted.identifier) on this device.")
        }
        engineName = pick.engine
        localeID = pick.locale.identifier(.bcp47)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [pick.module]) {
                guard run == generation else { return }
                set(.downloading)
                try await request.downloadAndInstall()
            }
            guard run == generation else { return }
            guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [pick.module]) else {
                return fail(run, "unavailable", "The speech model takes no audio this device records.")
            }
            let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
            // Words the page expects (names, technical terms) bias what is
            // heard. The analyzer takes them for any module; one that does
            // not use them hears as it would without.
            let context = AnalysisContext()
            let words = vocabulary.prefix(100).map { String($0.prefix(64)) }.filter { !$0.isEmpty }
            if !words.isEmpty { context.contextualStrings[.general] = Array(words) }
            let analyzer = SpeechAnalyzer(modules: [pick.module])
            self.analyzer = analyzer
            if !words.isEmpty { try await analyzer.setContext(context) }
            let heard = pick.results()
            results = Task { [weak self] in
                do {
                    for try await (text, isFinal) in heard {
                        self?.heard(run, text, isFinal: isFinal)
                    }
                } catch {
                    self?.fail(run, "failed", error.localizedDescription)
                }
            }
            try await analyzer.prepareToAnalyze(in: format)
            guard run == generation else { feed.finish(); return }
            try await startAudio(into: format, feed: feed, run: run)
            try await analyzer.start(inputSequence: inputs)
            guard run == generation else { return }
            lastWords = CFAbsoluteTimeGetCurrent()
            set(.listening)
        } catch {
            fail(run, "failed", error.localizedDescription)
        }
    }

    /// Stops listening, lets the model finish what it heard, and hands the
    /// page the whole text.
    func stop(reason: String) async {
        guard state != .idle, state != .stopping else { return }
        let run = generation
        endHeard = Self.byHand(reason)
        set(.stopping)
        stopAudio()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        _ = await results?.value
        guard run == generation else { return }
        end(reason: reason)
    }

    /// Ends at once and keeps nothing still on its way.
    func cancel(reason: String) {
        guard state != .idle else { return }
        if state != .stopping { endHeard = Self.byHand(reason) }
        stopAudio()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        results?.cancel()
        volatileText = ""
        end(reason: reason)
    }

    /// Whether the end of this session is felt and heard: only when the
    /// person ended it (the page's stop or cancel, a press). A phone locked,
    /// a Mac asleep, a silence, another session taking the microphone or an
    /// error end it quietly: a tone as the power button is pressed is a
    /// sound with no reason anyone can see (2026-12-13).
    private var endHeard = true

    static func byHand(_ reason: String) -> Bool { reason == "stopped" || reason == "cancelled" }

    private func end(reason: String) {
        Self.log.notice("session ended: \(reason, privacy: .public)")
        generation += 1
        results = nil
        analyzer = nil
        if Self.active === self { Self.active = nil }
        let text = finalText
        set(.idle)
        send(["type": "end", "reason": reason, "text": text])
        webView = screenPage
    }

    private func fail(_ run: Int, _ code: String, _ message: String) {
        guard run == generation, state != .idle else { return }
        send(["type": "error", "code": code, "message": message])
        stopAudio()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
        results?.cancel()
        volatileText = ""
        end(reason: "error")
    }

    private func heard(_ run: Int, _ text: String, isFinal: Bool) {
        guard run == generation else { return }
        lastWords = CFAbsoluteTimeGetCurrent()
        if isFinal {
            finalText += text
            volatileText = ""
        } else {
            volatileText = text
        }
        send([
            "type": "transcript",
            "final": finalText,
            "volatile": volatileText,
            "text": finalText + volatileText,
            "isFinal": isFinal,
        ])
    }

    private func set(_ next: State) {
        let was = state
        state = next
        cue(from: was, to: next)
        if next == .idle { endHeard = true }
        #if os(iOS)
        // A phone stays awake while it listens, as a call does: it never
        // locks itself on someone speaking. Locked by a press, it stops.
        UIApplication.shared.isIdleTimerDisabled = next != .idle
        #endif
        var body: [String: Any] = ["type": "state", "state": next.rawValue]
        if let engineName { body["engine"] = engineName }
        if let localeID { body["locale"] = localeID }
        send(body)
    }

    /// Felt and heard as the microphone goes on and off, as the system's own
    /// dictation is: a tap the moment the press is taken, the "began" tone
    /// when it truly hears, and the "ended" tone with a tap when it lets go.
    /// Nothing on a Mac.
    private func cue(from was: State, to next: State) {
        #if os(iOS)
        guard was != next else { return }
        switch (was, next) {
        case (.idle, .preparing):
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case (_, .listening):
            Self.tone(.began)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case (.listening, .stopping), (.listening, .idle):
            guard endHeard else { break }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Self.tone(.ended)
        default:
            break
        }
        #endif
    }

    #if os(iOS)
    /// The system's recording tones (the files behind system sounds 1113
    /// and 1114), played on the app's own audio session rather than as
    /// system sounds. A system sound is a ringer sound: the ring switch
    /// silences it, and with AirPods playing music it was not heard at all.
    /// Played on the session that records, it is a sound like any the app
    /// makes: at the media volume, through whatever is playing (AirPods,
    /// the speaker), mixed over the music, never stopping it.
    enum Tone: String {
        case began = "begin_record", ended = "end_record"
        var systemSound: SystemSoundID { self == .began ? 1113 : 1114 }
        var file: URL { URL(fileURLWithPath: "/System/Library/Audio/UISounds/\(rawValue).caf") }
    }
    /// Felt and heard as listening follows the person to another page: a
    /// light tap and one short high tick, quieter than the start, as a
    /// browser's page plays it (the extension's page module, `switch`).
    static func cueSwitch() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let player = try? AVAudioPlayer(data: tick) else { return }
        play(player)
    }

    /// The tick: 1318.51 Hz (E6), up in 10 ms and ringing out over 90 ms,
    /// as a short WAV made once.
    private static let tick: Data = {
        let rate = 44_100.0, length = 0.1, freq = 1318.51
        let count = Int(rate * length)
        var samples = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / rate
            let envelope = t < 0.01 ? t / 0.01 : exp(-(t - 0.01) * 60)
            let value = Int16(sin(2 * .pi * freq * t) * envelope * 0.35 * Double(Int16.max))
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }
        var wav = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + samples.count))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); put(UInt32(samples.count))
        wav.append(samples)
        return wav
    }()

    /// The tone playing, held until it ends; the session is let go after it.
    private static var tonePlayer: AVAudioPlayer?
    private static var toneEnds: CFAbsoluteTime = 0
    /// Below the media volume: a cue, not a sound to listen to.
    static let toneVolume: Float = 0.6

    static func tone(_ tone: Tone) {
        let session = AVAudioSession.sharedInstance()
        // Mixed, never taking the output from what plays: the category the
        // session records in (or will), so playing it changes nothing.
        if session.category != .playAndRecord {
            try? session.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        }
        guard (try? session.setActive(true)) != nil,
              let player = try? AVAudioPlayer(contentsOf: tone.file)
        else {
            // No file to play (a system that moved it): the system sound.
            AudioServicesPlaySystemSound(tone.systemSound)
            return
        }
        if !play(player) { AudioServicesPlaySystemSound(tone.systemSound) }
    }

    /// Plays a cue on the app's audio session, mixed over what plays, and
    /// holds it until it ends. False when it would not play.
    @discardableResult
    private static func play(_ player: AVAudioPlayer) -> Bool {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        }
        guard (try? session.setActive(true)) != nil else { return false }
        player.volume = toneVolume
        player.prepareToPlay()
        guard player.play() else { return false }
        tonePlayer = player
        toneEnds = CFAbsoluteTimeGetCurrent() + player.duration
        // Played after the microphone let go (a cancel, an error): the
        // session it woke goes back once the tone is over.
        if active == nil { letGoOfSession() }
        return true
    }

    /// Bumped each time a session opens the app's audio session: a letting
    /// go that was waiting on a tone leaves alone one opened since.
    private static var opened = 0

    /// Lets go of the app's audio session once the microphone is closed and
    /// no tone is still sounding (deactivating under a tone cut it off).
    /// Others are told, so music that ducked comes back.
    static func letGoOfSession() { letGoOfSession(since: opened) }

    private static func letGoOfSession(since: Int) {
        guard since == opened else { return }
        let left = toneEnds - CFAbsoluteTimeGetCurrent()
        if left > 0 {
            // Kept: the tone's own end, known from its length, plus a
            // margin so letting go does not clip its tail.
            DispatchQueue.main.asyncAfter(deadline: .now() + left + 0.15) {
                MainActor.assumeIsolated { letGoOfSession(since: since) }
            }
            return
        }
        tonePlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    #endif

    // MARK: The microphone

    private func startAudio(into format: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation, run: Int) async throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // Play and record, mixed: a page's own sounds keep playing, and the
        // speaker stays the speaker (record alone would route to the earpiece).
        // Bluetooth headphones only ever play (A2DP), and the device's own
        // microphone hears. Recording through them changes how they are
        // connected: the hands-free profile turns them into a telephone,
        // and even full-bandwidth recording (`bluetoothHighQualityRecording`)
        // reconnects them as listening starts and again as it stops, cutting
        // out whatever they were playing (music, a call to another app) both
        // times. Left alone, what plays goes on playing, unbroken.
        try session.setCategory(
            .playAndRecord, mode: .default,
            options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        // The taps and tones of the microphone going on and off (`cue`): a
        // session that records silences both unless told otherwise.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        Self.opened += 1
        try session.setActive(true)
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            // An interruption is not the end of listening: a page's own
            // audio coming or going (a web view made or let go of, as the
            // person moves between screens) raises one too, for a moment.
            // The microphone is opened again, as for any input that went
            // quiet; one that will not come back (a call holds it) ends the
            // session once the retries run out (`reopen`).
            let info = note.userInfo ?? [:]
            let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let type = AVAudioSession.InterruptionType(rawValue: raw)
            let suspended = info[AVAudioSessionInterruptionWasSuspendedKey] as? Bool ?? false
            Self.log.notice("interruption \(type == .began ? "began" : "ended", privacy: .public) (was suspended: \(suspended, privacy: .public))")
            // One that ends finds the microphone open again already, mostly:
            // only a quiet one is opened again.
            Task { @MainActor in
                guard let self else { return }
                if type == .began || (self.pump?.silentFor ?? 1) > 0.5 { self.reopen() }
            }
        }
        mediaReset = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main
        ) { [weak self] _ in
            Self.log.notice("media services were reset: reopening")
            Task { @MainActor in self?.reopen() }
        }
        #endif
        target = format
        self.feed = feed
        try await openInput(run: run)
    }

    /// Opening a microphone can take seconds (an iPhone over Continuity
    /// wakes and connects; AirPods change how they are connected), and
    /// blocks while it does: it is done here, never on the main thread.
    private static let audioQueue = DispatchQueue(label: "hyperkit.dictation.audio", qos: .userInitiated)

    /// The input being opened, from the moment it is asked for until it
    /// hears: a page shows it connecting.
    private(set) var connecting: String?

    /// Opens the chosen microphone onto the session's feed. Where the chosen
    /// one will not open, the system's input hears instead.
    private func openInput(run: Int) async throws {
        guard let target, let feed else { throw DictationError.noMicrophone }
        let onLevel: (Float) -> Void = { [weak self] level in
            DispatchQueue.main.async { self?.level(level, run: run) }
        }
        #if os(iOS)
        // Again, each time: a page's own sound may have changed the app's
        // session since listening began, and a session that may not record
        // opens an input that hears nothing.
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        }
        try? session.setActive(true)
        let wanted = ShellMicrophones.apply(to: session)
        let device: UInt32? = nil
        #else
        let choice = ShellMicrophones.chosen()
        let wanted = choice?.id
        let device = choice.flatMap { ShellMicrophones.deviceID(for: $0.id) }
        #endif
        connecting = wanted
        ShellMicrophones.changed()
        defer { connecting = nil }
        var opened: (AVAudioEngine, AudioPump)
        do {
            opened = try await Self.open(device: device, target: target, feed: feed, onLevel: onLevel)
            hearing = wanted
        } catch where device != nil {
            opened = try await Self.open(device: nil, target: target, feed: feed, onLevel: onLevel)
            #if os(macOS)
            hearing = ShellMicrophones.inputs().first(where: \.isDefault)?.id
            #endif
        }
        let (engine, pump) = opened
        guard run == generation, state == .preparing || state == .listening else {
            Self.close(engine)
            return
        }
        audio = engine
        self.pump = pump
        // The system stops an engine whose device changes under it (the
        // microphone unplugged, its format changed): open it again.
        engineChanged = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                ShellDictation.log.notice("engine configuration changed: reopening")
                self?.reopen()
            }
        }
        watch(run: run)
        connecting = nil
        ShellMicrophones.changed()
        // Picked again while this one was connecting.
        if ShellMicrophones.chosen()?.id != wanted, wanted != nil { inputsChanged() }
    }

    private static func open(
        device: UInt32?, target: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping (Float) -> Void
    ) async throws -> (AVAudioEngine, AudioPump) {
        try await withCheckedThrowingContinuation { done in
            audioQueue.async {
                do {
                    let engine = AVAudioEngine()
                    #if os(macOS)
                    if let device { ShellMicrophones.use(device, on: engine) }
                    #endif
                    let input = engine.inputNode
                    let natural = input.outputFormat(forBus: 0)
                    guard natural.sampleRate > 0, natural.channelCount > 0 else {
                        throw DictationError.noMicrophone
                    }
                    let pump = try AudioPump(from: natural, to: target, feed: feed, onLevel: onLevel)
                    pump.install(on: input, format: natural)
                    engine.prepare()
                    do { try engine.start() } catch {
                        input.removeTap(onBus: 0)
                        throw error
                    }
                    done.resume(returning: (engine, pump))
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    /// Stopping a device can block as opening it does.
    private static func close(_ engine: AVAudioEngine) {
        audioQueue.async {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    private func watch(run: Int) {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, run == self.generation, self.state == .listening || self.state == .preparing else {
                    timer.invalidate()
                    return
                }
                if self.state == .listening, self.silenceLimit > 0,
                   CFAbsoluteTimeGetCurrent() - self.lastWords > self.silenceLimit {
                    Self.log.notice("no words for \(Int(self.silenceLimit), privacy: .public)s: ending")
                    timer.invalidate()
                    Task { await self.stop(reason: "silence") }
                    return
                }
                guard let pump = self.pump, !self.reopening else { return }
                if pump.silentFor > 1.5 {
                    Self.log.error("microphone delivered nothing for \(pump.silentFor, privacy: .public)s: reopening")
                    self.reopen()
                }
            }
        }
    }

    private func closeInput() {
        if let engineChanged { NotificationCenter.default.removeObserver(engineChanged) }
        engineChanged = nil
        if let audio { Self.close(audio) }
        audio = nil
        pump = nil
    }

    /// A microphone came or went, the system's input moved, or the person
    /// picked another: a session hearing through anything but the one it
    /// should moves over without stopping.
    func inputsChanged() {
        guard audio != nil else { return }
        #if os(iOS)
        // iOS routes the session's input itself; only a pin it no longer
        // follows needs the input opened again. (A route change mid-session
        // that stops the engine is caught by the watchdog.)
        guard let pinned = ShellMicrophones.pinned,
              ShellMicrophones.inputs().contains(where: { $0.id == pinned }),
              pinned != hearing else { return }
        #else
        guard ShellMicrophones.chosen()?.id != hearing else { return }
        #endif
        Self.log.notice("input changed: reopening (was \(self.hearing ?? "none", privacy: .public))")
        reopen()
    }

    private func reopen() {
        guard audio != nil, !reopening, state == .preparing || state == .listening else { return }
        reopening = true
        let run = generation
        closeInput()
        Task { [weak self] in
            // A moment for the device to settle, then again a few times: a
            // session the system is reconfiguring may not open at once.
            var last: Error?
            // Twelve seconds in all: long enough for a web view's audio or
            // a headphone to settle, short of holding a dead microphone on
            // through a call.
            // Kept: a back-off between tries. The system says the route
            // changed, not when a device will open.
            for wait in [150, 400, 1000, 2000, 3500, 5000] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self else { return }
                guard run == self.generation, self.state != .idle, self.state != .stopping else {
                    self.reopening = false
                    return
                }
                do {
                    try await self.openInput(run: run)
                    Self.log.notice("microphone reopened")
                    self.reopening = false
                    return
                } catch {
                    last = error
                    Self.log.error("reopen failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            guard let self else { return }
            self.reopening = false
            self.fail(run, "unavailable", last?.localizedDescription ?? "No microphone is connected.")
        }
    }

    private func stopAudio() {
        watchdog?.invalidate()
        watchdog = nil
        closeInput()
        pump?.finish()
        feed?.finish()
        feed = nil
        target = nil
        hearing = nil
        #if os(iOS)
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        if let mediaReset { NotificationCenter.default.removeObserver(mediaReset) }
        mediaReset = nil
        // Once the "ended" tone, which may be sounding, is over.
        Self.letGoOfSession()
        #endif
    }

    /// How loud, 0 to 1, about twenty times a second: enough for a page to
    /// draw a microphone that moves with the voice.
    private func level(_ level: Float, run: Int) {
        guard run == generation, state == .listening else { return }
        ShellMicrophones.sessionHeard(level, on: hearing)
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastLevel >= 0.05 else { return }
        lastLevel = now
        send(["type": "level", "level": (Double(level) * 100).rounded() / 100])
    }

    // MARK: Which engine

    struct Pick {
        let module: any SpeechModule
        let engine: String
        let locale: Locale
        /// Made only for a session: a stream starts reading the model's results.
        let results: () -> AsyncThrowingStream<(String, Bool), Error>
    }

    /// The best model for the language: the newer transcriber where the
    /// device has it, the dictation one (the keyboard's) everywhere else.
    static func module(for locale: Locale) async -> Pick? {
        if SpeechTranscriber.isAvailable,
           let found = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let module = SpeechTranscriber(locale: found, preset: .progressiveTranscription)
            return Pick(module: module, engine: "speech", locale: found, results: { stream(module.results) {
                (String($0.text.characters), $0.isFinal)
            } })
        }
        if let found = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            let module = DictationTranscriber(locale: found, preset: .progressiveLongDictation)
            return Pick(module: module, engine: "dictation", locale: found, results: { stream(module.results) {
                (String($0.text.characters), $0.isFinal)
            } })
        }
        return nil
    }

    private static func stream<S: AsyncSequence & Sendable>(
        _ source: S, _ map: @escaping @Sendable (S.Element) -> (String, Bool)
    ) -> AsyncThrowingStream<(String, Bool), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await element in source { continuation.yield(map(element)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: To the page

    func send(_ body: [String: Any]) {
        if held != nil {
            switch body["type"] as? String {
            case "level": return
            case "transcript": held!.removeAll { $0["type"] as? String == "transcript" }
            default: break
            }
            held!.append(body)
            return
        }
        Self.post(body, to: webView)
    }

    /// One message to one page, whatever the session's page is.
    static func post(_ body: [String: Any], to page: WKWebView?) {
        guard let page,
              let data = try? JSONSerialization.data(withJSONObject: body),
              let json = String(data: data, encoding: .utf8)
        else { return }
        page.evaluateJavaScript("window.__shellDictation && window.__shellDictation(\(json));")
    }

    enum DictationError: LocalizedError {
        case noMicrophone
        var errorDescription: String? { "No microphone is connected." }
    }

    /// The page's half: `window.shellDictation`, there from the document's
    /// start so a page can tell at once that it may offer dictation, and
    /// the `shell:dictation` events it hears back on.
    public static let script = """
    (function() {
      if (window.shellDictation) { return; }
      var post = function(msg) {
        msg.kind = "dictation";
        try { window.webkit.messageHandlers.shell.postMessage(msg); } catch (e) {}
      };
      var next = 1, waiting = {};
      var ask = function(msg) {
        return new Promise(function(resolve) {
          msg.id = next++;
          waiting[msg.id] = resolve;
          post(msg);
        });
      };
      var api = {
        available: true,
        state: "idle",
        start: function(opts) {
          opts = opts || {};
          var msg = {op: "start", locale: opts.locale || null, vocabulary: Array.isArray(opts.vocabulary) ? opts.vocabulary.map(String) : []};
          if (typeof opts.silence === "number") { msg.silence = opts.silence; }
          post(msg);
        },
        stop: function() { post({op: "stop"}); },
        claim: function() { post({op: "claim"}); },
        cancel: function() { post({op: "cancel"}); },
        status: function(opts) {
          return ask({op: "status", locale: opts && opts.locale || null});
        },
        inputs: function() { return ask({op: "inputs"}); },
        select: function(id) { post({op: "select", input: id == null ? null : String(id)}); },
        meter: function(on) { post({op: "meter", on: on !== false}); }
      };
      Object.defineProperty(window, "shellDictation", {value: api});
      window.__shellDictation = function(detail) {
        if (detail.type === "state") { api.state = detail.state; }
        if (detail.id && waiting[detail.id]) {
          waiting[detail.id](detail);
          delete waiting[detail.id];
        }
        window.dispatchEvent(new CustomEvent("shell:dictation", {detail: detail}));
      };
      var mark = function() { document.documentElement.classList.add("shell-dictation"); };
      if (document.documentElement) { mark(); } else { document.addEventListener("DOMContentLoaded", mark); }
    })();
    """
}

/// The microphone's buffers, on the audio thread: converted to the format
/// the model takes and handed to it, and measured for how loud they are.
final class AudioPump: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let target: AVAudioFormat
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: (Float) -> Void
    private let lock = NSLock()
    private var lastBuffer = CFAbsoluteTimeGetCurrent()

    /// Seconds since the microphone last delivered: a running engine
    /// delivers about ten times a second, silence or not.
    var silentFor: Double { CFAbsoluteTimeGetCurrent() - lock.withLock { lastBuffer } }

    init(from: AVAudioFormat, to: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation,
         onLevel: @escaping (Float) -> Void) throws {
        target = to
        self.feed = feed
        self.onLevel = onLevel
        if from == to {
            converter = nil
        } else if let converter = AVAudioConverter(from: from, to: to) {
            self.converter = converter
        } else {
            throw ShellDictation.DictationError.noMicrophone
        }
    }

    func install(on node: AVAudioInputNode, format: AVAudioFormat) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [self] buffer, _ in
            lock.withLock { lastBuffer = CFAbsoluteTimeGetCurrent() }
            onLevel(Self.loudness(buffer))
            if let converted = convert(buffer) { feed.yield(AnalyzerInput(buffer: converted)) }
        }
    }

    func finish() { feed.finish() }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }

    /// Root mean square of the first channel, as decibels from -50 (quiet
    /// room) to 0, mapped to 0...1.
    static func loudness(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = (sum / Float(n)).squareRoot()
        let db = 20 * log10(max(rms, 0.000_001))
        return min(1, max(0, (db + 50) / 50))
    }
}
