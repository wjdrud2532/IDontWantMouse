import AppKit

/// 웹 내용(Chromium·Electron·Safari) 스크롤 영역에서 휠을 보낼 자리.
///
/// 영역 가운데로 보내면 대화·문서 안의 작은 스크롤 상자(명령 출력·코드 블록·인용 상자)가 스크롤되며 그 자리를 지날 때 휠을
/// 가로챈다. VS Code 의 Claude Code 대화에서 Bash 출력(OUT) 상자가 가운데를 지나면 대화 대신 그 상자가 움직였다(2026-11-18).
/// Chromium 은 그런 상자 안 글자의 틀을 상자 크기로 잘라 알려 주어서 AX 로는 그 상자가 스크롤되는지 알 수 없다.
///
/// 그래서 가운데에서 맞은 요소부터 위로 올라가 영역의 스크롤 상자(영역 요소, 없으면 영역만 한 조상)를 찾고, 그 상자의
/// 오른쪽·왼쪽 가장자리 띠 중 세 높이(30·50·70%) 모두에서 상자 자신이 맞는(내용이 없는) 곳을 고른다. 내용이 스크롤돼
/// 지나가도 띠는 비어 있어서 휠이 늘 상자로 간다. 빈 띠가 없으면 상자 폭 그대로인 낮은 줄(상자 높이의 1/4 이하)만 지나서
/// 상자에 닿는 띠를 쓰고(Slack 처럼 줄이 폭 전체인 목록), 그것도 없으면 nil(예전처럼 가운데). 웹 내용이 아닌 영역은 건드리지 않는다.
///
/// 가운데가 다른 것에 덮였거나 목록의 긴 한 줄이면 상자를 잘못 고른다(2026-12-02, "VS Code 2번 창에서 가끔 j·k 가 잘 안 된다"):
/// - 화면 반을 넘는 긴 메시지가 가운데면 그 메시지를 상자로 보고 그 가장자리를 띠로 골랐다. 메시지 가장자리는 대화 줄 안이라
///   다른 메시지의 OUT 상자가 지나가다 누르는 순간 그 자리에 있으면 휠을 가로챘다 → 목록의 한 줄이면 목록으로 올라간다.
/// - VS Code 툴팁(role=tooltip)이 가운데를 덮으면 툴팁 가장자리를 골라 툴팁만 움직였다 → 툴팁이나 영역 밖으로 나간 떠 있는 것이
///   덮은 자리는 건너뛰고 영역의 다른 자리에서 맞힌다.
/// - Claude Code 대화 상자(덮개 + role=dialog)가 떠 있으면 페이지 전체를 덮은 덮개 가장자리를 골라 아무것도 안 움직였다 →
///   대화 상자 안에서 찾는다.
/// 다른 영역으로 갔다 돌아오면 그 순간의 가운데로 다시 찾아서 되는 것처럼 보였다.
struct WheelSpot {
    /// 휠을 보낼 자리 (화면 좌표, AX 처럼 위가 0)
    let point: CGPoint
    /// 영역의 스크롤 상자로 본 요소. 스크롤됐는지 볼 표지(ScrollProbe)를 여기서 찾는다
    /// (VS Code 의 웹뷰는 영역 요소 split-view-view 밖에 붙어 있어서 영역 안에서는 표지를 찾지 못했다).
    let scroller: AXUIElement
    let scrollerFrame: CGRect
    /// 띠가 상자 자신을 맞혔는지(true), 상자 폭 그대로인 줄을 맞혔는지(false)
    let empty: Bool
    /// 기록용: 상자의 DOM 클래스
    let scrollerClasses: [String]
    /// 기록용: 가운데에서 바로 찾지 않았을 때 그 까닭(대화 상자 안, 툴팁을 피해, 긴 줄 대신 목록)
    var note: String?

    private struct Node {
        let ref: AXUIElement
        let role: String
        let subrole: String
        let frame: CGRect

        var isDialog: Bool { subrole == "AXApplicationDialog" || subrole == "AXApplicationAlertDialog" }
        var isTooltip: Bool { subrole == "AXUserInterfaceTooltip" }
    }

