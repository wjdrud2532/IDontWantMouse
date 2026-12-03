//! GNOME Shell 확장(org.hanmium.Shell) 부르기. 확장 쪽은 rust/gnome-extension/hanmium@hanmium.local/extension.js.

use serde_json::Value;

#[zbus::proxy(interface = "org.hanmium.Shell", default_service = "org.hanmium.Shell", default_path = "/org/hanmium/Shell")]
pub trait Shell {
    fn ping(&self) -> zbus::Result<String>;
    fn prepare(&self) -> zbus::Result<()>;
    fn windows(&self) -> zbus::Result<String>;
    fn activate(&self, id: u64) -> zbus::Result<()>;
    fn monitors(&self) -> zbus::Result<String>;
    fn label_metrics(&self, chars: &str) -> zbus::Result<String>;
    fn show_overlay(&self, json: &str) -> zbus::Result<()>;
    fn show_search(&self, json: &str) -> zbus::Result<()>;
    fn hide_overlay(&self) -> zbus::Result<()>;
    fn grab(&self, on: bool) -> zbus::Result<bool>;
    fn click(&self, x: f64, y: f64, button: u32) -> zbus::Result<()>;
    fn scroll(&self, x: f64, y: f64, dx: f64, dy: f64) -> zbus::Result<()>;
    fn move_pointer(&self, x: f64, y: f64) -> zbus::Result<()>;
    fn key_focus(&self, on: bool) -> zbus::Result<bool>;
    fn pointer(&self) -> zbus::Result<(f64, f64)>;
    fn scroll_params(&self, json: &str) -> zbus::Result<()>;
    fn scroll_aim(&self, x: f64, y: f64) -> zbus::Result<()>;
    fn scroll_hold(&self, id: u32, dx: f64, dy: f64) -> zbus::Result<()>;
    fn scroll_release(&self, id: u32) -> zbus::Result<()>;
    fn scroll_page(&self, id: u32, dx: f64, dy: f64, cdx: f64, cdy: f64) -> zbus::Result<()>;
    fn scroll_jump(&self, dy: f64) -> zbus::Result<()>;
    fn scroll_stop(&self) -> zbus::Result<()>;
    fn send_keys(&self, json: &str) -> zbus::Result<()>;
    fn test_key(&self, keycode: u32, pressed: bool) -> zbus::Result<()>;
    fn screenshot(&self, path: &str) -> zbus::Result<bool>;
    #[zbus(signal)]
    fn key(&self, json: String) -> zbus::Result<()>;
    #[zbus(signal)]
    fn hotkey(&self, name: String) -> zbus::Result<()>;
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    fn from_json(v: &Value) -> Rect {
        let f = |k: &str| v.get(k).and_then(Value::as_f64).unwrap_or(0.0);
        Rect { x: f("x"), y: f("y"), w: f("w"), h: f("h") }
    }
    pub fn center(&self) -> (f64, f64) {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
    /// 겹치는 부분 (안 겹치면 그대로)
    pub fn clip(&self, o: &Rect) -> Rect {
        let (x0, y0) = (self.x.max(o.x), self.y.max(o.y));
        let (x1, y1) = ((self.x + self.w).min(o.x + o.w), (self.y + self.h).min(o.y + o.h));
        if x1 - x0 < 1.0 || y1 - y0 < 1.0 {
            return *self;
        }
        Rect { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
    }

    pub fn intersects(&self, o: &Rect) -> bool {
        self.x < o.x + o.w && o.x < self.x + self.w && self.y < o.y + o.h && o.y < self.y + self.h
    }

    pub fn core(&self) -> hanmium_core::label_layout::Rect {
        hanmium_core::label_layout::Rect::new(self.x, self.y, self.w, self.h)
    }
}

/// 확장이 알려 주는 모니터들
pub fn parse_monitors(json: &str) -> Vec<Rect> {
    let list: Value = serde_json::from_str(json).unwrap_or(Value::Null);
    list.as_array().map(|a| a.iter().map(Rect::from_json).collect()).unwrap_or_default()
}

/// 확장이 알려 주는 창 하나
#[derive(Clone, Debug)]
pub struct Window {
    pub id: u64,
    pub pid: i32,
    pub app: Option<String>,
    pub title: String,
    /// 창 틀(그림자 뺀 창 모양)
    pub frame: Rect,
    /// 그림자까지 든 버퍼 (GTK 의 클라이언트 쪽 장식 창은 이 안에 그림자 여백이 있다)
    pub buffer: Rect,
    pub focused: bool,
}

pub fn parse_windows(json: &str) -> Vec<Window> {
    let list: Value = serde_json::from_str(json).unwrap_or(Value::Null);
    list.as_array()
        .map(|a| {
            a.iter()
                .map(|w| Window {
                    id: w.get("id").and_then(Value::as_u64).unwrap_or(0),
                    pid: w.get("pid").and_then(Value::as_i64).unwrap_or(0) as i32,
                    app: w.get("app").and_then(Value::as_str).map(String::from),
                    title: w.get("title").and_then(Value::as_str).unwrap_or("").to_string(),
                    frame: Rect::from_json(&w["frame"]),
                    buffer: Rect::from_json(&w["buffer"]),
                    focused: w.get("focused").and_then(Value::as_bool).unwrap_or(false),
                })
                .collect()
        })
        .unwrap_or_default()
}
