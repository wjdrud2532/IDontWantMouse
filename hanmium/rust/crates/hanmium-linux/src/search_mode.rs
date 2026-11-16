//! 검색 모드: 앞 창의 클릭 대상을 글자로 찾아 누른다 (맥판 ClickMode 검색과 같다).
//!   글자 입력(확장의 St.Entry 라 입력기로 한글도) → 맞는 대상에 테두리(고른 것은 굵게)와 상태 줄 "i/n 이름".
//!   Tab·↓ 다음, Shift+Tab·↑ 이전, Return 누르기 (Shift+Return 새 탭, Ctrl+Return 오른쪽, Alt+Return 두 번: 맥판과 같은 뜻),
//!   Esc 닫기. 라벨 모드에서 / 로도 넘어온다(찾은 대상을 그대로 쓴다).

use crate::a11y::{A11y, Origin, Target};
use crate::label_mode::{find_targets, press, Res};
use crate::shell::ShellProxy;
use hanmium_core::search;
use serde_json::{json, Value};
use std::time::Instant;

pub enum SearchStep {
    Continue,
    Done,
}

pub struct SearchMode {
    targets: Vec<Target>,
    /// 대상마다 찾을 글자(이름·설명)
    texts: Vec<Vec<String>>,
    query: String,
    results: Vec<usize>,
    focused: usize,
}

const PLACEHOLDER: &str = "검색 · Return 누르기 · Tab 다음 · Esc 닫기";

// GDK 키 값
const KEY_ESCAPE: u64 = 0xff1b;
const KEY_TAB: u64 = 0xff09;
const KEY_LEFT_TAB: u64 = 0xfe20;
const KEY_UP: u64 = 0xff52;
const KEY_DOWN: u64 = 0xff54;
const KEY_RETURN: u64 = 0xff0d;
const KEY_KP_ENTER: u64 = 0xff8d;
const KEY_ISO_ENTER: u64 = 0xfe34;

impl SearchMode {
    /// 대상을 찾아 검색 칸을 띄우고 키보드를 잡는다
    pub async fn open(shell: &ShellProxy<'_>, a: &A11y, origin: Origin, started: Instant) -> Res<SearchMode> {
        let (window, targets, _) = find_targets(shell, a, origin).await?;
        if targets.is_empty() {
            return Err(format!("[{}] 클릭 대상이 없습니다", window.title).into());
        }
        let found = started.elapsed().as_millis();
        let mode = Self::start(shell, a, targets, true).await?;
        println!("검색 모드 [{}]: 대상 {}개 찾기 {found}ms · 띄움 {}ms", window.title, mode.targets.len(),
                 started.elapsed().as_millis());
        Ok(mode)
    }

    /// 라벨 모드의 대상으로 (키보드는 이미 잡혀 있다)
    pub async fn from_labels(shell: &ShellProxy<'_>, a: &A11y, targets: Vec<Target>) -> Res<SearchMode> {
        let started = Instant::now();
        let mode = Self::start(shell, a, targets, false).await?;
        println!("라벨에서 검색 모드로: 대상 {}개 {}ms", mode.targets.len(), started.elapsed().as_millis());
        Ok(mode)
    }

    async fn start(shell: &ShellProxy<'_>, a: &A11y, targets: Vec<Target>, grab: bool) -> Res<SearchMode> {
        let descriptions = a.descriptions(&targets).await;
        let texts = targets.iter().zip(descriptions).map(|(t, d)| vec![t.name.clone(), d]).collect();
        let mode = SearchMode { targets, texts, query: String::new(), results: vec![], focused: 0 };
        shell.show_overlay(&mode.overlay()).await?;
        if grab && !shell.grab(true).await? {
            shell.hide_overlay().await?;
            return Err("키보드를 잡지 못했습니다".into());
        }
        shell.show_search(&json!({ "placeholder": PLACEHOLDER, "status": mode.status() }).to_string()).await?;
        Ok(mode)
    }