    private enum Kind { case empty, fullWidth, other }

    /// area: 영역의 보이는 틀, element: 영역 요소(가운데에서 올라가다 만나면 그것을 스크롤 상자로 본다)
    static func find(pid: pid_t, area: CGRect, element: AXUIElement? = nil) -> WheelSpot? {
        let app = AXUIElementCreateApplication(pid)
        var notes: [String] = []
        // 가운데부터. 툴팁이나 영역 밖으로 나간 떠 있는 것이 덮었으면 영역의 다른 자리에서 맞힌다.
        for (n, p) in samplePoints(area).enumerated() {
            let chain = ancestors(at: p, app: app)
            // 웹 내용이 아니면 건드리지 않는다(다른 자리는 창 테두리 같은 것을 맞혔을 수 있어 건너뛴다)
            guard chain.contains(where: { $0.role == "AXWebArea" }) else {
                if n == 0 { return nil }
                continue
            }
            if let dialog = dialog(in: chain, area: area) {
                return inside(dialog, area: area, app: app)
            }
            if chain.contains(where: \.isTooltip) {
                if n == 0 { notes.append("가운데를 덮은 툴팁을 피해") }
                continue
            }
            switch pick(chain, area: area, element: element, app: app) {
            case .covered:
                if n == 0 { notes.append("가운데를 덮은 떠 있는 상자를 피해") }
                continue
            case .none:
                // 가운데가 덮이지 않았는데 못 찾았으면 예전처럼 가운데로. 덮여서 옮겨 온 자리면 다음 자리를 본다.
                if n == 0 { return nil }
                continue
            case .spot(var s):
                if s.note != nil { notes.append(s.note!) }
                s.note = notes.isEmpty ? nil : notes.joined(separator: ", ")
                return s
            }
        }
        return nil
    }

    /// 휠 자리를 찾을 때 맞혀 볼 자리: 가운데, 그다음 가운데 줄·세로줄의 1/4 자리, 네 귀퉁이 쪽
    private static func samplePoints(_ a: CGRect) -> [CGPoint] {
        [(0.5, 0.5), (0.75, 0.5), (0.25, 0.5), (0.5, 0.25), (0.5, 0.75), (0.75, 0.25), (0.25, 0.25), (0.75, 0.75), (0.25, 0.75)]
            .map { CGPoint(x: a.minX + a.width * $0.0, y: a.minY + a.height * $0.1) }
    }

    private enum Pick {
        case spot(WheelSpot)
        /// 이 자리는 영역 밖으로 나간 떠 있는 것이 덮었다: 다른 자리에서
        case covered
        /// 찾을 수 없다(예전처럼 가운데로)
        case none
    }

    private static func pick(_ chain: [Node], area: CGRect, element: AXUIElement?, app: AXUIElement) -> Pick {
        func covers(_ n: Node, _ k: CGFloat) -> Bool { n.frame.width >= area.width * k && n.frame.height >= area.height * k }
        // 영역 요소가 가운데의 조상이면 그것, 아니면(VS Code 웹뷰는 영역 요소 밖에 붙어 있다) 영역의 가로·세로 반을 넘는 가장
        // 안쪽 조상(대화 옆에 Side question 창이 붙어 대화가 영역 폭의 70% 일 때도 대화 상자).
        if let element, let outer = chain.first(where: { CFEqual($0.ref, element) }) {
            return spot(main: sameFrame(outer, chain), area: area, app: app).map { .spot($0) } ?? .none
        }
        guard var i = chain.firstIndex(where: { covers($0, 0.5) }) else { return .none }
        // 영역 밖으로 나간 것은 영역의 내용이 아니라 위에 떠 있는 것이다(창 가장자리에 붙어 나온 툴팁·메뉴)
        if !area.insetBy(dx: -4, dy: -4).contains(chain[i].frame) { return .covered }
        // 목록의 한 줄(긴 메시지)이면 목록으로 올라간다. 줄의 가장자리는 다른 줄이 지나가는 자리다.
        let first = i
        while let up = listParent(of: i, in: chain) { i = up }
        if i != first, var s = spot(main: sameFrame(chain[i], chain), area: area, app: app) {
            s.note = "긴 줄 대신 목록"
            return .spot(s)
        }
        // 목록에서 못 찾았으면 예전처럼 그 줄에서
        return spot(main: sameFrame(chain[first], chain), area: area, app: app).map { .spot($0) } ?? .none
    }

