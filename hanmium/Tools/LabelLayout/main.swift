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

// 1. 겹치지 않는 라벨은 1pt 도 움직이지 않는다 (값까지 같은 CGRect)
do {
    var rng = SystemRandomNumberGenerator()
    var moved = 0, total = 0
    for _ in 0..<200 {
        // 40pt 칸마다 하나씩: 가장자리가 닿거나 조금(6pt 미만) 겹칠 수는 있다
        var items: [LabelLayout.Item] = []
        for gx in 0..<40 {
            for gy in 0..<20 where Bool.random(using: &rng) {
                let t = CGRect(x: CGFloat(gx) * 30 + CGFloat.random(in: 0...4, using: &rng),
                               y: CGFloat(gy) * 30 + CGFloat.random(in: 0...4, using: &rng), width: 20, height: 20)
                items.append(item(t, chars: Int.random(in: 1...2, using: &rng)))
            }
        }
        let r = LabelLayout.place(items, bounds: screen)
        total += items.count
        for (a, b) in zip(items, r.frames) where a.frame != b { moved += 1 }
        if r.crowded > 0 { moved += 1000 }
    }
    check(moved == 0, "글자를 가리지 않는 라벨 \(total)개(무작위 200판): 옮긴 것 \(moved)개")
}

// 2. 가장자리만 조금(5pt) 겹친 두 라벨은 그대로
do {
    let a = item(CGRect(x: 100, y: 100, width: 20, height: 20), chars: 2)
    var b = a
    b.frame = a.frame.offsetBy(dx: a.frame.width - 5, dy: 0)
    b.anchor = CGPoint(x: b.frame.midX, y: b.frame.midY)
    b.target = b.target.offsetBy(dx: a.frame.width - 5, dy: 0)
    let r = LabelLayout.place([a, b], bounds: screen)
    check(r.frames == [a.frame, b.frame] && r.leaders.isEmpty, "5pt 겹친 두 라벨: 그대로")
}

// 3. 가동률 막대
do {
    let bar = uptimeBar(y: 560)
    let t0 = CFAbsoluteTimeGetCurrent()
    let r = LabelLayout.place(bar.items, bounds: screen)
    let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
    check(r.crowded == 96 && r.moved == 96 && r.stuck == 0,
          "가동률 막대 96칸: 겹친 \(r.crowded)개 · 옮김 \(r.moved)개 · 못 놓음 \(r.stuck)개 (\(String(format: "%.2f", ms))ms)")
    check(bar.buttons.allSatisfy { r.frames[$0] == bar.items[$0].frame }, "막대 위 보통 단추 셋: 그대로")
    let bad = overlaps(r.frames)
    check(bad.isEmpty, "펼친 뒤 겹치는 라벨 쌍 \(bad.count)개")
    check(r.leaders.allSatisfy { onEdge($0.line.to, bar.items[$0.index].target) }, "선이 모두 제 칸의 테두리에서 끝남")
    check(r.leaders.allSatisfy { screen.contains(r.frames[$0.index]) }, "옮긴 라벨이 모두 화면 안")
    let rows = Set(r.leaders.map { Int(r.frames[$0.index].minY.rounded()) })
    let above = r.leaders.filter { r.frames[$0.index].maxY <= bar.items[$0.index].target.minY }.count
    print("      줄 \(rows.count)개 사용 (위 \(above)개 · 아래 \(r.moved - above)개)")
    // 칸마다 가장 가까운 줄부터: 첫 칸은 바로 위 줄
    check(r.frames[3].maxY == bar.items[3].target.minY - LabelLayout.edgeGap, "첫 칸 라벨은 바로 위 줄")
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
    check(overlaps(r.frames).isEmpty, "화면 맨 위 줄: 겹치는 라벨 없음")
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
    check(r.moved == 2 && overlaps(r.frames).isEmpty, "붙은 단추 둘: 둘 다 옮겨 겹침 없음 (위 하나·아래 하나)")
}

// 7. 세로로 촘촘한 목록(줄 간격 9pt 30줄): 위아래로 안 되면 좌우
do {
    let items = (0..<30).map { item(CGRect(x: 900, y: 300 + CGFloat($0) * 9, width: 160, height: 8), chars: 2) }
    let r = LabelLayout.place(items, bounds: screen)
    let moved = Set(r.leaders.map(\.index))
    check(overlaps(r.frames, only: moved).isEmpty, "세로 목록 30줄: 옮긴 라벨은 다른 라벨과 겹치지 않음")
    print("      옮김 \(r.moved)개 · 빈 자리 없어 그대로 \(r.stuck)개")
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
    check(overlaps(r.frames, only: moved).isEmpty, "격자 7×40: 옮긴 라벨은 다른 라벨과 겹치지 않음")
    let stuckSame = items.indices.filter { !moved.contains($0) }.allSatisfy { r.frames[$0] == items[$0].frame }
    check(stuckSame, "격자: 못 옮긴 라벨은 예전 자리 그대로")
    print("      옮김 \(r.moved)개 · 빈 자리 없어 그대로 \(r.stuck)개 (격자는 첫 버전에서 다 펼치지 못함)")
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
    check(same && overlaps(r.frames, only: moved).isEmpty,
          "\(head.prefix(40)): 라벨 \(items.count)개 중 옮김 \(r.moved)개, 나머지는 그대로")
}

print(failures == 0 ? "모두 통과" : "실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
