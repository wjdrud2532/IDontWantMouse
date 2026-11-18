import CoreGraphics

/// 겹친 라벨 펼치기 (2026-11-17, 설정 › 라벨 › "겹친 라벨 펼치기").
///
/// 라벨은 대상 가운데에 둔다(Element.labelPoint). 그런데 가동률 막대(폭 9px 칸 96개)처럼 대상이 라벨보다 촘촘하면 라벨끼리
/// 덮어서 글자를 읽을 수 없다. 그런 라벨만 대상 위아래(세로로 촘촘하면 좌우) 빈 줄로 옮기고 가는 선으로 대상과 잇는다.
///
/// 지키는 것:
/// - 다른 라벨의 글자를 가릴 만큼 겹친 라벨(가로·세로 모두 `hideOverlap` 이상)만 옮긴다. 나머지는 들어온 자리 그대로다
///   (같은 CGRect 값 그대로 돌려준다 — Tools/label-layout.sh 가 확인한다).
/// - 옮길 자리는 화면 안에 다 들어가고 다른 라벨·장애물(스크롤 영역 번호)과 겹치지 않는 곳만 쓴다. 그런 자리가 없으면
///   예전처럼 가운데에 둔다(지금보다 나빠지지 않게).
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
        /// 글자를 가릴 만큼 겹친 라벨 수
        var crowded: Int
        /// 그중 빈 자리가 없어 가운데에 그대로 둔 수
        var stuck: Int
        var moved: Int { leaders.count }
    }

    /// 이만큼(pt) 가로·세로 모두 겹치면 글자를 가린다고 본다. 가장자리가 조금 닿는 것은 그대로 둔다.
    static let hideOverlap: CGFloat = 6
    /// 옮긴 라벨 사이·대상과의 틈
    static let gap: CGFloat = 2
    static let edgeGap: CGFloat = 4
    static let rowGap: CGFloat = 3
    /// 위아래로 몇 줄까지 쓸지 (그다음 좌우 2줄)
    static let rows = 3
    static let sideRows = 2
    /// 큰 대상(카드 등)은 라벨 점 근처만 대상으로 본다: 이보다 멀리 떨어진 줄에 라벨을 놓지 않게
    static let reach: CGFloat = 24

    static func place(_ items: [Item], obstacles: [CGRect] = [], bounds: CGRect) -> Result {
        let crowded = crowdedIndices(items.map(\.frame))
        guard !crowded.isEmpty else { return Result(frames: items.map(\.frame), leaders: [], crowded: 0, stuck: 0) }
        // 읽는 순서(위 → 아래, 왼쪽 → 오른쪽). 가로 한 줄이면 왼쪽부터 위·아래 줄을 번갈아 채운다.
        let order = crowded.sorted { a, b in
            let ya = (items[a].anchor.y / 4).rounded(), yb = (items[b].anchor.y / 4).rounded()
            return ya != yb ? ya < yb : items[a].anchor.x < items[b].anchor.x
        }
        // 빈 자리가 없어 가운데에 남는 라벨은 처음부터 장애물로 두고 다시 놓는다(나중에 남은 라벨 위에 옮긴 라벨이 앉지 않게).
        // 촘촘한 격자처럼 남는 것이 많으면 몇 번 되풀이한다.
        var fixed = Set<Int>()
        var attempt = arrange(items, order: order, fixed: fixed, obstacles: obstacles, bounds: bounds)
        for _ in 0..<4 where !attempt.stuck.isSubset(of: fixed) {
            fixed.formUnion(attempt.stuck)
            attempt = arrange(items, order: order, fixed: fixed, obstacles: obstacles, bounds: bounds)
        }
        // 그래도 옮긴 라벨이 가운데 남은 라벨을 덮으면 그 옮긴 라벨도 가운데로 돌린다: 옮긴 라벨은 어떤 라벨도 가리지 않는다
        var frames = attempt.frames
        var moved = attempt.moved
        var changed = true
        while changed {
            changed = false
            let kept = items.indices.filter { moved[$0] == nil }
            for (i, _) in moved where kept.contains(where: { frames[$0].intersects(frames[i]) }) {
                moved[i] = nil
                frames[i] = items[i].frame
                changed = true
            }
        }
        let leaders = moved.sorted { $0.key < $1.key }.map { (index: $0.key, line: $0.value) }
        return Result(frames: frames, leaders: leaders, crowded: crowded.count, stuck: crowded.count - leaders.count)
    }

    /// 한 번 놓아 본다. fixed 는 가운데에 그대로 둘 라벨.
    private static func arrange(_ items: [Item], order: [Int], fixed: Set<Int>, obstacles: [CGRect], bounds: CGRect)
        -> (frames: [CGRect], moved: [Int: Leader], stuck: Set<Int>) {
        var frames = items.map(\.frame)
        let crowded = Set(order)
        var grid = Grid(cell: 40)
        for f in obstacles { grid.insert(f) }
        for i in items.indices where !crowded.contains(i) || fixed.contains(i) { grid.insert(frames[i]) }
        var moved: [Int: Leader] = [:]
        var stuck = Set<Int>()
        for i in order where !fixed.contains(i) {
            let item = items[i]
            let base = core(of: item)
            var chosen: (CGRect, Leader)?
            for slot in slots(size: item.frame.size, base: base, anchor: item.anchor) {
                guard bounds.contains(slot.0), !grid.hits(slot.0.insetBy(dx: -gap / 2, dy: -gap / 2)) else { continue }
                chosen = slot
                break
            }
            if let (frame, line) = chosen {
                frames[i] = frame
                moved[i] = line
            } else {
                stuck.insert(i)
            }
            grid.insert(frames[i])
        }
        return (frames, moved, stuck.union(fixed))
    }

    /// 다른 라벨의 글자를 가릴 만큼 겹친 라벨들 (왼쪽 끝으로 정렬해 훑는다)
    static func crowdedIndices(_ frames: [CGRect]) -> Set<Int> {
        let byX = frames.indices.sorted { frames[$0].minX < frames[$1].minX }
        var out = Set<Int>()
        for (n, i) in byX.enumerated() {
            let a = frames[i]
            for j in byX[(n + 1)...] {
                let b = frames[j]
                if b.minX > a.maxX - hideOverlap { break }
                let o = a.intersection(b)
                if !o.isNull, o.width >= hideOverlap, o.height >= hideOverlap {
                    out.insert(i)
                    out.insert(j)
                }
            }
        }
        return out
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

    /// 놓아 볼 자리: 위 1줄, 아래 1줄, 위 2줄, 아래 2줄 … 그다음 왼쪽·오른쪽. 선은 라벨 가장자리 → 대상 테두리.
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
        return out
    }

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
    }
}