    /// 틀이 같은 것 중 가장 안쪽이 실제로 스크롤하는 상자일 수 있다(Slack: 영역 요소 p-message_pane 안의 c-scrollbar__hider).
    /// 바깥 것을 맞히는 자리(직접 그린 스크롤 막대)는 안쪽 상자로 휠이 가지 않는다.
    private static func sameFrame(_ outer: Node, _ chain: [Node]) -> Node {
        chain.first { $0.frame.isClose(to: outer.frame, tolerance: 4) } ?? outer
    }

    /// chain[i] 가 세로 목록의 한 줄이면 그 목록(부모)의 자리: 부모의 다른 자식 둘 넘게가 같은 세로 줄(가로로 반 넘게 겹침)에 있다.
    /// VS Code 의 Claude Code 대화는 messagesContainer 아래에 메시지 수백 개가 있다(화면 밖 것은 위아래 끝에 높이 2 로 잘려 있다).
    private static func listParent(of i: Int, in chain: [Node]) -> Int? {
        guard i + 1 < chain.count, chain[i + 1].role != "AXWebArea" else { return nil }
        let me = chain[i].frame
        let kids = AX.elements(AX.copy(chain[i + 1].ref, kAXChildrenAttribute))
        guard kids.count >= 3 else { return nil }
        var same = 0
        for k in kids where !CFEqual(k, chain[i].ref) {
            let v = AX.multi(k, [kAXPositionAttribute, kAXSizeAttribute])
            guard let o = AX.point(v[0]), let s = AX.size(v[1]) else { continue }
            if min(me.maxX, o.x + s.width) - max(me.minX, o.x) >= me.width * 0.5 {
                same += 1
                if same >= 2 { return i + 1 }
            }
        }
        return nil
    }

    /// 가운데가 모달 대화 상자 안이면 그 대화 상자. 가운데가 대화 상자 밖 덮개(영역을 거의 다 덮은 것)면 덮개가 품은 대화 상자.
    private static func dialog(in chain: [Node], area: CGRect) -> Node? {
        if let d = chain.first(where: \.isDialog) { return d }
        guard let top = chain.first, top.frame.width >= area.width * 0.9, top.frame.height >= area.height * 0.9 else { return nil }
        for k in AX.elements(AX.copy(top.ref, kAXChildrenAttribute)).prefix(8) {
            if let n = node(k), n.isDialog { return n }
        }
        return nil
    }

    /// 대화 상자 안에서 찾는다: 대화 상자의 가로·세로 반을 넘는 가장 안쪽 상자(Claude Code 는 내용 칸만 스크롤된다)의 빈 띠,
    /// 없으면 대화 상자 가운데(확인함). 덮개 가장자리로 보내면 덮개는 스크롤되지 않아 아무것도 안 움직였다.
    private static func inside(_ dialog: Node, area: CGRect, app: AXUIElement) -> WheelSpot? {
        let box = dialog.frame.intersection(area)
        guard !box.isNull, box.width >= 20, box.height >= 20 else { return nil }
        let middle = WheelSpot(point: CGPoint(x: box.midX, y: box.midY), scroller: dialog.ref, scrollerFrame: dialog.frame,
                               empty: false, scrollerClasses: classes(dialog.ref), note: "대화 상자 안")
        let chain = ancestors(at: middle.point, app: app)
        guard let d = chain.firstIndex(where: { CFEqual($0.ref, dialog.ref) }) else { return middle }
        let local = Array(chain[...d])
        // 대화 상자 자신의 가장자리는 안 된다: 거기 보낸 휠은 내용 칸으로 내려가지 않는다(대화 상자 가운데는 내용 칸 위다)
        guard let outer = local.dropLast().first(where: { $0.frame.width >= box.width * 0.5 && $0.frame.height >= box.height * 0.5 }),
              var s = spot(main: sameFrame(outer, local), area: box, app: app),
              !CFEqual(s.scroller, dialog.ref) else { return middle }
        s.note = "대화 상자 안"
        return s
    }

