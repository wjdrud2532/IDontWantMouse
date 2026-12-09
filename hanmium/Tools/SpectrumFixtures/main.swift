import Foundation

// 메뉴 막대 이퀄라이저 분석(Spectrum·SampleRing) 회귀 시험. 소리 장치·권한 없이 합성 신호만 넣는다.
// Tools/spectrum-fixtures.sh 로 돌린다.

var failures = 0
var checks = 0
func expect(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "", line: Int = #line) {
    checks += 1
    if !ok {
        failures += 1
        print("✗ \(name) (줄 \(line)) \(detail())")
    }
}

/// 사인파 표본(가장 최근이 끝)
func sine(_ f: Double, amplitude: Double = 0.5, rate: Double, count: Int = Spectrum.maxWindow, phase: Double = 0) -> [Float] {
    (0..<count).map { Float(amplitude * sin(2 * .pi * f * Double($0) / rate + phase)) }
}

/// 20Hz~20kHz 를 로그 간격으로 고르게 채운 사인 묶음(같은 크기). 로그 칸마다 같은 세기라 핑크 노이즈처럼 고르게 나와야 한다.
/// 시험이 매번 같게 위상은 고정 시드 난수로
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

func logComb(rate: Double, count: Int = Spectrum.maxWindow, tones: Int = 600) -> [Float] {
    var rng = SeededRandom(state: 2026)
    let top = min(20_000, rate / 2 * 0.98)
    var out = [Float](repeating: 0, count: count)
    for t in 0..<tones {
        let f = 20 * pow(top / 20, (Double(t) + 0.5) / Double(tones))
        let ph = Double.random(in: 0..<(2 * .pi), using: &rng)
        for i in 0..<count { out[i] += Float(0.01 * sin(2 * .pi * f * Double(i) / rate + ph)) }
    }
    return out
}

func argmax(_ a: [Double]) -> Int { a.indices.max { a[$0] < a[$1] } ?? -1 }

// 1. 칸 수·표본율마다 각 칸 가운데 주파수의 사인이 그 칸에서 가장 크게 나온다
for rate in [44_100.0, 48_000.0, 16_000.0] {
    for bars in [8, 12, 16, 24, 32] {
        let s = Spectrum(sampleRate: rate, bands: bars)
        expect("칸 경계 \(bars)칸 \(Int(rate))", s.edges.count == bars + 1 && s.edges.first! >= 19.9
               && s.edges.last! <= min(20_000, rate / 2) + 0.01)
        var wrong: [String] = []
        for b in 0..<bars {
            s.update(samples: sine(s.center(b), rate: rate), dt: 1.0 / 60)
            let got = argmax(s.levels)
            if got != b { wrong.append("\(Int(s.center(b)))Hz→\(got)(기대 \(b))") }
        }
        expect("사인 위치 \(bars)칸 \(Int(rate))Hz", wrong.isEmpty, wrong.joined(separator: ", "))
    }
}

// 2. 같은 크기 사인은 저음·중음·고음 어느 칸에서든 같은 세기(옥타브당 dB)로 나온다 (짧은 구간·긴 구간 FFT 를 섞어도)
do {
    let rate = 48_000.0
    for bars in [8, 12, 32] {
        let s = Spectrum(sampleRate: rate, bands: bars)
        let octaves = log2(s.edges.last! / s.edges.first!) / Double(bars)
        let want = 10 * log10(0.5 * 0.5 / 2 / octaves)
        var off: [String] = []
        for b in stride(from: 0, to: bars, by: max(1, bars / 6)) {
            s.update(samples: sine(s.center(b), rate: rate), dt: 1.0 / 60)
            let got = s.levels[b]
            // 가장 긴 구간(8192)으로도 칸 폭이 성분 4개가 안 되는 좁은 저음 칸은 이웃 칸으로 새는 몫이 커서 낮게 나온다(물리적 한계)
            let narrow = s.edges[b + 1] - s.edges[b] < 4 * rate / Double(Spectrum.maxWindow)
            if abs(got - want) > (narrow ? 5 : 1.5) { off.append("\(Int(s.center(b)))Hz \(String(format: "%.1f", got))dB") }
        }
        expect("사인 세기 \(bars)칸 (기대 \(String(format: "%.1f", want))dB)", off.isEmpty, off.joined(separator: ", "))
    }
}

// 3. 크기가 1/10 이면 정확히 20dB 낮다
do {
    let s = Spectrum(sampleRate: 48_000, bands: 16)
    let b = 9
    s.update(samples: sine(s.center(b), amplitude: 0.5, rate: 48_000), dt: 1.0 / 60)
    let loud = s.levels[b]
    s.update(samples: sine(s.center(b), amplitude: 0.05, rate: 48_000), dt: 1.0 / 60)
    let quiet = s.levels[b]
    expect("크기 1/10 → -20dB", abs(loud - quiet - 20) < 0.2, String(format: "%.2fdB 차이", loud - quiet))
}

