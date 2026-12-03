// 겹친 라벨 펼치기(LabelLayout) 시험. Tools/label-layout.sh 로 돌린다. 화면에 아무것도 띄우지 않는다.
// 라벨 크기는 실제 라벨(11pt 굵은 고정폭, 유리 라벨 여백)과 같은 값을 쓴다: 한 글자 18.6, 두 글자 25.2, 세 글자 31.9 × 17.1pt.
//   Tools/label-layout.sh                     기본 시험
//   Tools/label-layout.sh 덤프.txt …          Hanmium --dump 출력(실제 앱의 대상)으로 "안 겹친 라벨은 그대로"도 본다
import CoreGraphics
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "통과" : "실패")  \(what)")
    if !ok { failures += 1 }
}

let H: CGFloat = 17.1
func width(_ chars: Int) -> CGFloat { 12 + 6.62 * CGFloat(chars) }
let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

/// 지금 방식의 라벨 자리(Draw.pillFrame 과 같은 계산)
func centered(_ p: CGPoint, chars: Int, in bounds: CGRect = screen) -> CGRect {
    let w = width(chars)
    var r = CGRect(x: p.x - w / 2, y: p.y - H / 2, width: w, height: H)
    r.origin.x = min(max(r.minX, bounds.minX), bounds.maxX - r.width)
    r.origin.y = min(max(r.minY, bounds.minY), bounds.maxY - r.height)
    return r
}

func item(_ target: CGRect, chars: Int, in bounds: CGRect = screen) -> LabelLayout.Item {
    let p = CGPoint(x: target.midX, y: target.midY)
    return LabelLayout.Item(frame: centered(p, chars: chars, in: bounds), anchor: p, target: target)
}

/// 서로 조금이라도(0.5pt 넘게) 겹치는 라벨 쌍
func overlaps(_ frames: [CGRect], only: Set<Int>? = nil) -> [(Int, Int)] {
    var out: [(Int, Int)] = []
    for i in frames.indices {
        for j in frames.indices where j > i {
            if let only, !only.contains(i) && !only.contains(j) { continue }
            let o = frames[i].intersection(frames[j])
            if !o.isNull, o.width > 0.5, o.height > 0.5 { out.append((i, j)) }
        }
    }
    return out
}

/// 옮긴 라벨의 선이 다른 라벨을 지나가거나 다른 선과 2pt 안으로 붙은 수 (0 이어야 어느 라벨이 어느 대상인지 보인다)
func tangled(_ r: LabelLayout.Result) -> Int {
    var bad = 0
    for (n, a) in r.leaders.enumerated() {
        for j in r.frames.indices where j != a.index && LabelLayout.crosses(a.line, r.frames[j].insetBy(dx: -1, dy: -1)) {
            bad += 1
        }
        for b in r.leaders[(n + 1)...] where LabelLayout.distance(a.line, b.line) < LabelLayout.lineGap { bad += 1 }
    }
    return bad
}

/// 선의 대상 쪽 끝이 대상 테두리 위에 있는지
func onEdge(_ p: CGPoint, _ r: CGRect) -> Bool {
    let inX = p.x >= r.minX - 0.01 && p.x <= r.maxX + 0.01, inY = p.y >= r.minY - 0.01 && p.y <= r.maxY + 0.01
    let edgeY = abs(p.y - r.minY) < 0.01 || abs(p.y - r.maxY) < 0.01
    let edgeX = abs(p.x - r.minX) < 0.01 || abs(p.x - r.maxX) < 0.01
    return (inX && edgeY) || (inY && edgeX)
}

