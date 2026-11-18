// 겹친 라벨 펼치기(LabelLayout)를 실제 웹 페이지로 시험한다. Tools/label-spread.sh 로 돌린다.
// 시험용 Chrome(따로 쓰는 프로필, 뒤에 뜸)으로 Tools/WebHints/dense.html 을 열고, Hanmium 페이지 스크립트(ChromeJS)가 준 대상에
// Hanmium 과 같은 라벨 글자·크기(Draw.pillFrame)로 자리를 정한 뒤 확인한다. 끝나면 띄운 그 Chrome(pid)만 끈다.
// 결과 그림(화면을 찍지 않고 그린 것): .build/tools/label-spread.png (위: 처음, 아래: 첫 글자를 친 뒤)
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let page = root.appendingPathComponent("Tools/WebHints/dense.html")
let picture = root.appendingPathComponent(".build/tools/label-spread.png")
let profile = root.appendingPathComponent(".build/tools/chrome-profile")
try? FileManager.default.createDirectory(at: profile.appendingPathComponent("Default"), withIntermediateDirectories: true)
try! #"{"browser":{"allow_javascript_apple_events":true,"has_seen_welcome_page":true}}"#
    .write(to: profile.appendingPathComponent("Default/Preferences"), atomically: true, encoding: .utf8)

let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.createsNewApplicationInstance = true
config.arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
                    "--window-size=1200,1000", page.absoluteString]
var chrome: NSRunningApplication?
let opened = DispatchSemaphore(value: 0)
NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Google Chrome.app"), configuration: config) { app, error in
    chrome = app
    if let error { print("Chrome 을 띄우지 못함: \(error.localizedDescription)") }
    opened.signal()
}
opened.wait()
guard let chrome else { exit(2) }
let pid = chrome.processIdentifier

func js(_ code: String) -> String? {
    if case .success(let s) = ChromeJS.run(pid: pid, javascript: code) { return s }
    return nil
}
func fail(_ why: String) -> Never {
    print(why)
    chrome.terminate()
    exit(2)
}
var ready = false
for _ in 0..<50 {
    Thread.sleep(forTimeInterval: 0.2)
    if js("document.readyState === 'complete' && !!document.getElementById('g209') ? 'yes' : 'no'") == "yes" { ready = true; break }
}
guard ready, let text = js(ChromeJS.script), let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let list = json["t"] as? [[Any]], let vw = json["w"] as? Double, let vh = json["h"] as? Double else {
    fail("페이지 스크립트를 돌리지 못함 (Apple Events 의 JavaScript 허용?)")
}
let points = list.map { "[\($0[4]),\($0[5])]" }.joined(separator: ",")
let hitsText = js("""
JSON.stringify([\(points)].map(([x, y]) => { let n = document.elementFromPoint(x, y);
  while (n && !n.id) n = n.parentElement; return n ? n.id : '-'; }))
""") ?? "[]"
chrome.terminate()
let ids = (try? JSONSerialization.jsonObject(with: Data(hitsText.utf8)) as? [String]) ?? []
guard ids.count == list.count else { fail("대상 자리의 요소를 읽지 못함") }

struct Target { let id: String; let rect: CGRect; let point: CGPoint }
let num = { (v: Any) in CGFloat((v as? NSNumber)?.doubleValue ?? 0) }
let targets = zip(list, ids).map { t, id in
    Target(id: id, rect: CGRect(x: num(t[0]), y: num(t[1]), width: num(t[2]), height: num(t[3])),
           point: CGPoint(x: num(t[4]), y: num(t[5])))
}
let viewport = CGRect(x: 0, y: 0, width: vw, height: vh)
// 실제로는 Chrome 도구 막대·탭 대상이 앞에 있어 라벨이 두세 글자가 된다: 앞 120개를 비워 둔다
let skip = 120
let labels = LabelMaker.make(count: skip + targets.count, alphabet: Config.labelAlphabet).dropFirst(skip).map { $0 }

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "통과" : "실패")  \(what)")
    if !ok { failures += 1 }
}

/// Hanmium 이 그릴 때(ClickMode.placeLabels)와 같은 계산
func place(typed: String) -> (shown: [Int], items: [LabelLayout.Item], result: LabelLayout.Result) {
    let shown = targets.indices.filter { labels[$0].hasPrefix(typed) && viewport.contains(targets[$0].point) }
    let items = shown.map { i in
        LabelLayout.Item(frame: Draw.pillFrame(labels[i].uppercased(), center: targets[i].point, within: viewport),
                         anchor: targets[i].point, target: targets[i].rect)
    }
    return (shown, items, LabelLayout.place(items, bounds: viewport))
}
func overlapping(_ frames: [CGRect], moved: Set<Int>) -> Int {
    var n = 0
    for i in frames.indices {
        for j in frames.indices where j > i && (moved.contains(i) || moved.contains(j)) {
            let o = frames[i].intersection(frames[j])
            if !o.isNull, o.width > 0.5, o.height > 0.5 { n += 1 }
        }
    }
    return n
}
func onEdge(_ p: CGPoint, _ r: CGRect) -> Bool {
    let inX = p.x >= r.minX - 0.01 && p.x <= r.maxX + 0.01, inY = p.y >= r.minY - 0.01 && p.y <= r.maxY + 0.01
    return (inX && (abs(p.y - r.minY) < 0.01 || abs(p.y - r.maxY) < 0.01))
        || (inY && (abs(p.x - r.minX) < 0.01 || abs(p.x - r.maxX) < 0.01))
}
func group(_ prefix: String, _ count: Int) -> [Int] {
    (0..<count).compactMap { k in targets.firstIndex { $0.id == "\(prefix)\(k)" } }
}

