// 스크롤 모드 휠 자리(WheelSpot) 시험. Tools/nested-wheel.sh 로 돌린다.
// 시험용 Chrome(따로 쓰는 프로필, 앞으로 가져오지 않음)으로 Tools/NestedWheel/conversation.html 을 열고, 스크롤 모드처럼
// 창에 직접 휠을 보낸다(커서를 옮기지 않음). 대화 가운데에 OUT 상자가 오게 해 두고:
//   1. 예전처럼 가운데로 보내면 OUT 상자가 움직이는지(문제 재현)
//   2. WheelSpot 이 고른 빈 띠로 길게 보내면 대화만 움직이고 지나가는 OUT 상자는 하나도 안 움직이는지
//   3. 옆 창(줄 안에 작은 코드 상자)도 같은지
//   4. 화면 반을 넘는 긴 메시지가 가운데일 때도 대화 상자의 빈 띠를 찾아, 끊어 보내도 지나가는 OUT 상자가 휠을 가로채지 않는지
//   5. 툴팁처럼 대화 가운데를 덮은 떠 있는 상자를 피해 대화로 보내는지
//   6. 대화 상자(덮개 + role=dialog)가 떠 있으면 그 내용으로 보내는지
// 끝나면 띄운 그 Chrome(pid)만 끈다.
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let page = root.appendingPathComponent("Tools/NestedWheel/conversation.html")
let profile = root.appendingPathComponent(".build/tools/chrome-profile")
try? FileManager.default.createDirectory(at: profile.appendingPathComponent("Default"), withIntermediateDirectories: true)
try! #"{"browser":{"allow_javascript_apple_events":true,"has_seen_welcome_page":true}}"#
    .write(to: profile.appendingPathComponent("Default/Preferences"), atomically: true, encoding: .utf8)

let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.createsNewApplicationInstance = true
config.arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
                    "--window-size=1200,860", "--force-renderer-accessibility", page.absoluteString]
    // 화면 밖으로 옮긴 창도 그리고 AX 를 갱신하게 한다
    + ["--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--disable-background-timer-throttling"]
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
func fail(_ why: String) -> Never {
    print(why)
    chrome.terminate()
    exit(2)
}
func js(_ code: String) -> String? {
    if case .success(let s) = ChromeJS.run(pid: pid, javascript: code) { return s }
    return nil
}
// 사용자 화면을 가리지 않게 창을 왼쪽 아래 구석 밖에 둔다(macOS 는 가로 40·세로 120pt 를 화면에 남긴다).
// AX 가 자리의 요소를 알려 주는 것은 창이 화면에 보이는 곳뿐이라, 휠 자리를 찾는 동안만 처음 뜬 자리로 꺼낸다(shown).
// 휠은 창으로 직접 보내고 페이지 값은 JavaScript 로 읽어서 치워 둔 채로 된다. NW_ONSCREEN=1 이면 계속 화면에 둔다.
let app = AXUIElementCreateApplication(pid)
_ = AXEnabler.enable(app: app, pid: pid, bundleID: chrome.bundleIdentifier)
let parking = ProcessInfo.processInfo.environment["NW_ONSCREEN"] == nil
var windowRef: AXUIElement?
for _ in 0..<100 where windowRef == nil {
    windowRef = AX.elements(AX.copy(app, kAXWindowsAttribute)).first
    if windowRef == nil { Thread.sleep(forTimeInterval: 0.05) }
}
guard let windowRef, let home = AX.point(AX.copy(windowRef, kAXPositionAttribute)) else { fail("시험 창이 뜨지 않음") }
func moveWindow(to p: CGPoint) {
    var p = p
    if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(windowRef, kAXPositionAttribute as CFString, v) }
}
let screens = NSScreen.screens.map(\.frame)
let parkTarget = CGPoint(x: (screens.map(\.minX).min() ?? 0) - 2000, y: (screens.map(\.maxY).max() ?? 1080) + 2000)
if parking { moveWindow(to: parkTarget) }
/// 휠 자리 찾기처럼 AX 로 화면 자리를 물을 때만 창을 처음 자리로 꺼낸다
func shown<T>(_ body: () -> T) -> T {
    guard parking else { return body() }
    moveWindow(to: home)
    Thread.sleep(forTimeInterval: 0.15)
    defer { moveWindow(to: parkTarget) }
    return body()
}
var ready = false
for _ in 0..<50 {
    Thread.sleep(forTimeInterval: 0.2)
    if js("document.readyState === 'complete' && !!document.getElementById('c39') ? 'yes' : 'no'") == "yes" { ready = true; break }
}
guard ready else { fail("페이지를 열지 못함 (Apple Events 의 JavaScript 허용?)") }

