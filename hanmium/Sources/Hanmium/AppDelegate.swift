import AppKit
import ApplicationServices
import QuartzCore

protocol Mode: AnyObject {
    var onExit: (() -> Void)? { get set }
    func start()
    func stop()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let axQueue = DispatchQueue(label: "Hanmium.ax", qos: .userInteractive)
    private let launchMode: ModeKind?
    private var current: Mode?
    private var currentKind: ModeKind?
    /// 띄우려고 찾는 중인 openToken. 그 결과가 오면(버리게 되더라도) 비운다. 찾는 중에 그만둬서 openToken 이 바뀌어도
    /// 그 결과가 비우므로 '찾는 중'에 갇히지 않는다.
    private var buildingToken: Int?
    private var building: Bool { buildingToken != nil }
    /// 스크롤 모드를 연 뒤로 이어지는 흐름. f 로 라벨을 띄웠다가 Esc 로 돌아오고, 라벨을 눌러 옮겨 가거나 앱·창·탭·데스크톱을
    /// 바꿔도 옮겨 간 곳에 스크롤 모드를 다시 연다. 스크롤 모드의 Esc·Enter, 마우스 클릭, 스크롤 단축키, 입력칸으로 가면 끝난다.
    private var scrollSession = false
    /// 다른 모드로 바꾸거나 다시 열려고 닫는 중. 이렇게 닫힌 것으로는 흐름을 끝내거나 이어 가지 않는다.
    private var replacing = false
    private var reopenWork: DispatchWorkItem?
    /// 띄우려고 찾는 중에 그만두면 늘려서, 늦게 도착한 결과를 버린다
    private var openToken = 0 { didSet { liveToken.set(openToken) } }
    /// openToken 을 다른 스레드에서 볼 때(지난 라벨의 미리 찾기를 시작하기 전에 그만두려고)
    private let liveToken = TokenBox()
    /// 지난 영역(ScrollCache)으로 먼저 띄운 스크롤 모드와 그 영역. 새로 찾은 결과가 오면 그대로 둘지 바꿀지 정한다.
    private var provisional: (mode: ScrollMode, snapshot: ScrollSnapshot)?
    /// 라벨 모드가 떠 있는 동안 뒤에서 미리 찾아 둔 스크롤 영역(라벨에서 j 로 바로 띄우려고).
    /// token 은 그 라벨 모드를 연 openToken, windowID 는 찾을 때 그 앱의 맨 앞 창.
    private var prewarmed: (token: Int, windowID: CGWindowID?, snapshot: ScrollSnapshot)?
    private let prewarmQueue = DispatchQueue(label: "Hanmium.prewarm", qos: .userInitiated)
    /// 마지막 미리 찾기: 시작한 때, 끝났으면 걸린 시간과 찾은 영역 수. 라벨에서 j 를 눌렀는데 쓸 것이 없을 때 까닭을 남긴다.
    private var prewarmRun: (token: Int, began: CFTimeInterval, ms: Int?, areas: Int?)?
    /// 라벨 단축키를 누른 때(openToken 별). 영역 코드가 늦게 붙으면 로그에 남긴다(applyPrewarm).
    private var labelsOpenedAt: (token: Int, at: CFTimeInterval, coded: Bool)?
    /// 미리 찾은 영역이 없을 때 j·k 로 넘어가는 동안, 스크롤 모드가 뜰 때까지 숨겨 두고 키 포커스를 쥐고 있는 라벨 모드
    private var handoff: ClickMode?
    /// 라벨에서 스크롤 모드로 넘어간 j·k. 스크롤 모드가 뜰 때 아직 누르고 있으면 이어서 스크롤하고(continued), 이미 뗐으면
    /// 한 번 누른 것처럼 조금 옮긴다. 그 넘어가는 열기(open)에서 띄우는 스크롤 모드만 쓴다: 지난 영역으로 먼저 띄운 뒤 새로 찾은
    /// 영역이 달라 바꿔 띄우면 그 모드도 이어서 스크롤하고, 다른 열기를 시작하면 지운다.
    /// 예전에는 누른 채 넘어온 키를 지우지 않아서, 나중에 라벨을 눌러 스크롤 모드를 다시 열 때 그 키를 짧게 누른 것처럼 옮겼다
    /// ("라벨로 누르면 가끔 페이지가 조금 내려간다", 2026-12-02: 로그의 70~90px 움직임 6번이 모두 그 순서였다).
    private var heldKey: (event: NSEvent, continued: Bool)?
    /// 라벨을 누르거나 단축키를 넘기기 직전 앞 앱의 키 포커스. 그 뒤 '새' 입력칸으로 갔는지 볼 때 쓴다(typing).
    private var focusBefore: AXUIElement?
    /// 누른 것이 연 메뉴가 닫히기를 기다리는 동안 마우스 누름을 지켜보는 것 (waitForPopup)
    private var popupWait: Any?
    /// 흐름 중 다시 열었는데 스크롤 영역이 없어서(페이지를 그리는 중) 다시 찾아본 횟수
    private var emptyRetries = 0
    private var statusItem: StatusItem?
    private lazy var settings = SettingsWindowController(
        onHotkeysChanged: { [weak self] in self?.reloadHotkeys() },
        onRecording: { [weak self] recording in
            if recording { HotKeys.shared.unregisterAll() } else { self?.reloadHotkeys() }
        },
        onCheckApp: { [weak self] app in self?.check(app) })

    private let openSettings: Bool

    init(launchMode: ModeKind?, openSettings: Bool) {
        self.launchMode = launchMode
        self.openSettings = openSettings
    }

