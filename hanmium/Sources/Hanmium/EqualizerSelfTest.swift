import AVFoundation
import AppKit
import CoreAudio

/// `Hanmium --eq-selftest [그림 폴더]`: 노트북 소리 받기(프로세스 탭)를 스피커로 소리 내지 않고 확인한다.
/// 이 프로세스가 1kHz 사인을 재생하되, 그 소리만 받는 탭을 '음소거'로 걸어 두어 스피커로는 나가지 않는다.
/// 실제 앱이 쓰는 전체 탭(모든 앱 소리)에도 같은 사인이 들어오는지 함께 본다.
/// 권한이 같도록 Hanmium.app 신원으로 띄운다: open -n -W build/Hanmium.app --args --eq-selftest <폴더>
/// `--eq-selftest <폴더> render` 는 막대 그림만 저장하고 소리 장치·권한은 건드리지 않는다.
/// `--eq-selftest <폴더> demo [초]` 는 스피커로 나가지 않는 시험 음악을 재생해서, 실행 중인 Hanmium 메뉴 막대 이퀄라이저가
/// 움직이는 것을 볼 수 있게 한다(그 Hanmium 의 노트북 소리 탭에는 들어간다).
enum EqualizerSelfTest {
    /// 실행 중인 다른 Hanmium 의 메뉴 막대 항목 자리를 MenuBarAgent 에서 찾는다(StatusItemLocator 와 같은 길)
    static func locate() -> Int32 {
        let me = getpid()
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first(where: { $0.processIdentifier != me })?.processIdentifier else {
            print("✗ 실행 중인 Hanmium 이 없습니다")
            return 1
        }
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else {
            print("MenuBarAgent 없음(앱 쪽 단추 자리를 쓰는 macOS)")
            return 0
        }
        print("손쉬운 사용 권한: \(AXIsProcessTrusted())")
        let preferred = NSScreen.main.map { StatusItemLocator.cgRect($0.frame) }
        let start = CACurrentMediaTime()
        let found = StatusItemLocator.search(agent: agent.processIdentifier, pid: other, preferred: preferred)
        let ms = (CACurrentMediaTime() - start) * 1000
        guard let found else {
            print("✗ pid \(other) 항목을 찾지 못함 (\(Int(ms))ms, 화면 \(preferred.map { "\($0)" } ?? "없음"))")
            return 1
        }
        print("✓ pid \(other) 항목 자리 \(found.1) (\(Int(ms))ms)")
        return 0
    }

