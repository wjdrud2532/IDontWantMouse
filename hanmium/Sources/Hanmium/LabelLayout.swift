import CoreGraphics

/// 겹친 라벨 펼치기 (2026-11-17, 설정 › 라벨 › "겹친 라벨 펼치기").
///
/// 라벨은 대상 가운데에 둔다(Element.labelPoint). 그런데 가동률 막대(폭 9px 칸 96개)처럼 대상이 라벨보다 촘촘하면 라벨끼리
/// 덮어서 글자를 읽을 수 없다. 그런 라벨만 대상 위아래(세로로 촘촘하면 좌우) 빈 줄로 옮기고 가는 선으로 대상과 잇는다.
///
/// 지키는 것:
/// - 같은 줄(또는 같은 열)의 이웃 라벨과 `touchGap` 보다 가깝게 붙은 라벨(닿거나 겹친 것)만 옮긴다. 나머지는 들어온 자리
///   그대로다(같은 CGRect 값 그대로 돌려준다 — Tools/label-layout.sh 가 확인한다).
/// - 붙은 라벨도 읽는 순서로 보며 이미 제자리에 남기로 한 라벨과 붙을 때만 옮긴다: 둘이 붙었으면 하나만 옮긴다(2026-12-03, 예전에는
///   모두 옮겨서 선이 많고 자리가 모자랐다).
/// - 옮길 자리는 화면 안에 다 들어가고 다른 라벨·장애물(스크롤 영역 번호)과 `touchGap` 넘게 떨어진 곳만 쓴다. 그런 자리가 없으면
///   예전처럼 가운데에 둔다(지금보다 나빠지지 않게).
/// - 옮긴 라벨의 선은 다른 라벨을 지나가지 않고 다른 선과 `lineGap` 안으로 붙지 않는다(2026-12-03: 같은 세로줄에 있는 대상들의
///   라벨을 위아래 2·3번째 줄에 쌓았더니 선이 앞 줄 라벨을 지나 한 줄로 이어져서 어느 라벨이 어느 대상인지 알 수 없었다).
/// - 누르는 자리는 바꾸지 않는다. 여기서는 그릴 자리만 정한다.
/// 같은 입력에는 늘 같은 결과(그리기 전 유리 라벨 자리 모으기와 실제 그리기가 같은 자리를 쓴다).
enum LabelLayout {
    struct Item {
        /// 지금 방식의 라벨 자리(대상 가운데, 화면 안으로 민 것)
        var frame: CGRect
        /// 라벨이 가리키는 점(Element.labelPoint)
        var anchor: CGPoint
        /// 대상의 보이는 영역. 옮긴 라벨은 이 테두리 바깥 줄에 놓고 선을 이 테두리까지 긋는다.
        var target: CGRect
    }

    struct Leader: Equatable {
        var from: CGPoint
        var to: CGPoint
    }

    struct Result {
        var frames: [CGRect]
        /// 옮긴 라벨마다 하나 (frames 의 번호, 선)
        var leaders: [(index: Int, line: Leader)]
        /// 붙어서 읽기 어려운 라벨 수
        var crowded: Int
        /// 그중 빈 자리가 없어 가운데에 그대로 둔 수
        var stuck: Int
        var moved: Int { leaders.count }
        /// 붙었지만 이웃을 옮겨서 제자리에 둔 수
        var kept: Int { crowded - moved - stuck }
    }

