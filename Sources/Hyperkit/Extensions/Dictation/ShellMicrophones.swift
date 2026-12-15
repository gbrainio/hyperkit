import AVFoundation
import Foundation
import WebKit
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

/// The microphones dictation may hear through, which one the person picked,
/// and (on a Mac) how loud each one is while a page shows them a choice.
///
/// The system's own input is the default and is followed as it changes. A
/// person may pin one instead; the pin is kept for the app (not per page)
/// and outlives the microphone being unplugged: while it is away the system
/// input hears, and when it comes back it hears again.
@MainActor
enum ShellMicrophones {
    struct Input: Equatable {
        /// Stable across launches: the CoreAudio device UID on a Mac, the
        /// port UID on iOS.
        let id: String
        let name: String
        /// `builtIn`, `usb`, `bluetooth`, `headset`, `phone` (an iPhone
        /// heard over Continuity), `display`, `car`, `virtual` or `other`.
        let kind: String
        let isDefault: Bool

        var json: [String: Any] { ["id": id, "name": name, "kind": kind, "default": isDefault] }
    }

    private static let pinKey = "Hyperkit.dictation.input"
    private static let pinNameKey = "Hyperkit.dictation.inputName"

    /// The input the person pinned, or nil for the system's.
    static var pinned: String? { UserDefaults.standard.string(forKey: pinKey) }

    static func pin(_ id: String?) {
        let defaults = UserDefaults.standard
        guard let id, !id.isEmpty else {
            defaults.removeObject(forKey: pinKey)
            defaults.removeObject(forKey: pinNameKey)
            return
        }
        defaults.set(id, forKey: pinKey)
        if let name = inputs().first(where: { $0.id == id })?.name { defaults.set(name, forKey: pinNameKey) }
    }

    /// The input a session would hear through now: the pinned one where it
    /// is connected, the system's otherwise.
    static func chosen(in list: [Input]? = nil) -> Input? {
        let list = list ?? inputs()
        if let pinned, let found = list.first(where: { $0.id == pinned }) { return found }
        return list.first(where: \.isDefault) ?? list.first
    }

    /// Everything a page needs to draw the choice.
    static func describe(using: String?) -> [String: Any] {
        let list = inputs()
        var body: [String: Any] = [
            "inputs": list.map(\.json),
            "selected": pinned as Any? ?? NSNull(),
            "meters": canMeterAll,
        ]
        if let pinned, !list.contains(where: { $0.id == pinned }) {
            // Pinned but not connected: the page can say so by name.
            body["missing"] = UserDefaults.standard.string(forKey: pinNameKey) ?? "Microphone"
        }
        if let id = using ?? chosen(in: list)?.id { body["using"] = id }
        // Being opened: from the pick until it hears, which can take seconds.
        if let id = ShellDictation.active?.connecting { body["connecting"] = id }
        return body
    }

    // MARK: Pages told when the inputs change

    /// Every page that can dictate, told when a microphone comes or goes,
    /// the system's input changes, or the pin moves.
    private static let pages = NSHashTable<WKWebView>.weakObjects()
    private static var announcing = false
    static var onChange: (() -> Void)?

    static func register(_ page: WKWebView) {
        pages.add(page)
        watch()
    }

