import Accelerate
import Foundation

/// 소리 표본을 메뉴 막대 이퀄라이저의 막대 높이(0~1)로 바꾼다. 장치·권한과 상관없는 계산만 한다(Tools/SpectrumFixtures 로 시험).
///
/// - 대역: 20Hz ~ 20kHz(표본율의 절반이 더 낮으면 거기까지)를 로그 간격으로 칸 수만큼 나눈다. 칸 수와 상관없이 전체 대역을 덮는다.
/// - 해상도: 저음 칸은 좁아서 긴 구간(최대 8192 표본, 48kHz 에서 170ms)으로, 고음 칸은 짧은 구간(512 표본, 11ms)으로 본다.
///   칸마다 칸 폭의 절반보다 촘촘한 FFT 중 가장 짧은 것을 쓴다. 고음은 빨리, 저음은 정확하게 움직인다.
/// - 칸 값: 주파수별 세기를 이웃 사이로 이어서(선형 보간) 칸 경계까지 적분한다. 좁은 저음 칸도 비거나 튀지 않는다.
/// - 세기: 칸의 세기를 옥타브 폭으로 나눈 dB. 로그 간격 칸이라 핑크 노이즈(옥타브마다 같은 세기)가 고르게 나오고, 칸 수를 바꿔도 높이가 같다.
/// - 증폭: 저음(약 250Hz 아래)·고음(약 4kHz 위)을 단계마다 3dB 씩 부드럽게 올려 보인다. 소리는 바꾸지 않는다.
/// - 움직임: 올라갈 때는 바로(15ms), 내려갈 때는 0.3초에 걸쳐 바닥까지.
final class Spectrum {
    static let minFrequency = 20.0
    static let maxFrequency = 20_000.0
    /// 가장 긴 분석 구간. 입력 버퍼는 이만큼을 넘겨준다.
    static let maxWindow = 8192
    static let minWindow = 512
    /// 증폭 한 단계(dB)와 단계 수(끔·약·중·강)
    static let boostStepDb = 3.0
    static let boostSteps = 0...3
    static let bassCorner = 250.0
    static let trebleCorner = 4000.0
    /// 높이 0 과 1 에 해당하는 옥타브당 세기(dB, 디지털 최대 기준)
    static let floorDb = -72.0
    static let topDb = -12.0
    /// 자동 감도(마이크): 가장 큰 칸을 따라 위쪽 끝을 옮긴다. 범위는 그대로 60dB.
    static let autoGainRange = -50.0 ... -8.0
    static let autoGainReleaseDbPerSec = 4.0
    static let attackSeconds = 0.015
    static let fallSeconds = 0.3

    let sampleRate: Double
    let bandCount: Int
    /// 칸 경계(Hz), bandCount + 1 개
    let edges: [Double]
    var bassBoost = 0
    var trebleBoost = 0
    /// 마이크처럼 들어오는 크기가 일정하지 않은 입력에 켠다
    var autoGain = false

    /// 증폭 전 칸 세기(옥타브당 dB). 시험용.
    private(set) var levels: [Double]
    /// 화면에 그릴 높이(0~1, 움직임 적용 후)
    private(set) var heights: [Float]
    /// 자동 감도의 위쪽 끝(dB). 처음 소리가 들어올 때 그 크기로 정한다.
    private(set) var autoTopDb: Double?

    private struct Transform {
        let n: Int
        let log2n: vDSP_Length
        let setup: FFTSetup
        let window: [Float]
        /// 한쪽 주파수 성분 하나의 세기(평균 제곱)로 바꾸는 배율: 2 / (N · Σw²) / 4 (vDSP 실수 FFT 는 2배로 나온다)
        let scale: Float
        var real: [Float]
        var imag: [Float]
        var windowed: [Float]
        /// 성분별 세기 밀도(Hz 당), 0...N/2
        var density: [Double]
    }

    private var transforms: [Transform] = []
    /// 칸마다 쓸 FFT(transforms 의 번호)
    private let bandTransform: [Int]

