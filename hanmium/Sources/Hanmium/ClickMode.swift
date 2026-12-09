import AppKit

/// 라벨을 입력하거나(labels) 텍스트로 검색해서(search) 요소를 골라 클릭한다.
///
/// 라벨 모드: 라벨 입력 → 왼쪽 클릭. 마지막 글자를 Shift 와 함께 → 새 탭으로 열고 그 탭으로 가서 스크롤 모드(onNewTab),
///           Control → 오른쪽 클릭(macOS 의 Control-클릭), Option → 더블클릭. ⌘ 단축키(⌘W 등)는 앱으로 넘긴다(onPassThrough).
///           Backspace 로 지우기, '/' 로 검색 전환, 'j'·'k' 로 스크롤 모드(onScroll).
///           스크롤 영역마다 스크롤 모드와 같은 코드(QE·WE·QQE …)를 띄우고, 그 코드를 치면 그 영역을 고른 채 스크롤 모드(onScrollCode).
/// 검색 모드: 제목·설명·값으로 찾기. Tab/↓ 다음, Shift-Tab/↑ 이전, Return 클릭
///           (Shift·Cmd-Return 새 탭으로 가서 스크롤 모드, Control-Return 오른쪽, Option-Return 더블클릭).
final class ClickMode: NSObject, Mode, NSTextFieldDelegate {
    enum Kind { case labels, search }

    var onExit: (() -> Void)?
    /// 라벨 모드에서 j·k: 스크롤 모드로 바꾸고 그 키를 스크롤 모드에 넘긴다
    var onScroll: ((NSEvent) -> Void)?
    /// 라벨 모드에서 스크롤 영역 코드(QE·WE …)를 쳤을 때: 그 번호(1부터, ScrollMode.pickCodes 순서)의 영역(창)을 고른 채
    /// 스크롤 모드로 바꾼다. 두 번째 값은 친 코드(로그).
    var onScrollCode: ((Int, String) -> Void)?
    /// Shift + 스크롤 키(기본 h·l): 뒤로(true)·앞으로 — 스크롤 모드와 같다
    var onHistory: ((Bool) -> Void)?
    /// Shift + 스크롤 키(기본 j·k): 앞 탭(true)·뒤 탭 — 스크롤 모드와 같다
    var onTab: ((Bool) -> Void)?
    /// ⌘ 단축키(⌘W 탭 닫기 등): 라벨 창이 키를 쥐고 있어 앱에 가지 않으므로 넘긴다
    var onPassThrough: ((NSEvent) -> Void)?
    /// Shift 로 새 탭을 열었다(누른 뒤): 그 탭으로 갔으니 스크롤 모드를 연다
    var onNewTab: (() -> Void)?
    /// 스크롤 영역 코드(q·w 부분, 끝의 d 는 빼고)와 그릴 자리(ScrollMode.pickSpots). 뒤에서 스크롤 영역을 찾은 뒤에 채운다.
    private var scrollCodes: [(code: String, spot: CGPoint)] = []
    /// 스크롤 모드가 뜨기를 기다리는 중: 보이지 않게 하고 키 포커스만 쥐고 있다(hideForHandoff)
    private var handingOff = false
    /// 눌러서 닫혔으면 누른 대상 (Esc 로 닫았으면 nil)
    private(set) var clicked: Element?
    private let targets: [Element]
    private let labels: [String]
    private let alphabet: Set<Character>
    private let overlay: Overlay
    private var kind: Kind
    private var typed = ""
    private var results: [Int] = []
    private var focused = 0
    private var field: SearchField?
    private var status: NSTextField?
    private var stopped = false

    init(targets: [Element], kind: Kind, screen: NSScreen) {
        let alphabet = Config.labelAlphabet
        self.targets = targets
        self.labels = LabelMaker.make(count: targets.count, alphabet: alphabet)
        self.alphabet = Set(alphabet)
        self.kind = kind
        self.overlay = Overlay(keyScreen: screen, fades: Config.labelAnimation, glass: Config.labelTheme.glass != nil)
    }