    /// 두 라벨이 세로로 이만큼(pt) 겹치면 같은 줄, 가로로 이만큼 겹치면 같은 열에 있다고 본다. 모서리만 조금 겹친 것은 그대로 둔다.
    static let lineOverlap: CGFloat = 6
    /// 같은 줄(열)의 두 라벨 사이가 이보다 좁으면(닿거나 겹친 것 포함) 한 덩어리로 보여 읽기 어렵다고 보고 옮긴다. 옮긴 라벨도
    /// 다른 라벨과 이만큼 띄운다. 라벨 테두리(1pt)가 반씩 바깥으로 나와서 보이는 틈은 이보다 1pt 좁다. 노란 라벨을 틈마다 그려
    /// 보니 0~2pt 는 붙어 보이고 3pt 부터 따로 읽혔다. (2026-12-03: 예전에는 가로·세로 모두 6pt 넘게 겹쳐야 옮겨서, 조금 겹치거나
    /// 딱 붙어 나란히 선 라벨들이 그대로였다.)
    static let touchGap: CGFloat = 3
    /// 옮긴 라벨과 대상 사이
    static let edgeGap: CGFloat = 4
    static let rowGap: CGFloat = 3
    /// 위아래로 몇 줄까지 쓸지 (그다음 좌우 2줄, 그다음 비스듬히: 위아래 diagonalRows 줄에서 라벨 하나 폭만큼 옆)
    static let rows = 3
    static let sideRows = 2
    static let diagonalRows = 2
    /// 선이 다른 라벨·선과 이보다 가까우면 안 된다
    static let lineGap: CGFloat = 2
    /// 큰 대상(카드 등)은 라벨 점 근처만 대상으로 본다: 이보다 멀리 떨어진 줄에 라벨을 놓지 않게
    static let reach: CGFloat = 24

    static func place(_ items: [Item], obstacles: [CGRect] = [], bounds: CGRect) -> Result {
        let crowded = crowdedIndices(items.map(\.frame))
        guard !crowded.isEmpty else { return Result(frames: items.map(\.frame), leaders: [], crowded: 0, stuck: 0) }
        // 읽는 순서(위 → 아래, 왼쪽 → 오른쪽). 가로 한 줄이면 왼쪽부터 위·아래 줄을 번갈아 채운다.
        let sorted = crowded.sorted { a, b in
            let ya = (items[a].anchor.y / 4).rounded(), yb = (items[b].anchor.y / 4).rounded()
            return ya != yb ? ya < yb : items[a].anchor.x < items[b].anchor.x
        }
        // 제자리에 남는 라벨: 안 붙은 라벨, 그리고 앞에서 남기로 한 라벨과 붙지 않는 라벨
        var staying = Grid(cell: 40)
        for i in items.indices where !crowded.contains(i) { staying.insert(items[i].frame) }
        var order: [Int] = []
        for i in sorted {
            let f = items[i].frame
            if staying.candidates(f.insetBy(dx: -touchGap, dy: -touchGap)).contains(where: { Self.crowded($0, f) }) {
                order.append(i)
            } else {
                staying.insert(f)
            }
        }
        guard !order.isEmpty else { return Result(frames: items.map(\.frame), leaders: [], crowded: crowded.count, stuck: 0) }
        // 빈 자리가 없어 가운데에 남는 라벨은 처음부터 장애물로 두고 다시 놓는다(나중에 남은 라벨 위에 옮긴 라벨이 앉지 않게).
        // 촘촘한 격자처럼 남는 것이 많으면 몇 번 되풀이한다.
        var fixed = Set<Int>()
        var attempt = arrange(items, order: order, fixed: fixed, obstacles: obstacles, bounds: bounds)
        for _ in 0..<4 where !attempt.stuck.isSubset(of: fixed) {
            fixed.formUnion(attempt.stuck)
            attempt = arrange(items, order: order, fixed: fixed, obstacles: obstacles, bounds: bounds)
        }
        // 그래도 옮긴 라벨이나 그 선이 가운데 남은 라벨을 덮으면 그 옮긴 라벨도 가운데로 돌린다: 옮긴 라벨과 선은 어떤 라벨도
        // 가리지 않는다
        var frames = attempt.frames
        var moved = attempt.moved
        var changed = true
        while changed {
            changed = false
            let kept = items.indices.filter { moved[$0] == nil }
            for (i, line) in moved where kept.contains(where: {
                frames[$0].intersects(frames[i]) || crosses(line, frames[$0].insetBy(dx: -lineGap / 2, dy: -lineGap / 2))
            }) {
                moved[i] = nil
                frames[i] = items[i].frame
                changed = true
            }
        }
        let leaders = moved.sorted { $0.key < $1.key }.map { (index: $0.key, line: $0.value) }
        return Result(frames: frames, leaders: leaders, crowded: crowded.count, stuck: order.count - leaders.count)
    }