// 웹 영역(페이지)의 화면 틀. 창이 치워져 있으면 처음 자리로 꺼냈을 때의 틀로 옮겨 쓴다.
var web: CGRect?
for _ in 0..<30 where web == nil {
    Thread.sleep(forTimeInterval: 0.2)
    var queue = [windowRef]
    var n = 0
    while !queue.isEmpty, n < 400, web == nil {
        let e = queue.removeFirst()
        n += 1
        let v = AX.multi(e, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
        if AX.string(v[0]) == "AXWebArea", let o = AX.point(v[1]), let s = AX.size(v[2]), s.width > 500 {
            web = CGRect(origin: o, size: s)
        }
        queue += AX.elements(v[3])
    }
}
guard let web, let windowID = AX.windowID(windowRef), let now = AX.point(AX.copy(windowRef, kAXPositionAttribute))
else { fail("페이지의 AX 웹 영역을 찾지 못함") }
let area = web.offsetBy(dx: home.x - now.x, dy: home.y - now.y)
let target = Mouse.Target(pid: pid, window: windowID, windowOrigin: home)

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "통과" : "실패")  \(what)")
    if !ok { failures += 1 }
}
func num(_ code: String) -> Double { Double(js(code) ?? "") ?? .nan }
/// 화면 점 → 페이지 안 점의 요소 id(가장 가까운 id 가진 조상)
func idAt(_ p: CGPoint) -> String {
    js("(() => { let n = document.elementFromPoint(\(p.x - area.minX), \(p.y - area.minY)); while (n && !n.id) n = n.parentElement; return n ? n.id : '-'; })()") ?? "?"
}
let innerSum = { (sel: String) in num("[...document.querySelectorAll('\(sel)')].reduce((s, e) => s + e.scrollTop, 0)") }
func wheel(at p: CGPoint, events: Int, by dy: CGFloat) {
    for _ in 0..<events {
        _ = Mouse.scroll(by: CGVector(dx: 0, dy: dy), at: p, to: target)
        Thread.sleep(forTimeInterval: 0.016)
    }
    Thread.sleep(forTimeInterval: 0.4)
}
/// 대화를 o20 이 화면 가운데에 오게 두고 상자들을 처음으로
func arrange() {
    _ = js("""
    (() => { document.querySelectorAll('.out,.code').forEach(e => e.scrollTop = 0); side.scrollTop = 0;
      const o = document.getElementById('o20'); main.scrollTop = 0;
      const r = o.getBoundingClientRect(); main.scrollTop = r.top + r.height / 2 - innerHeight / 2; return 1; })()
    """)
    Thread.sleep(forTimeInterval: 0.3)
}

// 1. 가운데(예전 방식)
arrange()
let center = CGPoint(x: area.midX, y: area.midY)
let centerID = idAt(center)
check(centerID.hasPrefix("o"), "대화 가운데에 OUT 상자가 옴 (\(centerID))")
let top0 = num("main.scrollTop")
wheel(at: center, events: 12, by: 30)
let centerMain = num("main.scrollTop") - top0, centerInner = innerSum(".out")
check(centerInner > 0, String(format: "예전 방식(가운데로 360px): 대화 %.0fpx · OUT 상자 %.0fpx 움직임 — 문제 재현", centerMain, centerInner))

