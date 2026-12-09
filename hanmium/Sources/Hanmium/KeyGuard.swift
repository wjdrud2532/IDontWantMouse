import AppKit

/// 스크롤 모드가 떠 있는 동안 그 키가 다른 데로 새지 않게 지킨다.
///
/// 2026-12-09 사용자 보고: 라벨 모드에서 코드(당시 QWD 등, 지금은 QWE 등)로 스크롤 모드를 열면 가끔 j·k 가 전혀 먹지 않다가, 다른 창에 갔다 오면
/// 다시 됐다. 스크롤 모드는 키를 받는 패널(.nonactivatingPanel)을 키 창으로 삼아 키를 받는다. 라벨 창을 닫으며 키를 넘겨받는
/// 사이나 가려진 창을 올린 뒤(그 앱이 키를 가져간다) 키 포커스가 스크롤하는 앱이나 닫힌 라벨 창에 남는 때가 있다. 그러면 테두리는
/// 떠 있는데 키는 스크롤 모드에 오지 않는다.
/// - 앱으로 가는 키: 받을 앱이 정해진 자리(annotated session)의 이벤트 탭에서 받는 프로세스를 본다. 스크롤하는 그 앱이면 삼켜서
///   스크롤 모드에 넘기고 키 포커스를 되찾는다. 다른 앱(Spotlight 처럼 스스로 키를 가져간 것)으로 가는 키는 건드리지 않는다.
/// - Hanmium 의 다른 창(닫힌 라벨 창 등)으로 온 키: 그 창 대신 스크롤 모드에 넘긴다.
/// 모드마다 처음 한 번 기록한다(원인을 좁히려고: 열린 지 몇 ms, 라벨에서 넘어온 지 몇 ms, 그때 키 창).
final class KeyGuard {
    static let shared = KeyGuard()

    private weak var overlay: Overlay?
    private var pid: pid_t = 0
    private var name = ""
    private var openedAt: CFTimeInterval = 0
    private var reported = false
    private var reclaimedAt: CFTimeInterval = 0
    /// 라벨 모드에서 스크롤 모드로 넘어간 때(라벨 창을 닫은 때)
    private var handoffAt: CFTimeInterval?
    private var tap: CFMachPort?
    private var localMonitor: Any?

    /// 스크롤 모드가 뜰 때. 탭은 한 번 만들어 두고 지키는 동안만 켠다.
    func watch(overlay: Overlay, pid: pid_t, name: String) {
        self.overlay = overlay
        self.pid = pid
        self.name = name
        openedAt = CACurrentMediaTime()
        reported = false
        handoffAt = nil
        if tap == nil { makeTap() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
                guard let self else { return event }
                return handleLocal(event)
            }
        }
    }

    /// 스크롤 모드가 닫힐 때(그 모드의 오버레이일 때만)
    func stop(overlay: Overlay) {
        guard self.overlay === overlay else { return }
        self.overlay = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    /// 라벨 모드에서 스크롤 모드로 넘어갔다(로그용)
    func noteHandoff() { handoffAt = CACurrentMediaTime() }

    // MARK: - 앱으로 새는 키

    private func makeTap() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: { _, type, event, _ in
            // 콜백은 메인 런 루프에서 돈다
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = KeyGuard.shared.tap, KeyGuard.shared.overlay != nil { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return KeyGuard.shared.handleTap(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: nil) else {
            Log.write("키 지키기: 이벤트 탭을 만들지 못함")
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
    }

    /// 삼켰으면 true
    private func handleTap(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard let overlay, overlay.isShown else { return false }
        let target = pid_t(event.getIntegerValueField(.eventTargetUnixProcessID))
        guard target == pid, target != getpid() else { return false }
        // ⌘·⌃·⌥ 단축키는 스크롤 모드도 앱으로 넘긴다(넘길 때는 모드를 먼저 닫는다). 여기서는 건드리지 않는다.
        guard event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty,
              let ns = NSEvent(cgEvent: event) else { return false }
        recover(ns, from: "앱(pid \(target))")
        return true
    }

    // MARK: - Hanmium 의 다른 창으로 온 키

    private func handleLocal(_ event: NSEvent) -> NSEvent? {
        guard let overlay, overlay.isShown, let key = overlay.keyPanel, event.window !== key else { return event }
        // 설정 창처럼 키를 받는 Hanmium 의 다른 창은 그대로 둔다. 오버레이 패널(닫힌 라벨 창)이나 창이 없을 때만.
        guard event.window == nil || event.window is OverlayPanel else { return event }
        recover(event, from: event.window == nil ? "창 없음" : "다른 오버레이 창")
        return nil
    }

    private func recover(_ event: NSEvent, from: String) {
        guard let overlay else { return }
        if !reported {
            reported = true
            let now = CACurrentMediaTime()
            let handoff = handoffAt.map { "라벨에서 넘어온 지 \(Int((now - $0) * 1000))ms" } ?? "라벨에서 넘어오지 않음"
            let keyWindow = NSApp.keyWindow.map { $0 === overlay.keyPanel ? "이 모드" : String(describing: type(of: $0)) } ?? "없음"
            Log.write("스크롤 모드 키가 \(from)으로 감 → 스크롤 모드로 넘기고 키를 되찾음 [\(name)]: 열린 지 \(Int((now - openedAt) * 1000))ms, "
                + "\(handoff), 키 창 \(keyWindow), 이 모드 패널 키 창 \(overlay.keyPanel?.isKeyWindow == true ? "예" : "아니오")")
        }
        if event.type == .keyDown {
            // 누르고 있으면 반복 입력이 초당 30번 온다: 되찾기는 0.3초에 한 번만
            let now = CACurrentMediaTime()
            if now - reclaimedAt > 0.3 {
                reclaimedAt = now
                overlay.reclaimKey()
            }
            overlay.onKeyDown?(event)
        } else {
            overlay.onKeyUp?(event)
        }
    }
}
