import AppKit
import CoreAudio

/// 이퀄라이저 입력
enum EqualizerSource: String, CaseIterable {
    case system, mic, both

    var title: String {
        switch self {
        case .system: "노트북 소리"
        case .mic: "마이크"
        case .both: "둘 다 (왼쪽 노트북 소리, 오른쪽 마이크)"
        }
    }
}

/// 입력이 둘 다일 때 메뉴 막대 폭
enum EqualizerSplit: String, CaseIterable {
    /// 소스마다 정한 칸 수 그대로(폭 두 배)
    case double
    /// 폭은 그대로, 소스마다 칸 수 절반
    case half
}

/// 막대 색
enum EqualizerColor: String, CaseIterable {
    /// 메뉴 막대 글자색(다른 메뉴 막대 아이콘처럼 다크·라이트를 따른다)
    case mono
    /// 노트북 소리·마이크를 각각 고른 색으로
    case source
    /// macOS 강조 색
    case accent
}

extension Config {
    static let equalizerBarChoices = [8, 12, 16, 24, 32]
    static let defaultEqualizerBars = 12
    static let equalizerFPSChoices = [60, 50, 40, 30, 20, 10]
    static let defaultEqualizerFPS = 40
    static let defaultEqualizerSystemColor = "#0A84FF"
    static let defaultEqualizerMicColor = "#FF9F0A"

    /// 메뉴 막대의 jk 아이콘 자리에 이퀄라이저를 보일지. 끄면 소리를 받지 않는다.
    static var equalizerEnabled: Bool {
        get { defaults.bool(forKey: "equalizerEnabled") }
        set { defaults.set(newValue, forKey: "equalizerEnabled") }
    }
    static var equalizerSource: EqualizerSource {
        EqualizerSource(rawValue: defaults.string(forKey: "equalizerSource") ?? "")
            ?? (Equalizer.systemSupported ? .system : .mic)
    }
    static var equalizerBars: Int {
        let v = defaults.integer(forKey: "equalizerBars")
        return equalizerBarChoices.contains(v) ? v : defaultEqualizerBars
    }
    static var equalizerSplit: EqualizerSplit {
        EqualizerSplit(rawValue: defaults.string(forKey: "equalizerSplit") ?? "") ?? .double
    }
    static var equalizerColor: EqualizerColor {
        EqualizerColor(rawValue: defaults.string(forKey: "equalizerColor") ?? "") ?? .mono
    }
    static var equalizerSystemColor: NSColor {
        NSColor(hex: defaults.string(forKey: "equalizerSystemColor") ?? "") ?? NSColor(hex: defaultEqualizerSystemColor)!
    }
    static var equalizerMicColor: NSColor {
        NSColor(hex: defaults.string(forKey: "equalizerMicColor") ?? "") ?? NSColor(hex: defaultEqualizerMicColor)!
    }
    /// 막대를 초에 몇 번 새로 계산해 그릴지
    static var equalizerFPS: Int {
        let v = defaults.integer(forKey: "equalizerFPS")
        return equalizerFPSChoices.contains(v) ? v : defaultEqualizerFPS
    }
    /// 표시 증폭 단계 0(끔)·1(약)·2(중)·3(강). 막대만 키우고 소리는 그대로다.
    static var equalizerBassBoost: Int { min(max(defaults.integer(forKey: "equalizerBassBoost"), 0), 3) }
    static var equalizerTrebleBoost: Int { min(max(defaults.integer(forKey: "equalizerTrebleBoost"), 0), 3) }
}

/// 메뉴 막대 막대 모양. 칸 간격은 정한 칸 수로 정해지고, 둘 다일 때도 같은 간격을 쓴다.
enum EqualizerLayout {
    static let height: CGFloat = 18
    /// 막대가 서는 높이(바닥 1pt 위부터)
    static let barArea: CGFloat = 15
    static let laneGap: CGFloat = 3
    /// 소리가 없을 때도 보이는 바닥선(1px)
    static let baseline: CGFloat = 0.5

    static func pitch(bars: Int) -> CGFloat { bars <= 12 ? 3 : bars <= 16 ? 2.5 : 2 }
    static func gap(bars: Int) -> CGFloat { pitch(bars: bars) >= 3 ? 1 : 0.5 }

    static func barsPerLane(bars: Int, lanes: Int, split: EqualizerSplit) -> Int {
        lanes > 1 && split == .half ? max(4, bars / 2) : bars
    }

