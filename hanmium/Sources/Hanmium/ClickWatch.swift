import AppKit

/// [임시 진단 2026-11-16] "라벨로 누를 때 가끔 한 칸 위로 스크롤된다"(사용자 보고)의 원인을 잡는다. 원인을 찾으면 지운다.
/// 라벨·검색으로 누를 때마다:
/// - Chrome 계열이면 누르기 직전과 0.6초 뒤 페이지의 스크롤 위치를 물어, 주소가 같은데 바뀌었으면 기록한다.
/// - 누른 뒤 1.5초 동안 세션에 들어오는 휠 이벤트와 이동 키(화살표·Space·PageUp/Down·Home/End)를 보낸 프로세스와 함께 기록한다.
///   글자 키는 기록하지 않는다.
enum ClickWatch {
    private static let queue = DispatchQueue(label: "Hanmium.clickwatch", qos: .utility)
    private static var tap: CFMachPort?
    private static var source: CFRunLoopSource?
    private static var lines: [String] = []
    private static var started = CACurrentMediaTime()
    private static let lock = NSLock()

    private static let script = "JSON.stringify([location.href, Math.round(scrollY), Math.round((document.scrollingElement || document.body).scrollTop), (() => { let m = 0, top = 0; for (const el of document.querySelectorAll('main, [role=main], div')) { if (el.scrollHeight > el.clientHeight + 50 && el.clientHeight > m && /(auto|scroll)/.test(getComputedStyle(el).overflowY)) { m = el.clientHeight; top = el.scrollTop } } return Math.round(top) })()])"

    /// 누르기 직전(라벨 창을 닫은 뒤, 클릭을 보내기 전)에 부른다. click 은 이 안에서 위치를 읽은 뒤 보낸다.
    static func around(app: NSRunningApplication?, label: String, click: @escaping () -> Void) {
        let chromium = app?.bundleIdentifier.map(AXEnabler.chromiumBrowsers.contains) ?? false
        guard chromium, let pid = app?.processIdentifier else {
            click()
            listen(label)
            return
        }
        queue.async {
            let before = ChromeJS.run(pid: pid, javascript: script)
            DispatchQueue.main.async {
                click()
                listen(label)
                queue.asyncAfter(deadline: .now() + 0.6) {
                    let after = ChromeJS.run(pid: pid, javascript: script)
                    guard case .success(let b) = before, case .success(let a) = after,
                          let bb = try? JSONSerialization.jsonObject(with: Data(b.utf8)) as? [Any],
                          let aa = try? JSONSerialization.jsonObject(with: Data(a.utf8)) as? [Any],
                          bb.count == 4, aa.count == 4, bb[0] as? String == aa[0] as? String else { return }
                    let moved = (1...3).contains { (bb[$0] as? Int) != (aa[$0] as? Int) }
                    if moved {
                        Log.write("[진단] 라벨 클릭 뒤 페이지가 움직임 (\(label)): 창 scrollY \(bb[1]) → \(aa[1]), 문서 \(bb[2]) → \(aa[2]), 가장 큰 스크롤 상자 \(bb[3]) → \(aa[3])")
                    }
                }
            }
        }
    }

    /// 1.5초 동안 휠·이동 키를 듣는다
    private static func listen(_ label: String) {
        stop()
        lock.lock(); lines = []; lock.unlock()
        started = CACurrentMediaTime()
        let mask = (1 << CGEventType.scrollWheel.rawValue) | (1 << CGEventType.keyDown.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: CGEventMask(mask), callback: { _, type, e, _ in
            let ms = Int((CACurrentMediaTime() - ClickWatch.started) * 1000)
            let pid = e.getIntegerValueField(.eventSourceUnixProcessID)
            let ud = e.getIntegerValueField(.eventSourceUserData)
            var line: String?
            if type == .scrollWheel {
                line = "\(ms)ms 휠 dy \(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) 연속 \(e.getIntegerValueField(.scrollWheelEventIsContinuous)) 단계 \(e.getIntegerValueField(.scrollWheelEventScrollPhase))/\(e.getIntegerValueField(.scrollWheelEventMomentumPhase)) pid \(pid) ud \(ud)"
            } else if type == .keyDown {
                let code = e.getIntegerValueField(.keyboardEventKeycode)
                if [49, 115, 116, 119, 121, 123, 124, 125, 126].contains(code) {
                    line = "\(ms)ms 이동 키 \(code) 플래그 \(String(e.flags.rawValue & 0xFF0000, radix: 16)) pid \(pid) ud \(ud)"
                }
            }
            if let line { ClickWatch.lock.lock(); ClickWatch.lines.append(line); ClickWatch.lock.unlock() }
            return Unmanaged.passUnretained(e)
        }, userInfo: nil) else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            lock.lock(); let got = lines; lines = []; lock.unlock()
            stop()
            // 사용자가 직접 굴린 휠은 연속(트랙패드)·단계가 있다. 무엇이든 남겨서 비교한다.
            if !got.isEmpty { Log.write("[진단] 라벨 클릭 뒤 1.5초 (\(label)): " + got.prefix(12).joined(separator: " | ")) }
        }
    }

    private static func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }
}