    static func run(outputDir: String?, renderOnly: Bool = false, demoSeconds: Double? = nil) -> Int32 {
        if let demoSeconds {
            if #available(macOS 14.2, *) { return demo(seconds: demoSeconds) }
            return 2
        }
        print("권한: 마이크 \(MicInput.permission), 시스템 오디오 녹음 \(SystemAudioPermission.status)")
        if let outputDir { renderSamples(to: outputDir) }
        if renderOnly { return 0 }
        let mic = micTest()
        guard #available(macOS 14.2, *) else {
            print("macOS 14.2 미만이라 노트북 소리 시험은 건너뜀")
            return mic
        }
        if SystemAudioPermission.status == .undetermined {
            var answered = false
            SystemAudioPermission.request { ok in
                print("시스템 오디오 녹음 권한 요청 결과: \(ok)")
                answered = true
            }
            let until = Date() + 60
            while !answered, Date() < until { RunLoop.main.run(until: Date() + 0.1) }
        }
        return max(mic, tapTest(outputDir: outputDir))
    }

    /// 마이크를 1초 열어 표본이 들어오는지만 본다(소리를 내지 않는다). 기본 입력이 블루투스면 이어폰이 통화 모드로
    /// 바뀌므로 건너뛴다.
    private static func micTest() -> Int32 {
        if MicInput.defaultIsBluetooth {
            print("- 마이크: 기본 입력이 블루투스 장치라 건너뜀(열면 이어폰이 통화 모드로 바뀜)")
            return 0
        }
        if MicInput.permission == .undetermined {
            var answered = false
            MicInput.requestPermission { ok in
                print("마이크 권한 요청 결과: \(ok)")
                answered = true
            }
            let until = Date() + 60
            while !answered, Date() < until { RunLoop.main.run(until: Date() + 0.1) }
        }
        guard MicInput.permission == .granted else {
            print("✗ 마이크: 권한 없음")
            return 1
        }
        let mic = MicInput()
        if let error = mic.start() {
            print("✗ 마이크: \(error)")
            return 1
        }
        RunLoop.main.run(until: Date() + 1.2)
        mic.stop()
        var samples: [Float] = []
        mic.ring.latest(into: &samples)
        let nonzero = samples.filter { $0 != 0 }.count
        var meanSquare: Float = 0
        for v in samples { meanSquare += v * v }
        meanSquare /= Float(max(samples.count, 1))
        let spectrum = Spectrum(sampleRate: mic.ring.sampleRate, bands: 12)
        spectrum.autoGain = true
        spectrum.update(samples: samples, dt: 1)
        // 조용한 방이라도 마이크 잡음이 있어 0 이 아닌 표본이 대부분이어야 한다
        let ok = nonzero > samples.count / 2
        print("\(ok ? "✓" : "✗") 마이크: \(Int(mic.ring.sampleRate))Hz, 마지막 표본 \(mic.ring.lastWrite > 0 ? String(format: "%.2f초 전", ProcessInfo.processInfo.systemUptime - mic.ring.lastWrite) : "없음"), 0 아닌 표본 \(nonzero)/\(samples.count), "
            + "전체 세기 \(String(format: "%.0f", 10 * log10(meanSquare + 1e-20)))dB, 칸 세기 "
            + spectrum.levels.map { String(format: "%.0f", $0) }.joined(separator: " "))
        return ok ? 0 : 1
    }

    @available(macOS 14.2, *)
    private static func tapTest(outputDir: String?) -> Int32 {
        let tone = 1000.0
        let engine = AVAudioEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            print("✗ 출력 장치 형식을 읽지 못함")
            return 2
        }
        var phase = 0.0
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for i in 0..<Int(frames) {
                let v = Float(0.25 * sin(phase))
                phase += 2 * .pi * tone / rate
                for b in buffers { b.mData?.assumingMemoryBound(to: Float.self)[i] = v }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        // 프로세스 객체는 소리 장치를 연 뒤에 생긴다. 소리 크기 0 으로 먼저 열어 둔다.
        engine.mainMixerNode.outputVolume = 0
        do { try engine.start() } catch {
            print("✗ 재생 엔진을 열지 못함: \(error)")
            return 2
        }
        defer { engine.stop() }
        var me: AudioObjectID?
        for _ in 0..<20 where me == nil {
            me = AudioObjects.processObject(pid: getpid())
            if me == nil { RunLoop.main.run(until: Date() + 0.05) }
        }
        guard let me else {
            print("✗ 이 프로세스의 Core Audio 객체를 찾지 못함")
            return 2
        }
        let muted = SystemAudioInput()
        muted.onlyProcesses = [me]
        if let error = muted.start() {
            print("✗ 음소거 탭: \(error)")
            return 1
        }
        defer { muted.stop() }
        let global = SystemAudioInput()
        global.excludeSelf = false
        let globalError = global.start()
        if let globalError { print("✗ 전체 탭: \(globalError)") }
        defer { global.stop() }

        RunLoop.main.run(until: Date() + 0.3)
        engine.mainMixerNode.outputVolume = 1
        RunLoop.main.run(until: Date() + 1.2)

        var failed = false
        let inputs: [(String, SystemAudioInput?)] = [("음소거 탭(이 프로세스만)", muted), ("전체 탭", globalError == nil ? global : nil)]
        for (name, input) in inputs {
            guard let input else { continue }
            var samples: [Float] = []
            input.ring.latest(into: &samples)
            let peak = samples.map(abs).max() ?? 0
            let spectrum = Spectrum(sampleRate: input.ring.sampleRate, bands: 12)
            spectrum.update(samples: samples, dt: 1)
            let loudest = spectrum.levels.indices.max { spectrum.levels[$0] < spectrum.levels[$1] } ?? -1
            let want = (0..<12).first { spectrum.edges[$0] <= tone && tone < spectrum.edges[$0 + 1] } ?? -2
            let ok = peak > 0.01 && loudest == want
            if !ok, name.hasPrefix("음소거") { failed = true }
            print("\(ok ? "✓" : "✗") \(name): \(Int(input.ring.sampleRate))Hz, 최대 진폭 \(String(format: "%.3f", peak)), "
                + "가장 큰 칸 \(loudest) (1kHz 칸 \(want)), 칸 세기 "
                + spectrum.levels.map { String(format: "%.0f", $0) }.joined(separator: " "))
            if let outputDir {
                let image = EqualizerLayout.image(lanes: [spectrum.targets()], colors: [nil], bars: 12)
                save(image, background: .white, to: "\(outputDir)/tap-\(name.hasPrefix("음소거") ? "muted" : "global").png")
            }
        }
        return failed ? 1 : 0
    }

    /// 베이스 북(55Hz, 0.5초마다)·화음(2초마다 바뀜)·하이햇(잡음, 0.25초마다)·스윕(100Hz→10kHz, 4초) 을 섞는다
    @available(macOS 14.2, *)
    private static func demo(seconds: Double) -> Int32 {
        let engine = AVAudioEngine()
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return 2 }
        let chords: [[Double]] = [[220, 277.2, 329.6], [196, 246.9, 293.7], [174.6, 220, 261.6], [196, 246.9, 311.1]]
        var n = 0
        var noise: UInt32 = 12345
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for i in 0..<Int(frames) {
                let t = Double(n) / rate
                n += 1
                let beat = t.truncatingRemainder(dividingBy: 0.5)
                let kick = 0.5 * exp(-beat * 9) * sin(2 * .pi * 55 * beat)
                let chord = chords[Int(t / 2) % chords.count].reduce(0) { $0 + 0.06 * sin(2 * .pi * $1 * t) }
                noise = noise &* 1664525 &+ 1013904223
                let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
                let hat = 0.08 * exp(-t.truncatingRemainder(dividingBy: 0.25) * 40) * white
                let sweepT = t.truncatingRemainder(dividingBy: 4)
                let sweepPhase = 2 * .pi * 100 * 4 / log(100) * (pow(100, sweepT / 4) - 1)
                let sweep = 0.05 * sin(sweepPhase)
                let v = Float(kick + chord + hat + sweep)
                for b in buffers { b.mData?.assumingMemoryBound(to: Float.self)[i] = v }
            }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 0
        do { try engine.start() } catch { return 2 }
        defer { engine.stop() }
        var me: AudioObjectID?
        for _ in 0..<20 where me == nil {
            me = AudioObjects.processObject(pid: getpid())
            if me == nil { RunLoop.main.run(until: Date() + 0.05) }
        }
        guard let me else { return 2 }
        let muted = SystemAudioInput()
        muted.onlyProcesses = [me]
        if let error = muted.start() {
            print("✗ 음소거 탭: \(error)")
            return 1
        }
        defer { muted.stop() }
        RunLoop.main.run(until: Date() + 0.2)
        print("데모 \(Int(seconds))초 재생(스피커로는 나가지 않음)")
        engine.mainMixerNode.outputVolume = 1
        RunLoop.main.run(until: Date() + seconds)
        return 0
    }

    /// 설정별 막대 그림을 밝은·어두운 바탕에 그려 저장한다(실제 화면을 찍지 않고 모양만 본다)
    private static func renderSamples(to dir: String) {
        let ramp = { (n: Int) in (0..<n).map { Float(0.15 + 0.8 * abs(sin(Double($0) * 0.7))) } }
        for bars in Config.equalizerBarChoices {
            let image = EqualizerLayout.image(lanes: [ramp(bars)], colors: [nil], bars: bars)
            save(image, background: .white, to: "\(dir)/bars-\(bars)-light.png")
            save(image, background: .black, to: "\(dir)/bars-\(bars)-dark.png")
        }
        for split in EqualizerSplit.allCases {
            let per = EqualizerLayout.barsPerLane(bars: 16, lanes: 2, split: split)
            let image = EqualizerLayout.image(lanes: [ramp(per), ramp(per).reversed()],
                                              colors: [NSColor(hex: Config.defaultEqualizerSystemColor),
                                                       NSColor(hex: Config.defaultEqualizerMicColor)], bars: 16)
            save(image, background: .white, to: "\(dir)/both-16-\(split.rawValue).png")
        }
        let silent = EqualizerLayout.image(lanes: [[Float](repeating: 0, count: 12)], colors: [nil], bars: 12)
        save(silent, background: .white, to: "\(dir)/silent-12.png")
    }

    /// 4배로 키워 저장한다. 템플릿 그림은 바탕에 맞춰 검정·흰색으로 칠한다.
    private static func save(_ image: NSImage, background: NSColor, to path: String) {
        let scale: CGFloat = 4, pad: CGFloat = 4
        let size = NSSize(width: (image.size.width + pad * 2) * scale, height: (image.size.height + pad * 2) * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        background.setFill()
        NSRect(origin: .zero, size: size).fill()
        let rect = NSRect(x: pad * scale, y: pad * scale, width: image.size.width * scale, height: image.size.height * scale)
        if image.isTemplate {
            // 템플릿은 모양(알파)만 쓰고 메뉴 막대 글자색으로 칠해진다
            let tinted = NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                (background == .black ? NSColor.white : NSColor.black).setFill()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        } else {
            image.draw(in: rect)
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