    /// 키보드별 단순 바꾸기(UserKeyMapping)는 시스템에 남으므로 끌 때 걷는다
    func applicationWillTerminate(_ notification: Notification) {
        KeyboardDevices.shared.restore()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        replaceOtherInstances()
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(prompt) {
            print("접근성 권한이 필요합니다: 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용")
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        // 처음 단축키를 누를 때 기다리지 않게 미리: GPU 셰이더 컴파일, 상태 아이콘이 있는 앱 목록
        DispatchQueue.global(qos: .utility).async { _ = GlassGPU.shared }
        ExtrasCache.refreshIfStale(force: true)
        // 오버레이(패널·흐림 뷰)를 한 번 만들어 둔다. 앱을 켜고 처음 만들 때만 100ms 넘게 걸렸다(띄우지는 않는다).
        DispatchQueue.main.async {
            if let screen = NSScreen.main { Overlay(keyScreen: screen, stackedAbove: 1, fades: false).close() }
        }
        // 유리 라벨의 굴절은 뒤 화면을 찍어서 계산한다. 시스템은 처음 한 번만 묻는다.
        if GlassSnapshots.usesGlass, !GlassSnapshots.captureAllowed { CGRequestScreenCaptureAccess() }

        let status = StatusItem()
        status.onOpenSettings = { [weak self] in self?.settings.show() }
        statusItem = status
        // 메뉴 막대 이퀄라이저: 켜져 있으면 jk 아이콘 자리에 막대를 그린다
        let equalizer = Equalizer.shared
        equalizer.view = status.button
        equalizer.onFrame = { [weak status] frame, place in status?.showEqualizer(frame, at: place) }
        equalizer.start()
        // 키보드 규칙(Karabiner 형식): {"hanmium": …} 는 단축키처럼 모드를 연다
        KeyboardTap.shared.onHanmium = { [weak self] action in
            self?.toggle(action == "search" ? .search : action == "scroll" ? .scroll : .labels)
        }
        KeyboardStore.shared.load()
        reloadHotkeys()
        if openSettings { settings.show() }
        watchTrustUntilGranted()

        // 앞 앱이 바뀌어 사용 여부가 달라지면 단축키를 놓거나 다시 잡는다
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            // 크로미엄 브라우저가 앞으로 오면 라벨을 열기 전에 접근성 켜기·Chrome 과의 첫 연결을 미리 해 둔다(처음 열 때 100ms).
            // Electron 앱(Discord 등)은 꺼 둔 웹 내용 트리를 다시 켜 둔다: 다시 만드는 데 0.1~0.5초라 라벨을 열 때 켜면 기다린다.
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               let id = app.bundleIdentifier {
                let pid = app.processIdentifier
                axQueue.async {
                    if AXEnabler.chromiumBrowsers.contains(id) || AXEnabler.isElectron(pid: pid) {
                        AXEnabler.warmUp(pid: pid, bundleID: id)
                    }
                }
            }
            guard frontmostBlocked != blockedActive else { return }
            reloadHotkeys()
        }

        if let launchMode {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.toggle(launchMode) }
        }
        // 처음 모드를 열 때 드는 준비(실행 중인 앱 목록, 화면 캡처 첫 연결 약 80ms)를 미리 해 둔다:
        // 안 그러면 켠 뒤 첫 라벨만 140ms 가 걸렸다
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            _ = RunningApps.current()
            if GlassSnapshots.wanted { GlassSnapshots.retake() }
        }
    }

    /// 메뉴 막대 › "앱 점검": 그 앱에서 Hanmium 이 찾아야 할 것을 찾는지 보고 결과를 창으로 보여준다(로그에도 남김)
    private func check(_ target: NSRunningApplication) {
        let click = TreeBuilder.forFrontmost(target), scroll = TreeBuilder.forFrontmost(target)
        axQueue.async {
            let report = Diagnostics.check(target, builder: click, scrollBuilder: scroll)
            DispatchQueue.main.async {
                Log.write("점검 " + report.text.replacingOccurrences(of: "\n", with: " / "))
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = report.hasWarnings ? "\(report.app): 확인이 필요한 부분이 있습니다" : "\(report.app): 문제없음"
                alert.informativeText = report.findings.map { "\($0.level.rawValue) \($0.text)" }.joined(separator: "\n")
                alert.addButton(withTitle: "닫기")
                alert.addButton(withTitle: "결과 복사")
                if alert.runModal() == .alertSecondButtonReturn {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text, forType: .string)
                }
            }
        }
    }

    /// 권한이 없으면 2초마다 다시 확인해서, 시스템 설정에서 허용하는 즉시 메뉴 막대 아이콘에 반영한다.
    private func watchTrustUntilGranted() {
        guard !AXIsProcessTrusted() else { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            print("접근성 권한 허용됨")
            self?.statusItem?.refreshButton()
        }
    }

    /// 먼저 떠 있던 Hanmium(앱 번들이든 빌드한 실행 파일이든)은 끈다. 둘이 뜨면 메뉴 막대 아이콘도 둘이고
    /// 같은 단축키를 둘 다 잡아서 한 번 누르면 두 번 반응한다. 나중에 실행한 쪽이 최신이라고 보고 남긴다.
    private func replaceOtherInstances() {
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != getpid() && $0.executableURL?.lastPathComponent == "Hanmium"
        }
        guard !others.isEmpty else { return }
        others.forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        }
    }

    /// 지금 앞에 있는 앱에서 Hanmium 을 쓰지 않도록 되어 있는지 (앱별 사용 설정)
    private var frontmostBlocked: Bool { !Config.isAllowed(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
    /// 마지막으로 단축키를 잡을 때 그런 앱이 앞에 있었는지
    private var blockedActive = false

    /// 설정이 바뀌거나 쓰지 않는 앱을 오갈 때마다 단축키를 모두 놓고 다시 잡는다.
    private func reloadHotkeys() {
        HotKeys.shared.unregisterAll()
        blockedActive = frontmostBlocked
        statusItem?.hotkeys = ModeKind.allCases.map { kind in
            let spec = Config.hotkey(for: kind)
            guard let combo = KeyCombo(spec) else {
                print("단축키를 해석하지 못했습니다: \(spec)")
                return StatusItem.Hotkey(kind: kind, display: spec, state: .failed)
            }
            // 쓰지 않는 앱이 앞에 있으면 단축키를 잡지 않아서 키가 그 앱으로 간다
            guard Config.enabled, Config.isEnabled(kind), !blockedActive else {
                return StatusItem.Hotkey(kind: kind, display: combo.display, state: .off)
            }
            let ok = HotKeys.shared.register(combo) { [weak self] in self?.toggle(kind) }
            print(ok ? "\(kind): \(spec)" : "단축키 등록 실패 (다른 앱이 쓰는 중일 수 있음): \(spec)")
            return StatusItem.Hotkey(kind: kind, display: combo.display, state: ok ? .registered : .failed)
        }
        statusItem?.refreshButton()
    }

    /// 같은 모드 단축키를 다시 누르면 닫고, 다른 모드면 바꿔 띄운다. 단, 스크롤 모드에서 누른 라벨 단축키는 닫기다:
    /// 스크롤 모드에서 라벨은 f 로 띄우고, 라벨 단축키를 Tab 같은 키에 걸어 쓰면 그 키가 어느 모드에서나 '닫기'가 된다.
    /// 닫을 때는 스크롤 이어 쓰기도 끝낸다. f 로 띄운 라벨에서 눌러도 스크롤 모드로 돌아가지 않는다.
    func toggle(_ kind: ModeKind) {
        heldKey = nil
        // j·k 로 스크롤 모드를 여는 중: 스크롤 단축키면 그대로 기다리고, 다른 단축키면 둘 다 그만둔다(onExit)
        if handoff != nil {
            if kind != .scroll {
                scrollSession = false
                current?.stop()
            }
            return
        }
        if let mode = current {
            if currentKind == kind || kind == .labels && currentKind == .scroll {
                scrollSession = false
                mode.stop()
                return
            }
            replace(mode)
        } else if kind == .scroll && scrollSession {
            if popupWait == nil {
                // 흐름 중 다시 여는 사이에 누르면 끝낸다
                scrollSession = false
                openToken += 1
                return
            }
            // 메뉴가 닫히기를 기다리는 중(아무것도 떠 있지 않다): 지금 바로 연다
            reopenWork?.cancel()
            endPopupWait()
        }
        open(kind)
    }

    /// 이어 갈 모드를 띄우려고 지금 모드를 닫는다
    private func replace(_ mode: Mode?) {
        replacing = true
        mode?.stop()
        replacing = false
    }

    /// timed: 단축키로 열 때 여기서 시간 재기를 시작한다. 다시 열 때는 다시 열기를 부른 때부터 잰다(reopenScroll).
    /// ready: 라벨 모드에서 미리 찾아 둔 스크롤 영역. 찾기를 기다리지 않고 바로 띄우고, 새로 찾기는 뒤에서 한다.
    /// held: 라벨에서 스크롤 모드로 넘어가게 한 j·k (heldKey)
    private func open(_ kind: ModeKind, timed: Bool = true, ready: ScrollSnapshot? = nil, held: NSEvent? = nil) {
        guard !building else { return }
        guard AXIsProcessTrusted() else {
            NSSound.beep()
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        heldKey = held.map { ($0, false) }
        if kind == .labels {
            Timing.begin("라벨 모드 [\(front.localizedName ?? "?")]")
            labelsOpenedAt = (openToken + 1, CACurrentMediaTime(), false)
        }
        if kind == .scroll && timed { Timing.begin("스크롤 모드 [\(front.localizedName ?? "?")]") }
        // 라벨을 찾는 동안 유리 라벨이 굴절시킬 화면을 찍어둔다 (오버레이가 뜨기 전).
        // 라벨에서 바로 넘어갈 때는 라벨이 아직 떠 있어서 찍지 않고, 라벨을 열 때 찍은 것을 그대로 쓴다.
        if kind != .search && ready == nil && handoff == nil { GlassSnapshots.retake() }
        Timing.detail("캡처 요청")
        openToken += 1
        provisional = nil
        prewarmed = nil
        let token = openToken
        buildingToken = token
        let builder = TreeBuilder.forFrontmost(front)
        Timing.detail("빌더 1")
        let scrollBuilder = kind == .labels ? TreeBuilder.forFrontmost(front) : nil
        Timing.detail("빌더 2")
        let pid = front.processIdentifier
        if let ready {
            Timing.mark("미리 찾은 영역으로 [\(ready.bundleID ?? "?")] (\(ready.areas.count)개)")
            buildingToken = nil
            presentScroll(ready, cached: true)
            if let mode = current as? ScrollMode { provisional = (mode, ready) }
        }
        axQueue.async {
            switch kind {
            case .scroll:
                if ready == nil, let cached = ScrollCache.reusable(for: pid) {
                    DispatchQueue.main.async {
                        guard token == self.openToken else { return }
                        Timing.mark("지난 영역으로 먼저 [\(cached.bundleID ?? "?")] (\(cached.areas.count)개)")
                        // 띄운 뒤로는 다른 모드를 열 수 있다(그러면 openToken 이 바뀌어 새로 찾은 결과는 버린다)
                        if self.buildingToken == token { self.buildingToken = nil }
                        self.presentScroll(cached, cached: true)
                        if let mode = self.current as? ScrollMode { self.provisional = (mode, cached) }
                    }
                }
                let snapshot = builder.scrollSnapshot()
                ScrollCache.store(snapshot)
                DispatchQueue.main.async {
                    if self.buildingToken == token { self.buildingToken = nil }
                    guard token == self.openToken else { return }
                    if let shown = self.provisional {
                        self.provisional = nil
                        // 그사이 닫았거나 다른 모드로 바꿨으면 그대로 둔다
                        guard self.current === shown.mode else { return }
                        if shown.snapshot.sameLayout(as: snapshot) {
                            shown.mode.adopt(snapshot)
                            return
                        }
                        Log.write("새로 찾은 스크롤 영역이 지난 것과 달라서 바꿈")
                        self.replace(shown.mode)
                    }
                    self.presentScroll(snapshot)
                }
            case .labels, .search:
                let began = CACurrentMediaTime()
                let snapshot = builder.clickSnapshot()
                let ended = CACurrentMediaTime()
                DispatchQueue.main.async {
                    Timing.detail("찾기 시작", at: began)
                    Timing.detail("찾기 끝", at: ended)
                    Timing.mark("대상 찾기(\(snapshot.elements.count)개)")
                    if self.buildingToken == token { self.buildingToken = nil }
                    guard token == self.openToken else { return }
                    self.presentClick(kind, snapshot)
                    ExtrasCache.refreshIfStale()
                }
                // 라벨을 띄우는 동안 곧바로 스크롤 영역을 찾는다. 라벨이 다 뜬 뒤에 시작하면 그 사이(20~90ms)만큼 코드가 늦고,
                // 라벨 창이 키 포커스를 가져가 앱이 바쁠 때 묻게 된다. 라벨 찾기가 끝난 뒤라 라벨을 늦추지 않는다(같은 앱에
                // 묻는 AX 는 줄을 서서, 동시에 찾으면 라벨이 3~12ms 늦었다). WezTerm 패널은 라벨을 찾을 때 받은 것을 같이 쓴다.
                if let scrollBuilder {
                    scrollBuilder.wezPrefetch = builder.wezPrefetch
                    self.prewarmScroll(scrollBuilder, token: token, pid: pid)
                }
            }
        }
    }

    private func presentClick(_ kind: ModeKind, _ snapshot: Snapshot) {
        guard !snapshot.elements.isEmpty else {
            NSSound.beep()
            if scrollSession { reopenScroll(after: 0) }
            return
        }
        let screen = Screens.screen(for: snapshot.anchor)
        let mode = ClickMode(targets: snapshot.elements, kind: kind == .search ? .search : .labels, screen: screen)
        Timing.detail("라벨 준비")
        mode.onScroll = { [weak self, weak mode] event in
            guard let self, let mode else { return }
            Timing.begin("스크롤 모드 [\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")] (라벨에서 \(event.charactersIgnoringModifiers ?? "?"))")
            if let ready = readyScroll() {
                // 스크롤 창이 먼저 떠서 키 포커스를 넘겨받은 뒤 라벨 창을 닫는다
                open(.scroll, timed: false, ready: ready, held: event)
                replace(mode)
                handedOff()
            } else {
                // 찾는 동안 라벨은 숨기고 키 포커스는 쥐고 있다가, 스크롤 모드가 뜨면 닫는다(presentScroll)
                mode.hideForHandoff()
                handoff = mode
                open(.scroll, timed: false, held: event)
                if !building { endHandoff() }  // 열지 못했다
            }
        }
        mode.onScrollCode = { [weak self, weak mode] n, code in
            // 코드는 미리 찾은 영역이 있을 때만 그려지므로 그것으로 띄우고, 그 영역으로 옮긴다
            guard let self, let mode, let ready = readyScroll() else { return NSSound.beep() }
            Timing.begin("스크롤 모드 [\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")] (라벨에서 코드 \(code.uppercased()))")
            open(.scroll, timed: false, ready: ready)
            (current as? ScrollMode)?.choose(number: n, code: code)
            replace(mode)
            handedOff()
        }
        // Shift + h·l·j·k: 스크롤 모드처럼 뒤로·앞으로, 앞·뒤 탭. 바뀐 화면에 라벨을 다시 띄운다.
        mode.onHistory = { [weak self] back in self?.goHistory(back: back, then: .labels) }
        mode.onTab = { [weak self] previous in
            Log.write("\(previous ? "앞" : "뒤") 탭 (라벨) [\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")]")
            self?.passThrough(key: previous ? 33 : 30, flags: [.maskCommand, .maskShift], then: .labels)
        }
        // ⌘ 단축키(⌘W 탭 닫기 등)는 앱으로. 스크롤 흐름 중(스크롤 모드의 f 로 띄운 라벨)이면 스크롤 모드로 돌아가고, 아니면 끝.
        mode.onPassThrough = { [weak self] event in
            guard let self else { return }
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.intersection([.command, .control, .option, .shift]).rawValue))
            Log.write("라벨 모드에서 ⌘ 단축키를 앱으로 [\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")]")
            passThrough(key: event.keyCode, flags: flags, then: scrollSession ? .scroll : nil)
        }
        // Shift + 라벨: 새 탭으로 열고 그 탭으로 갔다. 새 페이지에 스크롤 모드를 연다(늦게 그려지는 페이지는 스크롤 모드가
        // 알아차리고 다시 연다: ScrollMode.onStale).
        mode.onNewTab = { [weak self] in
            guard let self else { return }
            Log.write("새 탭으로 열고 스크롤 모드 [\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")]")
            scrollSession = true
            focusBefore = nil
            reopenScroll(after: 0.4)
        }
        install(mode, kind)
        Timing.detail("창 띄움")
    }

    /// 라벨을 찾은 바로 뒤(axQueue 에서) 스크롤 영역을 미리 찾아 둔다. 영역마다 코드를 붙여 라벨에서 바로 고르게 하고,
    /// 라벨에서 j 를 누르면 이것으로 스크롤 모드를 바로 띄운다. 라벨에서 j 를 누를 때 찾으면 느리다: 라벨 창을 닫으면 키
    /// 포커스가 앱으로 돌아갔다가 곧 스크롤 창으로 다시 오는데, 그 사이 앱이 포커스를 받고 잃느라 바빠서 묻는 것마다 늦게
    /// 답한다(WezTerm 은 Claude Code 같은 프로그램이 다시 그려서 0.3~1.5초).
    /// 지난 영역(ScrollCache)이 아직 맞으면 그것으로 코드를 먼저 붙이고(2~3ms), 새로 찾은 것이 오면 바꾼다.
    private func prewarmScroll(_ builder: TreeBuilder, token: Int, pid: pid_t) {
        let began = CACurrentMediaTime()
        // 라벨을 띄우는 메인 작업(presentClick)보다 먼저 들어가지 않는다: 둘 다 메인 큐에 차례로 넣는다
        DispatchQueue.main.async {
            if token == self.openToken { self.prewarmRun = (token, began, nil, nil) }
        }
        prewarmQueue.async {
            // 그사이 다른 것을 열었으면(라벨을 빨리 다시 열거나 닫음) 지난 라벨의 것은 찾지 않는다
            guard self.liveToken.value == token else { return }
            let windowID = { (s: ScrollSnapshot) in
                s.windows.indices.contains(s.focusedWindow) ? AX.windowID(s.windows[s.focusedWindow].ref) : nil
            }
            if let cached = ScrollCache.reusable(for: pid) {
                let id = windowID(cached)
                DispatchQueue.main.async { self.applyPrewarm(cached, windowID: id, token: token, fresh: false) }
            }
            let snapshot = builder.scrollSnapshot()
            let id = windowID(snapshot)
            ScrollCache.store(snapshot)
            let ms = Int((CACurrentMediaTime() - began) * 1000)
            DispatchQueue.main.async {
                if self.prewarmRun?.token == token { self.prewarmRun = (token, began, ms, snapshot.areas.count) }
                // 보통 20~50ms. 앱이 바쁘면 늦어서(포커스가 오갈 때 WezTerm 245ms) 늦을 때만 남긴다.
                if ms >= 100, token == self.openToken {
                    Log.write("스크롤 영역 미리 찾기 \(ms)ms [\(snapshot.bundleID ?? "?")] (영역 \(snapshot.areas.count)개)")
                }
                self.applyPrewarm(snapshot, windowID: id, token: token, fresh: true)
            }
        }
    }

    /// 미리 찾은 스크롤 영역을 라벨 모드에 붙인다. fresh: 새로 찾은 것(아니면 지난 영역).
    private func applyPrewarm(_ snapshot: ScrollSnapshot, windowID: CGWindowID?, token: Int, fresh: Bool) {
        guard token == openToken, currentKind == .labels else { return }
        guard !snapshot.areas.isEmpty else {
            // 지난 영역으로 붙인 코드가 있는데 새로 찾으니 영역이 없으면 지운다
            if fresh, prewarmed?.token == token {
                prewarmed = nil
                (current as? ClickMode)?.showScrollCodes([])
            }
            return
        }
        prewarmed = (token, windowID, snapshot)
        // 스크롤 영역에 스크롤 모드와 같은 코드를 붙여 라벨에서 바로 고르게 한다
        (current as? ClickMode)?.showScrollCodes(ScrollMode.pickSpots(windows: snapshot.windows, areas: snapshot.areas))
        // 처음 붙인 때가 단축키부터 150ms 를 넘으면 남긴다(보통 라벨 뒤 몇 ms)
        if let opened = labelsOpenedAt, opened.token == token, !opened.coded {
            labelsOpenedAt?.coded = true
            let ms = Int((CACurrentMediaTime() - opened.at) * 1000)
            if ms >= 150 {
                Log.write("라벨 모드 영역 코드 늦음: 단축키부터 \(ms)ms [\(snapshot.bundleID ?? "?")] (\(fresh ? "새로 찾음" : "지난 영역"))")
            }
        }
    }

    /// 숨겨 두고 기다리던 라벨 모드를 닫는다(스크롤 모드가 떴거나 열지 못했을 때)
    private func endHandoff() {
        guard let mode = handoff else { return }
        handoff = nil
        replace(mode)
        handedOff()
    }

    /// 라벨 창을 닫고 스크롤 모드로 넘어간 뒤: 스크롤 모드가 키 포커스를 쥐고 있게 한다. 키를 쥔 라벨 창을 닫으면 키 포커스가
    /// 앱으로 돌아갈 수 있다(2026-12-09: 라벨에서 코드로 연 스크롤 모드에서 가끔 j·k 가 안 먹음, KeyGuard).
    private func handedOff() {
        guard let mode = current as? ScrollMode else { return }
        KeyGuard.shared.noteHandoff()
        mode.reclaimKey()
    }

    /// 미리 찾아 둔 스크롤 영역을 지금 쓸 수 있는지: 떠 있는 라벨 모드에서 찾은 것이고, 그 앱 창이 앞에서부터 초점 창까지
    /// 찾을 때와 그대로다.
    /// 앱에 묻지 않고 창 서버 목록만 본다. 영역 요소가 바뀌었으면 뒤에서 새로 찾은 결과로 바꾼다(open).
    private func readyScroll() -> ScrollSnapshot? {
        guard let p = prewarmed, p.token == openToken, let id = p.windowID else {
            Log.write("미리 찾은 스크롤 영역 없음: \(prewarmNote())")
            return nil
        }
        let shown = WindowStack.current().entries.filter { $0.pid == p.snapshot.pid }
        guard p.snapshot.sameStack(now: shown, focusedID: id) else {
            Log.write("미리 찾은 스크롤 영역 못 씀 [\(p.snapshot.bundleID ?? "?")]: 창 배치가 찾을 때와 다름 "
                + "(찾을 때 \(p.snapshot.stack.map(\.id)) → 지금 \(shown.map(\.id)), 초점 창 \(id))")
            return nil
        }
        return p.snapshot
    }

    /// 미리 찾은 영역을 쓸 수 없는 까닭(로그)
    private func prewarmNote() -> String {
        guard let run = prewarmRun, run.token == openToken else { return "미리 찾기를 시작하지 않음" }
        let since = Int((CACurrentMediaTime() - run.began) * 1000)
        guard let ms = run.ms else { return "미리 찾는 중 (시작한 지 \(since)ms)" }
        if run.areas == 0 { return "미리 찾았지만 스크롤 영역이 없음 (\(ms)ms)" }
        if let p = prewarmed, p.windowID == nil { return "초점 창 번호를 얻지 못함" }
        return "미리 찾기는 \(ms)ms 에 끝남 (영역 \(run.areas ?? 0)개)"
    }

    /// cached: 지난 영역(ScrollCache)으로 먼저 띄우는 것
    private func presentScroll(_ snapshot: ScrollSnapshot, cached: Bool = false) {
        guard !snapshot.areas.isEmpty else {
            endHandoff()
            // 흐름 중이면 옮겨 간 페이지를 아직 그리는 중일 수 있어서 조금 더 기다려 본다
            if scrollSession, emptyRetries < 3 {
                emptyRetries += 1
                reopenScroll(after: 0.3, retry: true)
                return
            }
            emptyRetries = 0
            NSSound.beep()
            scrollSession = false
            return
        }
        emptyRetries = 0
        if !cached { Timing.mark("영역 찾기 [\(snapshot.bundleID ?? "?")] (\(snapshot.areas.count)개)") }
        let anchor = snapshot.windows.indices.contains(snapshot.focusedWindow)
            ? snapshot.windows[snapshot.focusedWindow].frame : nil
        let mode = ScrollMode(snapshot: snapshot, screen: Screens.screen(for: anchor))
        mode.onLabels = { [weak self, weak mode] in
            guard let self else { return }
            replace(mode)
            open(.labels)
        }
        mode.onPassThrough = { [weak self] event in self?.passThrough(event) }
        mode.onHistory = { [weak self] back in self?.goHistory(back: back) }
        mode.onTab = { [weak self] previous in
            // 앞·뒤 탭: ⌘⇧[ ⌘⇧] (브라우저·VS Code·Finder·터미널 대부분이 받는다). 옮긴 탭에 스크롤 모드를 다시 연다.
            Log.write("\(previous ? "앞" : "뒤") 탭 [\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")]")
            self?.passThrough(key: previous ? 33 : 30, flags: [.maskCommand, .maskShift])
        }
        mode.onStale = { [weak self] in self?.reopenScroll(after: 0.05) }
        scrollSession = true
        install(mode, .scroll)
        endHandoff()
        // 라벨에서 j·k 를 누른 채 넘어왔으면 이어서 스크롤한다
        if let held = heldKey {
            if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(held.event.keyCode)) {
                mode.continuePress(held.event)
                heldKey?.continued = true
            } else {
                // 짧게 눌러 스크롤 모드가 뜨기 전에 뗐으면 스크롤 모드에서 한 번 누른 것처럼 조금만 옮긴다.
                // 먼저 띄운 모드에서 이어 스크롤하다 뗐으면 이미 움직였으니 더 옮기지 않는다.
                if !held.continued { mode.tapPress(held.event) }
                heldKey = nil
            }
        }
    }

    /// 스크롤 모드에서 누른 ⌘·⌃ 단축키(탭 바꾸기 등): 스크롤 모드를 닫아 키 포커스를 앱에 돌려준 뒤 같은 키를 보내고,
    /// 조금 뒤 그 자리에 스크롤 모드를 다시 연다. ⌘T·⌘L 처럼 입력칸으로 갔으면 글을 쓰려는 것이라 끝낸다.
    private func passThrough(_ event: NSEvent) {
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.intersection([.command, .control, .option, .shift]).rawValue))
        passThrough(key: event.keyCode, flags: flags)
    }

    /// 스크롤 모드의 Shift+h·l: 앱의 뒤로·앞으로 단축키를 넘기고 바뀐 화면에 스크롤 모드를 다시 연다
    private func goHistory(back: Bool, then: ModeKind = .scroll) {
        let app = NSWorkspace.shared.frontmostApplication
        guard let keys = HistoryKeys.keys(for: app?.bundleIdentifier) else {
            NSSound.beep()  // 터미널처럼 뒤로·앞으로가 없는 앱
            return
        }
        Log.write("\(back ? "뒤로" : "앞으로") [\(app?.bundleIdentifier ?? "?")]")
        let key = back ? keys.back : keys.forward
        passThrough(key: key.code, flags: key.flags, afterShiftUp: true, then: then)
    }

    /// afterShiftUp: 누른 Shift 를 뗀 뒤에 보낸다(Shift+h·l). 아직 누르고 있으면 앱이 ⌘[ 를 ⌘⇧[(앞 탭)처럼,
    /// ⌃- 를 ⌃⇧-(앞으로)처럼 받을 수 있다. 0.6초 넘게 누르고 있으면 그냥 보낸다.
    /// then: 보낸 뒤 다시 열 모드. 스크롤 모드는 흐름(이어 쓰기)대로, 라벨 모드는 바뀐 화면에 라벨을 다시 띄운다.
    /// then 이 nil 이면 보내기만 하고 끝낸다(라벨 모드의 ⌘W 등).
    private func passThrough(key: UInt16, flags: CGEventFlags, afterShiftUp: Bool = false, then: ModeKind? = .scroll) {
        focusBefore = Self.focusedElement()
        replace(current)
        if then == nil { scrollSession = false }
        func post(_ waited: Int) {
            if afterShiftUp, waited < 30, CGEventSource.flagsState(.hidSystemState).contains(.maskShift) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { post(waited + 1) }
                return
            }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
                e?.flags = flags
                e?.post(tap: .cghidEventTap)
            }
            // 탭을 바꾸는 단축키(⌃Tab)·뒤로 가기는 화면이 바뀌는 데 시간이 조금 걸린다
            if then == .labels {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, current == nil, !building else { return }
                    open(.labels)
                }
            } else if then == .scroll {
                reopenScroll(after: 0.15, unlessTyping: true)
            }
        }
        // 스크롤 모드를 닫아 키 포커스가 앱으로 돌아간 뒤에 보낸다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { post(0) }
    }

    /// 흐름 중이면 delay 뒤 앞 앱에 스크롤 모드를 다시 연다. 여러 번 불리면 마지막 것만.
    /// retry: 안에서 다시 부른 것(찾는 중이라 미룸, 메뉴 기다림, 빈 결과)이라 시간 재기를 새로 시작하지 않는다.
    private func reopenScroll(after delay: Double, unlessTyping: Bool = false, retry: Bool = false) {
        reopenWork?.cancel()
        if !retry { Timing.begin("스크롤 모드 다시 열기") }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard scrollSession else { return endPopupWait() }
            if building {
                reopenScroll(after: 0.1, unlessTyping: unlessTyping, retry: true)
                return
            }
            if Self.popupOpen() {
                // 누른 것이 메뉴를 열었다. 스크롤 모드가 키 포커스를 가져가면 VS Code 처럼 웹으로 그린 메뉴는 창이 포커스를
                // 잃자마자 닫혀서 고를 수가 없다. 닫힐 때까지(항목을 고르거나 Esc) 기다렸다가 연다.
                // 고른 항목이 입력칸을 열었으면(새 파일 이름 등) 글을 쓰려는 것이라 끝낸다.
                replace(current)
                waitForPopup()
                reopenScroll(after: 0.25, unlessTyping: true, retry: true)
                return
            }
            endPopupWait()
            if frontmostBlocked || unlessTyping && Self.typing(except: focusBefore) {
                scrollSession = false
                replace(current)
                return
            }
            replace(current)
            Timing.mark("기다림·확인")
            open(.scroll, timed: false)
        }
        reopenWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static let textInputRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// 앞 앱의 키 포커스가 입력칸에 있는지. before 와 같은 요소면 아니라고 본다: VS Code 편집기처럼 원래 있던
    /// 입력칸으로 포커스가 돌아온 것은 새로 글을 쓰려는 것이 아니다.
    private static func typing(except before: AXUIElement? = nil) -> Bool {
        guard let focused = focusedElement(), let role = AX.string(AX.copy(focused, kAXRoleAttribute)),
              textInputRoles.contains(role) else { return false }
        return before.map { !CFEqual($0, focused) } ?? true
    }

    private static func focusedElement() -> AXUIElement? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return AX.element(AX.copy(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute))
    }

    /// 웹으로 그린 메뉴(role="menu")도 AXMenu 다
    private static let popupRoles: Set<String> = ["AXMenu", "AXPopover"]

    /// 앞 앱에 메뉴가 열려 있는지: 앱 메뉴(컨텍스트 메뉴·메뉴 막대), 또는 키 포커스가 메뉴·팝오버 안에 있다
    private static func popupOpen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        let app = AXUIElementCreateApplication(pid)
        if !TreeBuilder.openMenus(of: app).isEmpty { return true }
        var element = AX.element(AX.copy(app, kAXFocusedUIElementAttribute))
        for _ in 0..<5 {
            guard let e = element else { break }
            if let role = AX.string(AX.copy(e, kAXRoleAttribute)), popupRoles.contains(role) { return true }
            element = AX.element(AX.copy(e, kAXParentAttribute))
        }
        return false
    }

    /// 메뉴가 닫히기를 기다리는 동안에는 떠 있는 모드가 없어 addCancelWatchers 도 없다. 마우스로 누르면 흐름을 끝낸다.
    private func waitForPopup() {
        guard popupWait == nil else { return }
        Log.write("메뉴가 열려 있어 닫힐 때까지 스크롤 모드를 미룸")
        popupWait = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            self?.scrollSession = false
            self?.endPopupWait()
        }
    }

    private func endPopupWait() {
        if let popupWait { NSEvent.removeMonitor(popupWait) }
        popupWait = nil
    }

    /// 모드가 스스로 닫혔을 때(Esc, 누름 등). 흐름 중이면 이어 갈지 정한다.
    private func modeEnded(_ mode: Mode, _ kind: ModeKind) {
        guard scrollSession else { return }
        switch kind {
        case .scroll:
            // 스크롤 모드의 Esc·Enter
            scrollSession = false
        case .labels, .search:
            guard let clicked = (mode as? ClickMode)?.clicked else {
                reopenScroll(after: 0)  // Esc: 스크롤 모드로 돌아가기
                return
            }
            if Self.textInputRoles.contains(clicked.role) {
                scrollSession = false  // 입력칸을 눌렀다: 글을 쓰려는 것
            } else {
                // 누르기 직전(클릭은 이 뒤에 보낸다)
                focusBefore = Self.focusedElement()
                // 클릭은 0.04초 뒤에 간다. 메뉴는 그사이 열리고, 늦게 바뀌는 페이지·늦게 뜨는 새 창은
                // 다시 연 스크롤 모드가 알아차리고 새로 연다(ScrollMode.onStale).
                reopenScroll(after: 0.15)
            }
        }
    }

    private func install(_ mode: Mode, _ kind: ModeKind) {
        // 기다리던 다시 열기·메뉴 기다리기보다 지금 띄운 것이 먼저다
        reopenWork?.cancel()
        endPopupWait()
        mode.onExit = { [weak self, weak mode] in
            guard let self, let mode, self.current === mode else { return }
            if let handoff, handoff === mode {
                // 스크롤 모드가 뜨기 전에 그만뒀다(마우스 누름, 앱 바뀜, 단축키): 찾던 것은 버린다
                self.handoff = nil
                openToken += 1
            }
            self.current = nil
            self.currentKind = nil
            removeCancelWatchers()
            if !replacing { modeEnded(mode, kind) }
        }
        current = mode
        currentKind = kind
        mode.start()
        addCancelWatchers()
    }

    private var mouseWatcher: Any?
    private var appWatcher: NSObjectProtocol?
    private var spaceWatcher: NSObjectProtocol?

    /// 마우스를 누르면 떠 있는 모드를 닫는다. 다른 앱·데스크톱으로 넘어가면, 스크롤 흐름 중이면 그곳에 스크롤 모드를
    /// 다시 열고 아니면 닫는다. 테두리·라벨이 다른 곳에 남지 않게.
    /// (휠은 지켜보지 않는다: 커서를 옮기는 스크롤 방식에서 Hanmium 이 보낸 휠까지 걸리기 때문)
    private func addCancelWatchers() {
        removeCancelWatchers()
        mouseWatcher = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            self?.scrollSession = false
            self?.current?.stop()
        }
        let moved: (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            // 앱이 바뀐 알림이 올 때는 창 순서·키 창이 이미 바뀌어 있다. 데스크톱을 옮기면 알림 두 개가 거의 같이 와서 하나로 모은다.
            if scrollSession { reopenScroll(after: 0.03) } else { current?.stop() }
        }
        let center = NSWorkspace.shared.notificationCenter
        appWatcher = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main,
                                        using: moved)
        spaceWatcher = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main,
                                          using: moved)
    }

    private func removeCancelWatchers() {
        if let mouseWatcher { NSEvent.removeMonitor(mouseWatcher) }
        for watcher in [appWatcher, spaceWatcher].compactMap({ $0 }) {
            NSWorkspace.shared.notificationCenter.removeObserver(watcher)
        }
        mouseWatcher = nil
        appWatcher = nil
        spaceWatcher = nil
    }
}