    /// 한 번 놓아 본다. order 는 옮길 라벨, fixed 는 그중 가운데에 그대로 둘 라벨.
    private static func arrange(_ items: [Item], order: [Int], fixed: Set<Int>, obstacles: [CGRect], bounds: CGRect)
        -> (frames: [CGRect], moved: [Int: Leader], stuck: Set<Int>) {
        var frames = items.map(\.frame)
        let moving = Set(order)
        var grid = Grid(cell: 40)
        for f in obstacles { grid.insert(f) }
        for i in items.indices where !moving.contains(i) || fixed.contains(i) { grid.insert(frames[i]) }
        var moved: [Int: Leader] = [:]
        var lines: [Leader] = []
        var stuck = Set<Int>()
        for i in order where !fixed.contains(i) {
            let item = items[i]
            let base = core(of: item)
            var chosen: (CGRect, Leader)?
            for slot in slots(size: item.frame.size, base: base, anchor: item.anchor) {
                guard bounds.contains(slot.0), !grid.hits(slot.0.insetBy(dx: -touchGap, dy: -touchGap)) else { continue }
                // 선이 다른 라벨을 지나거나 다른 선에 붙거나, 이 라벨이 다른 선 위에 앉으면 어느 라벨이 어느 대상인지 헷갈린다
                let line = slot.1
                guard !grid.crossed(by: line, pad: lineGap / 2),
                      !lines.contains(where: { distance($0, line) < lineGap }),
                      !lines.contains(where: { crosses($0, slot.0.insetBy(dx: -lineGap / 2, dy: -lineGap / 2)) }) else { continue }
                chosen = slot
                break
            }
            if let (frame, line) = chosen {
                frames[i] = frame
                moved[i] = line
                lines.append(line)
            } else {
                stuck.insert(i)
            }
            grid.insert(frames[i])
        }
        return (frames, moved, stuck.union(fixed))
    }

    /// 붙어서 읽기 어려운 라벨들 (왼쪽 끝으로 정렬해 훑는다)
    static func crowdedIndices(_ frames: [CGRect]) -> Set<Int> {
        let byX = frames.indices.sorted { frames[$0].minX < frames[$1].minX }
        var out = Set<Int>()
        for (n, i) in byX.enumerated() {
            let a = frames[i]
            for j in byX[(n + 1)...] {
                let b = frames[j]
                if b.minX >= a.maxX + touchGap { break }
                if crowded(a, b) {
                    out.insert(i)
                    out.insert(j)
                }
            }
        }
        return out
    }

    /// 같은 줄에서 옆으로, 또는 같은 열에서 위아래로 touchGap 보다 가깝게 붙었다(겹친 것 포함)
    static func crowded(_ a: CGRect, _ b: CGRect) -> Bool {
        // 겹친 길이. 음수면 그만큼 떨어져 있다.
        let ox = min(a.maxX, b.maxX) - max(a.minX, b.minX), oy = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return (ox > -touchGap && oy >= lineOverlap) || (oy > -touchGap && ox >= lineOverlap)
    }

    /// 대상 중 라벨 점 근처(위아래·좌우 reach 안). 라벨 점이 대상 밖이면 라벨 자리.
    private static func core(of item: Item) -> CGRect {
        let near = CGRect(x: item.anchor.x - reach, y: item.anchor.y - reach, width: reach * 2, height: reach * 2)
        let c = item.target.intersection(near)
        guard !c.isNull, c.width > 0, c.height > 0, c.contains(item.anchor) || item.target.contains(item.anchor) else {
            return item.frame
        }
        return c
    }