// 가동률 막대: 폭 1064 에 칸 96개(폭 9.09, 간격 2, 높이 32), 위에 보통 단추 셋
func uptimeBar(y: CGFloat, chars: (Int) -> Int = { $0 % 3 == 0 ? 3 : 2 }) -> (items: [LabelLayout.Item], buttons: Range<Int>) {
    var items: [LabelLayout.Item] = []
    for (n, w) in [70, 120, 80].enumerated() {
        items.append(item(CGRect(x: 760 + CGFloat(n) * 140, y: y - 130, width: CGFloat(w), height: 36), chars: 2))
    }
    let pitch: CGFloat = (1064 + 2) / 96
    for d in 0..<96 {
        items.append(item(CGRect(x: 750 + CGFloat(d) * pitch, y: y, width: pitch - 2, height: 32), chars: chars(d)))
    }
    return (items, 0..<3)
}

// 1. 붙지 않은 라벨은 1pt 도 움직이지 않는다 (값까지 같은 CGRect)
do {
    var rng = SystemRandomNumberGenerator()
    var moved = 0, total = 0
    for _ in 0..<200 {
        // 33pt 칸마다 하나씩: 두 글자 라벨(25.2pt) 사이가 3.8pt 까지 좁아진다
        var items: [LabelLayout.Item] = []
        for gx in 0..<40 {
            for gy in 0..<20 where Bool.random(using: &rng) {
                let t = CGRect(x: CGFloat(gx) * 33 + CGFloat.random(in: 0...4, using: &rng),
                               y: CGFloat(gy) * 33 + CGFloat.random(in: 0...4, using: &rng), width: 20, height: 20)
                items.append(item(t, chars: Int.random(in: 1...2, using: &rng)))
            }
        }
        let r = LabelLayout.place(items, bounds: screen)
        total += items.count
        for (a, b) in zip(items, r.frames) where a.frame != b { moved += 1 }
        if r.crowded > 0 { moved += 1000 }
    }
    check(moved == 0, "3pt 넘게 떨어진 라벨 \(total)개(무작위 200판): 옮긴 것 \(moved)개")
}

// 2. 3pt 넘게 떨어진 두 라벨, 모서리만 조금(5pt) 겹친 두 라벨은 그대로. 같은 줄(열)에서 닿거나 조금 겹친 두 라벨은 하나만 옮긴다.
do {
    let a = item(CGRect(x: 100, y: 100, width: 20, height: 20), chars: 2)
    func shifted(_ dx: CGFloat, _ dy: CGFloat) -> LabelLayout.Item {
        var b = a
        b.frame = a.frame.offsetBy(dx: dx, dy: dy)
        b.anchor = CGPoint(x: b.frame.midX, y: b.frame.midY)
        b.target = b.target.offsetBy(dx: dx, dy: dy)
        return b
    }
    let w = a.frame.width
    for (dx, dy, what) in [(w + 3.1, 0, "옆으로 3.1pt 떨어진"), (0, H + 3.1, "위아래로 3.1pt 떨어진"),
                           (w - 5, H - 5, "모서리만 5pt 겹친")] as [(CGFloat, CGFloat, String)] {
        let b = shifted(dx, dy)
        let r = LabelLayout.place([a, b], bounds: screen)
        check(r.frames == [a.frame, b.frame] && r.leaders.isEmpty, "\(what) 두 라벨: 그대로")
    }
    for (dx, dy, what) in [(w + 2.5, 0, "옆으로 2.5pt 떨어진"), (w, 0, "옆으로 딱 닿은"), (w - 5, 0, "옆으로 5pt 겹친"),
                           (0, H + 2.5, "위아래로 2.5pt 떨어진"), (0, H - 5, "위아래로 5pt 겹친")] as [(CGFloat, CGFloat, String)] {
        let r = LabelLayout.place([a, shifted(dx, dy)], bounds: screen)
        check(r.moved == 1 && r.kept == 1 && r.frames[0] == a.frame && LabelLayout.crowdedIndices(r.frames).isEmpty,
              "\(what) 두 라벨: 뒤의 것만 옮겨 떨어짐")
    }
}