    init(sampleRate: Double, bands: Int) {
        self.sampleRate = sampleRate
        let count = max(1, bands)
        bandCount = count
        let top = min(Self.maxFrequency, sampleRate / 2)
        let bottom = min(Self.minFrequency, top / 2)
        let ratio = top / bottom
        let edges = (0...count).map { bottom * pow(ratio, Double($0) / Double(count)) }
        self.edges = edges
        levels = Array(repeating: -200, count: count)
        heights = Array(repeating: 0, count: count)

        // 칸마다 칸 폭의 절반보다 촘촘한(성분 간격 ≤ 폭/2) 가장 짧은 구간. 가장 긴 것으로도 안 되면 가장 긴 것.
        var sizes: [Int] = []
        var choice: [Int] = []
        for b in 0..<count {
            let width = edges[b + 1] - edges[b]
            var n = Self.minWindow
            while n < Self.maxWindow, sampleRate / Double(n) > width / 2 { n *= 2 }
            if !sizes.contains(n) { sizes.append(n) }
            choice.append(n)
        }
        sizes.sort()
        for n in sizes {
            let log2n = vDSP_Length(log2(Double(n)))
            guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { continue }
            var window = [Float](repeating: 0, count: n)
            vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
            var energy: Float = 0
            vDSP_svesq(window, 1, &energy, vDSP_Length(n))
            transforms.append(Transform(n: n, log2n: log2n, setup: setup, window: window,
                                        scale: 2 / (Float(n) * energy) / 4,
                                        real: [Float](repeating: 0, count: n / 2),
                                        imag: [Float](repeating: 0, count: n / 2),
                                        windowed: [Float](repeating: 0, count: n),
                                        density: [Double](repeating: 0, count: n / 2 + 1)))
        }
        bandTransform = choice.map { n in sizes.firstIndex(of: n) ?? 0 }
    }

    deinit {
        for t in transforms { vDSP_destroy_fftsetup(t.setup) }
    }

    /// samples: 가장 최근 표본이 끝에 오는 모노 표본. maxWindow 보다 짧으면 앞을 0 으로 본다.
    /// dt: 지난 갱신 뒤 지난 시간(초). 움직임 계산에 쓴다.
    func update(samples: [Float], dt: Double) {
        for i in transforms.indices { analyze(&transforms[i], samples) }
        for b in 0..<bandCount {
            levels[b] = bandLevel(transforms[bandTransform[b]], low: edges[b], high: edges[b + 1])
        }
        let target = targets(dt: dt)
        let attack = Float(1 - exp(-dt / Self.attackSeconds))
        let fall = Float(dt / Self.fallSeconds)
        for b in 0..<bandCount {
            let t = target[b]
            heights[b] = t > heights[b] ? heights[b] + (t - heights[b]) * attack : max(t, heights[b] - fall)
        }
    }

    /// 높이 0~1 목표(움직임 적용 전)
    func targets(dt: Double = 0) -> [Float] {
        let boosted = (0..<bandCount).map { levels[$0] + boostDb(at: center($0)) }
        var top = Self.topDb
        if autoGain {
            // 가장 큰 칸이 위쪽 끝을 넘으면 바로 올리고, 작아지면 천천히 내린다
            let loudest = boosted.max() ?? Self.floorDb
            let released = autoTopDb.map { $0 - Self.autoGainReleaseDbPerSec * dt } ?? loudest
            let next = min(max(loudest, released, Self.autoGainRange.lowerBound), Self.autoGainRange.upperBound)
            autoTopDb = next
            top = next
        }
        let bottom = top - (Self.topDb - Self.floorDb)
        return boosted.map { Float(min(max(($0 - bottom) / (top - bottom), 0), 1)) }
    }

    /// 칸 가운데 주파수(로그 기준)
    func center(_ band: Int) -> Double { sqrt(edges[band] * edges[band + 1]) }

    /// 표시 증폭(dB). 모서리 주파수에서 절반, 멀어질수록 전부(또는 0)로 부드럽게 바뀐다.
    func boostDb(at f: Double) -> Double {
        let bass = Double(min(max(bassBoost, 0), 3)) * Self.boostStepDb / (1 + pow(f / Self.bassCorner, 2))
        let treble = Double(min(max(trebleBoost, 0), 3)) * Self.boostStepDb / (1 + pow(Self.trebleCorner / f, 2))
        return bass + treble
    }