    /// 놓아 볼 자리: 위 1줄, 아래 1줄, 위 2줄, 아래 2줄 … 그다음 왼쪽·오른쪽, 그다음 위아래 1·2줄에서 라벨 하나 폭만큼 오른쪽·왼쪽
    /// (선이 비스듬하다). 선은 라벨 가장자리 → 대상 테두리.
    private static func slots(size: CGSize, base: CGRect, anchor: CGPoint) -> [(CGRect, Leader)] {
        let x = anchor.x - size.width / 2, y = anchor.y - size.height / 2
        let ax = min(max(anchor.x, base.minX), base.maxX), ay = min(max(anchor.y, base.minY), base.maxY)
        var out: [(CGRect, Leader)] = []
        for r in 0..<rows {
            let step = CGFloat(r) * (size.height + rowGap)
            let up = CGRect(x: x, y: base.minY - edgeGap - size.height - step, width: size.width, height: size.height)
            out.append((up, Leader(from: CGPoint(x: up.midX, y: up.maxY), to: CGPoint(x: ax, y: base.minY))))
            let down = CGRect(x: x, y: base.maxY + edgeGap + step, width: size.width, height: size.height)
            out.append((down, Leader(from: CGPoint(x: down.midX, y: down.minY), to: CGPoint(x: ax, y: base.maxY))))
        }
        for r in 0..<sideRows {
            let step = CGFloat(r) * (size.width + rowGap)
            let left = CGRect(x: base.minX - edgeGap - size.width - step, y: y, width: size.width, height: size.height)
            out.append((left, Leader(from: CGPoint(x: left.maxX, y: left.midY), to: CGPoint(x: base.minX, y: ay))))
            let right = CGRect(x: base.maxX + edgeGap + step, y: y, width: size.width, height: size.height)
            out.append((right, Leader(from: CGPoint(x: right.minX, y: right.midY), to: CGPoint(x: base.maxX, y: ay))))
        }
        for r in 0..<diagonalRows {
            let step = CGFloat(r) * (size.height + rowGap)
            for dx in [size.width + touchGap, -(size.width + touchGap)] {
                let up = CGRect(x: x + dx, y: base.minY - edgeGap - size.height - step, width: size.width, height: size.height)
                out.append((up, Leader(from: CGPoint(x: up.midX, y: up.maxY), to: CGPoint(x: ax, y: base.minY))))
            }
            for dx in [size.width + touchGap, -(size.width + touchGap)] {
                let down = CGRect(x: x + dx, y: base.maxY + edgeGap + step, width: size.width, height: size.height)
                out.append((down, Leader(from: CGPoint(x: down.midX, y: down.minY), to: CGPoint(x: ax, y: base.maxY))))
            }
        }
        return out
    }

    /// 선이 사각형 안을 지나는지 (테두리에 닿기만 하는 것은 아니다)
    static func crosses(_ l: Leader, _ r: CGRect) -> Bool {
        var t0: CGFloat = 0, t1: CGFloat = 1
        let dx = l.to.x - l.from.x, dy = l.to.y - l.from.y
        for (p, q) in [(-dx, l.from.x - r.minX), (dx, r.maxX - l.from.x), (-dy, l.from.y - r.minY), (dy, r.maxY - l.from.y)] {
            if p == 0 {
                if q <= 0 { return false }
                continue
            }
            let t = q / p
            if p < 0 {
                if t > t1 { return false }
                t0 = max(t0, t)
            } else {
                if t < t0 { return false }
                t1 = min(t1, t)
            }
        }
        return t0 < t1
    }

