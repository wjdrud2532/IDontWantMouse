import AppKit
import ApplicationServices

/// 메뉴 막대 아이콘. 실행 중인지, 단축키·권한 상태를 보여주고 설정 창을 연다. 설정은 모두 설정 창에서 한다.
final class StatusItem: NSObject, NSMenuDelegate {
    enum HotkeyState { case registered, failed, off }

    struct Hotkey {
        let kind: ModeKind
        let display: String
        let state: HotkeyState
    }

    var hotkeys: [Hotkey] = []
    var onOpenSettings: (() -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var equalizerOverlay: EqualizerOverlay?
    /// 이퀄라이저 자리 폭(0 이면 jk 아이콘)
    private var placeholderWidth: CGFloat = 0

    override init() {
        super.init()
        item.button?.image = Self.icon
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshButton()
    }

    /// 이퀄라이저 갱신을 화면 주사율에 맞추는 데 쓸 단추
    var button: NSView? { item.button }

    /// 이퀄라이저가 켜져 있으면 jk 아이콘 대신 같은 폭의 빈 자리를 두고, 그 위에 겹친 창(EqualizerOverlay)으로 막대를 그린다.
    /// frame 이 nil 이면 jk 아이콘으로 돌아간다. place 는 막대를 그릴 화면 자리(nil 이면 메뉴 막대가 숨어서 감춤).
    func showEqualizer(_ frame: EqualizerBarsView.Frame?, at place: NSRect?) {
        guard let button = item.button else { return }
        guard let frame else {
            equalizerOverlay?.orderOut(nil)
            equalizerOverlay = nil
            if placeholderWidth > 0 {
                placeholderWidth = 0
                button.image = Self.icon
                item.length = NSStatusItem.squareLength
            }
            return
        }
        // 폭은 칸 수·소스 수가 바뀔 때만 바뀐다(소리에 따라 옆 아이콘이 밀리지 않게)
        let width = EqualizerLayout.width(lanes: frame.lanes, bars: frame.bars).rounded(.up)
        if placeholderWidth != width {
            placeholderWidth = width
            let blank = NSImage(size: NSSize(width: width, height: EqualizerLayout.height), flipped: false) { _ in true }
            blank.isTemplate = true
            blank.accessibilityDescription = "Hanmium 이퀄라이저"
            button.image = blank
            item.length = NSStatusItem.variableLength
        }
        let overlay = equalizerOverlay ?? EqualizerOverlay()
        equalizerOverlay = overlay
        guard let place else {
            overlay.orderOut(nil)
            return
        }
        overlay.show(frame, at: place, appearance: button.effectiveAppearance, dimmed: button.appearsDisabled)
    }


    /// 앱 아이콘의 노란 라벨을 옮긴 "jk" 알약. 템플릿이라 메뉴 막대 색을 따르고, 글자는 알약을 뚫어서 그린다.
    private static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let pill = CGRect(x: 0.5, y: 2.5, width: 19, height: 13)
            ctx.setFillColor(.black)
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
            let base = NSFont.systemFont(ofSize: 11.5, weight: .heavy)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 11.5) } ?? base
            let text = NSAttributedString(string: "jk", attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
            let line = CTLineCreateWithAttributedString(text)
            // j 의 아래 꼬리까지 넣은 글자 모양 기준으로 알약 가운데에 둔다
            let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            ctx.setBlendMode(.destinationOut)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: pill.midX - glyphs.midX, y: pill.midY - glyphs.midY)
            CTLineDraw(line, ctx)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Hanmium"
        return image
    }()

    /// 메뉴 막대 메뉴가 열려도 앞 앱은 그대로라서, 이 앱이 '지금 쓰던 앱'이다. Hanmium 자신(설정 창)은 뺀다.
    private var frontmostOther: NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              app.bundleIdentifier != nil else { return nil }
        return app
    }

    /// 권한이 없거나, 일시 정지 중이거나, 앱별 설정으로 지금 앱에서 꺼진 상태면 아이콘을 흐리게
    func refreshButton() {
        let trusted = AXIsProcessTrusted()
        let blockedApp = frontmostOther.flatMap { Config.isAllowed($0.bundleIdentifier) ? nil : $0 }
        item.button?.appearsDisabled = !trusted || !Config.enabled || blockedApp != nil
        equalizerOverlay?.setDimmed(item.button?.appearsDisabled ?? false)

        let state = !trusted ? "Hanmium: 손쉬운 사용 권한 필요"
            : !Config.enabled ? "Hanmium 일시 정지됨"
            : blockedApp.map { "Hanmium: \($0.localizedName ?? "이 앱")에서 꺼짐" } ?? "Hanmium 실행 중"
        item.button?.toolTip = state + (Self.glassNeedsCapture ? " · 화면 기록 권한 없음(유리 굴절 꺼짐)" : "")
    }

    // 열 때마다 권한 상태를 다시 확인해서 메뉴를 만든다
    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshButton()
        menu.removeAllItems()
        menu.addItem(withTitle: item.button?.toolTip ?? "Hanmium", action: nil, keyEquivalent: "")
        if !AXIsProcessTrusted() {
            let fix = menu.addItem(withTitle: "⚠︎ 손쉬운 사용 권한 필요 — 설정 열기",
                                   action: #selector(openAccessibilitySettings), keyEquivalent: "")
            fix.target = self
        }
        if Self.glassNeedsCapture {
            let fix = menu.addItem(withTitle: "⚠︎ 화면 기록 권한 필요(유리 굴절) — 설정 열기",
                                   action: #selector(openScreenCaptureSettings), keyEquivalent: "")
            fix.target = self
        }
        menu.addItem(.separator())
        // 단축키를 오른쪽 열에 맞춰 보여준다
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 170)]
        for h in hotkeys {
            let (state, color): (String, NSColor) = switch h.state {
            case .registered: (h.display, .secondaryLabelColor)
            case .failed: ("\(h.display) (등록 실패)", .systemRed)
            case .off: ("꺼짐", .tertiaryLabelColor)
            }
            let line = NSMenuItem(title: h.kind.title, action: nil, keyEquivalent: "")
            line.attributedTitle = NSAttributedString(string: "\(h.kind.title)\t\(state)", attributes: [
                .font: NSFont.menuFont(ofSize: 0),
                .foregroundColor: color,
                .paragraphStyle: style,
            ])
            menu.addItem(line)
        }
        let eq = menu.addItem(withTitle: "메뉴 막대 이퀄라이저", action: #selector(toggleEqualizer), keyEquivalent: "")
        eq.target = self
        eq.state = Config.equalizerEnabled ? .on : .off
        if Config.equalizerEnabled {
            for problem in Equalizer.shared.problems {
                let line = menu.addItem(withTitle: "⚠︎ " + problem.text + (problem.settings != nil ? " — 설정 열기" : ""),
                                        action: problem.settings != nil ? #selector(openProblemSettings(_:)) : nil,
                                        keyEquivalent: "")
                line.target = self
                line.representedObject = problem.settings
            }
        }
        let keyboard = KeyboardStore.shared.enabled
            ? (KeyboardTap.shared.running ? "키보드 규칙 켜짐" : "키보드 규칙: 키 입력을 받지 못함") : "키보드 규칙 꺼짐"
        menu.addItem(withTitle: keyboard, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let settings = menu.addItem(withTitle: "설정 열기…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hanmium 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func openSettings() { onOpenSettings?() }

    @objc private func toggleEqualizer() { Config.equalizerEnabled.toggle() }

    @objc private func openProblemSettings(_ sender: NSMenuItem) {
        if let link = sender.representedObject as? String, let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    /// 유리를 쓰는데 화면 기록 권한이 없어 굴절 대신 흐림으로 그리는 중인지
    static var glassNeedsCapture: Bool { GlassSnapshots.usesGlass && !CGPreflightScreenCaptureAccess() }

    @objc private func openScreenCaptureSettings() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