// 2. 빈 띠
arrange()
let t = CACurrentMediaTime()
let spot = shown { WheelSpot.find(pid: pid, area: area) }
let ms = (CACurrentMediaTime() - t) * 1000
guard let spot else { fail("휠 자리를 찾지 못함 (창이 다른 창에 가려졌나?)") }
let sideLeft = area.minX + area.width * 0.7
check(spot.empty && idAt(spot.point) == "main" && spot.point.x < sideLeft,
      String(format: "빈 띠 (%.0f,%.0f) 는 대화 상자 자신 (%@, %.0fms)", spot.point.x, spot.point.y, idAt(spot.point), ms))
let top1 = num("main.scrollTop")
wheel(at: spot.point, events: 80, by: 30)
let spotMain = num("main.scrollTop") - top1, spotInner = innerSum(".out")
check(spotMain >= 2000 && spotInner == 0,
      String(format: "빈 띠로 2400px: 대화 %.0fpx · OUT 상자 %.0fpx (지나간 OUT 상자 30개쯤)", spotMain, spotInner))

// 3. 옆 창(줄 안에 들여 쓴 코드 상자): 영역을 옆 창으로
arrange()
let sideRect = CGRect(x: sideLeft, y: area.minY, width: area.maxX - sideLeft, height: area.height)
if let s2 = shown({ WheelSpot.find(pid: pid, area: sideRect) }) {
    let id = idAt(s2.point)
    wheel(at: s2.point, events: 40, by: 30)
    let sMain = num("side.scrollTop"), sInner = innerSum(".code")
    check(sMain >= 900 && sInner == 0 && !id.hasPrefix("c"),
          String(format: "옆 창 %@ (%.0f,%.0f, 맞은 것 %@): 옆 창 %.0fpx · 코드 상자 %.0fpx", s2.empty ? "빈 띠" : "줄 끝",
                 s2.point.x, s2.point.y, id, sMain, sInner))
} else {
    check(false, "옆 창의 휠 자리를 찾지 못함")
}