// 4. 로그 간격으로 고르게 채운 소리는 모든 칸이 고르게 나온다 (칸 수를 바꿔도 높이가 같다).
//    한 프레임은 잡음처럼 칸마다 ±3~5dB 흔들리는 게 정상이라(움직임으로 다듬는다) 120 프레임(약 5초) 평균의 치우침을 본다.
do {
    for rate in [44_100.0, 48_000.0] {
        let hop = 2048, frames = 120
        let comb = logComb(rate: rate, count: Spectrum.maxWindow + hop * frames)
        var medians: [Double] = []
        for bars in [8, 16, 32] {
            let s = Spectrum(sampleRate: rate, bands: bars)
            var sum = [Double](repeating: 0, count: bars)
            for f in 0..<frames {
                s.update(samples: Array(comb[(f * hop)..<(f * hop + Spectrum.maxWindow)]), dt: 1.0 / 60)
                for b in 0..<bars { sum[b] += pow(10, s.levels[b] / 10) }
            }
            let mean = sum.map { 10 * log10($0 / Double(frames)) }
            let median = mean.sorted()[bars / 2]
            medians.append(median)
            // 20Hz 가까운 칸(40Hz 아래)은 20Hz 아래로 새는 몫만 있고 들어오는 몫은 없어 최대 3.5dB 낮게 나온다
            let spread = mean.indices.map { b in
                s.edges[b] < 40 ? max(0, median - mean[b] - 2) : abs(mean[b] - median)
            }.max()!
            expect("고른 소리 \(bars)칸 \(Int(rate))Hz: 평균이 칸끼리 ±1.5dB 안", spread <= 1.5,
                   mean.map { String(format: "%.1f", $0) }.joined(separator: " "))
        }
        expect("고른 소리: 칸 수와 상관없이 같은 높이(±1dB)", medians.max()! - medians.min()! <= 1,
               medians.map { String(format: "%.1f", $0) }.joined(separator: " "))
    }
}

// 5. 무음이면 모든 칸이 바닥
do {
    let s = Spectrum(sampleRate: 48_000, bands: 12)
    s.update(samples: [Float](repeating: 0, count: Spectrum.maxWindow), dt: 1.0 / 60)
    expect("무음 → 높이 0", s.heights.allSatisfy { $0 == 0 }, "\(s.heights)")
    // 표본이 아직 덜 찼어도(앞이 0) 문제없다
    s.update(samples: [], dt: 1.0 / 60)
    expect("빈 입력 → 높이 0", s.heights.allSatisfy { $0 == 0 })
}

// 6. 증폭: 저음 강이면 맨 아래 칸이 약 9dB 올라가고 1kHz 칸은 거의 그대로. 고음도 마찬가지. 세기(levels)는 그대로.
do {
    let s = Spectrum(sampleRate: 48_000, bands: 16)
    // 꼭대기(1)에 닿아 잘리지 않게 작은 소리로
    s.update(samples: logComb(rate: 48_000).map { $0 * 0.1 }, dt: 1.0 / 60)
    let before = s.targets()
    let range = Float(Spectrum.topDb - Spectrum.floorDb)
    let mid = (0..<16).min { abs(s.center($0) - 1000) < abs(s.center($1) - 1000) }!
    s.bassBoost = 3
    let bass = s.targets()
    expect("저음 강: 맨 아래 칸 +8~9dB", (8...9).contains(Double((bass[0] - before[0]) * range)),
           "\((bass[0] - before[0]) * range)dB")
    expect("저음 강: 1kHz 칸 +0.9dB 이하", (bass[mid] - before[mid]) * range <= 0.9, "\((bass[mid] - before[mid]) * range)dB")
    expect("저음 강: 맨 위 칸 그대로", abs(bass[15] - before[15]) * range < 0.01)
    s.bassBoost = 0
    s.trebleBoost = 3
    let treble = s.targets()
    expect("고음 강: 맨 위 칸 +8~9dB", (8...9).contains(Double((treble[15] - before[15]) * range)),
           "\((treble[15] - before[15]) * range)dB")
    expect("고음 강: 1kHz 칸 +0.9dB 이하", (treble[mid] - before[mid]) * range <= 0.9, "\((treble[mid] - before[mid]) * range)dB")
    s.trebleBoost = 1
    let weak = s.targets()
    expect("고음 약: 맨 위 칸 약 3dB", abs((weak[15] - before[15]) * range - 3) < 0.4, "\((weak[15] - before[15]) * range)dB")
    expect("증폭은 표시만: 세기는 그대로", s.boostDb(at: 1000) < 0.6)
}