// 2-1. 한 줄에 나란히 붙은 라벨 다섯(2026-12-03): 이웃끼리 2.7·2.2·0pt 겹치고, 마지막은 2.5pt 떨어짐
do {
    var x: CGFloat = 400
    var items = [item(CGRect(x: x, y: 200, width: 18, height: 18), chars: 2)]
    for step in [22.5, 23, 25.2, 27.7] as [CGFloat] {
        x += step
        items.append(item(CGRect(x: x, y: 200, width: 18, height: 18), chars: 2))
    }
    let r = LabelLayout.place(items, bounds: screen)
    check(r.crowded == 5 && r.stuck == 0 && r.moved < 5, "나란히 붙은 라벨 다섯: 옮김 \(r.moved)개 · 제자리 \(r.kept)개")
    check(LabelLayout.crowdedIndices(r.frames).isEmpty && overlaps(r.frames).isEmpty, "펼친 뒤 붙은 라벨 없음")
}

// 3. 가동률 막대
do {
    let bar = uptimeBar(y: 560)
    let t0 = CFAbsoluteTimeGetCurrent()
    let r = LabelLayout.place(bar.items, bounds: screen)
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    check(r.crowded == 96 && r.stuck == 0 && LabelLayout.crowdedIndices(r.frames).isEmpty,
          "가동률 막대 96칸: 붙은 \(r.crowded)개 · 옮김 \(r.moved)개 · 제자리 \(r.kept)개 · 못 놓음 \(r.stuck)개, 펼친 뒤 붙은 라벨 없음 "
          + "(\(String(format: "%.2f", ms))ms)")
    check(bar.buttons.allSatisfy { r.frames[$0] == bar.items[$0].frame }, "막대 위 보통 단추 셋: 그대로")
    let bad = overlaps(r.frames)
    check(bad.isEmpty, "펼친 뒤 겹치는 라벨 쌍 \(bad.count)개")
    check(r.leaders.allSatisfy { onEdge($0.line.to, bar.items[$0.index].target) }, "선이 모두 제 칸의 테두리에서 끝남")
    check(tangled(r) == 0, "선이 다른 라벨을 지나거나 다른 선에 붙은 곳 \(tangled(r))개")
    check(r.leaders.allSatisfy { screen.contains(r.frames[$0.index]) }, "옮긴 라벨이 모두 화면 안")
    let rows = Set(r.leaders.map { Int(r.frames[$0.index].minY.rounded()) })
    let above = r.leaders.filter { r.frames[$0.index].maxY <= bar.items[$0.index].target.minY }.count
    print("      줄 \(rows.count)개 사용 (위 \(above)개 · 아래 \(r.moved - above)개)")
    // 첫 칸은 제자리, 그와 붙은 둘째 칸은 가장 가까운 바로 위 줄
    check(r.frames[3] == bar.items[3].frame && r.frames[4].maxY == bar.items[4].target.minY - LabelLayout.edgeGap,
          "첫 칸 라벨은 제자리, 둘째 칸은 바로 위 줄")
    let again = LabelLayout.place(bar.items, bounds: screen)
    check(again.frames == r.frames, "같은 입력이면 같은 자리 (그리기 전 자리 모으기와 실제 그리기가 같음)")

    // 첫 글자를 친 뒤처럼 라벨이 12개 중 하나꼴로 줄면 다시 가운데로
    let few = bar.items.enumerated().filter { $0.offset < 3 || ($0.offset - 3) % 12 == 0 }.map(\.element)
    let rf = LabelLayout.place(few, bounds: screen)
    check(rf.moved == 0 && rf.frames == few.map(\.frame), "라벨이 \(few.count)개로 줄면 모두 가운데로 돌아옴")
}

