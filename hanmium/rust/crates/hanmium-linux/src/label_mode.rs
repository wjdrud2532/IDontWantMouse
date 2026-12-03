//! 라벨 모드: 앞 창의 클릭 대상에 라벨을 띄우고, 친 글자로 골라 누른다. 마지막 글자를 Shift 와 함께 → 새 탭(가운데 클릭),
//! Ctrl → 오른쪽 클릭, Alt → 두 번 클릭 (맥판과 같은 뜻).

use crate::a11y::{A11y, Origin, Target};
use crate::evdev_keys;
use crate::shell::{self, Rect, ShellProxy, Window};
use hanmium_core::label_layout::{self as layout, Item};
use hanmium_core::labels;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::OnceLock;
use std::time::Instant;

pub type Res<T> = Result<T, Box<dyn std::error::Error + Send + Sync>>;

pub enum Step {
    Continue,
    Done,
    /// j·k: 스크롤 모드로 넘어가며 그 키를 누른 채로 (evdev 코드)
    ToScroll(u16),
    /// Shift+h·l·j·k: 앱에 보낼 단축키 (스크롤 모드와 같음, scroll_mode::shift_action)
    Send(Vec<(u16, bool)>),
    /// /: 찾은 대상 그대로 검색 모드로
    ToSearch,
}

pub struct LabelMode {
    targets: Vec<Target>,
    names: Vec<String>,
    typed: String,
    window: Rect,
    monitors: Vec<Rect>,
    metrics: &'static Metrics,
    noted: bool,
}

/// 라벨 크기(확장의 LabelMetrics 로 한 번 잰다): 폭 = pad + 글자 폭의 합을 올린 것 + 1 (글자 쌍 간격 여유)
pub struct Metrics {
    pad: f64,
    height: f64,
    advance: HashMap<char, f64>,
}

impl Metrics {
    fn size(&self, text: &str) -> (f64, f64) {
        let w: f64 = text.chars().map(|c| self.advance.get(&c).copied().unwrap_or(10.0)).sum();
        ((self.pad + w).ceil() + 1.0, self.height)
    }
}

static METRICS: OnceLock<Metrics> = OnceLock::new();