    func start() {
        overlay.paint = { [unowned self] rect in paint(rect) }
        overlay.onKeyDown = { [unowned self] event in keyDown(event) }
        overlay.show(drawFirst: true)
        if kind == .search { showSearchField() }
    }

    /// 스크롤 모드가 뜰 때까지: 라벨은 지우고 키 포커스는 쥐고 있는다. 닫으면 키 포커스가 앱으로 가서, j·k 를 누르고
    /// 있는 동안 반복 입력이 앱에 글자로 들어가고 앱도 포커스를 받고 잃느라 늦게 답한다.
    func hideForHandoff() {
        handingOff = true
        overlay.hideKeepingKey()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        overlay.close()
        onExit?()
    }

    /// 미리 찾은 스크롤 영역에 스크롤 모드와 같은 코드를 붙인다. 그 코드를 치면 그 영역을 고른 채 스크롤 모드로 간다.
    func showScrollCodes(_ spots: [CGPoint]) {
        // 지난 영역으로 먼저 붙인 뒤 새로 찾은 것이 같으면 다시 그리지 않는다
        guard spots != scrollCodes.map(\.spot) else { return }
        scrollCodes = Array(zip(ScrollMode.pickCodes(count: spots.count), spots)).map { (code: $0.0, spot: $0.1) }
        overlay.redraw()
    }

    /// 확인용(--dump 의 HANMIUM_LABEL_PNG): 띄우지 않고 라벨과 스크롤 영역 코드를 그린 장면을 PNG 로 남긴다. typed: 친 글자.
    func renderCheck(to path: String, codeSpots: [CGPoint], typed: String = "") {
        stopped = true
        self.typed = typed
        scrollCodes = Array(zip(ScrollMode.pickCodes(count: codeSpots.count), codeSpots)).map { (code: $0.0, spot: $0.1) }
        overlay.paint = { [unowned self] rect in paint(rect) }
        overlay.saveOffscreen(to: path)
        overlay.close()
    }

    /// 이 화면에 그릴 코드 배지의 글자와 처음 자리(라벨을 피해 옮기기 전)
    private func codeBadges(in rect: CGRect) -> [(text: String, frame: CGRect)] {
        scrollCodes.filter { rect.contains($0.spot) }.map {
            let text = ScrollMode.typed($0.code)
            return (text, Draw.numberBadgeFrame(text, center: $0.spot, within: rect))
        }
    }

    // MARK: 그리기

    /// 이 화면(rect)에 그릴 라벨들의 자리. indices 는 targets 의 번호, result.frames 는 그 순서의 라벨 자리.
    /// spread 가 꺼져 있거나 붙은 라벨이 없으면 모두 대상 가운데(예전과 같은 자리)다.
    /// obstacles: 라벨을 펼칠 때 피할 자리(스크롤 영역 코드 배지)
    static func placeLabels(targets: [Element], labels: [String], typed: String, in rect: CGRect,
                            spread: Bool, obstacles: [CGRect] = []) -> (indices: [Int], result: LabelLayout.Result) {
        var indices: [Int] = []
        var items: [LabelLayout.Item] = []
        for (i, t) in targets.enumerated() where labels[i].hasPrefix(typed) {
            let p = t.labelPoint
            guard rect.contains(p) else { continue }
            indices.append(i)
            items.append(LabelLayout.Item(frame: Draw.pillFrame(labels[i].uppercased(), center: p, within: rect),
                                          anchor: p, target: t.visibleFrame))
        }
        guard spread else {
            return (indices, LabelLayout.Result(frames: items.map(\.frame), leaders: [], crowded: 0, stuck: 0))
        }
        return (indices, LabelLayout.place(items, obstacles: obstacles, bounds: rect))
    }

    /// 처음 그릴 때 한 번, 라벨을 펼쳤으면 로그에 남긴다
    private var spreadNoted = false
    private func noteSpread(_ r: LabelLayout.Result) {
        guard !spreadNoted, typed.isEmpty, Draw.collecting == nil else { return }
        spreadNoted = true
        guard r.crowded > 0 else { return }
        Log.write("라벨 펼치기: 붙어 있던 라벨 \(r.crowded)개 중 \(r.moved)개를 옮김" + (r.kept > 0 ? ", \(r.kept)개는 제자리" : "")
                  + (r.stuck > 0 ? ", 빈 자리가 없어 \(r.stuck)개는 가운데 그대로" : ""))
    }