    /// main(스크롤 상자로 본 것)의 가장자리 띠에서 휠 자리를 찾는다
    private static func spot(main: Node, area: CGRect, app: AXUIElement) -> WheelSpot? {
        let box = main.frame.intersection(area)
        guard !box.isNull, box.width >= 80, box.height >= 60 else { return nil }
        let ys = [0.3, 0.5, 0.7].map { box.minY + box.height * $0 }
        let xs = [box.maxX - 6, box.maxX - 14, box.minX + 6, box.minX + 14, box.maxX - 26, box.minX + 26]

        func kind(_ p: CGPoint) -> Kind {
            let nodes = ancestors(at: p, app: app)
            // 상자 자신까지 올라가야 한다. 틀이 같아도 상자의 부모가 맞으면 그 자리의 휠은 상자로 가지 않는다
            // (Slack 메시지 목록 오른쪽 끝은 스크롤 상자가 아니라 그 부모 p-message_pane 이 맞았다: 직접 그린 스크롤 막대 자리).
            guard let reach = nodes.firstIndex(where: { CFEqual($0.ref, main.ref) }) else { return .other }
            // 상자 안에서 틀이 같은 것(감싼 것)은 상자와 같이 본다
            let inner = nodes[..<reach].filter { !$0.frame.isClose(to: main.frame, tolerance: 4) }
            if inner.isEmpty { return .empty }
            // 상자 폭 그대로이고 낮은 것(줄)만 지나야 한다. 상자의 1/4 보다 높은 것은 그 안이 따로 스크롤될 수 있다
            // (VS Code 사이드바의 세션 목록처럼 폭이 거의 같은 큰 상자).
            return inner.allSatisfy {
                $0.frame.width >= main.frame.width - 40 && $0.frame.height <= main.frame.height * 0.25
            } ? .fullWidth : .other
        }

        func make(_ x: CGFloat, empty: Bool) -> WheelSpot {
            WheelSpot(point: CGPoint(x: x, y: box.midY), scroller: main.ref, scrollerFrame: main.frame, empty: empty,
                      scrollerClasses: classes(main.ref))
        }
        var plain: CGFloat?
        for x in xs {
            var kinds: [Kind] = []
            for y in ys {
                let k = kind(CGPoint(x: x, y: y))
                kinds.append(k)
                if k == .other { break }
            }
            if kinds.count == ys.count, kinds.allSatisfy({ $0 == .empty }) { return make(x, empty: true) }
            if plain == nil, kinds.count == ys.count, kinds.allSatisfy({ $0 != .other }) { plain = x }
        }
        return plain.map { make($0, empty: false) }
    }

    private static func classes(_ ref: AXUIElement) -> [String] { (AX.copy(ref, "AXDOMClassList") as? [String]) ?? [] }

    private static func node(_ el: AXUIElement) -> Node? {
        let v = AX.multi(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute])
        guard let o = AX.point(v[2]), let s = AX.size(v[3]) else { return nil }
        return Node(ref: el, role: AX.string(v[0]) ?? "", subrole: AX.string(v[1]) ?? "", frame: CGRect(origin: o, size: s))
    }

    /// p 에서 맞은 요소와 그 조상들(가까운 것부터, 웹 영역까지)
    private static func ancestors(at p: CGPoint, app: AXUIElement) -> [Node] {
        guard var el = AX.element(at: p, in: app) else { return [] }
        var nodes: [Node] = []
        for _ in 0..<40 {
            let v = AX.multi(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                                  kAXParentAttribute])
            let role = AX.string(v[0]) ?? ""
            if let o = AX.point(v[2]), let s = AX.size(v[3]) {
                nodes.append(Node(ref: el, role: role, subrole: AX.string(v[1]) ?? "", frame: CGRect(origin: o, size: s)))
            }
            if role == "AXWebArea" || role == kAXWindowRole { break }
            guard let parent = AX.element(v[4]) else { break }
            el = parent
        }
        return nodes
    }
}
