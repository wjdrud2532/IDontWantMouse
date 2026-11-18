import AppKit

/// Chrome 페이지 안의 클릭 대상은 페이지에 직접 물어서 Vimium 의 링크 힌트와 같은 규칙으로 찾는다.
///
/// 왜 접근성(AX)이 아니라 페이지인가: 접근성은 "무엇이 누를 수 있는가"와 "어디가 보이는가"를 페이지만큼 알지 못한다.
/// - 키보드로 옮겨 다니려고 tabindex 를 단 칸(GitHub 변경 화면의 줄 칸 815×24)을 대상으로 주고, 정작 그 안의 펼치기 단추는 빠졌다.
/// - 화면에서 숨긴 링크(clip 1px)를 원래 크기로 주고, 클릭 처리기만 단 카드는 검색에 걸리지 않는다.
/// - GeekNews 처럼 html·body 에 `height: 100%` 와 `overflow-x: clip` 이 있는 페이지는 아래로 스크롤하면 Chrome(157)이 모든 요소의
///   위치를 웹 영역 맨 위 높이 1px 로 준다.
/// 그때마다 접근성 결과에 규칙을 덧대 왔는데, Vimium(link_hints.js `getLocalHintsForElement`·`getLocalHints`)이 오래 다듬어 온
/// 규칙을 그대로 쓰는 것이 맞다:
/// - 누를 수 있는 것: a·button·select·textarea·input(숨김·비활성·읽기 전용 빼고)·summary·object·embed, onclick, 누르는 role,
///   contenteditable, 입력칸이 따로 대상이 아닌 label. aria-disabled 는 뺀다.
/// - tabindex 만 단 것은 대상이 아니다(키보드 이동용 칸·스크롤 상자).
/// - 약한 표시(클래스 이름에 button·btn, span, Google 의 jsaction click, 그리고 Hanmium 이 더한 손가락 포인터 상자)는 안에 누를
///   것이 있거나 누를 것 안에 있으면 버린다. (Vimium 은 jsaction 을 확실한 표시로 보지만 Google 은 검색창을 감싼 상자·AI 개요 본문
///   같은 데도 달아서 같은 자리에 라벨이 겹쳤다.)
/// - 보이는 자리: 처음 보이는 조각(여러 줄로 접힌 링크는 첫 줄), 화면·스크롤 상자에 잘린 만큼. 화면에서 숨긴 것(visibility,
///   clip, clip-path, 투명 — 조상의 투명까지)은 뺀다. 다만 꾸민 단추 위에 투명하게 겹쳐 둔 진짜 입력칸은 대상이다(Vimium 도 투명은 보지 않는다).
/// - 겹침: 뒤(위에 그려지는 자손)부터, 이미 받은 안쪽 대상 자리를 빼고 남은 곳의 정가운데에 실제로 그 요소가 있는지
///   elementFromPoint 로 본다. 아니면 다른 점을 보고, 어디에도 없으면(가려짐) 뺀다. 안쪽 대상이 틀을 거의 다 덮으면 바깥 것 하나만.
/// Hanmium 이 다른 점: 라벨과 누르는 자리는 그 점(정가운데, 사용자 요청), 제목(h1–h6)을 품은 링크(검색 결과)는 제목에.
/// 다른 출처 iframe 안은 페이지 스크립트가 못 보므로 그 자리만 알려 주고 접근성 것을 쓴다.
///
/// 좌표: 페이지 좌표(CSS px)에 웹 영역 너비 ÷ innerWidth 를 곱하고 웹 영역 위치를 더한다 — 확대 비율이 몇이든 맞는다.
/// 필요한 것: Chrome 의 "보기 › 개발자 정보 › Apple Events 의 JavaScript 허용", 그리고 처음 한 번 macOS 의 "Hanmium 이
/// Chrome 을 제어" 허락. 안 되면(꺼짐, chrome:// 페이지 등) 접근성 것을 쓴다.
enum ChromeJS {
    /// 페이지에서 찾은 것: 클릭 대상, 그리고 페이지 스크립트가 들여다볼 수 없는 다른 출처 iframe 자리(화면 좌표)
    struct Page {
        var targets: [Target]
        var foreignFrames: [CGRect]
        /// 페이지 안에서 걸린 시간·훑은 요소 수(로그용)
        var milliseconds = 0
        var scanned = 0
    }

    struct Target {
        /// 보이는 틀(검색 모드의 테두리)
        let rect: CGRect
        /// 라벨을 그리고 누르는 자리: 그 요소가 실제로 있는 곳
        let point: CGPoint
        let title: String
        let role: String
    }