    fn overlay(&self) -> String {
        let rects: Vec<Value> = self
            .results
            .iter()
            .enumerate()
            .map(|(n, &i)| {
                let r = self.targets[i].rect;
                json!({"x": r.x - 2.0, "y": r.y - 2.0, "w": r.w + 4.0, "h": r.h + 4.0, "kind": "match", "focused": n == self.focused})
            })
            .collect();
        json!({ "rects": rects }).to_string()
    }

    fn status(&self) -> String {
        if self.results.is_empty() {
            return if self.query.trim().is_empty() {
                format!(" 대상 {}개", self.targets.len())
            } else {
                " 일치 없음".into()
            };
        }
        let t = &self.targets[self.results[self.focused]];
        format!(" {}/{}  {:?} {}", self.focused + 1, self.results.len(), t.role, t.name)
    }

    async fn redraw(&self, shell: &ShellProxy<'_>) -> Res<()> {
        shell.show_overlay(&self.overlay()).await?;
        shell.show_search(&json!({ "status": self.status() }).to_string()).await?;
        Ok(())
    }

    fn update(&mut self) {
        let items: Vec<(Vec<String>, (f64, f64))> =
            self.texts.iter().zip(&self.targets).map(|(t, g)| (t.clone(), (g.rect.y, g.rect.x))).collect();
        self.results = search::rank(&items, &self.query);
        self.focused = 0;
    }

    /// 확장이 보낸 키나 글자(JSON). 누르거나 닫으면 Done.
    pub async fn key(&mut self, shell: &ShellProxy<'_>, a: &A11y, json: &str) -> Res<SearchStep> {
        let info: Value = serde_json::from_str(json).unwrap_or(Value::Null);
        if let Some(q) = info.get("search").and_then(Value::as_str) {
            self.query = q.to_string();
            self.update();
            self.redraw(shell).await?;
            return Ok(SearchStep::Continue);
        }
        if info["pressed"] != Value::Bool(true) {
            return Ok(SearchStep::Continue);
        }
        let state = info["state"].as_u64().unwrap_or(0);
        let (shift, ctrl, alt) = (state & 1 != 0, state & 4 != 0, state & 8 != 0);
        match info["keyval"].as_u64().unwrap_or(0) {
            KEY_ESCAPE => return self.close(shell).await,
            KEY_TAB => self.move_focus(if shift { -1 } else { 1 }),
            KEY_LEFT_TAB | KEY_UP => self.move_focus(-1),
            KEY_DOWN => self.move_focus(1),
            KEY_RETURN | KEY_KP_ENTER | KEY_ISO_ENTER => return self.press(shell, a, shift, ctrl, alt).await,
            _ => return Ok(SearchStep::Continue),
        }
        self.redraw(shell).await?;
        Ok(SearchStep::Continue)
    }

    fn move_focus(&mut self, delta: i64) {
        let n = self.results.len() as i64;
        if n > 0 {
            self.focused = ((self.focused as i64 + delta).rem_euclid(n)) as usize;
        }
    }

    /// 고른 대상을 누른다 (label_mode::press)
    async fn press(&mut self, shell: &ShellProxy<'_>, a: &A11y, shift: bool, ctrl: bool, alt: bool) -> Res<SearchStep> {
        let Some(&i) = self.results.get(self.focused) else { return Ok(SearchStep::Continue) };
        shell.hide_overlay().await?;
        let t = &self.targets[i];
        let how = press(shell, a, t, shift, ctrl, alt).await?;
        println!("검색 {:?} → {:?} {:?} ({how})", self.query, t.role, t.name);
        Ok(SearchStep::Done)
    }

    pub async fn close(&mut self, shell: &ShellProxy<'_>) -> Res<SearchStep> {
        shell.hide_overlay().await?;
        println!("검색 닫음");
        Ok(SearchStep::Done)
    }
}