// 4. 화면 맨 위(메뉴 막대 같은 곳)의 촘촘한 줄은 아래로만
do {
    let items = (0..<20).map { item(CGRect(x: 600 + CGFloat($0) * 14, y: 0, width: 12, height: 24), chars: 2) }
    let r = LabelLayout.place(items, bounds: screen)
    check(r.stuck == 0 && r.leaders.allSatisfy { r.frames[$0.index].minY >= items[$0.index].target.maxY },
          "화면 맨 위 줄 20칸: 모두 아래로 (못 놓음 \(r.stuck)개)")
    check(overlaps(r.frames).isEmpty && tangled(r) == 0, "화면 맨 위 줄: 겹치는 라벨·얽힌 선 없음")
}

// 5. 화면 맨 아래(Dock 같은 곳)는 위로만
do {
    let items = (0..<20).map { item(CGRect(x: 600 + CGFloat($0) * 14, y: 1056, width: 12, height: 24), chars: 2) }
    let r = LabelLayout.place(items, bounds: screen)
    check(r.stuck == 0 && r.leaders.allSatisfy { r.frames[$0.index].maxY <= items[$0.index].target.minY },
          "화면 맨 아래 줄 20칸: 모두 위로 (못 놓음 \(r.stuck)개)")
}

// 6. 겹친 두 라벨(도구 막대의 붙은 단추 둘)
do {
    let a = item(CGRect(x: 300, y: 300, width: 16, height: 16), chars: 2)
    let b = item(CGRect(x: 312, y: 300, width: 16, height: 16), chars: 2)
    let r = LabelLayout.place([a, b], bounds: screen)
    check(r.moved == 1 && r.kept == 1 && overlaps(r.frames).isEmpty, "붙은 단추 둘: 하나만 옮겨 겹침 없음")
}

// 7. 세로로 촘촘한 목록(줄 간격 9pt 30줄): 위아래로 안 되면 좌우
do {
    let items = (0..<30).map { item(CGRect(x: 900, y: 300 + CGFloat($0) * 9, width: 160, height: 8), chars: 2) }
    let r = LabelLayout.place(items, bounds: screen)
    let moved = Set(r.leaders.map(\.index))
    check(overlaps(r.frames, only: moved).isEmpty && tangled(r) == 0, "세로 목록 30줄: 옮긴 라벨은 다른 라벨과 겹치지 않고 선도 안 얽힘")
    print("      옮김 \(r.moved)개 · 제자리 \(r.kept)개 · 빈 자리 없어 그대로 \(r.stuck)개")
}

// 8. 스크롤 영역 번호(장애물)는 피한다
do {
    let bar = uptimeBar(y: 560)
    let badge = CGRect(x: 740, y: 515, width: 40, height: 23)
    let r = LabelLayout.place(bar.items, obstacles: [badge], bounds: screen)
    check(r.leaders.allSatisfy { !r.frames[$0.index].intersects(badge) }, "스크롤 영역 번호 자리는 피함")
}

// 9. 2차원 격자(7 × 40, 칸 10 + 간격 3): 못 놓은 라벨은 예전처럼 가운데, 옮긴 라벨은 겹치지 않음
do {
    var items: [LabelLayout.Item] = []
    for row in 0..<7 {
        for col in 0..<40 {
            items.append(item(CGRect(x: 500 + CGFloat(col) * 13, y: 400 + CGFloat(row) * 13, width: 10, height: 10), chars: 2))
        }
    }
    let r = LabelLayout.place(items, bounds: screen)
    let moved = Set(r.leaders.map(\.index))
    check(overlaps(r.frames, only: moved).isEmpty && tangled(r) == 0, "격자 7×40: 옮긴 라벨은 다른 라벨과 겹치지 않고 선도 안 얽힘")
    let stuckSame = items.indices.filter { !moved.contains($0) }.allSatisfy { r.frames[$0] == items[$0].frame }
    check(stuckSame, "격자: 못 옮긴 라벨은 예전 자리 그대로")
    print("      옮김 \(r.moved)개 · 제자리 \(r.kept)개 · 빈 자리 없어 그대로 \(r.stuck)개 (격자는 첫 버전에서 다 펼치지 못함)")
}

