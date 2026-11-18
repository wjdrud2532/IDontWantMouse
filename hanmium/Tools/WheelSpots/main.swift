// 실행 중인 앱의 스크롤 영역마다 휠을 보낼 자리(WheelSpot)를 보여 준다. 키·휠을 보내지 않고 AX 만 읽는다.
// Tools/wheel-spots.sh [번들 ID …] (없으면 앞 앱). 창이 다른 창에 가려져 있거나 다른 화면(Space)에 있으면 AX 가 그 자리의
// 요소를 알려 주지 않아 찾지 못한다.
import AppKit

let ids = Array(CommandLine.arguments.dropFirst())
let apps: [NSRunningApplication] = ids.isEmpty ? [NSWorkspace.shared.frontmostApplication!]
    : ids.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
let r = { (f: CGRect) in "(\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)))" }

func head(_ pid: pid_t, _ p: CGPoint) -> String {
    guard var el = AX.element(at: p, in: AXUIElementCreateApplication(pid)) else { return "없음" }
    var parts: [String] = []
    for _ in 0..<4 {
        let v = AX.multi(el, [kAXRoleAttribute, "AXDOMClassList", kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute])
        let cls = ((v[1] as? [String]) ?? []).first ?? ""
        let f = AX.point(v[2]).flatMap { o in AX.size(v[3]).map { CGRect(origin: o, size: $0) } } ?? .zero
        parts.append("\(AX.string(v[0]) ?? "?")\(cls.isEmpty ? "" : "." + cls) \(r(f))")
        guard let parent = AX.element(v[4]) else { break }
        el = parent
    }
    return parts.joined(separator: " ← ")
}

for app in apps {
    let snap = TreeBuilder.forFrontmost(app).scrollSnapshot()
    print("[\(app.localizedName ?? "?")] 영역 \(snap.areas.count)개")
    for (i, a) in snap.areas.enumerated() {
        let f = a.area.visibleFrame
        print("  영역 \(i) \(a.area.role) \(r(f))")
        print("    가운데: \(head(app.processIdentifier, CGPoint(x: f.midX, y: f.midY)))")
        let t = CACurrentMediaTime()
        if let s = WheelSpot.find(pid: app.processIdentifier, area: f, element: a.area.ref) {
            print(String(format: "    휠 자리: %@ (%d,%d) · 스크롤 상자 %@ %@ · %.0fms", s.empty ? "빈 띠" : "줄 끝",
                         Int(s.point.x), Int(s.point.y), s.scrollerClasses.first ?? "-", r(s.scrollerFrame),
                         (CACurrentMediaTime() - t) * 1000))
            print("    그 자리: \(head(app.processIdentifier, s.point))")
        } else {
            print(String(format: "    휠 자리: 없음 (가운데로) · %.0fms", (CACurrentMediaTime() - t) * 1000))
        }
    }
}