/// AX 로 본 p 의 맞은 요소와 조상들(역할/하위 역할#DOM id) — 실패할 때 무엇을 맞혔는지 보려고
func axChain(_ p: CGPoint) -> String {
    guard var el = AX.element(at: p, in: app) else { return "없음" }
    var parts: [String] = []
    for _ in 0..<6 {
        let v = AX.multi(el, [kAXRoleAttribute, kAXSubroleAttribute, "AXDOMIdentifier", kAXParentAttribute])
        let id = AX.string(v[2]) ?? ""
        parts.append("\(AX.string(v[0]) ?? "?")\(AX.string(v[1]).map { "/" + $0 } ?? "")\(id.isEmpty ? "" : "#" + id)")
        guard let parent = AX.element(v[3]) else { break }
        el = parent
    }
    return parts.joined(separator: " ← ")
}
/// 키를 한 번씩 누르는 것처럼: 휠 events 개를 보내고, Chromium 이 휠을 한 상자에 묶어 두는 시간(0.5초)보다 길게 쉰다
func presses(at p: CGPoint, _ n: Int, events: Int, by dy: CGFloat) {
    for _ in 0..<n {
        wheel(at: p, events: events, by: dy)
        Thread.sleep(forTimeInterval: 0.25)
    }
}
func spotText(_ s: WheelSpot?) -> String {
    guard let s else { return "없음(가운데로)" }
    let id = AX.string(AX.copy(s.scroller, "AXDOMIdentifier")) ?? ""
    return String(format: "%@ (%.0f,%.0f) 상자 %@ · 맞은 것 %@", s.empty ? "빈 띠" : "줄 끝", s.point.x, s.point.y,
                  id.isEmpty ? (s.scrollerClasses.first ?? "-") : "#" + id, idAt(s.point))
}

// 4. 화면 반을 넘는 긴 메시지가 가운데일 때 찾은 자리: 그 메시지 가장자리면 다른 메시지의 OUT 상자가 지나가며 휠을 가로챈다.
//    j 를 여러 번 누르듯 끊어서 보낸다(누를 때마다 Chromium 이 그 순간 자리의 상자에 휠을 묶는다).
_ = js("""
(() => { document.querySelectorAll('.out,.code').forEach(e => e.scrollTop = 0); side.scrollTop = 0; main.scrollTop = 0;
  const r = document.getElementById('long').getBoundingClientRect();
  main.scrollTop = r.top + r.height / 2 - innerHeight / 2; return 1; })()
""")
Thread.sleep(forTimeInterval: 0.3)
check(idAt(center) == "long", "가운데에 긴 메시지가 옴 (\(idAt(center)))")
let s4 = shown { WheelSpot.find(pid: pid, area: area) }
print("    긴 메시지: \(spotText(s4))")
let top4 = num("main.scrollTop")
// 누르는 길이를 조금씩 달리한다: 같은 길이면 메시지 간격과 맞물려 늘 같은 자리(OUT 상자 밖)에서 누르게 된다
for (k, n) in [8, 5, 7, 6, 9, 5, 8, 7, 6, 9, 5, 7].enumerated() {
    let before = idAt(s4?.point ?? center)
    wheel(at: s4?.point ?? center, events: n, by: 30)
    Thread.sleep(forTimeInterval: 0.25)
    if ProcessInfo.processInfo.environment["NW_DEBUG"] != nil { print("      누름 \(k): 시작 자리 \(before)") }
}
let long4 = num("main.scrollTop") - top4, inner4 = innerSum(".out")
check(long4 >= 2300 && inner4 == 0,
      String(format: "긴 메시지 뒤 j 12번(2460px): 대화 %.0fpx · OUT 상자 %.0fpx", long4, inner4))

// 5. VS Code 툴팁처럼 대화 가운데를 덮고 영역(대화 칸) 밖까지 나간 떠 있는 상자(role=tooltip, 스크롤됨)
arrange()
_ = js("document.getElementById('tip').style.display = 'block'; document.getElementById('tip').scrollTop = 0; 1")
Thread.sleep(forTimeInterval: 0.3)
let chat = CGRect(x: area.minX, y: area.minY, width: area.width * 0.7, height: area.height)
let chatCenter = CGPoint(x: chat.midX, y: chat.midY)
let (chain5, s5) = shown { (axChain(chatCenter), WheelSpot.find(pid: pid, area: chat)) }
print("    툴팁 가운데 AX: \(chain5)")
print("    툴팁: \(spotText(s5))")
let top5 = num("main.scrollTop")
wheel(at: s5?.point ?? chatCenter, events: 40, by: 30)
let main5 = num("main.scrollTop") - top5, tip5 = num("document.getElementById('tip').scrollTop")
check(main5 >= 1000 && tip5 == 0, String(format: "툴팁이 덮은 대화 칸에 1200px: 대화 %.0fpx · 툴팁 %.0fpx", main5, tip5))
_ = js("document.getElementById('tip').style.display = 'none'; 1")

// 6. Claude Code 대화 상자처럼 페이지 전체를 덮는 덮개 + 안에 내용만 스크롤되는 대화 상자(role=dialog, aria-modal)
arrange()
_ = js("document.getElementById('veil').style.display = 'flex'; document.getElementById('dlgBody').scrollTop = 0; 1")
Thread.sleep(forTimeInterval: 0.3)
let (chain6, s6) = shown { (axChain(center), WheelSpot.find(pid: pid, area: area)) }
print("    대화 상자 가운데 AX: \(chain6)")
print("    대화 상자: \(spotText(s6))")
let top6 = num("main.scrollTop")
wheel(at: s6?.point ?? center, events: 20, by: 30)
let body6 = num("document.getElementById('dlgBody').scrollTop"), main6 = num("main.scrollTop") - top6
check(body6 >= 300 && main6 == 0, String(format: "대화 상자가 떠 있을 때 600px: 대화 상자 내용 %.0fpx · 뒤 대화 %.0fpx", body6, main6))
_ = js("document.getElementById('veil').style.display = 'none'; 1")

chrome.terminate()
print(failures == 0 ? "모두 통과" : "실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