    /// 두 선 사이 가장 가까운 거리 (만나면 0)
    static func distance(_ a: Leader, _ b: Leader) -> CGFloat {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat { (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) }
        let d1 = cross(b.from, b.to, a.from), d2 = cross(b.from, b.to, a.to)
        let d3 = cross(a.from, a.to, b.from), d4 = cross(a.from, a.to, b.to)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return 0 }
        func toSegment(_ p: CGPoint, _ s: Leader) -> CGFloat {
            let vx = s.to.x - s.from.x, vy = s.to.y - s.from.y
            let len = vx * vx + vy * vy
            let t = len == 0 ? 0 : min(max(((p.x - s.from.x) * vx + (p.y - s.from.y) * vy) / len, 0), 1)
            return hypot(p.x - (s.from.x + t * vx), p.y - (s.from.y + t * vy))
        }
        return min(toSegment(a.from, b), toSegment(a.to, b), toSegment(b.from, a), toSegment(b.to, a))
    }

    /// 스크롤 영역 번호(창이 여럿이면 창 위쪽 가운데, 아니면 영역 왼쪽 위)가 라벨을 덮으면 번호를 가까운 빈 곳으로 옮긴다
    /// (2026-12-03: Chrome 번역 창 위쪽 가운데의 창 번호가 탭 라벨을 덮었다). 번호는 라벨이 뜬 뒤에 붙어서, 라벨을 옮기면 보던
    /// 라벨이 뛴다. 그래서 번호를 옮긴다. 가까운 곳부터(세로로 옮긴 거리는 두 배로 친다, 같으면 오른쪽·아래 — 번호가 창·영역의
    /// 위쪽·왼쪽 끝에 있어서 그쪽이 안이다) 4pt 씩 옆 badgeReach.width·위아래 badgeReach.height 안에서 찾고, 없으면 그 자리 그대로.
    static func placeBadges(_ badges: [CGRect], avoiding labels: [CGRect], bounds: CGRect) -> [CGRect] {
        var placed: [CGRect] = []
        for b in badges {
            let zone = b.insetBy(dx: -(badgeReach.width + touchGap * 2), dy: -(badgeReach.height + touchGap * 2))
            let near = labels.filter { $0.intersects(zone) }
            func free(_ r: CGRect) -> Bool {
                let grown = r.insetBy(dx: -touchGap, dy: -touchGap)
                return !near.contains { $0.intersects(grown) } && !placed.contains { $0.intersects(grown) }
            }
            guard !free(b) else {
                placed.append(b)
                continue
            }
            let spot = badgeOffsets.lazy.map { b.offsetBy(dx: $0.x, dy: $0.y) }.first { bounds.contains($0) && free($0) }
            placed.append(spot ?? b)
        }
        return placed
    }

    static let badgeReach = CGSize(width: 120, height: 60)
    private static let badgeOffsets: [CGPoint] = {
        var out: [CGPoint] = []
        for dx in stride(from: -badgeReach.width, through: badgeReach.width, by: 4) {
            for dy in stride(from: -badgeReach.height, through: badgeReach.height, by: 4) where dx != 0 || dy != 0 {
                out.append(CGPoint(x: dx, y: dy))
            }
        }
        return out.sorted { a, b in
            let ca = abs(a.x) + 2 * abs(a.y), cb = abs(b.x) + 2 * abs(b.y)
            if ca != cb { return ca < cb }
            if abs(a.y) != abs(b.y) { return abs(a.y) < abs(b.y) }
            return a.x != b.x ? a.x > b.x : a.y > b.y
        }
    }()

    /// 놓은 사각형을 칸으로 나눠 두고 겹치는지 빨리 본다
    private struct Grid {
        let cell: CGFloat
        private var cells: [Int64: [CGRect]] = [:]

        init(cell: CGFloat) { self.cell = cell }

        private func keys(_ r: CGRect) -> [Int64] {
            let x0 = Int64((r.minX / cell).rounded(.down)), x1 = Int64((r.maxX / cell).rounded(.down))
            let y0 = Int64((r.minY / cell).rounded(.down)), y1 = Int64((r.maxY / cell).rounded(.down))
            var out: [Int64] = []
            for x in x0...x1 { for y in y0...y1 { out.append(x &* 1_000_003 &+ y) } }
            return out
        }

        mutating func insert(_ r: CGRect) {
            guard !r.isNull, !r.isEmpty else { return }
            for k in keys(r) { cells[k, default: []].append(r) }
        }

        func hits(_ r: CGRect) -> Bool {
            for k in keys(r) {
                for o in cells[k] ?? [] where o.intersects(r) { return true }
            }
            return false
        }

        /// r 과 겹치는 사각형들
        func candidates(_ r: CGRect) -> [CGRect] {
            keys(r).flatMap { cells[$0] ?? [] }.filter { $0.intersects(r) }
        }

        /// 선이 놓인 사각형(pad 만큼 키운 것) 안을 지나는지
        func crossed(by l: Leader, pad: CGFloat) -> Bool {
            let box = CGRect(x: min(l.from.x, l.to.x), y: min(l.from.y, l.to.y), width: abs(l.to.x - l.from.x),
                             height: abs(l.to.y - l.from.y)).insetBy(dx: -pad, dy: -pad)
            for k in keys(box) {
                for o in cells[k] ?? [] where LabelLayout.crosses(l, o.insetBy(dx: -pad, dy: -pad)) { return true }
            }
            return false
        }
    }
}
