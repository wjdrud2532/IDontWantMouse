// Chrome 페이지 대상 찾기(ChromeJS.script, Vimium 규칙) 시험. Tools/web-hints.sh 로 돌린다.
// 프로필을 따로 쓰는 시험용 Chrome 을 뒤에서(앞으로 가져오지 않고) 띄워 Tools/WebHints/hard.html 을 열고, 페이지 스크립트가
// 준 누를 자리마다 거기 실제로 있는 요소(가장 가까운 id)를 본다. 끝나면 띄운 그 Chrome(pid)만 끈다.
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let page = root.appendingPathComponent("Tools/WebHints/hard.html")
let profile = root.appendingPathComponent(".build/tools/chrome-profile")
try? FileManager.default.createDirectory(at: profile.appendingPathComponent("Default"), withIntermediateDirectories: true)
try! #"{"browser":{"allow_javascript_apple_events":true,"has_seen_welcome_page":true}}"#
    .write(to: profile.appendingPathComponent("Default/Preferences"), atomically: true, encoding: .utf8)

let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.createsNewApplicationInstance = true
config.arguments = ["--user-data-dir=\(profile.path)", "--no-first-run", "--no-default-browser-check",
                    "--window-size=1000,900", page.absoluteString]
var chrome: NSRunningApplication?
let opened = DispatchSemaphore(value: 0)
NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Google Chrome.app"), configuration: config) { app, error in
    chrome = app
    if let error { print("Chrome 을 띄우지 못함: \(error.localizedDescription)") }
    opened.signal()
}
opened.wait()
guard let chrome else { exit(2) }
defer { chrome.terminate() }
let pid = chrome.processIdentifier

func js(_ code: String) -> String? {
    if case .success(let s) = ChromeJS.run(pid: pid, javascript: code) { return s }
    return nil
}
// 페이지가 뜰 때까지
var ready = false
for _ in 0..<50 {
    Thread.sleep(forTimeInterval: 0.2)
    if js("document.readyState === 'complete' && !!document.getElementById('glink') ? 'yes' : 'no'") == "yes" { ready = true; break }
}
guard ready, let text = js(ChromeJS.script), let data = text.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = json["t"] as? [[Any]] else {
    print("페이지 스크립트를 돌리지 못함 (Apple Events 의 JavaScript 허용?)")
    chrome.terminate()
    exit(2)
}
// 누를 자리마다 거기 있는 요소의 가장 가까운 id
let points = list.map { "[\($0[4]),\($0[5])]" }.joined(separator: ",")
let hitsText = js("""
JSON.stringify([\(points)].map(([x, y]) => { let n = document.elementFromPoint(x, y);
  while (n && !n.id) n = n.parentElement; return n ? n.id : '-'; }))
""") ?? "[]"
let hits = (try? JSONSerialization.jsonObject(with: Data(hitsText.utf8)) as? [String]) ?? []
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "통과" : "실패")  \(what)")
    if !ok { failures += 1 }
}
let count = Dictionary(hits.map { ($0, 1) }, uniquingKeysWith: +)
let present: [(String, String)] = [
    ("hdr", "떠 있는 머리글의 링크"), ("hb", "떠 있는 머리글의 단추"),
    ("expand", "tabindex 칸 안의 단추(GitHub 변경 화면의 펼치기)"), ("ovcb", "꾸민 단추 위에 투명하게 겹친 체크박스(위키백과 메뉴)"),
    ("linkbtn", "단추를 품은 링크: 단추를 뺀 자리"), ("inner", "링크 안의 단추"), ("card1", "손가락 포인터만 단 카드"),
    ("c2link", "카드 안의 링크"), ("dc", "display: contents 링크"), ("spanlink", "span.btn 안의 링크"), ("s1", "스크롤 상자 안 보이는 링크"),
    ("wrap", "두 줄로 접힌 링크"), ("wrap2", "좁은 칸에서 접힌 링크"), ("same", "같은 출처 iframe 안의 링크"),
    ("host", "열린 shadow DOM 의 단추"), ("glink", "제목을 품은 링크(검색 결과)"),
]
for (id, what) in present { check(count[id] == 1, "\(what) — 라벨 \(count[id] ?? 0)개") }
check(count["samebtn", default: 0] + count["samelink", default: 0] == 1, "링크를 꽉 채운 단추: 라벨 하나")
let absent: [(String, String)] = [
    ("cell", "tabindex 만 단 칸"), ("cell2", "tabindex=-1 칸"), ("skip", "clip 으로 숨긴 바로 가기 링크"),
    ("hidbtn", "투명한 조상 안의 단추"), ("hoverbar", "투명한 상자"), ("s5", "스크롤 상자 밖으로 나간 링크"),
    ("card2", "링크를 품은 카드"), ("spanbtn", "링크를 품은 span.btn"),
]
for (id, what) in absent { check(count[id] == nil, "\(what) — 라벨 없어야 함") }
let outside = list.filter { t in
    guard let x = t[0] as? Double, let y = t[1] as? Double, let w = t[2] as? Double, let h = t[3] as? Double,
          let px = t[4] as? Double, let py = t[5] as? Double else { return true }
    return !CGRect(x: x, y: y, width: w, height: h).insetBy(dx: -1, dy: -1).contains(CGPoint(x: px, y: py))
}
check(outside.isEmpty, "라벨 자리가 모두 자기 틀 안 (\(outside.count)개 밖)")
// 제목을 품은 링크의 라벨은 제목 줄에
if let i = hits.firstIndex(of: "glink"), let py = list[i][5] as? Double,
   let hy = js("(() => { const r = document.querySelector('#glink h3').getBoundingClientRect(); return JSON.stringify([r.top, r.bottom]) })()"),
   let range = try? JSONSerialization.jsonObject(with: Data(hy.utf8)) as? [Double], range.count == 2 {
    check(py >= range[0] && py <= range[1], "검색 결과 링크의 라벨이 제목 줄에")
}
print("페이지 안 \(json["ms"] ?? "?")ms · 대상 \(list.count)개 · 실패 \(failures)개")
chrome.terminate()
exit(failures == 0 ? 0 : 1)