/// --dump: 오버레이 없이 찾은 대상만 출력한다. 트리 탐색이 제대로 되는지 볼 때 쓴다.
enum Dump {
    static func run(bundleID: String?) {
        guard AXIsProcessTrusted() else {
            print("접근성 권한이 없습니다. 이 프로그램을 실행한 터미널 앱에 손쉬운 사용 권한을 주세요.")
            return
        }
        let running = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
            ?? NSWorkspace.shared.frontmostApplication
        guard let running else {
            print("앱을 찾지 못했습니다.")
            return
        }
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1.0)
        let name = running.localizedName ?? running.bundleIdentifier ?? "?"

        // HANMIUM_TREE=정규식: 창 구조(역할·자리·DOM 클래스·자식이 상자 밖으로 넘치는지)만 출력하고 끝낸다. 글·제목은 적지 않는다.
        // 스크롤 영역을 못 찾는 웹 앱 화면을 볼 때 쓴다. 빈 값이면 스크롤·대화상자 관련 이름만, '*' 이면 작은 것까지 모두.
        if let pattern = ProcessInfo.processInfo.environment["HANMIUM_TREE"] {
            printTree(app: AXUIElementCreateApplication(running.processIdentifier),
                      pattern: pattern.isEmpty ? "scroll|dialog|modal|overlay|popover|side|question" : pattern)
            return
        }
        let builder = TreeBuilder.forFrontmost(running)
        let t0 = CACurrentMediaTime()
        let click = builder.clickSnapshot()
        let ms = Int((CACurrentMediaTime() - t0) * 1000)
        // 실제로 라벨을 다시 열 때처럼 한 번 더 찾아 본다(첫 번째는 이 프로세스의 첫 연결·캐시 채우기가 들어 있다)
        let t1 = CACurrentMediaTime()
        let again = TreeBuilder.forFrontmost(running).clickSnapshot()
        let againMs = Int((CACurrentMediaTime() - t1) * 1000)
        let labels = LabelMaker.make(count: click.elements.count, alphabet: Config.labelAlphabet)
        print("[\(name)] 클릭 대상 \(click.elements.count)개 · AX 노드 \(builder.visited)개 · \(ms)ms"
            + " (다시 찾기 \(again.elements.count)개 \(againMs)ms)")
        for (label, e) in zip(labels, click.elements) {
            let f = e.visibleFrame
            let role = e.role.padding(toLength: 16, withPad: " ", startingAt: 0)
            print("  \(label.uppercased())  \(role) (\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)))  \(e.summary)")
        }
        // 겹친 라벨 펼치기(LabelLayout): 화면마다 그릴 때와 같은 계산
        for (n, screen) in NSScreen.screens.enumerated() {
            let rect = Screens.axFrame(screen)
            // 처음 한 번은 글꼴·설정을 읽느라 느리다(앱에서는 띄울 때 이미 읽혀 있다): 두 번째 것을 잰다
            _ = ClickMode.placeLabels(targets: click.elements, labels: labels, typed: "", in: rect, spread: true)
            let t1 = CACurrentMediaTime()
            let placed = ClickMode.placeLabels(targets: click.elements, labels: labels, typed: "", in: rect,
                                               spread: true)
            let layoutMs = (CACurrentMediaTime() - t1) * 1000
            guard !placed.indices.isEmpty else { continue }
            print(String(format: "라벨 펼치기 [화면 %d]: 라벨 %d개 · 붙어 있던 것 %d개 · 옮긴 것 %d개 · 이웃을 옮겨 제자리 %d개 · 빈 자리 없어 그대로 %d개 · %.1fms",
                         n + 1, placed.indices.count, placed.result.crowded, placed.result.moved, placed.result.kept,
                         placed.result.stuck, layoutMs))
            for (index, line) in placed.result.leaders {
                let f = placed.result.frames[index]
                print("    \(labels[placed.indices[index]].uppercased())  → (\(Int(f.minX)),\(Int(f.minY)))  선 (\(Int(line.from.x)),\(Int(line.from.y)))–(\(Int(line.to.x)),\(Int(line.to.y)))")
            }
        }