    /// Debounced: plugging a device in raises several notices at once. The
    /// delay is the debounce, the time those notices take to come; there
    /// is no signal for the last of them.
    static func changed() {
        guard !announcing else { return }
        announcing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            MainActor.assumeIsolated {
                announcing = false
                onChange?()
                var body = describe(using: ShellDictation.active?.hearing)
                body["type"] = "inputs"
                for page in pages.allObjects { ShellDictation.post(body, to: page) }
            }
        }
    }

    // MARK: Levels for every input (Mac)

    /// Whether a page can be shown every input's level at once. A Mac can
    /// open each microphone side by side; an iPhone hears through one at a
    /// time, so only the session's own level moves there.
    static var canMeterAll: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private static var meterUntil: Date?
    private static var meterPages = NSHashTable<WKWebView>.weakObjects()
    private static var meterTimer: Timer?
    #if os(macOS)
    private static var meters: [String: MeterTap] = [:]
    private static var opening: Set<String> = []
    private static let meterQueue = DispatchQueue(label: "hyperkit.dictation.meters", qos: .userInitiated)
    #endif
    /// The running session's own level, by the input it hears through: that
    /// microphone is open already, and Bluetooth is only ever measured this way.
    private static var sessionLevel: (id: String, level: Float)?

    /// A page shows the choice (`on`) or stops showing it. Measuring lasts a
    /// few seconds unless asked again, so a page that goes away without
    /// saying so does not leave microphones open.
    static func meter(_ on: Bool, for page: WKWebView?) {
        guard on else {
            if let page { meterPages.remove(page) }
            if meterPages.allObjects.isEmpty { stopMetering() }
            return
        }
        if let page { meterPages.add(page) }
        meterUntil = Date().addingTimeInterval(8)
        #if os(macOS)
        if AVAudioApplication.shared.recordPermission == .granted { openMeters() }
        #endif
        if meterTimer == nil {
            meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { _ in
                MainActor.assumeIsolated { tick() }
            }
        }
    }

    static func sessionHeard(_ level: Float, on id: String?) {
        guard let id else { return }
        sessionLevel = (id, level)
    }

    private static func tick() {
        guard let until = meterUntil, until > Date(), !meterPages.allObjects.isEmpty else {
            return stopMetering()
        }
        var levels: [String: Double] = [:]
        #if os(macOS)
        for (id, tap) in meters { levels[id] = rounded(tap.level) }
        #endif
        if let sessionLevel, ShellDictation.active?.hearing == sessionLevel.id {
            levels[sessionLevel.id] = rounded(sessionLevel.level)
        }
        let body: [String: Any] = ["type": "meters", "levels": levels]
        for page in meterPages.allObjects { ShellDictation.post(body, to: page) }
    }

    private static func rounded(_ level: Float) -> Double { (Double(level) * 100).rounded() / 100 }

    private static func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
        meterUntil = nil
        meterPages.removeAllObjects()
        #if os(macOS)
        let closing = Array(meters.values)
        meterQueue.async { for tap in closing { tap.close() } }
        meters = [:]
        #endif
    }

    #if os(macOS)
    /// Opens a meter on each input not open already. Not Bluetooth: opening
    /// AirPods' microphone turns them into a telephone and cuts out what
    /// they play. Not an iPhone over Continuity: it would wake the phone's
    /// microphone. Those move only while a session hears through them.
    private static func openMeters() {
        let list = inputs()
        let wanted = Set(list.filter { $0.kind != "bluetooth" && $0.kind != "phone" }.map(\.id))
        for (id, tap) in meters where !wanted.contains(id) {
            meterQueue.async { tap.close() }
            meters[id] = nil
        }
        // Opened one at a time, away from the main thread: a device can take
        // a moment to open, and the page must not stop while it does.
        for id in wanted where meters[id] == nil && !opening.contains(id) {
            guard let device = deviceID(for: id) else { continue }
            opening.insert(id)
            meterQueue.async {
                let tap = MeterTap(device: device)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        opening.remove(id)
                        guard let tap else { return }
                        if meterTimer == nil { meterQueue.async { tap.close() } } else { meters[id] = tap }
                    }
                }
            }
        }
    }
    #endif

    // MARK: Listing

    #if os(macOS)
    static func inputs() -> [Input] {
        let fallback = defaultDevice()
        return devices().compactMap { device -> Input? in
            guard inputChannels(device) > 0, !isHidden(device),
                  let uid = string(device, kAudioDevicePropertyDeviceUID),
                  let name = string(device, kAudioObjectPropertyName)
            else { return nil }
            // The aggregate devices the system makes for itself (voice
            // processing, a call) are not anything a person plugged in.
            if uid.hasPrefix("CADefaultDeviceAggregate") || name.hasPrefix("CADefaultDeviceAggregate") { return nil }
            return Input(id: uid, name: name, kind: kind(device), isDefault: device == fallback)
        }
    }

    static func deviceID(for uid: String) -> AudioDeviceID? {
        devices().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    /// The device a new engine hears through, set on its input before
    /// anything reads the input's format. Off the main thread: it can block.
    nonisolated static func use(_ device: AudioDeviceID, on engine: AVAudioEngine) {
        guard let unit = engine.inputNode.audioUnit else { return }
        var id = device
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private static var watching = false

    private static func watch() {
        guard !watching else { return }
        watching = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
                MainActor.assumeIsolated { changed() }
            }
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func devices() -> [AudioDeviceID] {
        var where_ = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &where_, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &where_, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func defaultDevice() -> AudioDeviceID? {
        var where_ = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    private static func inputChannels(_ device: AudioDeviceID) -> Int {
        var where_ = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &where_, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(device, &where_, 0, nil, &size, list) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func isHidden(_ device: AudioDeviceID) -> Bool {
        var where_ = address(kAudioDevicePropertyIsHidden)
        var hidden: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &hidden) == noErr && hidden != 0
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var where_ = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func kind(_ device: AudioDeviceID) -> String {
        var where_ = address(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &where_, 0, nil, &size, &transport) == noErr else { return "other" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "builtIn"
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeFireWire, kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypePCI, kAudioDeviceTransportTypeAVB: return "usb"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return "phone"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "virtual"
        default: return "other"
        }
    }
    #else
    static func inputs() -> [Input] {
        let session = AVAudioSession.sharedInstance()
        // The inputs are listed only once the session may record.
        if session.category != .playAndRecord {
            try? session.setCategory(
                .playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        }
        let current = session.currentRoute.inputs.first?.uid
        let ports = session.availableInputs ?? []
        return ports.map { port in
            let isDefault = current.map { $0 == port.uid } ?? (port.portType == .builtInMic)
            return Input(id: port.uid, name: port.portName, kind: kind(port.portType), isDefault: isDefault)
        }
    }

    /// Asks the session to hear through the chosen input. Called with the
    /// session active, before an engine reads its input's format.
    static func apply(to session: AVAudioSession) -> String? {
        guard let pinned, let port = session.availableInputs?.first(where: { $0.uid == pinned }) else {
            try? session.setPreferredInput(nil)
            return session.currentRoute.inputs.first?.uid
        }
        try? session.setPreferredInput(port)
        return port.uid
    }

    private static var watching = false

    private static func watch() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { changed() } }
    }

    private static func kind(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .builtInMic: "builtIn"
        case .headsetMic, .lineIn: "headset"
        case .usbAudio: "usb"
        case .bluetoothHFP, .bluetoothLE: "bluetooth"
        case .carAudio: "car"
        default: "other"
        }
    }
    #endif
}

#if os(macOS)
/// One microphone open only to be measured, while a page shows the choice.
private final class MeterTap: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var latest: Float = 0

    var level: Float { lock.withLock { latest } }

    init?(device: AudioDeviceID) {
        guard let unit = engine.inputNode.audioUnit else { return nil }
        var id = device
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else { return nil }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            let level = AudioPump.loudness(buffer)
            self?.lock.withLock { self?.latest = level }
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            return nil
        }
    }

    func close() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
#endif
