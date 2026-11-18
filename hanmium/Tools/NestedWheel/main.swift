// 스크롤 모드 휠 자리(WheelSpot) 시험. Tools/nested-wheel.sh 로 돌린다.
// 시험용 Chrome(따로 쓰는 프로필, 앞으로 가져오지 않음)으로 Tools/NestedWheel/conversation.html 을 열고, 스크롤 모드처럼
// 창에 직접 휠을 보낸다(커서를 옮기지 않음). 대화 가운데에 OUT 상자가 오게 해 두고:
//   1. 예전처럼 가운데로 보내면 OUT 상자가 움직이는지(문제 재현)
//   2. WheelSpot 이 고른 빈 띠로 길게 보내면 대화만 움직이고 지나가는 OUT 상자는 하나도 안 움직이는지
//   3. 옆 창(줄 안에 작은 코드 상자)도 같은지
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
var ready = false
for _ in 0..<50 {
    Thread.sleep(forTimeInterval: 0.2)
    if js("document.readyState === 'complete' && !!document.getElementById('c39') ? 'yes' : 'no'") == "yes" { ready = true; break }
}
guard ready else { fail("페이지를 열지 못함 (Apple Events 의 JavaScript 허용?)") }

let app = AXUIElementCreateApplication(pid)
_ = AXEnabler.enable(app: app, pid: pid, bundleID: chrome.bundleIdentifier)
// 웹 영역(페이지)의 화면 틀과 창
var web: (ref: AXUIElement, frame: CGRect)?
var windowRef: AXUIElement?
for _ in 0..<30 where web == nil {
    Thread.sleep(forTimeInterval: 0.2)
    for w in AX.elements(AX.copy(app, kAXWindowsAttribute)) {
        var queue = [w]
        var n = 0
        while !queue.isEmpty, n < 400, web == nil {
            let e = queue.removeFirst()
            n += 1
            let v = AX.multi(e, [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
            if AX.string(v[0]) == "AXWebArea", let o = AX.point(v[1]), let s = AX.size(v[2]), s.width > 500 {
                web = (e, CGRect(origin: o, size: s))
                windowRef = w
            }
            queue += AX.elements(v[3])
        }
    }
}
guard let web, let windowRef, let windowID = AX.windowID(windowRef),
      let wo = AX.point(AX.copy(windowRef, kAXPositionAttribute)) else { fail("페이지의 AX 웹 영역을 찾지 못함") }
let area = web.frame
let target = Mouse.Target(pid: pid, window: windowID, windowOrigin: wo)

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
let spot = WheelSpot.find(pid: pid, area: area)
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
if let s2 = WheelSpot.find(pid: pid, area: sideRect) {
    let id = idAt(s2.point)
    wheel(at: s2.point, events: 40, by: 30)
    let sMain = num("side.scrollTop"), sInner = innerSum(".code")
    check(sMain >= 900 && sInner == 0 && !id.hasPrefix("c"),
          String(format: "옆 창 %@ (%.0f,%.0f, 맞은 것 %@): 옆 창 %.0fpx · 코드 상자 %.0fpx", s2.empty ? "빈 띠" : "줄 끝",
                 s2.point.x, s2.point.y, id, sMain, sInner))
} else {
    check(false, "옆 창의 휠 자리를 찾지 못함")
}

chrome.terminate()
print(failures == 0 ? "모두 통과" : "실패 \(failures)개")
exit(failures == 0 ? 0 : 1)