// 9-1. 한 세로줄에 쌓인 대상(2026-12-03, 대화 가운데의 날짜 구분선·단추처럼): 줄과 그 안 단추가 같은 가운데를 쓰고, 줄 높이
//      18pt 로 붙어 있다. 예전에는 위아래 2·3번째 줄에 쌓아 선이 앞 줄 라벨을 지나 한 줄로 이어졌다.
do {
    var items: [LabelLayout.Item] = []
    for k in 0..<5 {
        let y = 300 + CGFloat(k) * 18
        items.append(item(CGRect(x: 400, y: y, width: 400, height: 18), chars: 2))
        items.append(item(CGRect(x: 560, y: y + 1, width: 80, height: 16), chars: 2))
    }
    let r = LabelLayout.place(items, bounds: screen)
    let moved = Set(r.leaders.map(\.index))
    check(tangled(r) == 0 && overlaps(r.frames, only: moved).isEmpty,
          "한 세로줄에 쌓인 대상 10개: 선이 다른 라벨을 지나거나 겹치지 않음 (옮김 \(r.moved)개 · 제자리 \(r.kept)개 · 못 놓음 \(r.stuck)개)")
    check(r.stuck == 0 && LabelLayout.crowdedIndices(r.frames).isEmpty, "한 세로줄: 펼친 뒤 붙은 라벨 없음")
}

// 9-2. 스크롤 영역 번호가 라벨을 덮으면 번호를 옮긴다 (Chrome 번역 창: 창 위쪽 가운데 번호가 탭 라벨 위)
do {
    let labels = [CGRect(x: 40, y: 104, width: 15, height: 16), CGRect(x: 118, y: 104, width: 15, height: 16),
                  CGRect(x: 170, y: 104, width: 15, height: 16), CGRect(x: 205, y: 104, width: 15, height: 16)]
    let badge = CGRect(x: 113, y: 99, width: 23, height: 23)
    let away = CGRect(x: 300, y: 300, width: 23, height: 23)
    let out = LabelLayout.placeBadges([badge, away], avoiding: labels, bounds: screen)
    let clear = labels.allSatisfy { !$0.insetBy(dx: -LabelLayout.touchGap, dy: -LabelLayout.touchGap).intersects(out[0]) }
    check(clear && out[0].minY == badge.minY && abs(out[0].midX - badge.midX) <= 40,
          "라벨을 덮은 번호: 같은 높이에서 \(Int(out[0].midX - badge.midX))pt 옆으로 옮김, 라벨과 3pt 넘게 떨어짐")
    check(out[1] == away, "라벨과 떨어진 번호: 그대로")
    check(LabelLayout.placeBadges([badge, away], avoiding: labels, bounds: screen) == out, "번호도 같은 입력이면 같은 자리")
}

// 10. 실제 앱 대상(Hanmium --dump 출력)
for path in CommandLine.arguments.dropFirst() {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
    var items: [LabelLayout.Item] = []
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0].allSatisfy(\.isUppercase), parts[2].hasPrefix("("),
              let open = line.firstIndex(of: "("), let close = line.firstIndex(of: ")") else { continue }
        let nums = line[line.index(after: open)..<close].split(whereSeparator: { ",x ".contains($0) }).compactMap { Double($0) }
        guard nums.count == 4 else { continue }
        let t = CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
        items.append(item(t, chars: parts[0].count))
    }
    let head = text.split(separator: "\n").first.map(String.init) ?? path
    let r = LabelLayout.place(items, bounds: screen)
    let moved = Set(r.leaders.map(\.index))
    let same = items.indices.filter { !moved.contains($0) }.allSatisfy { r.frames[$0] == items[$0].frame }
    check(same && overlaps(r.frames, only: moved).isEmpty && tangled(r) == 0,
          "\(head.prefix(40)): 라벨 \(items.count)개 중 옮김 \(r.moved)개, 나머지는 그대로")
}

print(failures == 0 ? "모두 통과" : "실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
