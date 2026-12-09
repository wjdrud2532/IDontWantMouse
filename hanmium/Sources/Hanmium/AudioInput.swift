import AVFoundation
import AppKit
import CoreAudio
import IOKit

/// 이퀄라이저 입력의 권한 상태
enum AudioPermission { case granted, denied, undetermined }

/// 이퀄라이저 입력 하나(노트북 소리 또는 마이크). 표본은 ring 에 모노로 쌓인다. 소리는 메모리에서 막대 값으로만 쓰고 어디에도 남기지 않는다.
protocol AudioInput: AnyObject {
    var ring: SampleRing { get }
    /// 시작하지 못하면 이유를 돌려준다
    func start() -> String?
    func stop()
    /// 장치가 바뀌어서 다시 시작해야 할 때 부른다(메인 스레드)
    var onRestartNeeded: (() -> Void)? { get set }
}

/// Core Audio 객체 속성 읽기
enum AudioObjects {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        let id = uint32(AudioObjectID(kAudioObjectSystemObject),
                        input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        return id.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let t = uint32(device, kAudioDevicePropertyTransportType)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    /// 이 프로세스의 Core Audio 프로세스 객체(소리 장치를 한 번이라도 쓴 뒤에 생긴다)
    static func processObject(pid: pid_t) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                             UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return err == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// 속성이 바뀌면 메인 스레드에서 알린다. 돌려준 블록으로 해제한다.
    static func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ handler: @escaping () -> Void) -> () -> Void {
        var address = address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block) == noErr else { return {} }
        return {
            var address = address
            AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
        }
    }
}

// MARK: 마이크

/// 장치 IOProc 이 넘겨준 버퍼를 모노로 섞어 넣는다. 채널이 섞인 버퍼 하나거나, 채널마다 따로 된 버퍼 여러 개다.
private func appendBuffers(_ input: UnsafePointer<AudioBufferList>, to ring: SampleRing) {
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    var mono: [UnsafePointer<Float>] = []
    var frames = Int.max
    for b in buffers {
        guard let data = b.mData, b.mNumberChannels > 0 else { continue }
        let channels = Int(b.mNumberChannels)
        let count = Int(b.mDataByteSize) / MemoryLayout<Float>.size / channels
        if channels > 1 {
            ring.append(interleaved: data.assumingMemoryBound(to: Float.self), channels: channels, frames: count)
            return
        }
        mono.append(UnsafePointer(data.assumingMemoryBound(to: Float.self)))
        frames = min(frames, count)
    }
    if !mono.isEmpty, frames != .max { ring.append(channels: mono, frames: frames) }
}

/// 마이크: macOS 기본 입력 장치에서 바로 받는다(출력 장치는 열지 않는다).
/// 블루투스 이어폰 마이크를 열면 이어폰이 통화 모드로 바뀌어 재생 음질이 떨어진다(설정 창에서 알린다).
final class MicInput: AudioInput {
    let ring = SampleRing()
    var onRestartNeeded: (() -> Void)?
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var unlisten: [() -> Void] = []
    private let queue = DispatchQueue(label: "Hanmium.equalizer.mic", qos: .userInteractive)

    static var permission: AudioPermission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .undetermined
        default: .denied
        }
    }

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
    }

    static var defaultIsBluetooth: Bool { AudioObjects.defaultDevice(input: true).map(AudioObjects.isBluetooth) ?? false }

    /// 노트북 덮개를 닫으면 macOS 가 내장 마이크를 하드웨어에서 끊어 0 만 들어온다
    static var builtInMuted: Bool {
        guard let device = AudioObjects.defaultDevice(input: true),
              AudioObjects.uint32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn else { return false }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let closed = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
        return closed ?? false
    }

    func start() -> String? {
        stop()
        guard let device = AudioObjects.defaultDevice(input: true) else { return "입력 장치가 없습니다" }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjects.address(kAudioDevicePropertyStreamFormat, scope: kAudioDevicePropertyScopeInput)
        let err = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &format)
        guard err == noErr, format.mSampleRate > 0, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
            return "입력 장치 형식을 읽지 못했습니다 (\(err))"
        }
        ring.reset(sampleRate: format.mSampleRate)
        let ring = ring
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, queue) { _, input, _, _, _ in
            appendBuffers(input, to: ring)
        }
        guard status == noErr, procID != nil else { return "마이크를 열지 못했습니다 (\(status))" }
        self.device = device
        status = AudioDeviceStart(device, procID)
        guard status == noErr else {
            stop()
            return "마이크를 열지 못했습니다 (\(status))"
        }
        // 기본 입력 장치나 그 표본율이 바뀌면 새로 연다
        unlisten.append(AudioObjects.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) {
            [weak self] in self?.onRestartNeeded?()
        })
        unlisten.append(AudioObjects.listen(device, kAudioDevicePropertyNominalSampleRate) { [weak self] in self?.onRestartNeeded?() })
        Log.write("이퀄라이저: 마이크 받기 시작 (\(Int(format.mSampleRate))Hz \(format.mChannelsPerFrame)채널"
            + (AudioObjects.isBluetooth(device) ? ", 블루투스" : "") + ")")
        return nil
    }

    func stop() {
        unlisten.forEach { $0() }
        unlisten = []
        if device != kAudioObjectUnknown, let procID {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        }
        procID = nil
        device = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}

