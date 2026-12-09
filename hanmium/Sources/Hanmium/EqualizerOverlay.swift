import AppKit
import CoreGraphics

/// 메뉴 막대가 지금 보이는지, 내려오는(올라가는) 중이면 얼마나 내려왔는지 알려 준다.
///
/// macOS 26 부터 메뉴 막대 항목은 MenuBarAgent 가 사본으로 그려서 앱 쪽 단추 창은 늘 '안 보임'이다(occlusion 으로 알 수 없다).
/// 대신 Window Server 가 공간마다 둔 메뉴 막대 창(층 24, 화면 폭, 이름 "Menubar")을 본다. 보이는 공간의 창만 화면에 있고,
/// 전체 화면에서 메뉴 막대가 내려올 때는 그 창의 y 가 -60 쯤에서 0 까지 약 0.15초에 걸쳐 바뀐다(2026-12-04 기록).
/// 창 번호는 공간이 바뀔 때만 전체 목록에서 다시 찾고, 매 프레임은 그 창들만 묻는다(한 번에 0.2ms 안쪽).
final class MenuBarTracker {
    private var windows: [CGWindowID] = []
    /// CGWindowListCreateDescriptionFromArray 는 창 번호를 CFNumber 가 아니라 값 그대로 담은 배열로 받는다
    /// (CFNumber 배열을 주면 빈 목록이 온다, 2026-12-04 확인)
    private var ids: CFArray = [] as CFArray
    private var display: CGRect = .null
    private var lastRefresh: CFTimeInterval = 0
    /// 메뉴 막대 창을 찾지 못했으면(다른 macOS) 늘 보인다고 본다
    private var found = false

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(invalidate),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(invalidate),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func invalidate() { lastRefresh = 0 }