    static func width(bars: Int, lanes: Int, split: EqualizerSplit) -> CGFloat {
        let per = barsPerLane(bars: bars, lanes: lanes, split: split)
        let lane = CGFloat(per) * pitch(bars: bars) - gap(bars: bars)
        return CGFloat(lanes) * lane + CGFloat(max(0, lanes - 1)) * laneGap
    }

    /// 막대 전체 폭(칸 간격은 정한 칸 수로 정해진다)
    static func width(lanes: [[Float]], bars: Int) -> CGFloat {
        let pitch = pitch(bars: bars), gap = gap(bars: bars)
        return lanes.map { CGFloat($0.count) * pitch - gap }.reduce(0, +) + CGFloat(max(0, lanes.count - 1)) * laneGap
    }

    /// (x, y) 를 왼쪽 아래로 해서 막대를 그린다. colors: 소스마다 색.
    static func draw(_ ctx: CGContext, lanes: [[Float]], colors: [CGColor], bars: Int, at origin: CGPoint) {
        let pitch = pitch(bars: bars), gap = gap(bars: bars)
        var x = origin.x
        for (i, lane) in lanes.enumerated() {
            ctx.setFillColor(colors[safe: i] ?? colors.last ?? CGColor(gray: 0, alpha: 1))
            for h in lane {
                let barHeight = baseline + CGFloat(min(max(h, 0), 1)) * (barArea - baseline)
                let rect = CGRect(x: x, y: origin.y + 1.5, width: pitch - gap, height: barHeight)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: min(0.5, rect.width / 2),
                                   cornerHeight: min(0.5, barHeight / 2), transform: nil))
                x += pitch
            }
            ctx.fillPath()
            x += laneGap - gap
        }
    }

    /// 그림으로(시험용). colors 가 모두 nil 이면 템플릿(메뉴 막대 글자색으로 칠해짐).
    static func image(lanes: [[Float]], colors: [NSColor?], bars: Int) -> NSImage {
        let width = width(lanes: lanes, bars: bars)
        let template = colors.allSatisfy { $0 == nil }
        let image = NSImage(size: NSSize(width: max(width, 1), height: height), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(ctx, lanes: lanes, colors: colors.map { ($0 ?? .black).cgColor }, bars: bars, at: .zero)
            return true
        }
        image.isTemplate = template
        image.accessibilityDescription = "Hanmium 이퀄라이저"
        return image
    }
}

/// 이퀄라이저 막대를 그리는 뷰(EqualizerOverlay 의 내용). 색이 nil 인 소스는 메뉴 막대 글자색을 따른다.
/// 막대마다 CALayer 하나를 두고 매 프레임 높이만 바꾼다(그림을 새로 그려 올리지 않아서 가볍다).
final class EqualizerBarsView: NSView {
    struct Frame: Equatable {
        var lanes: [[Float]]
        var colors: [NSColor?]
        var bars: Int
    }

    var frameData: Frame? { didSet { if frameData != oldValue { refresh() } } }
    /// 권한이 없거나 일시 정지 등으로 jk 아이콘이 흐리게 보일 상태면 막대도 흐리게
    var dimmed = false { didSet { if dimmed != oldValue { resolved = nil; refresh() } } }