        let scroll = TreeBuilder.forFrontmost(running).scrollSnapshot()
        print("[\(name)] 창 \(scroll.windows.count)개 · 스크롤 영역 \(scroll.areas.count)개")
        for (i, w) in scroll.windows.enumerated() {
            let f = w.frame
            let mark = i == scroll.focusedWindow ? " (포커스)" : ""
            print("  창 \(i + 1)\(mark)  (\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)))  \(w.title ?? "")")
            for (n, (area, window)) in scroll.areas.enumerated() where window == i {
                let a = area.visibleFrame
                let focus = n == scroll.focusedArea ? "  ← 포커스" : ""
                print("      \(area.role) (\(Int(a.minX)),\(Int(a.minY)) \(Int(a.width))x\(Int(a.height)))\(focus)")
            }
        }
        // HANMIUM_SCROLL_PNG=경로: 스크롤 모드가 처음 그리는 장면을 띄우지 않고 PNG 로(유리는 가짜 화면). HANMIUM_SCROLL_TYPED=q 등.
        // HANMIUM_LABEL_PNG=경로: 라벨 모드(라벨 + 스크롤 영역 코드)를 같은 식으로. HANMIUM_LABEL_TYPED=w 등.
        let env = ProcessInfo.processInfo.environment
        let screen = NSScreen.screens.first { s in scroll.areas.first.map { Screens.axFrame(s).intersects($0.area.visibleFrame) } ?? false }
            ?? NSScreen.main ?? NSScreen.screens[0]
        if let path = env["HANMIUM_SCROLL_PNG"], !scroll.areas.isEmpty {
            ScrollMode(snapshot: scroll, screen: screen).renderCheck(to: path, pending: env["HANMIUM_SCROLL_TYPED"] ?? "")
        }
        if let path = env["HANMIUM_LABEL_PNG"] {
            let spots = ScrollMode.pickSpots(windows: scroll.windows, areas: scroll.areas)
            ClickMode(targets: click.elements, kind: .labels, screen: screen)
                .renderCheck(to: path, codeSpots: spots, typed: env["HANMIUM_LABEL_TYPED"] ?? "")
            print("코드 \(spots.count)개: " + ScrollMode.pickCodes(count: spots.count).map(ScrollMode.typed).joined(separator: " "))
        }
    }

    private static func printTree(app: AXUIElement, pattern: String) {
        let windows = AX.elements(AX.copy(app, kAXWindowsAttribute))
        func fmt(_ r: CGRect) -> String { "(\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)))" }
        var seen = 0
        func visit(_ e: AXUIElement, _ depth: Int) {
            guard depth < 120, seen < 60000 else { return }
            seen += 1
            let v = AX.multi(e, [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                                 "AXDOMClassList", kAXChildrenAttribute])
            let role = AX.string(v[0]) ?? "?", sub = AX.string(v[1]) ?? ""
            let r = AX.point(v[2]).flatMap { o in AX.size(v[3]).map { CGRect(origin: o, size: $0) } } ?? .zero
            let classes = ((v[4] as? [String]) ?? []).joined(separator: " ")
            let kids = AX.elements(v[5])
            let marked = pattern == "*" || role == "AXScrollArea" || role == "AXWebArea" || role == "AXSheet" || sub.contains("Dialog")
                || classes.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            if marked, pattern == "*" || (r.width >= 60 && r.height >= 40) {
                var over = 0
                for c in kids.prefix(6) + kids.suffix(6) {
                    let cv = AX.multi(c, [kAXPositionAttribute, kAXSizeAttribute])
                    if let o = AX.point(cv[0]), let s = AX.size(cv[1]), s.height >= 8,
                       o.y + s.height / 2 < r.minY || o.y + s.height / 2 > r.maxY { over += 1 }
                }
                print(String(repeating: " ", count: min(depth, 40)) + "\(depth) \(role)\(sub.isEmpty ? "" : "/" + sub) \(fmt(r))"
                      + " 자식 \(kids.count) 넘침 \(over) [\(classes.prefix(200))]")
                if ProcessInfo.processInfo.environment["HANMIUM_TREE_ATTRS"] != nil {
                    var names: CFArray?
                    AXUIElementCopyAttributeNames(e, &names)
                    var actions: CFArray?
                    AXUIElementCopyActionNames(e, &actions)
                    print(String(repeating: " ", count: min(depth, 40)) + "   속성 \((names as? [String]) ?? []) 동작 \((actions as? [String]) ?? [])")
                }
            }
            for c in kids { visit(c, depth + 1) }
        }
        for (i, w) in windows.enumerated() {
            print("── 창 \(i + 1) \(AX.frame(w).map(fmt) ?? "?")")
            visit(w, 0)
        }
        print("본 요소 \(seen)개")
    }
}

