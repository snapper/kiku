import CoreAudio
import CoreMediaIO
import Foundation
import IOKit

/// Streaming-safe mode: notices when you're live (a microphone or camera in use, the GPU busy,
/// the Mac hot or in Low Power Mode) so kiku holds its automatic work (watch-folder
/// transcription, background chat notes) until you're done. Work you start yourself still runs.
@MainActor
final class LiveActivityMonitor: ObservableObject {
    static let shared = LiveActivityMonitor()

    // Settings keys (all on unless turned off).
    static let enabledKey = "streamingSafe"
    static let micCameraKey = "streamingSafeMicCamera"
    static let gpuKey = "streamingSafeGPU"
    static let heatKey = "streamingSafeHeat"
    /// Run speaker separation on the CPU and Neural Engine only (read by the pipeline).
    static let keepOffGPUKey = "keepSpeakerSeparationOffGPU"
    /// Apps whose microphone use doesn't count (newline-separated bundle IDs), added with Ignore.
    static let ignoredAppsKey = "streamingSafeIgnoredApps"

    /// Ignored to begin with: background audio engines that capture all the time, whether or
    /// not you're live (Rogue Amoeba's, behind Audio Hijack, SoundSource and Loopback). They go
    /// into your ignored list once, so you can remove them like anything else.
    static let defaultIgnored = ["com.rogueamoeba.arkaudiod", "com.rogueamoeba.ace", "com.rogueamoeba.aceagent"]
    private static let seededKey = "streamingSafeIgnoredSeeded"