// 7. 움직임: 올라갈 때는 거의 바로, 내려갈 때는 0.3초에 걸쳐 바닥까지
do {
    let s = Spectrum(sampleRate: 48_000, bands: 12)
    let tone = sine(s.center(6), rate: 48_000)
    let dt = 1.0 / 60
    s.update(samples: tone, dt: dt)
    let first = s.heights[6]
    s.update(samples: tone, dt: dt)
    s.update(samples: tone, dt: dt)
    let target = s.targets()[6]
    expect("올라갈 때: 한 프레임에 목표의 60% 이상", first >= target * 0.6, "\(first) / \(target)")
    expect("올라갈 때: 세 프레임(50ms) 안에 목표의 95% 이상", s.heights[6] >= target * 0.95, "\(s.heights[6]) / \(target)")
    let silence = [Float](repeating: 0, count: Spectrum.maxWindow)
    let peak = s.heights[6]
    s.update(samples: silence, dt: dt)
    expect("내려갈 때: 한 프레임에 1/18 만큼만", abs(s.heights[6] - (peak - Float(dt / 0.3))) < 0.001, "\(peak) → \(s.heights[6])")
    var t = dt
    while s.heights[6] > 0, t < 1 { s.update(samples: silence, dt: dt); t += dt }
    expect("내려갈 때: 0.3초 정도에 바닥(0.2~0.35초)", t >= 0.2 && t <= 0.35, String(format: "%.3f초", t))
}

// 8. 자동 감도(마이크): 작은 소리도 위쪽까지 올라오고, 소리가 작아지면 천천히(초당 4dB) 따라 내려간다
do {
    let s = Spectrum(sampleRate: 48_000, bands: 12)
    s.autoGain = true
    let quiet = sine(s.center(5), amplitude: 0.003, rate: 48_000)
    for _ in 0..<30 { s.update(samples: quiet, dt: 1.0 / 60) }
    expect("자동 감도: 작은 사인도 높이 0.9 이상", s.heights[5] >= 0.9, "\(s.heights[5]) top=\(s.autoTopDb ?? 0)")
    let s2 = Spectrum(sampleRate: 48_000, bands: 12)
    s2.update(samples: quiet, dt: 1.0 / 60)
    expect("자동 감도 끄면: 같은 소리가 훨씬 낮다", s2.targets()[5] < s.heights[5] - 0.3, "\(s2.targets()[5])")
    // 시험 소리를 키워서(위쪽 끝이 아래 한계에서 떨어지게) 줄였을 때 내려가는 빠르기를 본다
    let mid = sine(s.center(5), amplitude: 0.05, rate: 48_000)
    for _ in 0..<5 { s.update(samples: mid, dt: 1.0 / 60) }
    let loudTop = s.autoTopDb ?? 0
    let quieter = sine(s.center(5), amplitude: 0.0005, rate: 48_000)
    for _ in 0..<60 { s.update(samples: quieter, dt: 1.0 / 60) }
    expect("자동 감도: 1초에 약 4dB 내려감", abs((loudTop - (s.autoTopDb ?? 0)) - 4) < 0.5, "\(loudTop - (s.autoTopDb ?? 0))dB")
    // 아주 조용하면(방 잡음) 끝없이 키우지 않는다
    let s3 = Spectrum(sampleRate: 48_000, bands: 12)
    s3.autoGain = true
    let hiss = sine(s3.center(5), amplitude: 0.00001, rate: 48_000)
    for _ in 0..<600 { s3.update(samples: hiss, dt: 1.0 / 60) }
    expect("자동 감도: 아래 한계(-50dB)에서 멈춤", (s3.autoTopDb ?? 0) >= Spectrum.autoGainRange.lowerBound - 0.01, "\(s3.autoTopDb ?? 0)")
}

// 9. 고리 버퍼: 스테레오를 모노로 섞고, 넘치면 오래된 것부터 버리고 순서대로 꺼낸다
do {
    let ring = SampleRing(capacity: 8)
    ring.reset(sampleRate: 48_000)
    var interleaved: [Float] = [1, -1, 0.5, 0.5, 1, 0]  // (1,-1) (0.5,0.5) (1,0)
    interleaved.withUnsafeMutableBufferPointer { ring.append(interleaved: $0.baseAddress!, channels: 2, frames: 3) }
    var out: [Float] = []
    ring.latest(into: &out)
    expect("고리 버퍼: 섞은 스테레오", out == [0, 0, 0, 0, 0, 0, 0.5, 0.5], "\(out)")
    let left: [Float] = (1...7).map(Float.init), right: [Float] = (1...7).map { Float($0) * 3 }
    left.withUnsafeBufferPointer { l in
        right.withUnsafeBufferPointer { r in ring.append(channels: [l.baseAddress!, r.baseAddress!], frames: 7) }
    }
    ring.latest(into: &out)
    expect("고리 버퍼: 넘치면 최근 8개를 순서대로", out == [0.5, 2, 4, 6, 8, 10, 12, 14], "\(out)")
}

print(failures == 0 ? "✓ 이퀄라이저 분석 \(checks)개 모두 통과" : "\(failures)/\(checks)개 실패")
exit(failures == 0 ? 0 : 1)