    /// bounds(화면 하나, 왼쪽 위 원점 전역 좌표)의 메뉴 막대가 숨어 있으면 nil, 보이면 위로 밀려 올라간 정도(pt, 0 이면 다 내려옴)
    func hiddenAmount(display bounds: CGRect) -> CGFloat? {
        let now = CACurrentMediaTime()
        // 공간이 바뀌거나 화면이 바뀌면, 그리고 혹시 놓친 새 공간이 있을까 봐 10초마다 다시 찾는다
        if bounds != display || now - lastRefresh > 10 {
            refresh(bounds)
            lastRefresh = now
        }
        guard found else { return 0 }
        let list = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]] ?? []
        var best: CGFloat?
        for w in list where (w[kCGWindowIsOnscreen as String] as? Bool) == true {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat], let y = b["Y"] else { continue }
            let hidden = max(0, bounds.minY - y)
            best = min(best ?? hidden, hidden)
        }
        return best
    }

    private func refresh(_ bounds: CGRect) {
        display = bounds
        let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        windows = all.compactMap { w in
            guard (w[kCGWindowOwnerName as String] as? String) == "Window Server",
                  (w[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  b["X"] == bounds.minX, b["Width"] == bounds.width, (b["Height"] ?? 0) <= 60,
                  let id = w[kCGWindowNumber as String] as? Int else { return nil }
            return CGWindowID(id)
        }
        var values: [UnsafeRawPointer?] = windows.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        ids = values.withUnsafeMutableBufferPointer { CFArrayCreate(nil, $0.baseAddress, $0.count, nil) } ?? ([] as CFArray)
        found = !windows.isEmpty
    }
}

/// 이 앱의 메뉴 막대 항목이 화면 어디에 보이는지 찾는다.
///
/// macOS 26 부터는 MenuBarAgent 가 항목 사본을 그리고, 앱 쪽 단추 창은 화면 밖(x 6990 같은 곳)에 있어서 그 자리를 쓸 수 없다
/// (2026-12-04 확인). MenuBarAgent 의 손쉬운 사용 나무에는 다른 앱 항목마다 묶음(AXGroup)이 있고 그 안에 그 앱(AXApplication,
/// pid)이 들어 있어서, 내 pid 가 든 묶음의 위치가 jk 아이콘 자리다. 처음 찾기는 0.3초쯤 걸려서 뒤에서 하고,
/// 찾은 묶음은 기억해 두었다가 1초마다 위치만 다시 묻는다(항목이 늘거나 줄면 자리가 밀린다).
/// MenuBarAgent 가 없는 macOS 에서는 앱 쪽 단추 창이 제자리에 있으니 그걸 쓴다(available 가 false).
final class StatusItemLocator {
    /// 마지막으로 찾은 자리(왼쪽 위 원점 전역 좌표). 못 찾았으면 nil.
    private(set) var rect: CGRect?
    private var group: AXUIElement?
    private var busy = false
    private var lastCheck: CFTimeInterval = 0
    /// 찾았으면 1초, 못 찾았으면(노치 뒤로 숨었거나 메뉴 막대에서 뺐음) 5초마다 다시 본다. 찾기가 0.3초쯤 걸린다.
    private var interval: CFTimeInterval = 1
    private let queue = DispatchQueue(label: "hanmium.equalizer.locator", qos: .utility)

    /// MenuBarAgent 가 항목을 그리는 macOS 인지
    var available: Bool { agent != nil }
    /// 갱신마다 앱 목록을 뒤지지 않게 10초 동안 기억한다(MenuBarAgent 가 다시 뜨면 pid 가 바뀐다)
    private var agentCache: (pid: pid_t?, at: CFTimeInterval)?
    private var agent: pid_t? {
        let now = CACurrentMediaTime()
        if let agentCache, now - agentCache.at < 10 { return agentCache.pid }
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        agentCache = (pid, now)
        return pid
    }

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(invalidate),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(invalidate),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// 공간·화면·항목 폭이 바뀌면 처음부터 다시 찾는다
    @objc func invalidate() {
        group = nil
        lastCheck = 0
    }

    /// 지금 아는 자리를 바로 돌려주고, 때가 됐으면 뒤에서 다시 확인한다
    func current() -> CGRect? {
        let now = CACurrentMediaTime()
        if !busy, now - lastCheck > interval {
            lastCheck = now
            update()
        }
        return rect
    }

    private func update() {
        guard let agent else {
            rect = nil
            return
        }
        busy = true
        let cached = group
        // 화면이 여럿이면 지금 쓰는 화면(키 창이 있는 화면)의 메뉴 막대
        let preferred = NSScreen.main.map { Self.cgRect($0.frame) }
        let me = getpid()
        queue.async { [weak self] in
            var found: (AXUIElement, CGRect)?
            if let cached, let r = Self.frame(of: cached), preferred?.contains(CGPoint(x: r.midX, y: r.midY)) ?? true {
                found = (cached, r)
            } else {
                found = Self.search(agent: agent, pid: me, preferred: preferred)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.group = found?.0
                self.rect = found?.1
                self.interval = found == nil ? 5 : 1
            }
        }
    }

    static func search(agent: pid_t, pid: pid_t, preferred: CGRect?) -> (AXUIElement, CGRect)? {
        let app = AXUIElementCreateApplication(agent)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var fallback: (AXUIElement, CGRect)?
        for window in AX.elements(AX.copy(app, kAXWindowsAttribute)) {
            // 다른 화면의 메뉴 막대 창은 건너뛴다
            if let preferred, let w = frame(of: window), !preferred.intersects(w) { continue }
            for group in AX.elements(AX.copy(window, kAXChildrenAttribute)) {
                let mine = AX.elements(AX.copy(group, kAXChildrenAttribute)).contains { child in
                    var owner: pid_t = 0
                    return AXUIElementGetPid(child, &owner) == .success && owner == pid
                        && (AX.copy(child, kAXRoleAttribute) as? String) == (kAXApplicationRole as String)
                }
                guard mine, let r = frame(of: group), r.width > 0 else { continue }
                if preferred == nil || preferred!.contains(CGPoint(x: r.midX, y: r.midY)) { return (group, r) }
                fallback = fallback ?? (group, r)
            }
        }
        return fallback
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = AX.copy(element, kAXPositionAttribute), CFGetTypeID(pv) == AXValueGetTypeID(),
              let sv = AX.copy(element, kAXSizeAttribute), CFGetTypeID(sv) == AXValueGetTypeID(),
              AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// AppKit(왼쪽 아래 원점) ↔ CG(왼쪽 위 원점) 전역 좌표. 기준은 첫 화면 높이.
    static func cgRect(_ r: NSRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
    }

    static func nsRect(_ r: CGRect) -> NSRect { cgRect(r) }
}

/// 메뉴 막대 이퀄라이저 막대를 그리는 작은 창. 메뉴 막대 항목(같은 폭의 빈 자리) 위에 겹쳐 둔다.
/// 메뉴 막대 항목 그림을 바꾸면 macOS 가 사본마다 단추를 다시 찍어 보내서 비싸다(30fps 에 CPU 39%). 이 창은 직접 그려서 가볍다.
/// 클릭은 아래 메뉴 막대 항목으로 간다. 포커스를 가져가지 않고, 모든 공간·전체 화면에 뜬다.
final class EqualizerOverlay: NSPanel {
    private let bars = EqualizerBarsView(frame: .zero)

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        // 메뉴 막대(층 24) 바로 위. 펼친 메뉴(층 101)보다는 아래다.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        contentView = bars
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// rect: 메뉴 막대 항목 단추 자리(화면 좌표). appearance: 메뉴 막대 글자색을 정할 모양.
    func show(_ frame: EqualizerBarsView.Frame, at rect: NSRect, appearance: NSAppearance, dimmed: Bool) {
        if self.frame != rect { setFrame(rect, display: false) }
        if self.appearance?.name != appearance.name { self.appearance = appearance }
        bars.dimmed = dimmed
        bars.frameData = frame
        if !isVisible { orderFrontRegardless() }
    }

    func setDimmed(_ dimmed: Bool) { bars.dimmed = dimmed }
}