    private var barLayers: [CALayer] = []
    /// 모양(appearance)에 맞춰 푼 소스별 색. 모양·흐림·색 설정이 바뀌면 다시 푼다.
    private var resolved: (colors: [NSColor?], cg: [CGColor])?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolved = nil
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    private func colors(for data: Frame) -> [CGColor] {
        if let resolved, resolved.colors == data.colors { return resolved.cg }
        var cg: [CGColor] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = data.colors.map { ($0 ?? NSColor.labelColor).withAlphaComponent(dimmed ? 0.35 : 1).cgColor }
        }
        resolved = (data.colors, cg)
        return cg
    }

    private func refresh() {
        guard let root = layer else { return }
        let data = frameData
        let count = data?.lanes.reduce(0) { $0 + $1.count } ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while barLayers.count < count {
            let bar = CALayer()
            bar.allowsEdgeAntialiasing = true
            root.addSublayer(bar)
            barLayers.append(bar)
        }
        while barLayers.count > count { barLayers.removeLast().removeFromSuperlayer() }
        guard let data else { return }
        let cg = colors(for: data)
        let pitch = EqualizerLayout.pitch(bars: data.bars), gap = EqualizerLayout.gap(bars: data.bars)
        let width = EqualizerLayout.width(lanes: data.lanes, bars: data.bars)
        var x = ((bounds.width - width) / 2).rounded()
        let y = ((bounds.height - EqualizerLayout.height) / 2).rounded() + 1.5
        var k = 0
        for (i, lane) in data.lanes.enumerated() {
            let color = cg[safe: i] ?? cg.last ?? CGColor(gray: 0, alpha: 1)
            for h in lane {
                let height = EqualizerLayout.baseline + CGFloat(min(max(h, 0), 1)) * (EqualizerLayout.barArea - EqualizerLayout.baseline)
                let bar = barLayers[k]
                k += 1
                bar.frame = CGRect(x: x, y: y, width: pitch - gap, height: height)
                bar.cornerRadius = min(0.5, (pitch - gap) / 2, height / 2)
                if bar.backgroundColor != color { bar.backgroundColor = color }
                x += pitch
            }
            x += EqualizerLayout.laneGap - gap
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}


/// 메뉴 막대 이퀄라이저. 켜져 있는 동안 jk 아이콘 자리에 소리를 대역별 막대로 보인다.
/// 설정이 바뀌면(UserDefaults) 바로 맞춘다. 메뉴 막대가 숨으면(전체 화면 등) 분석·그리기를 멈춘다.
final class Equalizer: NSObject {
    static let shared = Equalizer()

    static var systemSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    /// 메뉴·설정 창에 보일 문제. settings 는 시스템 설정의 해당 화면.
    struct Problem: Equatable {
        let text: String
        var settings: String?
    }

    static let microphoneSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    static let audioCaptureSettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"

    /// 그릴 막대(nil 이면 jk 아이콘)와 메뉴 막대가 위로 밀려 올라간 정도(nil 이면 메뉴 막대가 숨어 있음)
    var onFrame: ((EqualizerBarsView.Frame?, NSRect?) -> Void)?
    /// 문제 목록이 바뀌면 알린다(설정 창)
    static let problemsChanged = Notification.Name("HanmiumEqualizerProblemsChanged")
    private(set) var problems: [Problem] = [] {
        didSet { if problems != oldValue { NotificationCenter.default.post(name: Self.problemsChanged, object: nil) } }
    }

    private final class Lane {
        let kind: EqualizerSource
        let input: AudioInput
        var spectrum: Spectrum?
        var samples: [Float] = []
        var restartPending = false
        init(kind: EqualizerSource, input: AudioInput) {
            self.kind = kind
            self.input = input
        }
    }

    private var lanes: [Lane] = []
    private var requested = Set<EqualizerSource>()
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    /// 막대를 마지막으로 새로 계산한 때(0 이면 다음 갱신에 바로)
    private var lastBars: CFTimeInterval = 0
    private var started = false
    /// 무음으로 바닥에 멈춰 있기 시작한 때
    private var silentSince: CFTimeInterval?

    /// 메뉴 막대 단추. MenuBarAgent 가 없는 macOS 에서 자리를 정하는 데 쓴다.
    weak var view: NSView?

    func start() {
        guard !started else { return }
        started = true
        // 설정 창·메뉴(이 프로세스)와 `defaults write`(다른 프로세스) 둘 다 바로 맞춘다. 다른 프로세스가 바꾼 값은
        // didChangeNotification 이 오지 않아 키마다 KVO 로 본다.
        for key in SettingsTransfer.keys where key.hasPrefix("equalizer") {
            Config.defaults.addObserver(self, forKeyPath: key, options: [], context: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        // 덮개를 열고 닫으면 화면 구성이 바뀐다(내장 마이크가 켜지고 꺼짐)
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        apply()
    }


    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { self.defaultsChanged() }
    }

    @objc private func defaultsChanged() {
        // 설정 창에서 여러 값이 한꺼번에 바뀌어도 한 번만
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(applyNow), object: nil)
        perform(#selector(applyNow), with: nil, afterDelay: 0.05)
    }

    @objc private func applyNow() { apply() }

    @objc private func didWake() {
        // 잠자기에서 깨면 장치가 바뀌었거나 멈췄을 수 있다
        for lane in lanes { restart(lane) }
    }

    /// 설정대로 입력을 열고 닫는다
    func apply() {
        guard Config.equalizerEnabled else {
            stopAll()
            problems = []
            return
        }
        let wanted: [EqualizerSource] = switch Config.equalizerSource {
        case .both: [.system, .mic]
        case let one: [one]
        }
        var problems: [Problem] = []
        var keep: [Lane] = []
        for kind in wanted {
            if let problem = permissionProblem(kind) {
                if let problem = problem { problems.append(problem) }
                continue
            }
            if let lane = lanes.first(where: { $0.kind == kind }) {
                keep.append(lane)
                continue
            }
            guard let input = makeInput(kind) else { continue }
            if let error = input.start() {
                problems.append(Problem(text: "\(kind == .mic ? "마이크" : "노트북 소리"): \(error)"))
                Log.write("이퀄라이저: \(kind.rawValue) 시작 실패 — \(error)")
                continue
            }
            let lane = Lane(kind: kind, input: input)
            input.onRestartNeeded = { [weak self, weak lane] in
                guard let self, let lane else { return }
                self.restart(lane)
            }
            keep.append(lane)
        }
        for lane in lanes where !keep.contains(where: { $0 === lane }) {
            lane.input.stop()
            Log.write("이퀄라이저: \(lane.kind.rawValue) 받기 멈춤")
        }
        lanes = keep
        if keep.contains(where: { $0.kind == .mic }) {
            if MicInput.defaultIsBluetooth {
                problems.append(Problem(text: "마이크가 블루투스 장치라 그 이어폰의 재생 음질이 떨어질 수 있습니다"))
            }
            if MicInput.builtInMuted {
                problems.append(Problem(text: "노트북 덮개가 닫혀 있어 내장 마이크가 꺼져 있습니다. 덮개를 열거나 "
                    + "다른 마이크를 기본 입력으로 고르세요", settings: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input"))
            }
        }
        self.problems = problems
        lastFrame = nil
        lastPlace = nil
        silentSince = nil
        // 칸 수·소스가 바뀌면 항목 폭이 바뀌어 옆 항목들이 밀린다
        locator.invalidate()
        updateClock()
        if lanes.isEmpty { onFrame?(nil, nil) }
    }

    /// 권한 때문에 아직 시작할 수 없으면 Optional(문제), 시작해도 되면 nil.
    /// 처음이면 권한을 묻고 답이 오면 다시 apply 한다.
    private func permissionProblem(_ kind: EqualizerSource) -> Problem?? {
        switch kind {
        case .system:
            guard Self.systemSupported else {
                return .some(Problem(text: "노트북 소리는 macOS 14.2 이상에서만 받을 수 있습니다. 마이크는 쓸 수 있습니다."))
            }
            switch SystemAudioPermission.status {
            case .granted: return nil
            case .denied:
                return .some(Problem(text: "노트북 소리: 시스템 오디오 녹음 권한이 필요합니다", settings: Self.audioCaptureSettings))
            case .undetermined:
                // TCC 를 물을 수 없는 macOS 면 그냥 시작한다(처음 시작할 때 시스템이 묻는다)
                guard !requested.contains(.system) else { return nil }
                requested.insert(.system)
                SystemAudioPermission.request { [weak self] _ in self?.apply() }
                return .some(nil)
            }
        case .mic:
            switch MicInput.permission {
            case .granted: return nil
            case .denied:
                return .some(Problem(text: "마이크: 마이크 권한이 필요합니다", settings: Self.microphoneSettings))
            case .undetermined:
                guard !requested.contains(.mic) else { return .some(nil) }
                requested.insert(.mic)
                MicInput.requestPermission { [weak self] _ in self?.apply() }
                return .some(nil)
            }
        case .both:
            return nil
        }
    }

    private func makeInput(_ kind: EqualizerSource) -> AudioInput? {
        switch kind {
        case .mic: return MicInput()
        case .system:
            if #available(macOS 14.2, *) { return SystemAudioInput() }
            return nil
        case .both: return nil
        }
    }

    /// 장치가 바뀌면 잠깐 기다렸다가(연달아 오는 알림을 모아서) 다시 연다
    private func restart(_ lane: Lane) {
        guard !lane.restartPending else { return }
        lane.restartPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak lane] in
            guard let self, let lane, self.lanes.contains(where: { $0 === lane }) else { return }
            lane.restartPending = false
            lane.input.stop()
            lane.spectrum = nil
            if let error = lane.input.start() {
                Log.write("이퀄라이저: \(lane.kind.rawValue) 다시 시작 실패 — \(error)")
                self.lanes.removeAll { $0 === lane }
                self.problems.append(Problem(text: "\(lane.kind == .mic ? "마이크" : "노트북 소리"): \(error)"))
                if self.lanes.isEmpty { self.onFrame?(nil, nil) }
                self.updateClock()
            }
        }
    }

    private func stopAll() {
        for lane in lanes {
            lane.input.stop()
            Log.write("이퀄라이저: \(lane.kind.rawValue) 받기 멈춤")
        }
        lanes = []
        updateClock()
        onFrame?(nil, nil)
    }

    // MARK: 화면 갱신

    /// 빠르게(설정한 fps, 메뉴 막대가 움직이는 동안은 화면 주사율): 메뉴 막대가 보이고 소리가 나거나 메뉴 막대가 내려오는 중.
    /// 천천히(초당 10번): 메뉴 막대가 숨었거나 조용해서 막대가 바닥에 멈춰 있을 때. 소리나 메뉴 막대만 살핀다.
    private enum Pace { case off, slow, fast }
    private var pace = Pace.off
    private var slowTimer: Timer?
    private let tracker = MenuBarTracker()
    private let locator = StatusItemLocator()
    /// 마지막으로 그린 막대와 자리(nil 이면 숨김)
    private var lastFrame: EqualizerBarsView.Frame?
    private var lastPlace: NSRect??

    private func updateClock() {
        setPace(lanes.isEmpty ? .off : .fast)
    }

    private func setPace(_ next: Pace) {
        guard next != pace else { return }
        pace = next
        if next != .slow {
            slowTimer?.invalidate()
            slowTimer = nil
        }
        if next != .fast {
            timer?.invalidate()
            timer = nil
        }
        switch next {
        case .off:
            lastFrame = nil
            lastPlace = nil
        case .slow:
            let t = Timer(timeInterval: 0.1, target: self, selector: #selector(slowTick), userInfo: nil, repeats: true)
            t.tolerance = 0.03
            RunLoop.main.add(t, forMode: .common)
            slowTimer = t
        case .fast:
            silentSince = nil
            lastBars = 0
            schedule(barInterval)
        }
    }

    private var barInterval: TimeInterval { 1 / Double(Config.equalizerFPS) }

    /// 빠른 갱신 타이머를 interval 로 (이미 그 간격이면 그대로).
    /// 디스플레이 링크는 화면 주사율을 나눈 값(75Hz 면 75·37.5·25…)만 줘서 설정한 fps 를 맞출 수 없어 타이머를 쓴다.
    private func schedule(_ interval: TimeInterval) {
        guard timer == nil || interval != timerInterval else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        t.tolerance = interval * 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
        timerInterval = interval
    }

    /// 천천히 살피다가 메뉴 막대가 보이고(내려오는 중이거나 아직 안 그렸거나) 소리가 나면 빠르게
    @objc private func slowTick() {
        guard let place = placement() else {
            hideOverlay()
            return
        }
        let sound = lanes.contains { $0.input.ring.peak() > Self.silence }
        if sound || lastPlace != .some(place) { setPace(.fast) }
    }

    private func hideOverlay() {
        guard let frame = lastFrame, lastPlace != .some(nil) else { return }
        lastPlace = .some(nil)
        onFrame?(frame, nil)
    }

    /// 막대를 그릴 자리(AppKit 화면 좌표). 메뉴 막대가 숨었거나 jk 아이콘이 메뉴 막대에 없으면 nil.
    /// 메뉴 막대가 내려오는 중이면 그만큼 위로 올린다.
    private func placement() -> NSRect? {
        var item: CGRect?
        if !locator.available {
            // MenuBarAgent 가 없는 macOS: 앱 쪽 단추가 제자리에 있다
            guard let button = view, let window = button.window, window.screen != nil else { return nil }
            item = StatusItemLocator.cgRect(window.convertToScreen(button.convert(button.bounds, to: nil)))
        }
        // 메뉴 막대가 숨어 있으면 MenuBarAgent 에 묻지 않는다. 화면은 지난번 자리(없으면 주 화면)로 정한다.
        var display = Self.display(containing: item ?? locator.rect)
        var displayID: CGDirectDisplayID = 0, count: UInt32 = 0
        CGGetDisplaysWithPoint(CGPoint(x: display.midX, y: display.midY), 1, &displayID, &count)
        if count > 0, CGDisplayIsAsleep(displayID) != 0 { return nil }
        guard var hidden = tracker.hiddenAmount(display: display) else { return nil }
        if locator.available {
            guard let found = locator.current() else { return nil }
            item = found
            let actual = Self.display(containing: found)
            if actual != display {
                display = actual
                guard let h = tracker.hiddenAmount(display: actual) else { return nil }
                hidden = h
            }
        }
        guard let item else { return nil }
        var place = StatusItemLocator.nsRect(item)
        place.origin.y += hidden
        return place
    }

    /// rect 의 가운데가 있는 화면(왼쪽 위 원점 전역 좌표). rect 가 없거나 어느 화면에도 없으면 주 화면.
    private static func display(containing rect: CGRect?) -> CGRect {
        let screens = NSScreen.screens.map { StatusItemLocator.cgRect($0.frame) }
        if let rect, let hit = screens.first(where: { $0.contains(CGPoint(x: rect.midX, y: rect.midY)) }) { return hit }
        return NSScreen.main.map { StatusItemLocator.cgRect($0.frame) } ?? screens.first ?? .null
    }

    /// 이보다 작으면 무음으로 본다(-140dB)
    static let silence: Float = 1e-7

    @objc private func tick() {
        let now = CACurrentMediaTime()
        // 메뉴 막대가 숨어 있으면(전체 화면) 분석도 멈추고 천천히 살핀다
        guard let place = placement() else {
            hideOverlay()
            setPace(.slow)
            return
        }
        let moved = lastPlace != .some(place)
        // 메뉴 막대가 내려오거나 올라가는 동안은 화면 주사율로 자리를 따라간다. 막대는 그래도 설정한 fps 로만 새로 계산한다.
        let screen = NSScreen.screens.first { $0.frame.intersects(place) } ?? NSScreen.main
        let refresh = Double(max(screen?.maximumFramesPerSecond ?? 60, Config.equalizerFPS))
        schedule(moved ? 1 / refresh : barInterval)
        var frame = lastFrame
        if lastBars == 0 || now - lastBars >= barInterval * 0.75 {
            let dt = lastBars == 0 ? barInterval : min(now - lastBars, 0.25)
            lastBars = now
            let (next, sound) = analyze(dt: dt)
            frame = next
            // 조용하고 막대가 바닥에 멈췄고 자리도 그대로면(메뉴 막대가 다 내려옴) 0.5초 뒤 천천히
            if !sound, !moved, next.lanes.allSatisfy({ $0.allSatisfy { $0 == 0 } }) {
                silentSince = silentSince ?? now
            } else {
                silentSince = nil
            }
        } else if moved {
            silentSince = nil
        }
        // 막대도 메뉴 막대 자리도 그대로면 다시 그리지 않는다
        if let frame, frame != lastFrame || moved {
            lastFrame = frame
            lastPlace = .some(place)
            onFrame?(frame, place)
        }
        if let since = silentSince, now - since > 0.5 { setPace(.slow) }
    }

    /// 소스마다 최신 소리를 분석해 막대 높이를 낸다. sound: 소리가 났는지.
    private func analyze(dt: Double) -> (EqualizerBarsView.Frame, Bool) {
        let bars = Config.equalizerBars
        let per = EqualizerLayout.barsPerLane(bars: bars, lanes: lanes.count, split: Config.equalizerSplit)
        let bass = Config.equalizerBassBoost, treble = Config.equalizerTrebleBoost
        var heights: [[Float]] = []
        var sound = false
        for lane in lanes {
            let rate = lane.input.ring.sampleRate
            guard rate > 0 else {
                heights.append([Float](repeating: 0, count: per))
                continue
            }
            if lane.spectrum?.sampleRate != rate || lane.spectrum?.bandCount != per {
                lane.spectrum = Spectrum(sampleRate: rate, bands: per)
            }
            guard let spectrum = lane.spectrum else { continue }
            spectrum.autoGain = lane.kind == .mic
            spectrum.bassBoost = bass
            spectrum.trebleBoost = treble
            if lane.input.ring.peak() > Self.silence { sound = true }
            lane.input.ring.latest(into: &lane.samples)
            spectrum.update(samples: lane.samples, dt: dt)
            heights.append(spectrum.heights)
        }
        let colors: [NSColor?] = lanes.map { lane in
            switch Config.equalizerColor {
            case .mono: nil
            case .accent: NSColor.controlAccentColor
            case .source: lane.kind == .mic ? Config.equalizerMicColor : Config.equalizerSystemColor
            }
        }
        return (EqualizerBarsView.Frame(lanes: heights, colors: colors, bars: bars), sound)
    }
}
