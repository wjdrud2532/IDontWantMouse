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

    private struct Node {
        let ref: AXUIElement
        let role: String
        let frame: CGRect
    }

    private enum Kind { case empty, fullWidth, other }

    /// area: 영역의 보이는 틀, element: 영역 요소(가운데에서 올라가다 만나면 그것을 스크롤 상자로 본다)
    static func find(pid: pid_t, area: CGRect, element: AXUIElement? = nil) -> WheelSpot? {
        let app = AXUIElementCreateApplication(pid)
        let chain = ancestors(at: CGPoint(x: area.midX, y: area.midY), app: app)
        func covers(_ n: Node, _ k: CGFloat) -> Bool { n.frame.width >= area.width * k && n.frame.height >= area.height * k }
        // 영역 요소가 가운데의 조상이면 그것, 아니면(VS Code 웹뷰는 영역 요소 밖에 붙어 있다) 영역의 가로·세로 반을 넘는 가장
        // 안쪽 조상(대화 옆에 Side question 창이 붙어 대화가 영역 폭의 70% 일 때도 대화 상자). 너무 안쪽(긴 메시지 한 줄)을
        // 골라도 그 빈 띠의 휠은 위로 올라가 스크롤 상자에 닿는다.
        guard chain.contains(where: { $0.role == "AXWebArea" }),
              let outer = chain.first(where: { n in element.map { CFEqual(n.ref, $0) } ?? false })
                ?? chain.first(where: { covers($0, 0.5) })
        else { return nil }
        // 틀이 같은 것 중 가장 안쪽이 실제로 스크롤하는 상자일 수 있다(Slack: 영역 요소 p-message_pane 안의 c-scrollbar__hider).
        // 바깥 것을 맞히는 자리(직접 그린 스크롤 막대)는 안쪽 상자로 휠이 가지 않는다.
        let main = chain.first { $0.frame.isClose(to: outer.frame, tolerance: 4) } ?? outer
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

        var plain: CGFloat?
        for x in xs {
            var kinds: [Kind] = []
            for y in ys {
                let k = kind(CGPoint(x: x, y: y))
                kinds.append(k)
                if k == .other { break }
            }
            if kinds.count == ys.count, kinds.allSatisfy({ $0 == .empty }) {
                return spot(x: x, box: box, main: main, empty: true)
            }
            if plain == nil, kinds.count == ys.count, kinds.allSatisfy({ $0 != .other }) { plain = x }
        }
        return plain.map { spot(x: $0, box: box, main: main, empty: false) }
    }

    private static func spot(x: CGFloat, box: CGRect, main: Node, empty: Bool) -> WheelSpot {
        WheelSpot(point: CGPoint(x: x, y: box.midY), scroller: main.ref, scrollerFrame: main.frame, empty: empty,
                  scrollerClasses: (AX.copy(main.ref, "AXDOMClassList") as? [String]) ?? [])
    }

    /// p 에서 맞은 요소와 그 조상들(가까운 것부터, 웹 영역까지)
    private static func ancestors(at p: CGPoint, app: AXUIElement) -> [Node] {
        guard var el = AX.element(at: p, in: app) else { return [] }
        var nodes: [Node] = []
        for _ in 0..<40 {
            let v = AX.multi(el, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute])
            let role = AX.string(v[0]) ?? ""
            if let o = AX.point(v[1]), let s = AX.size(v[2]) {
                nodes.append(Node(ref: el, role: role, frame: CGRect(origin: o, size: s)))
            }
            if role == "AXWebArea" || role == kAXWindowRole { break }
            guard let parent = AX.element(v[3]) else { break }
            el = parent
        }
        return nodes
    }
}