// MARK: 노트북 소리

/// 노트북 소리(시스템 오디오 녹음) 권한. 공개 API 가 없어 TCC 를 직접 묻는다(없으면 모름으로 두고 그냥 시작한다).
enum SystemAudioPermission {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var status: AudioPermission {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessPreflight") else { return .undetermined }
        switch unsafeBitCast(sym, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undetermined
        }
    }

    static func request(_ done: @escaping (Bool) -> Void) {
        guard let tcc, let sym = dlsym(tcc, "TCCAccessRequest") else { return done(true) }
        unsafeBitCast(sym, to: Request.self)(service, nil) { ok in DispatchQueue.main.async { done(ok) } }
    }
}

/// 노트북 소리: Core Audio 프로세스 탭(macOS 14.2+)으로 모든 앱의 출력을 섞어 받는다(Hanmium 자신은 뺀다).
/// 탭을 담은 비공개 집합 장치를 만들고 그 입력을 읽는다. 비공개라 Hanmium 이 꺼지면 시스템이 함께 지운다.
@available(macOS 14.2, *)
final class SystemAudioInput: AudioInput {
    let ring = SampleRing()
    var onRestartNeeded: (() -> Void)?
    /// 시험용(--eq-selftest): 이 프로세스들만 받고 그 소리는 스피커로 내보내지 않는다
    var onlyProcesses: [AudioObjectID]?
    /// Hanmium 자신의 소리는 뺀다(시험에서만 끈다)
    var excludeSelf = true
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var unlisten: [() -> Void] = []
    private let queue = DispatchQueue(label: "Hanmium.equalizer.system", qos: .userInteractive)

    func start() -> String? {
        stop()
        let description: CATapDescription
        if let only = onlyProcesses {
            description = CATapDescription(stereoMixdownOfProcesses: only)
            description.muteBehavior = .muted
        } else {
            let me = excludeSelf ? AudioObjects.processObject(pid: getpid()) : nil
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: me.map { [$0] } ?? [])
            description.muteBehavior = .unmuted
        }
        description.name = "Hanmium 이퀄라이저"
        description.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(description, &tap)
        guard err == noErr else { return "소리 탭을 만들지 못했습니다 (\(err))" }
        tapID = tap

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjects.address(kAudioTapPropertyFormat)
        err = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format)
        guard err == noErr, format.mSampleRate > 0, format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
            stop()
            return "소리 탭 형식을 읽지 못했습니다 (\(err))"
        }

        // 집합 장치에는 탭만 넣는다. 출력 장치를 하위 장치로 넣으면 헤드셋처럼 마이크가 달린 장치의 입력까지 섞여 들어온다.
        let uid = "com.local.Hanmium.equalizer.\(UUID().uuidString)"
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Hanmium 이퀄라이저",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [] as [Any],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate)
        guard err == noErr else {
            stop()
            return "집합 장치를 만들지 못했습니다 (\(err))"
        }
        aggregateID = aggregate

        ring.reset(sampleRate: format.mSampleRate)
        let ring = ring
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, queue) { _, input, _, _, _ in
            appendBuffers(input, to: ring)
        }
        guard err == noErr, procID != nil else {
            stop()
            return "소리 받기를 시작하지 못했습니다 (\(err))"
        }
        err = AudioDeviceStart(aggregate, procID)
        guard err == noErr else {
            stop()
            return "소리 받기를 시작하지 못했습니다 (\(err))"
        }
        // 출력 장치가 바뀌면 탭 형식(표본율)이 바뀔 수 있다
        let rate = format.mSampleRate, channels = format.mChannelsPerFrame
        unlisten.append(AudioObjects.listen(tap, kAudioTapPropertyFormat) { [weak self] in
            var now = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var address = AudioObjects.address(kAudioTapPropertyFormat)
            AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &now)
            if now.mSampleRate != rate || now.mChannelsPerFrame != channels { self?.onRestartNeeded?() }
        })
        unlisten.append(AudioObjects.listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) {
            [weak self] in self?.onRestartNeeded?()
        })
        Log.write("이퀄라이저: 노트북 소리 받기 시작 (\(Int(format.mSampleRate))Hz \(format.mChannelsPerFrame)채널"
            + ((format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0 ? ", 채널 따로" : ", 채널 섞임") + ")")
        return nil
    }

    func stop() {
        unlisten.forEach { $0() }
        unlisten = []
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}