    enum Failure: Error {
        /// Chrome 의 "Apple Events 의 JavaScript 허용"이 꺼짐
        case disabled
        case failed(String)
    }

    /// 결과: {w, h, t: [[x, y, w, h, 누를 x, 누를 y, 글, 태그, role, input type]], foreign: [[x, y, w, h]], ms, n}
    static let script = #"""
    (() => {
      const started = performance.now();
      const ROLES = new Set(['button', 'tab', 'link', 'checkbox', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'radio',
        'textbox', 'switch', 'option', 'treeitem', 'combobox', 'searchbox', 'slider', 'spinbutton']);
      const POINTER_TAGS = new Set(['DIV', 'LI', 'ARTICLE', 'SECTION', 'FIGURE', 'IMG', 'SPAN', 'TD', 'TR', 'DD', 'DT', 'P']);
      const vw = innerWidth, vh = innerHeight, out = [], foreign = [];
      let scanned = 0;
      const inter = (a, b) => {
        const l = Math.max(a.l, b.l), t = Math.max(a.t, b.t), r = Math.min(a.r, b.r), bt = Math.min(a.b, b.b);
        return r - l >= 3 && bt - t >= 3 ? { l, t, r, b: bt } : null;
      };
      const box = (r) => ({ l: r.left, t: r.top, r: r.right, b: r.bottom });
      const subtract = (a, b) => {
        const i = inter(a, b);
        if (!i) return [a];
        return [{ l: a.l, t: a.t, r: a.r, b: i.t }, { l: a.l, t: i.b, r: a.r, b: a.b },
          { l: a.l, t: i.t, r: i.l, b: i.b }, { l: i.r, t: i.t, r: a.r, b: i.b }]
          .filter((p) => p.r - p.l >= 3 && p.b - p.t >= 3);
      };
      const area = (p) => (p.r - p.l) * (p.b - p.t);
      const up = (n) => n.parentElement || (n.parentNode && n.parentNode.host) || null;
      const FORM = new Set(['INPUT', 'SELECT', 'TEXTAREA', 'BUTTON']);
      const invisible = (el, st) => {
        if (st.visibility !== 'visible' || (st.clip && st.clip !== 'auto') || /inset\((50|100)%/.test(st.clipPath)) return true;
        // 꾸민 단추 위에 투명하게 겹쳐 둔 진짜 입력칸(위키백과 메뉴 단추의 체크박스, 파일 올리기)은 눌리는 그것이다: 자기 투명은 보지 않는다
        if (st.display === 'contents') return false;  // 상자가 없어 checkVisibility 가 늘 거짓이다(자식이 보이는 링크)
        const form = FORM.has(el.tagName) && +st.opacity === 0;
        if (!el.checkVisibility) return +st.opacity === 0 && !form;
        if (form) { const p = up(el); return !!p && !!p.checkVisibility && !p.checkVisibility({ opacityProperty: true }); }
        return !el.checkVisibility({ opacityProperty: true, visibilityProperty: true });
      };
      // 0 아님, 1 누를 수 있음, 2 약한 표시(안에 누를 것이 있으면 버림), 3 label
      const kind = (el, tag) => {
        const disabled = el.getAttribute('aria-disabled');
        if (disabled === '' || disabled === 'true') return 0;
        let sure = el.hasAttribute('onclick');
        if (!sure) { const role = el.getAttribute('role'); sure = !!role && ROLES.has(role.toLowerCase()); }
        if (!sure) {
          const ce = el.getAttribute('contenteditable');
          sure = ce !== null && ['', 'true', 'contenteditable', 'plaintext-only'].includes(ce.toLowerCase());
        }
        // Google 의 jsaction click: Google 은 입력칸을 감싼 상자·본문 강조 같은 데도 달아서 약한 표시로 본다
        let weak = false;
        if (!sure && el.hasAttribute('jsaction')) {
          for (const rule of el.getAttribute('jsaction').split(';')) {
            const parts = rule.trim().split(':');
            if (parts.length < 1 || parts.length > 2) continue;
            const [type, handler] = parts.length === 1 ? ['click', parts[0]] : parts;
            const [ns, name] = handler.trim().split('.');
            if (type === 'click' && !['none', '_'].includes(ns) && name !== '_') { weak = true; break; }
          }
        }
        switch (tag) {
          case 'A': case 'SUMMARY': case 'OBJECT': case 'EMBED': sure = true; break;
          case 'TEXTAREA': sure ||= !el.disabled && !el.readOnly; break;
          case 'INPUT': sure ||= !(el.type === 'hidden' || el.disabled || el.readOnly); break;
          case 'BUTTON': case 'SELECT': sure ||= !el.disabled; break;
          case 'LABEL': if (!sure && el.control && !el.control.disabled) return 3; break;
          case 'IMG': sure ||= ['zoom-in', 'zoom-out'].includes(el.style.cursor); break;
        }
        if (sure) return tag === 'SPAN' ? 2 : 1;
        const cls = (el.getAttribute('class') || '').toLowerCase();
        return weak || cls.includes('button') || cls.includes('btn') ? 2 : 0;
      };
      // Vimium getVisibleClientRect: 처음 보이는 조각. 크기가 없으면(띄운 자식만 품은 링크, display: contents) 자식에서.
      const visibleRect = (el, view) => {
        const rects = el.getClientRects();
        if (rects.length === 0 && el.children.length && getComputedStyle(el).display === 'contents') {
          for (const child of el.children) { const r = visibleRect(child, view); if (r) return r; }
          return null;
        }
        for (const cr of rects) {
          if (cr.width === 0 || cr.height === 0) {
            for (const child of el.children) {
              const cs = getComputedStyle(child);
              if (cs.float === 'none' && !['absolute', 'fixed'].includes(cs.position)) continue;
              const r = visibleRect(child, view);
              if (r) return r;
            }
            continue;
          }
          const r = inter(box(cr), view);
          if (r) return r;
        }
        return null;
      };
      // 스크롤 상자·overflow 로 잘리는 조상들의 보이는 범위(조상마다 한 번)
      const clips = new Map();
      const clipOf = (el, view) => {
        const parent = up(el);
        if (!parent || parent === document.documentElement || parent === document.body) return view;
        if (clips.has(parent)) return clips.get(parent);
        let c = clipOf(parent, view);
        const st = getComputedStyle(parent);
        if (st.position === 'fixed') c = view;
        if (c && (st.overflowX !== 'visible' || st.overflowY !== 'visible')) c = inter(c, box(parent.getBoundingClientRect()));
        clips.set(parent, c);
        return c;
      };
      const scan = (doc, ox, oy, view) => {
        const all = [];
        const collect = (root) => {
          for (const el of root.querySelectorAll('*')) { all.push(el); if (el.shadowRoot) collect(el.shadowRoot); }
        };
        collect(doc);
        scanned += all.length;
        const cands = [], isCand = new Map();
        for (const el of all) {
          const tag = el.tagName;
          if (tag === 'IFRAME' || tag === 'FRAME') {
            const r = visibleRect(el, view);
            if (!r) continue;
            let inner = null;
            try { inner = el.contentDocument; } catch (e) { inner = null; }
            if (inner && inner.documentElement) {
              const b = el.getBoundingClientRect(), dx = b.left + el.clientLeft, dy = b.top + el.clientTop;
              scan(inner, ox + dx, oy + dy, { l: r.l - dx, t: r.t - dy, r: r.r - dx, b: r.b - dy });
            } else {
              foreign.push([ox + r.l, oy + r.t, r.r - r.l, r.b - r.t]);
            }
            continue;
          }
          let k = kind(el, tag);
          // 클릭 처리기만 단 상자(React 카드 등): 손가락 포인터인 가장 바깥 것. Vimium 에는 없고 Hanmium 이 더함.
          if (k === 0 && POINTER_TAGS.has(tag) && getComputedStyle(el).cursor === 'pointer') {
            const parent = el.parentElement;
            if (!parent || getComputedStyle(parent).cursor !== 'pointer') {
              const r = el.getBoundingClientRect();
              if (r.width >= 8 && r.height >= 8 && r.width * r.height <= vw * vh / 2) k = 2;
            }
          }
          if (k === 0) continue;
          const r = visibleRect(el, view);
          if (!r) continue;
          const st = getComputedStyle(el);
          if (invisible(el, st) || st.pointerEvents === 'none') continue;
          const c = { el, tag, k, rect: r, ok: true };
          cands.push(c);
          isCand.set(el, c);
        }
        for (const c of cands) if (c.k === 3 && isCand.has(c.el.control)) c.ok = false;
        for (const c of cands) {
          for (let p = up(c.el); p; p = up(p)) {
            const a = isCand.get(p);
            if (!a) continue;
            if (a.k === 2) a.ok = false;
            if (c.k === 2 && a.k !== 2) c.ok = false;
          }
        }
        const accepted = new Set(), picked = [];
        const owns = (el, hit) => {
          for (let n = hit; n; n = up(n)) { if (n === el) return true; if (accepted.has(n)) return false; }
          return false;
        };
        const TRIES = [[0.5, 0.5], [0.25, 0.5], [0.75, 0.5], [0.5, 0.25], [0.5, 0.75], [0.1, 0.1], [0.9, 0.9], [0.1, 0.9], [0.9, 0.1]];
        for (let i = cands.length - 1; i >= 0; i--) {
          const c = cands[i];
          if (!c.ok) continue;
          let rect = c.rect;
          const clip = clipOf(c.el, view);
          if (clip) rect = inter(rect, clip) || rect;
          if (c.tag === 'A') {
            const h = c.el.querySelector('h1, h2, h3, h4, h5, h6, [role=heading]');
            const hr = h && visibleRect(h, view);
            if (hr) rect = hr;
          }
          const inner = picked.filter((p) => !p.gone && c.el.contains(p.el));
          // 안쪽 대상이 이 틀을 거의 다(80%) 덮으면 같은 것을 두 번 다는 셈이라 바깥 것 하나만
          const same = inner.find((p) => { const i = inter(p.rect, rect); return i && area(i) >= 0.8 * area(rect); });
          if (same) { same.gone = true; accepted.delete(same.el); }
          let pieces = [rect];
          for (const p of inner) if (!p.gone) pieces = pieces.flatMap((q) => subtract(q, p.rect));
          pieces.sort((a, b) => area(b) - area(a));
          const root = c.el.getRootNode();
          const at = (x, y) => (root.elementFromPoint ? root : doc).elementFromPoint(x, y);
          let point = null;
          for (const p of pieces.slice(0, 4)) {
            for (const [fx, fy] of TRIES) {
              const x = p.l + (p.r - p.l) * fx, y = p.t + (p.b - p.t) * fy;
              if (owns(c.el, at(x, y))) { point = [x, y]; break; }
            }
            if (point) break;
          }
          if (!point) { if (same) { same.gone = false; accepted.add(same.el); } continue; }
          c.rect = rect;
          c.point = point;
          picked.push(c);
          accepted.add(c.el);
        }
        for (const c of picked.reverse()) {
          if (c.gone) continue;
          const el = c.el;
          const check = el.tagName === 'INPUT' && ['checkbox', 'radio'].includes(el.type);
          const text = (el.innerText || (el.labels && el.labels[0] && el.labels[0].innerText) || el.getAttribute('aria-label')
            || (check ? el.parentElement && el.parentElement.innerText : el.value) || el.title || el.getAttribute('placeholder')
            || el.getAttribute('alt') || '').trim().replace(/\s+/g, ' ').slice(0, 80);
          let role = (el.getAttribute('role') || '').toLowerCase();
          if (!role && el.isContentEditable && el.hasAttribute('contenteditable')) role = 'textbox';
          out.push([ox + c.rect.l, oy + c.rect.t, c.rect.r - c.rect.l, c.rect.b - c.rect.t, ox + c.point[0], oy + c.point[1],
            text, el.tagName, role, (el.getAttribute('type') || '').toLowerCase()]);
        }
      };
      scan(document, 0, 0, { l: 0, t: 0, r: vw, b: vh });
      return JSON.stringify({ w: vw, h: vh, t: out, foreign, ms: Math.round(performance.now() - started), n: scanned });
    })()
    """#

    /// 페이지 태그·role 을 접근성 역할로(입력칸이면 누른 뒤 스크롤 모드로 돌아가지 않는 등 역할을 보는 곳이 있다)
    static func axRole(tag: String, role: String, type: String) -> String {
        switch role {
        case "link": return "AXLink"
        case "textbox", "searchbox": return "AXTextField"
        case "combobox": return "AXComboBox"
        case "checkbox", "switch", "menuitemcheckbox": return "AXCheckBox"
        case "radio", "tab", "menuitemradio": return "AXRadioButton"
        case "slider": return "AXSlider"
        case "button", "menuitem", "option", "treeitem", "spinbutton": return "AXButton"
        default: break
        }
        switch tag {
        case "A": return "AXLink"
        case "TEXTAREA": return "AXTextArea"
        case "SELECT": return "AXPopUpButton"
        case "INPUT":
            switch type {
            case "checkbox": return "AXCheckBox"
            case "radio": return "AXRadioButton"
            case "button", "submit", "reset", "image", "file", "color": return "AXButton"
            case "range": return "AXSlider"
            default: return "AXTextField"
            }
        default: return "AXButton"
        }
    }

    /// webArea: 웹 영역의 화면 위치(접근성, 이것은 맞다)
    static func targets(pid: pid_t, webArea: CGRect) -> Result<Page, Failure> {
        let data: Data
        switch run(pid: pid, javascript: script) {
        case .success(let text): data = Data(text.utf8)
        case .failure(let f): return .failure(f)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let width = json["w"] as? Double, width > 0, let list = json["t"] as? [[Any]] else {
            return .failure(.failed("결과를 읽지 못함"))
        }
        let scale = webArea.width / width
        func screen(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: webArea.minX + x * scale, y: webArea.minY + y * scale) }
        let targets: [Target] = list.compactMap { item in
            guard item.count >= 10, let x = item[0] as? Double, let y = item[1] as? Double, let w = item[2] as? Double,
                  let h = item[3] as? Double, let px = item[4] as? Double, let py = item[5] as? Double else { return nil }
            let rect = CGRect(origin: screen(x, y), size: CGSize(width: w * scale, height: h * scale)).intersection(webArea)
            let point = screen(px, py)
            guard !rect.isNull, rect.width >= 3, rect.height >= 3, webArea.contains(point) else { return nil }
            let role = axRole(tag: item[7] as? String ?? "", role: item[8] as? String ?? "", type: item[9] as? String ?? "")
            return Target(rect: rect, point: point, title: item[6] as? String ?? "", role: role)
        }
        let frames: [CGRect] = (json["foreign"] as? [[Double]] ?? []).compactMap { r in
            guard r.count == 4 else { return nil }
            return CGRect(origin: screen(r[0], r[1]), size: CGSize(width: r[2] * scale, height: r[3] * scale))
        }
        return .success(Page(targets: targets, foreignFrames: frames, milliseconds: json["ms"] as? Int ?? 0,
                             scanned: json["n"] as? Int ?? 0))
    }

    /// 앞 창의 지금 탭에서 자바스크립트를 돌린다. osascript 를 띄우지 않고 Apple Event 를 바로 보낸다(프로세스 띄우기·
    /// AppleScript 컴파일에 200ms 가 들었다). Chrome 사전: execute(CrSu/ExJa) ← active tab(acTa) of window 1, javascript(JvSc).
    /// 프로세스 번호로 보낸다: 같은 브라우저가 둘 떠 있으면(프로필을 따로 쓰는 시험용 Chrome 등) 이름으로는 어느 쪽에 갈지 모른다.
    static func run(pid: pid_t, javascript: String) -> Result<String, Failure> {
        func code(_ s: String) -> FourCharCode { s.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
        func specifier(want: FourCharCode, from: NSAppleEventDescriptor, form: FourCharCode,
                       data: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
            let record = NSAppleEventDescriptor.record()
            record.setDescriptor(NSAppleEventDescriptor(typeCode: want), forKeyword: AEKeyword(keyAEDesiredClass))
            record.setDescriptor(from, forKeyword: AEKeyword(keyAEContainer))
            record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
            record.setDescriptor(data, forKeyword: AEKeyword(keyAEKeyData))
            return record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? record
        }
        let window = specifier(want: code("cwin"), from: .null(), form: DescType(formAbsolutePosition),
                               data: NSAppleEventDescriptor(int32: 1))
        let tab = specifier(want: DescType(typeProperty), from: window, form: DescType(formPropertyID),
                            data: NSAppleEventDescriptor(typeCode: code("acTa")))
        let event = NSAppleEventDescriptor(eventClass: code("CrSu"), eventID: code("ExJa"),
                                           targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(tab, forKeyword: AEKeyword(keyDirectObject))
        event.setParam(NSAppleEventDescriptor(string: javascript), forKeyword: code("JvSc"))
        do {
            let reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 3)
            if let number = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, number != 0 {
                let message = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue ?? "\(number)"
                if message.contains("JavaScript") { return .failure(.disabled) }
                return .failure(.failed("\(number) \(message)"))
            }
            guard let text = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue else {
                return .failure(.failed("답이 비어 있음"))
            }
            return .success(text)
        } catch {
            // -1743: macOS 의 "Hanmium 이 Chrome 제어" 허락이 없음
            return .failure(.failed("\(error.localizedDescription) (\((error as NSError).code))"))
        }
    }
}