    private func paint(_ rect: CGRect) {
        switch kind {
        case .labels:
            let codes = codeBadges(in: rect)
            let placed = Self.placeLabels(targets: targets, labels: labels, typed: typed, in: rect, spread: Config.labelSpread,
                                          obstacles: codes.map(\.frame))
            noteSpread(placed.result)
            // 선을 먼저 그어 라벨 아래로 가게 한다
            for (_, line) in placed.result.leaders { Draw.leader(from: line.from, to: line.to) }
            for (n, i) in placed.indices.enumerated() {
                Draw.pill(labels[i].uppercased(), typedCount: typed.count, frame: placed.result.frames[n])
            }
            // 스크롤 영역 코드. 라벨을 덮으면 옆으로 비킨다(라벨은 먼저 떠 있어서 그대로 둔다). 치는 중이면 맞지 않는 코드는
            // 흐리게, 맞는 코드는 친 글자를 흐리게(스크롤 모드와 같다).
            let frames = LabelLayout.placeBadges(codes.map(\.frame), avoiding: placed.result.frames, bounds: rect)
            let typedUpper = typed.uppercased()
            for (n, badge) in codes.enumerated() {
                let matches = badge.text.hasPrefix(typedUpper)
                Draw.numberBadge(badge.text, dim: !typed.isEmpty && !matches,
                                 typedCount: matches ? typed.count : 0, frame: frames[n])
            }
        case .search:
            for (n, i) in results.enumerated() {
                let t = targets[i]
                guard rect.intersects(t.visibleFrame) else { continue }
                let accent = Draw.theme.accent
                Draw.box(t.visibleFrame, color: n == focused ? accent : accent.withAlphaComponent(0.45),
                         width: n == focused ? 3 : 1.5)
            }
        }
    }

    // MARK: 라벨 모드