/// 라벨 크기. 처음 한 번 확장에 묻는다(글꼴은 셸 테마라 데몬이 직접 재지 못한다). 확장이 못 재면 어림값.
async fn metrics(shell: &ShellProxy<'_>) -> &'static Metrics {
    if let Some(m) = METRICS.get() {
        return m;
    }
    let chars: String = ('A'..='Z').collect();
    let measured = shell.label_metrics(&chars).await.ok().and_then(|j| serde_json::from_str::<Value>(&j).ok()).and_then(|v| {
        let advance = v["advance"].as_object()?.iter()
            .filter_map(|(k, w)| Some((k.chars().next()?, w.as_f64()?)))
            .collect::<HashMap<_, _>>();
        Some(Metrics { pad: v["pad"].as_f64()?, height: v["height"].as_f64()?, advance })
    });
    let m = measured.unwrap_or_else(|| {
        eprintln!("라벨 크기를 재지 못해 어림값을 씀");
        Metrics { pad: 13.0, height: 22.0, advance: HashMap::new() }
    });
    METRICS.get_or_init(|| m)
}

/// 포커스가 있는 창, 없으면 맨 앞 창
pub async fn front_window(shell: &ShellProxy<'_>) -> Res<Window> {
    let list = shell::parse_windows(&shell.windows().await?);
    list.iter().find(|w| w.focused).or(list.first()).cloned().ok_or_else(|| "창이 없습니다".into())
}

pub async fn find_targets(shell: &ShellProxy<'_>, a: &A11y, origin: Origin) -> Res<(Window, Vec<Target>, usize)> {
    let window = front_window(shell).await?;
    let app = a.app_for_pid(window.pid).await.ok_or("이 창의 앱이 접근성 버스에 없습니다")?;
    let top = a.window_for(&app, &window).await.ok_or("앱에서 창을 찾지 못했습니다")?;
    a.wake(&[&app, &top]).await;
    let (mut targets, mut visited) = a.targets(&top, &window, origin).await;
    // 막 깨운 Chromium 은 창 아래를 채우는 데 잠깐 걸린다: 비어 있으면 조금씩 다시 본다(최대 1초)
    let started = Instant::now();
    while visited <= 3 && started.elapsed().as_millis() < 1000 {
        tokio::time::sleep(std::time::Duration::from_millis(40)).await;
        (targets, visited) = a.targets(&top, &window, origin).await;
    }
    if started.elapsed().as_millis() > 0 && visited > 3 && started.elapsed().as_millis() >= 40 {
        println!("접근성을 깨우고 {}ms 기다림", started.elapsed().as_millis());
    }
    Ok((window, targets, visited))
}

impl LabelMode {
    /// 대상을 찾아 라벨을 띄우고 키보드를 잡는다
    pub async fn open(shell: &ShellProxy<'_>, a: &A11y, origin: Origin, started: Instant) -> Res<LabelMode> {
        let (window, targets, visited) = find_targets(shell, a, origin).await?;
        let found = started.elapsed().as_millis();
        if targets.is_empty() {
            return Err(format!("[{}] 클릭 대상이 없습니다", window.title).into());
        }
        let alphabet = labels::alphabet(labels::DEFAULT_ALPHABET);
        let names = labels::make(targets.len(), &alphabet);
        let monitors = shell::parse_monitors(&shell.monitors().await.unwrap_or_default());
        let metrics = metrics(shell).await;
        let mut mode = LabelMode { targets, names, typed: String::new(), window: window.frame, monitors, metrics,
                                   noted: false };
        let spec = mode.overlay();
        let laid = started.elapsed().as_millis();
        shell.show_overlay(&spec).await?;
        let drawn = started.elapsed().as_millis();
        if !shell.grab(true).await? {
            shell.hide_overlay().await?;
            return Err("키보드를 잡지 못했습니다".into());
        }
        println!("라벨 모드 [{}]: 대상 {}개(노드 {visited}개) 찾기 {found}ms · 자리 {}ms · 그리기 {}ms · 띄움 {}ms", window.title,
                 mode.targets.len(), laid - found, drawn - laid, started.elapsed().as_millis());
        Ok(mode)
    }

    /// 라벨은 대상의 보이는 부분 가운데에 둔다(맥판과 같다). 다른 라벨의 글자를 가릴 만큼 겹친 라벨만 대상 위아래 빈 줄로
    /// 옮기고 선으로 잇는다(hanmium_core::label_layout, 맥판 LabelLayout). 모니터마다 따로 놓는다. 누르는 자리는 그대로다.
    fn overlay(&mut self) -> String {
        let typed = self.typed.chars().count();
        let screens: Vec<Rect> = if self.monitors.is_empty() { vec![self.window] } else { self.monitors.clone() };
        let mut labels: Vec<Value> = vec![];
        let mut leaders: Vec<Value> = vec![];
        let (mut crowded, mut moved, mut stuck) = (0, 0, 0);
        for screen in &screens {
            let bounds = screen.core();
            let mut shown = vec![];
            let mut items = vec![];
            for (i, t) in self.targets.iter().enumerate() {
                if !self.names[i].starts_with(&self.typed) {
                    continue;
                }
                let target = t.rect.clip(&self.window).core();
                let anchor = target.center();
                if !bounds.contains(anchor) {
                    continue;
                }
                let size = self.metrics.size(&self.names[i].to_uppercase());
                shown.push(i);
                items.push(Item { frame: layout::centered(size, anchor, &bounds), anchor, target });
            }
            let placed = layout::place(&items, &[], &bounds);
            (crowded, moved, stuck) = (crowded + placed.crowded, moved + placed.moved(), stuck + placed.stuck);
            for (n, &i) in shown.iter().enumerate() {
                let f = placed.frames[n];
                labels.push(json!({"x": f.x, "y": f.y, "w": f.w, "h": f.h, "text": self.names[i], "typed": typed}));
            }
            for (_, l) in &placed.leaders {
                leaders.push(json!([l.from.x, l.from.y, l.to.x, l.to.y]));
            }
        }
        // 처음 그릴 때 한 번, 펼쳤으면 남긴다
        if !self.noted && crowded > 0 {
            println!("라벨 펼치기: 글자를 가리던 라벨 {crowded}개 중 {moved}개를 옮김{}",
                     if stuck > 0 { format!(", 빈 자리가 없어 {stuck}개는 가운데 그대로") } else { String::new() });
        }
        self.noted = true;
        json!({ "labels": labels, "leaders": leaders }).to_string()
    }

    /// 확장이 보낸 키 하나(JSON). 고르거나 닫으면 Done.
    pub async fn key(&mut self, shell: &ShellProxy<'_>, a: &A11y, json: &str) -> Res<Step> {
        let info: Value = serde_json::from_str(json).unwrap_or(Value::Null);
        if info["pressed"] != Value::Bool(true) {
            return Ok(Step::Continue);
        }
        let code = info["keycode"].as_u64().unwrap_or(0).saturating_sub(8) as u16;
        // 모드 중에 라벨 단축키(Alt+Space)를 다시 누르면 닫는다 — 잡은 동안은 단축키가 확장 키 바인딩으로 가지 않는다
        let alt = info["state"].as_u64().unwrap_or(0) & (1 << 3) != 0;
        let ctrl = info["state"].as_u64().unwrap_or(0) & 4 != 0;
        let shift = info["state"].as_u64().unwrap_or(0) & 1 != 0;
        let name = evdev_keys::key(code).map(|k| k.name()).unwrap_or("");
        if shift && !alt && !ctrl && self.typed.is_empty() {
            if let Some(keys) = crate::scroll_mode::shift_action(name) {
                return Ok(Step::Send(keys));
            }
        }
        match evdev_keys::key(code).map(|k| k.name()) {
            Some("escape") => return self.close(shell).await,
            Some("spacebar") if alt => return self.close(shell).await,
            // 라벨에서 j·k: 스크롤 모드로 (라벨 글자로 쓰지 않는다)
            Some("j") | Some("k") if !alt && !ctrl && self.typed.is_empty() => {
                // 테두리만 지우고 키보드는 계속 잡아 둔다 (j 를 뗀 것이 스크롤 모드로 와야 스크롤이 멈춘다)
                shell.show_overlay("{}").await?;
                return Ok(Step::ToScroll(code));
            }
            Some("slash") if !alt && !ctrl && !shift && self.typed.is_empty() => return Ok(Step::ToSearch),
            Some("delete_or_backspace") => {
                self.typed.pop();
            }
            _ => {
                if let Some(c) = evdev_keys::char_of(code) {
                    self.typed.push(c);
                }
            }
        }
        let matching: Vec<usize> = (0..self.names.len()).filter(|&i| self.names[i].starts_with(&self.typed)).collect();
        if matching.is_empty() {
            self.typed.clear();
        } else if matching.len() == 1 && self.names[matching[0]] == self.typed {
            shell.hide_overlay().await?;
            let t = &self.targets[matching[0]];
            let how = press(shell, a, t, shift, ctrl, alt).await?;
            println!("고름 {}: {:?} {:?} ({how})", self.typed, t.role, t.name);
            return Ok(Step::Done);
        }
        shell.show_overlay(&self.overlay()).await?;
        Ok(Step::Continue)
    }

    /// 검색 모드로 넘길 대상
    pub fn into_targets(self) -> Vec<Target> {
        self.targets
    }

    pub async fn close(&mut self, shell: &ShellProxy<'_>) -> Res<Step> {
        shell.hide_overlay().await?;
        println!("닫음");
        Ok(Step::Done)
    }
}

/// 대상을 누른다 (라벨·검색 모드 같음). 수정키 없으면 접근성 동작(없으면 클릭), Shift 새 탭(가운데 클릭: 브라우저는 새 탭으로
/// 연다. 리눅스 Chrome 의 Shift-클릭은 새 창이라 쓰지 않는다), Ctrl 오른쪽 클릭, Alt 두 번 클릭.
pub async fn press(shell: &ShellProxy<'_>, a: &A11y, t: &Target, shift: bool, ctrl: bool, alt: bool) -> Res<&'static str> {
    if !shift && !ctrl && !alt && a.activate(t).await {
        return Ok("접근성 동작");
    }
    // 덮개가 사라진 뒤에 눌러야 포인터 포커스가 창으로 간다
    tokio::time::sleep(std::time::Duration::from_millis(40)).await;
    let (x, y) = t.rect.center();
    let button = if ctrl { 3 } else if shift { 2 } else { 1 };
    shell.click(x, y, button).await?;
    if alt {
        shell.click(x, y, button).await?;
    }
    Ok(if ctrl { "오른쪽 클릭" } else if shift { "가운데 클릭(새 탭)" } else if alt { "두 번 클릭" } else { "클릭" })
}