let dots = group("d", 96), lines = group("l", 20), cells = group("g", 210)
let plain = ["b0", "b1", "b2", "far"].compactMap { id in targets.firstIndex { $0.id == id } }
check(dots.count == 96 && Set(dots.map { targets[$0].id }).count == 96, "페이지 스크립트가 막대 칸 96개를 모두 찾음 (\(dots.count)개)")
check(plain.count == 4, "보통 대상(단추 셋, 링크 하나) 찾음")

let full = place(typed: "")
let moved = Set(full.result.leaders.map(\.index))
let pos = Dictionary(uniqueKeysWithValues: full.shown.enumerated().map { ($0.element, $0.offset) })
let movedDots = dots.filter { pos[$0].map(moved.contains) ?? false }.count
check(movedDots == 96, "막대 칸 라벨 96개 모두 위아래로 옮김 (\(movedDots)개)")
check(plain.allSatisfy { i in pos[i].map { full.result.frames[$0] == full.items[$0].frame } ?? false },
      "보통 대상 라벨은 그대로 가운데")
check(overlapping(full.result.frames, moved: moved) == 0, "옮긴 라벨은 어떤 라벨과도 겹치지 않음")
// 선은 대상 안(작은 대상은 테두리, 큰 대상은 라벨 점 근처 테두리)에서 끝난다
let offEdge = full.result.leaders.filter { !onEdge($0.line.to, full.items[$0.index].target) }
for l in offEdge.prefix(3) {
    print("      테두리 아닌 곳에서 끝난 선: \(targets[full.shown[l.index]].id) 대상 \(full.items[l.index].target) 끝 \(l.line.to)")
}
check(full.result.leaders.allSatisfy { full.items[$0.index].target.insetBy(dx: -0.01, dy: -0.01).contains($0.line.to) },
      "선이 모두 제 대상에서 끝남 (테두리에서 끝난 것 \(full.result.moved - offEdge.count)개)")
let movedLines = lines.filter { pos[$0].map(moved.contains) ?? false }.count
let movedCells = cells.filter { pos[$0].map(moved.contains) ?? false }.count
print("      세로 목록 20줄: 옮김 \(movedLines)개 · 격자 7×30: 옮김 \(movedCells)개 / \(cells.count)개 (나머지는 예전처럼 가운데)")
print("      전체: 글자를 가리던 라벨 \(full.result.crowded)개 · 옮김 \(full.result.moved)개 · 그대로 \(full.result.stuck)개")

// 첫 글자를 친 뒤: 남은 라벨 중 더는 겹치지 않는 것은 가운데로
let first = String(labels[dots[0]].prefix(1))
let typed = place(typed: first)
let typedMoved = Set(typed.result.leaders.map(\.index))
let typedPos = Dictionary(uniqueKeysWithValues: typed.shown.enumerated().map { ($0.element, $0.offset) })
let leftDots = dots.filter { typedPos[$0] != nil }
let leftMoved = leftDots.filter { typedMoved.contains(typedPos[$0]!) }.count
check(overlapping(typed.result.frames, moved: typedMoved) == 0 && LabelLayout.crowdedIndices(
    typed.result.frames.enumerated().filter { !typedMoved.contains($0.offset) }.map(\.element)).count <= typed.result.stuck,
      "'\(first.uppercased())' 를 친 뒤: 막대 라벨 \(leftDots.count)개 중 \(leftMoved)개만 옮기고 나머지는 가운데")

// 그림: 위는 처음, 아래는 첫 글자를 친 뒤
let gap: CGFloat = 24
let size = CGSize(width: vw, height: vh * 2 + gap)
let image = NSImage(size: size, flipped: true) { _ in
    NSColor.white.setFill()
    CGRect(origin: .zero, size: size).fill()
    for (n, state) in [full, typed].enumerated() {
        let dy = CGFloat(n) * (vh + gap)
        NSGraphicsContext.saveGraphicsState()
        let shift = NSAffineTransform()
        shift.translateX(by: 0, yBy: dy)
        shift.concat()
        NSColor(white: 0.96, alpha: 1).setFill()
        viewport.fill()
        for (i, t) in targets.enumerated() {
            let color: NSColor
            if t.id.hasPrefix("d"), let k = Int(t.id.dropFirst()) {
                color = k < 34 ? NSColor(srgbRed: 0.37, green: 0.41, blue: 0.46, alpha: 1)
                    : [85, 86, 87, 92].contains(k) ? NSColor(srgbRed: 0.88, green: 0.28, blue: 0.31, alpha: 1)
                    : NSColor(srgbRed: 0.17, green: 0.62, blue: 0.35, alpha: 1)
            } else if t.id.hasPrefix("g") {
                color = NSColor(srgbRed: 0.61, green: 0.91, blue: 0.66, alpha: 1)
            } else {
                color = NSColor(srgbRed: 0.85, green: 0.87, blue: 0.9, alpha: 1)
            }
            color.setFill()
            NSBezierPath(roundedRect: t.rect, xRadius: 2, yRadius: 2).fill()
            _ = i
        }
        for (_, line) in state.result.leaders { Draw.leader(from: line.from, to: line.to) }
        for (k, i) in state.shown.enumerated() {
            Draw.pill(labels[i].uppercased(), typedCount: n == 0 ? 0 : first.count, frame: state.result.frames[k])
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    return true
}
if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    try? png.write(to: picture)
    print("그림: \(picture.path)")
}
print(failures == 0 ? "모두 통과" : "실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