    private func keyDown(_ event: NSEvent) {
        if handingOff { return }
        switch event.keyCode {
        case 53:  // Esc
            stop()
            return
        case 51:  // Backspace
            if !typed.isEmpty {
                typed.removeLast()
                overlay.redraw()
            }
            return
        default:
            break
        }
        // ⌘ 단축키는 라벨 글자가 아니라 앱 것이다(⌘W 로 탭 닫기 등)
        if event.modifierFlags.contains(.command), let onPassThrough {
            onPassThrough(event)
            return
        }
        guard let c = KeyTranslator.character(for: event.keyCode) else { return }
        if c == Config.labelToSearchKey {
            switchToSearch()
            return
        }
        // Shift + h·j·k·l: 스크롤 모드처럼 뒤로·앞으로, 앞·뒤 탭. 라벨을 치기 시작한 뒤라면 라벨 글자(Shift 는 오른쪽 클릭)로 본다.
        if typed.isEmpty, event.modifierFlags.contains(.shift),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            let keys = Config.scrollKeys
            if let onHistory, c == keys[0] || c == keys[3] {
                onHistory(c == keys[0])
                return
            }
            if let onTab, c == keys[1] || c == keys[2] {
                onTab(c == keys[1])
                return
            }
        }
        if Config.labelToScrollKeys.contains(c), let onScroll,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            onScroll(event)
            return
        }
        // 스크롤 영역 코드(QE·WE …): 다 치면 그 영역으로 스크롤 모드. 라벨과 겹치는 앞부분(w, ww …)은 아래 라벨 쪽에서
        // 같이 받는다. 라벨은 코드와 헷갈리지 않게 만든다(LabelMaker.conflictsWithCode).
        if !scrollCodes.isEmpty, let onScrollCode,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            let next = typed + String(c)
            if let i = scrollCodes.firstIndex(where: { ScrollMode.typed($0.code).lowercased() == next }) {
                onScrollCode(i + 1, next)
                return
            }
            if scrollCodes.contains(where: { ScrollMode.typed($0.code).lowercased().hasPrefix(next) }),
               !labels.contains(where: { $0.hasPrefix(next) }) {
                typed = next
                overlay.redraw()
                return
            }
        }
        guard alphabet.contains(c) else {
            NSSound.beep()
            return
        }
        let next = typed + String(c)
        let matches = labels.indices.filter { labels[$0].hasPrefix(next) }
        guard !matches.isEmpty else {
            NSSound.beep()
            return
        }
        typed = next
        // 어느 라벨도 다른 라벨의 접두사가 아니어서 완전히 일치하면 후보는 하나뿐이다
        if matches.count == 1, labels[matches[0]] == next {
            click(targets[matches[0]], modifiers: event.modifierFlags)
            return
        }
        overlay.redraw()
    }

    private func click(_ target: Element, modifiers: NSEvent.ModifierFlags) {
        clicked = target
        if let pane = target.wezTermPane {
            stop()
            WezTerm.activate(pane: pane)
            return
        }
        let point = target.clickPoint
        // Shift 는 새 탭으로 열고 그 탭으로 간다(⌘⇧-클릭: 브라우저는 새 탭을 앞에 연다). 뒤에 열면 그 탭으로 넘어갈 길이 없다.
        // 오른쪽 클릭은 macOS 처럼 Control. (검색 모드의 ⌘-Return 도 새 탭.)
        let button: Mouse.Button = modifiers.contains(.control) ? .right : .left
        let newTab = button == .left && !modifiers.intersection([.shift, .command]).isEmpty
        let flags: CGEventFlags = newTab ? [.maskCommand, .maskShift] : []
        let count = modifiers.contains(.option) ? 2 : 1
        let onNewTab = newTab ? self.onNewTab : nil
        let app = NSWorkspace.shared.frontmostApplication
        let label = "\(target.role) \(Int(point.x)),\(Int(point.y))"
        stop()
        // 오버레이가 사라진 뒤에 클릭해야 포커스가 꼬이지 않는다
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            ClickWatch.around(app: app, label: label) {
                Mouse.click(at: point, button: button, flags: flags, count: count)
                onNewTab?()
            }
        }
    }

    // MARK: 검색 모드

    private func switchToSearch() {
        kind = .search
        typed = ""
        showSearchField()
        overlay.redraw()
    }

    private func showSearchField() {
        let canvas = overlay.keyCanvas!
        let width: CGFloat = 520
        let x = (canvas.bounds.width - width) / 2
        let y = canvas.bounds.height - 180

        let field = SearchField(frame: NSRect(x: x, y: y, width: width, height: 30))
        field.font = .systemFont(ofSize: 17)
        field.placeholderString = "검색 · Return 클릭 · Tab 다음 · Esc 닫기"
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.onCommandReturn = { [unowned self] in clickFocused(modifiers: .command) }

        let status = NSTextField(labelWithString: "")
        status.frame = NSRect(x: x + 4, y: y + 34, width: width - 8, height: 18)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .white
        status.drawsBackground = true
        status.backgroundColor = NSColor(white: 0.1, alpha: 0.92)
        status.lineBreakMode = .byTruncatingTail

        canvas.addSubview(field)
        canvas.addSubview(status)
        overlay.keyPanel.makeFirstResponder(field)
        self.field = field
        self.status = status
        updateResults()
    }

    func controlTextDidChange(_ notification: Notification) {
        updateResults()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            stop()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            clickFocused(modifiers: NSApp.currentEvent?.modifierFlags ?? [])
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveDown(_:)):
            moveFocus(1)
        case #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.moveUp(_:)):
            moveFocus(-1)
        default:
            return false
        }
        return true
    }

    private func clickFocused(modifiers: NSEvent.ModifierFlags) {
        guard results.indices.contains(focused) else {
            NSSound.beep()
            return
        }
        click(targets[results[focused]], modifiers: modifiers)
    }

    private func moveFocus(_ delta: Int) {
        guard !results.isEmpty else { return }
        focused = (focused + delta + results.count) % results.count
        updateStatus()
        overlay.redraw()
    }

    private func updateResults() {
        let query = (field?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            results = []
        } else {
            let scored = targets.indices.compactMap { i in Self.score(targets[i], query).map { (i, $0) } }
            results = scored.sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                let fa = targets[a.0].visibleFrame, fb = targets[b.0].visibleFrame
                return (fa.minY, fa.minX) < (fb.minY, fb.minX)
            }.map(\.0)
        }
        focused = 0
        updateStatus()
        overlay.redraw()
    }

    private func updateStatus() {
        guard let status else { return }
        if results.isEmpty {
            status.stringValue = field?.stringValue.isEmpty ?? true ? " 대상 \(targets.count)개" : " 일치 없음"
        } else {
            status.stringValue = " \(focused + 1)/\(results.count)  \(targets[results[focused]].summary)"
        }
    }

    /// 완전 일치 3, 접두 일치 2, 포함 1. 비교는 대소문자·NFC/NFD 차이를 무시한다.
    private static func score(_ e: Element, _ query: String) -> Int? {
        var best = 0
        for text in e.searchTexts {
            if text.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 3 }
            if text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
                best = max(best, 2)
            } else if text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                best = max(best, 1)
            }
        }
        return best > 0 ? best : nil
    }
}