    private func analyze(_ t: inout Transform, _ samples: [Float]) {
        let n = t.n
        // 가장 최근 n 개(모자라면 앞을 0 으로)
        let available = min(n, samples.count)
        for i in 0..<(n - available) { t.windowed[i] = 0 }
        samples.withUnsafeBufferPointer { src in
            t.windowed.withUnsafeMutableBufferPointer { dst in
                if available > 0 {
                    vDSP_vmul(src.baseAddress! + (samples.count - available), 1,
                              t.window.withUnsafeBufferPointer { $0.baseAddress! + (n - available) }, 1,
                              dst.baseAddress! + (n - available), 1, vDSP_Length(available))
                }
            }
        }
        let df = sampleRate / Double(n)
        t.real.withUnsafeMutableBufferPointer { re in
            t.imag.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                t.windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(t.setup, &split, 1, t.log2n, FFTDirection(FFT_FORWARD))
                // [0] 의 실수부는 직류, 허수부는 표본율 절반 성분이다. 둘은 한쪽 배율(2)을 받지 않는다.
                let s = Double(t.scale)
                t.density[0] = Double(re[0] * re[0]) * s / 2 / df
                t.density[n / 2] = Double(im[0] * im[0]) * s / 2 / df
                for k in 1..<(n / 2) {
                    t.density[k] = Double(re[k] * re[k] + im[k] * im[k]) * s / df
                }
            }
        }
    }

    /// [low, high] 구간의 세기를 옥타브당 dB 로. 성분 사이는 선형으로 잇고 그 아래 넓이를 잰다.
    private func bandLevel(_ t: Transform, low: Double, high: Double) -> Double {
        let df = sampleRate / Double(t.n)
        let last = t.n / 2
        var power = 0.0
        var k = max(0, Int(floor(low / df)))
        while k < last, Double(k) * df < high {
            let f0 = Double(k) * df, f1 = Double(k + 1) * df
            let a = max(low, f0), b = min(high, f1)
            if b > a {
                let d0 = t.density[k], d1 = t.density[k + 1]
                let da = d0 + (d1 - d0) * (a - f0) / df
                let db = d0 + (d1 - d0) * (b - f0) / df
                power += (da + db) / 2 * (b - a)
            }
            k += 1
        }
        let octaves = log2(high / low)
        return 10 * log10(power / octaves + 1e-20)
    }
}

/// 소리 장치가 넘겨준 표본을 모노로 모아 두는 고리 버퍼. 오디오 스레드가 쓰고 화면 갱신(메인)이 읽는다. 잠금 구간은 복사뿐이다.
final class SampleRing {
    private var buffer: [Float]
    private var write = 0
    private var filled = 0
    private var lock = os_unfair_lock()
    private(set) var sampleRate: Double = 0
    /// 마지막으로 표본이 들어온 시각(초, 단조). 장치가 멈췄는지 볼 때 쓴다.
    private(set) var lastWrite: Double = 0

    init(capacity: Int = Spectrum.maxWindow) {
        buffer = [Float](repeating: 0, count: capacity)
    }

    func reset(sampleRate: Double) {
        os_unfair_lock_lock(&lock)
        self.sampleRate = sampleRate
        write = 0
        filled = 0
        for i in buffer.indices { buffer[i] = 0 }
        os_unfair_lock_unlock(&lock)
    }

    /// 채널마다 따로 된(non-interleaved) 표본을 평균 내서 넣는다
    func append(channels: [UnsafePointer<Float>], frames: Int) {
        guard !channels.isEmpty, frames > 0 else { return }
        let gain = 1 / Float(channels.count)
        os_unfair_lock_lock(&lock)
        let cap = buffer.count
        for i in 0..<frames {
            var sum: Float = 0
            for c in channels { sum += c[i] }
            buffer[write] = sum * gain
            write = write + 1 == cap ? 0 : write + 1
        }
        filled = min(cap, filled + frames)
        lastWrite = ProcessInfo.processInfo.systemUptime
        os_unfair_lock_unlock(&lock)
    }

    /// 채널이 섞여 있는(interleaved) 표본
    func append(interleaved data: UnsafePointer<Float>, channels: Int, frames: Int) {
        guard channels > 0, frames > 0 else { return }
        let gain = 1 / Float(channels)
        os_unfair_lock_lock(&lock)
        let cap = buffer.count
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels { sum += data[i * channels + c] }
            buffer[write] = sum * gain
            write = write + 1 == cap ? 0 : write + 1
        }
        filled = min(cap, filled + frames)
        lastWrite = ProcessInfo.processInfo.systemUptime
        os_unfair_lock_unlock(&lock)
    }

    /// 버퍼 전체(약 0.17초)에서 가장 큰 진폭. 무음인지 볼 때 쓴다.
    func peak() -> Float {
        os_unfair_lock_lock(&lock)
        var m: Float = 0
        buffer.withUnsafeBufferPointer { vDSP_maxmgv($0.baseAddress!, 1, &m, vDSP_Length($0.count)) }
        os_unfair_lock_unlock(&lock)
        return m
    }

    /// 가장 최근 표본이 끝에 오도록 순서대로 꺼낸다(아직 덜 찼으면 앞이 0)
    func latest(into out: inout [Float]) {
        os_unfair_lock_lock(&lock)
        let cap = buffer.count
        if out.count != cap { out = [Float](repeating: 0, count: cap) }
        let head = cap - write
        buffer.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.update(from: src.baseAddress! + write, count: head)
                (dst.baseAddress! + head).update(from: src.baseAddress!, count: write)
            }
        }
        os_unfair_lock_unlock(&lock)
    }
}