/// 단축키를 누른 때부터 단계별로 걸린 시간을 로그에 남긴다 (최적화할 때 실제 체감 시간을 보려고)
enum Timing {
    private static var title = ""
    private static var start: CFTimeInterval?
    private static var marks: [String] = []

    static func begin(_ name: String) {
        title = name
        start = CACurrentMediaTime()
        marks = []
    }

    static var running: Bool { start != nil }

    static func mark(_ name: String) {
        guard let start else { return }
        marks.append("\(name) \(Int((CACurrentMediaTime() - start) * 1000))ms")
    }

    /// 자세히 재기(설정 profile 또는 HANMIUM_PROFILE)일 때만 남기는 표시. at: 다른 스레드에서 잰 시각.
    static func detail(_ name: String, at time: CFTimeInterval? = nil) {
        guard Profile.enabled, let start else { return }
        marks.append("\(name) \(Int(((time ?? CACurrentMediaTime()) - start) * 1000))ms")
    }

    static func finish(_ name: String) {
        guard start != nil else { return }
        mark(name)
        Log.write("\(title): " + marks.joined(separator: " · "))
        start = nil
    }
}

/// 다른 스레드에서 읽는 정수 하나(AppDelegate.openToken)
final class TokenBox {
    private let lock = NSLock()
    private var stored = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func set(_ value: Int) {
        lock.lock()
        stored = value
        lock.unlock()
    }
}