    /// Add the defaults to the ignored list the first time (keeping anything already there).
    static func seedIgnoredAppsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: seededKey) else { return }
        var list = (defaults.string(forKey: ignoredAppsKey) ?? "")
            .split(whereSeparator: \.isNewline).map(String.init)
        for id in defaultIgnored where !list.contains(where: { $0.lowercased() == id }) { list.append(id) }
        defaults.set(list.joined(separator: "\n"), forKey: ignoredAppsKey)
        defaults.set(true, forKey: seededKey)
    }

    static var ignoredApps: Set<String> {
        seedIgnoredAppsIfNeeded()
        return Set(userIgnoredApps.map { $0.lowercased() })
    }

    /// Readable names for helper processes that capture on behalf of another app.
    static func friendlyName(_ bundleID: String) -> String {
        let id = bundleID.lowercased()
        if id == "com.rogueamoeba.arkaudiod" { return "Rogue Amoeba audio engine (Audio Hijack, SoundSource, Loopback)" }
        if id.hasPrefix("com.rogueamoeba.ace") { return "Rogue Amoeba audio capture (older versions)" }
        if id.hasPrefix("com.apple.webkit") { return "a web page in Safari or a web app" }
        if id.hasPrefix("com.google.chrome") { return "Google Chrome" }
        if id.hasPrefix("com.microsoft.edgemac") { return "Microsoft Edge" }
        if id.hasPrefix("org.mozilla.firefox") { return "Firefox" }
        if id.hasPrefix("company.thebrowser") { return "Arc" }
        if id == "us.zoom.xos" { return "Zoom" }
        if id.hasPrefix("com.microsoft.teams") { return "Microsoft Teams" }
        if id == "com.apple.facetime" || id.hasPrefix("com.apple.avconferenced") { return "FaceTime" }
        return bundleID
    }

    /// Apps whose microphone use is ignored (the defaults plus any you added).
    static var userIgnoredApps: [String] {
        (UserDefaults.standard.string(forKey: ignoredAppsKey) ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Count an ignored app's microphone use again.
    func unignore(app bundleID: String) {
        let list = Self.userIgnoredApps.filter { $0.lowercased() != bundleID.lowercased() }
        UserDefaults.standard.set(list.joined(separator: "\n"), forKey: Self.ignoredAppsKey)
        AppLog.info("live", "counting microphone use by \(bundleID) again")
        check()
    }

    /// Stop counting an app's microphone use.
    func ignore(app bundleID: String) {
        var list = (UserDefaults.standard.string(forKey: Self.ignoredAppsKey) ?? "")
            .split(whereSeparator: \.isNewline).map(String.init)
        guard !list.contains(bundleID) else { return }
        list.append(bundleID)
        UserDefaults.standard.set(list.joined(separator: "\n"), forKey: Self.ignoredAppsKey)
        AppLog.info("live", "ignoring microphone use by \(bundleID)")
        check()
    }

    static func setting(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Why automatic work is on hold right now (empty = it isn't).
    @Published private(set) var reasons: [String] = []
    /// Latest overall GPU use, 0–100 (nil if macOS doesn't report it).
    @Published private(set) var gpuPercent: Int?
    /// The app currently counted as using a microphone (for the Ignore button).
    @Published private(set) var microphoneApp: String?

    var shouldHold: Bool { !reasons.isEmpty }
    var summary: String { reasons.joined(separator: ", ") }

    /// GPU use at or above this for `busyAfter` seconds counts as busy, until it has stayed
    /// below for `quietAfter` seconds.
    private let gpuThreshold = 60
    private let busyAfter: TimeInterval = 15
    private let quietAfter: TimeInterval = 60
    private var gpuHighSince: Date?
    private var gpuLowSince: Date?
    private var gpuBusy = false

    private var loop: Task<Void, Never>?
    private var lastLogged = ""

    func start() {
        Self.seedIgnoredAppsIfNeeded()
        check()
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func check() {
        var now: [String] = []
        if Self.setting(Self.enabledKey) {
            if Self.setting(Self.micCameraKey) {
                let who = Self.microphoneUser()
                if microphoneApp != who.flatMap({ $0.isEmpty ? nil : $0 }) { microphoneApp = who.flatMap { $0.isEmpty ? nil : $0 } }
                if let who { now.append(who.isEmpty ? "microphone in use" : "microphone in use (\(Self.friendlyName(who)))") }
                if Self.cameraInUse() { now.append("camera in use") }
            }
            if Self.setting(Self.gpuKey), updateGPU() { now.append("GPU busy") }
            if Self.setting(Self.heatKey) {
                let thermal = ProcessInfo.processInfo.thermalState
                if thermal == .serious || thermal == .critical { now.append("Mac running hot") }
                if ProcessInfo.processInfo.isLowPowerModeEnabled { now.append("Low Power Mode") }
            }
        }
        if now != reasons { reasons = now }
        let line = summary
        if line != lastLogged {
            AppLog.info("live", line.isEmpty ? "automatic work resumed" : "holding automatic work: \(line)")
            lastLogged = line
        }
    }

    // MARK: - GPU

    /// Sustained-use tracking with hysteresis. Readings are ignored while kiku itself is using
    /// Apple's model (chat), so kiku doesn't pause itself.
    private func updateGPU() -> Bool {
        let percent = Self.gpuUtilization()
        gpuPercent = percent
        guard let percent, !ChatPreparer.shared.isUsingModel else { return gpuBusy }
        let now = Date()
        if percent >= gpuThreshold {
            gpuLowSince = nil
            if gpuHighSince == nil { gpuHighSince = now }
            if let since = gpuHighSince, now.timeIntervalSince(since) >= busyAfter { gpuBusy = true }
        } else {
            gpuHighSince = nil
            if gpuLowSince == nil { gpuLowSince = now }
            if let since = gpuLowSince, now.timeIntervalSince(since) >= quietAfter { gpuBusy = false }
        }
        return gpuBusy
    }

    /// Overall GPU use from the graphics driver's statistics (the figure Activity Monitor shows).
    static func gpuUtilization() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Int?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let stats = dict["PerformanceStatistics"] as? [String: Any],
               let value = stats["Device Utilization %"] as? NSNumber {
                best = max(best ?? 0, value.intValue)
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return best
    }

    // MARK: - Microphone

    /// The app recording from a microphone ("" if macOS can't say which), or nil if none is.
    static func microphoneUser() -> String? {
        if #available(macOS 14.2, *) { return processRecordingInput() }
        return inputDeviceRunning() ? "" : nil
    }

    /// Per-app check (macOS 14.2+): only apps actually capturing input count, so playing sound
    /// through an audio interface doesn't look like recording.
    @available(macOS 14.2, *)
    private static func processRecordingInput() -> String? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        let me = getpid()
        let ignored = ignoredApps
        for id in ids {
            guard uint32(id, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            if AudioObjectGetPropertyData(id, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid == me { continue }
            let app = bundleID(of: id) ?? ""
            if ignored.contains(app.lowercased()) { continue }
            return app
        }
        return nil
    }

    @available(macOS 14.2, *)
    private static func bundleID(of process: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &addr, 0, nil, &size, &value) == noErr,
              let s = value?.takeRetainedValue() as String?, !s.isEmpty
        else { return nil }
        return s
    }

    /// Fallback for older macOS: any input-only device running.
    private static func inputDeviceRunning() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return false }
        for id in ids where streamCount(id, kAudioDevicePropertyScopeInput) > 0 && streamCount(id, kAudioDevicePropertyScopeOutput) == 0 {
            if uint32(id, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 { return true }
        }
        return false
    }

    private static func streamCount(_ device: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    // MARK: - Camera

    /// Any camera (including virtual ones like OBS's) in use by any app.
    static func cameraInUse() -> Bool {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &ids) == noErr else { return false }
        for id in ids {
            var runAddr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var running: UInt32 = 0
            var got: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &runAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &got, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }
}