/// Cmd-Return 은 필드 에디터의 명령으로 오지 않아서 키 등가물 단계에서 가로챈다.
final class SearchField: NSTextField {
    var onCommandReturn: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.contains(.command) {
            onCommandReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum LabelMaker {
    /// Vimium 과 같은 방식으로 라벨 n 개를 만든다. 라벨이 적으면 모두 한 글자이고, 모자라면 앞 글자부터
    /// 두 글자(더 모자라면 세 글자)로 늘린다. 늘린 글자는 한 글자 라벨로 쓰지 않으므로 어느 라벨도
    /// 다른 라벨의 접두사가 아니다 — 완전히 일치하면 곧 하나뿐이다.
    ///
    /// 스크롤 영역 코드(q·w 로 된 앞부분 + e: QE·WE·QQE …, ScrollMode.pickCodes)와 같은 화면에서 쳐도 헷갈리지 않게,
    /// 코드의 앞부분이 되는 라벨(w, ww …)과 코드로 시작하는 라벨(we, wea …)은 만들지 않는다. w 로 시작하는 다른 라벨(wa …)은 쓴다.
    static func make(count n: Int, alphabet: [Character]) -> [String] {
        guard n > 0, alphabet.count > 1 else { return [] }
        // hints 는 라벨을 뒤집은 것(뒤에 글자를 붙여 늘린다)
        var hints: [(hint: String, usable: Bool)] = [("", false)]
        var offset = 0
        var usableCount = 0  // hints[offset...] 중 라벨로 쓸 수 있는 것
        while offset < hints.count, usableCount < n || hints.count == 1 {
            let (hint, usable) = hints[offset]
            offset += 1
            if usable { usableCount -= 1 }
            for c in alphabet {
                let next = String(c) + hint
                let conflict = conflictsWithCode(String(next.reversed()))
                // 코드로 시작하는 라벨은 늘려도 코드로 시작한다
                if conflict == .startsWithCode { continue }
                hints.append((next, conflict == nil))
                if conflict == nil { usableCount += 1 }
            }
        }
        return hints[offset...].filter(\.usable).prefix(n).map(\.hint).sorted().map { String($0.reversed()) }
    }

    enum CodeConflict { case prefixOfCode, startsWithCode }

    /// 라벨이 스크롤 영역 코드([qw]+e)의 앞부분이거나(빈 것 포함) 코드로 시작하는지
    static func conflictsWithCode(_ label: String) -> CodeConflict? {
        let head = label.prefix { $0 == "q" || $0 == "w" }
        if head.count == label.count { return .prefixOfCode }
        if !head.isEmpty, label.dropFirst(head.count).first == ScrollMode.codeEnd { return .startsWithCode }
        return nil
    }
}
