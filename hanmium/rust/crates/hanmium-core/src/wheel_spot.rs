//! 웹 내용(Chromium·Electron·Firefox) 스크롤 영역에서 휠을 보낼 자리 (맥판 WheelSpot.swift 를 옮김, 2026-11-18).
//!
//! 영역 가운데로 보내면 대화·문서 안의 작은 스크롤 상자(명령 출력·코드 블록·인용 상자)가 스크롤되며 그 자리를 지날 때 휠을
//! 가로챈다(VS Code 의 Claude Code 대화에서 Bash 출력 상자가 가운데를 지나면 대화 대신 그 상자가 움직였다). Chromium 은 그런
//! 상자 안 글자의 틀을 상자 크기로 잘라 알려 주어서 접근성으로는 그 상자가 스크롤되는지 알 수 없다.
//!
//! 그래서 가운데에서 맞은 요소부터 위로 올라가 영역의 스크롤 상자(영역 요소, 없으면 영역만 한 조상)를 찾고, 그 상자의
//! 오른쪽·왼쪽 가장자리 띠 중 세 높이(30·50·70%) 모두에서 상자 자신이 맞는(내용이 없는) 곳을 고른다. 내용이 스크롤돼
//! 지나가도 띠는 비어 있어서 휠이 늘 상자로 간다. 빈 띠가 없으면 상자 폭 그대로인 낮은 줄(상자 높이의 1/4 이하)만 지나서
//! 상자에 닿는 띠를 쓰고(Slack 처럼 줄이 폭 전체인 목록), 그것도 없으면 None(예전처럼 가운데). 웹 내용이 아닌 영역은
//! 건드리지 않는다.
//!
//! 자리 찾기(접근성 hit test)는 운영체제마다 달라 백엔드가 하고, 여기서는 그 결과로 고르기만 한다:
//! 1. [`plan`]: 가운데의 조상 줄로 스크롤 상자와 물어볼 자리(xs × ys)를 정한다.
//! 2. 백엔드가 x 마다 ys 를 차례로 물어 [`kind`] 로 가르고(Other 가 나오면 그 x 는 그만), [`Column`] 을 [`Picker`] 에 넣는다.

use crate::label_layout::{Point, Rect};

/// 맞은 요소와 그 조상 하나
#[derive(Clone, Debug)]
pub struct Node<T> {
    pub id: T,
    /// 웹 문서(맥 AXWebArea, AT-SPI DocumentWeb)
    pub web_area: bool,
    /// 화면 좌표
    pub frame: Rect,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    /// 상자 자신(또는 상자와 틀이 같은 것)이 맞음: 내용이 없다
    Empty,
    /// 상자 폭 그대로인 낮은 줄만 지나서 상자에 닿음
    FullWidth,
    /// 다른 것(따로 스크롤될 수 있는 상자, 글자, 상자 밖)
    Other,
}

#[derive(Clone, Debug)]
pub struct Plan<T> {
    /// 스크롤 상자로 본 것
    pub main: Node<T>,
    /// 상자 중 영역 안 부분
    pub boxed: Rect,
    /// 물어볼 x (먼저 것부터) · y
    pub xs: Vec<f64>,
    pub ys: Vec<f64>,
}

#[derive(Clone, Debug)]
pub struct Spot<T> {
    pub point: Point,
    pub scroller: Node<T>,
    /// 띠가 상자 자신을 맞혔는지(true), 상자 폭 그대로인 줄을 맞혔는지(false)
    pub empty: bool,
}

fn close(a: &Rect, b: &Rect, tolerance: f64) -> bool {
    (a.x - b.x).abs() <= tolerance && (a.y - b.y).abs() <= tolerance && (a.w - b.w).abs() <= tolerance
        && (a.h - b.h).abs() <= tolerance
}

/// chain: 영역 가운데에서 맞은 요소와 조상들(가까운 것부터). element: 영역 요소(가운데에서 올라가다 만나면 그것을 스크롤
/// 상자로 본다).
pub fn plan<T: Clone + PartialEq>(chain: &[Node<T>], area: &Rect, element: Option<&T>) -> Option<Plan<T>> {
    if !chain.iter().any(|n| n.web_area) {
        return None;
    }
    let covers = |n: &Node<T>| n.frame.w >= area.w * 0.5 && n.frame.h >= area.h * 0.5;
    // 영역 요소가 가운데의 조상이면 그것, 아니면(VS Code 웹뷰는 영역 요소 밖에 붙어 있다) 영역의 가로·세로 반을 넘는 가장
    // 안쪽 조상(대화 옆에 다른 창이 붙어 대화가 영역 폭의 70% 일 때도 대화 상자). 너무 안쪽(긴 메시지 한 줄)을 골라도
    // 그 빈 띠의 휠은 위로 올라가 스크롤 상자에 닿는다.
    let outer = element
        .and_then(|e| chain.iter().find(|n| n.id == *e))
        .or_else(|| chain.iter().find(|n| covers(n)))?;
    // 틀이 같은 것 중 가장 안쪽이 실제로 스크롤하는 상자일 수 있다(Slack: 영역 요소 p-message_pane 안의 c-scrollbar__hider).
    // 바깥 것을 맞히는 자리(직접 그린 스크롤 막대)는 안쪽 상자로 휠이 가지 않는다.
    let main = chain.iter().find(|n| close(&n.frame, &outer.frame, 4.0)).unwrap_or(outer).clone();
    let boxed = main.frame.intersection(area)?;
    if boxed.w < 80.0 || boxed.h < 60.0 {
        return None;
    }
    let ys = [0.3, 0.5, 0.7].iter().map(|k| boxed.y + boxed.h * k).collect();
    let (l, r) = (boxed.x, boxed.max_x());
    let xs = vec![r - 6.0, r - 14.0, l + 6.0, l + 14.0, r - 26.0, l + 26.0];
    Some(Plan { main, boxed, xs, ys })
}

/// 한 자리에서 맞은 요소와 조상들(nodes, 가까운 것부터)로 그 자리를 가른다
pub fn kind<T: PartialEq>(nodes: &[Node<T>], main: &Node<T>) -> Kind {
    // 상자 자신까지 올라가야 한다. 틀이 같아도 상자의 부모가 맞으면 그 자리의 휠은 상자로 가지 않는다
    // (Slack 메시지 목록 오른쪽 끝은 스크롤 상자가 아니라 그 부모가 맞았다: 직접 그린 스크롤 막대 자리).
    let Some(reach) = nodes.iter().position(|n| n.id == main.id) else { return Kind::Other };
    // 상자 안에서 틀이 같은 것(감싼 것)은 상자와 같이 본다
    let inner: Vec<&Node<T>> = nodes[..reach].iter().filter(|n| !close(&n.frame, &main.frame, 4.0)).collect();
    if inner.is_empty() {
        return Kind::Empty;
    }
    // 상자 폭 그대로이고 낮은 것(줄)만 지나야 한다. 상자의 1/4 보다 높은 것은 그 안이 따로 스크롤될 수 있다
    // (VS Code 사이드바의 세션 목록처럼 폭이 거의 같은 큰 상자).
    if inner.iter().all(|n| n.frame.w >= main.frame.w - 40.0 && n.frame.h <= main.frame.h * 0.25) {
        Kind::FullWidth
    } else {
        Kind::Other
    }
}

/// x 하나를 ys 모두에서 물어본 결과
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Column {
    /// 모두 Empty
    Empty,
    /// Other 없이 FullWidth 가 섞임
    Plain,
    /// Other 가 있음 (그 뒤 y 는 묻지 않아도 된다)
    Other,
}

impl Column {
    pub fn of(kinds: &[Kind]) -> Column {
        if kinds.contains(&Kind::Other) {
            Column::Other
        } else if kinds.iter().all(|k| *k == Kind::Empty) {
            Column::Empty
        } else {
            Column::Plain
        }
    }
}

/// x 를 차례로 넣어 고른다: 처음 Empty 인 x 면 바로 끝, 아니면 처음 Plain 인 x
#[derive(Default)]
pub struct Picker {
    plain: Option<f64>,
}

impl Picker {
    /// 이 x 로 정했으면 Some((x, empty)) — 더 묻지 않는다
    pub fn add(&mut self, x: f64, column: Column) -> Option<(f64, bool)> {
        match column {
            Column::Empty => return Some((x, true)),
            Column::Plain if self.plain.is_none() => self.plain = Some(x),
            _ => {}
        }
        None
    }

    /// 빈 띠가 없을 때: 처음 Plain 인 x
    pub fn finish(&self) -> Option<(f64, bool)> {
        self.plain.map(|x| (x, false))
    }
}

pub fn spot<T: Clone>(plan: &Plan<T>, x: f64, empty: bool) -> Spot<T> {
    Spot { point: Point { x, y: plan.boxed.mid_y() }, scroller: plan.main.clone(), empty }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn n(id: u32, web: bool, x: f64, y: f64, w: f64, h: f64) -> Node<u32> {
        Node { id, web_area: web, frame: Rect::new(x, y, w, h) }
    }

    // 대화(#main 0..700 × 0..900) 안에 출력 상자(OUT: 40..660, 높이 58)와 문단. 문서(웹 영역)는 0..1000.
    fn conversation() -> (Rect, Vec<Node<u32>>) {
        let area = Rect::new(0.0, 0.0, 1000.0, 900.0);
        let doc = n(1, true, 0.0, 0.0, 1000.0, 900.0);
        let main = n(2, false, 0.0, 0.0, 700.0, 900.0);
        let out = n(3, false, 40.0, 420.0, 620.0, 58.0);
        let text = n(4, false, 50.0, 430.0, 200.0, 14.0);
        (area, vec![text, out, main, doc])
    }

    #[test]
    fn picks_conversation_box_not_document() {
        let (area, chain) = conversation();
        let p = plan(&chain, &area, None).unwrap();
        assert_eq!(p.main.id, 2, "영역 가로·세로 반을 넘는 가장 안쪽 조상 = 대화 상자");
        assert_eq!(p.xs[0], 694.0);
        assert_eq!(p.ys, vec![270.0, 450.0, 630.0]);
    }

    #[test]
    fn element_wins_and_same_frame_innermost() {
        let area = Rect::new(0.0, 0.0, 800.0, 600.0);
        // 영역 요소(5)와 틀이 같은 안쪽 상자(6): 안쪽 것이 스크롤 상자
        let chain = vec![n(7, false, 10.0, 10.0, 100.0, 20.0), n(6, false, 0.0, 0.0, 800.0, 600.0),
                         n(5, false, 0.0, 0.0, 800.0, 600.0), n(1, true, 0.0, 0.0, 800.0, 600.0)];
        let p = plan(&chain, &area, Some(&5)).unwrap();
        assert_eq!(p.main.id, 6);
    }

    #[test]
    fn not_web_is_none() {
        let area = Rect::new(0.0, 0.0, 800.0, 600.0);
        let chain = vec![n(2, false, 0.0, 0.0, 800.0, 600.0)];
        assert!(plan(&chain, &area, None).is_none());
    }

    #[test]
    fn kinds() {
        let (_, chain) = conversation();
        let main = chain[2].clone();
        // 오른쪽 끝 빈 띠: 상자 자신이 맞음
        assert_eq!(kind(&chain[2..], &main), Kind::Empty);
        // 출력 상자 안 글자: Other
        assert_eq!(kind(&chain, &main), Kind::Other);
        // 상자 밖(옆 창): Other
        assert_eq!(kind(&[n(9, false, 700.0, 0.0, 300.0, 900.0), chain[3].clone()], &main), Kind::Other);
        // 폭 그대로인 낮은 줄(Slack 메시지 줄)
        let row = n(8, false, 0.0, 300.0, 690.0, 60.0);
        assert_eq!(kind(&[row, main.clone(), chain[3].clone()], &main), Kind::FullWidth);
        // 폭은 같지만 높은 상자(1/4 넘음): Other
        let tall = n(8, false, 0.0, 300.0, 690.0, 400.0);
        assert_eq!(kind(&[tall, main.clone()], &main), Kind::Other);
    }

    #[test]
    fn picker() {
        let mut p = Picker::default();
        assert_eq!(p.add(694.0, Column::Other), None);
        assert_eq!(p.add(686.0, Column::Plain), None);
        assert_eq!(p.add(6.0, Column::Plain), None);
        assert_eq!(p.finish(), Some((686.0, false)));
        assert_eq!(p.add(14.0, Column::Empty), Some((14.0, true)));
        assert_eq!(Column::of(&[Kind::Empty, Kind::FullWidth]), Column::Plain);
        assert_eq!(Column::of(&[Kind::Empty, Kind::Empty, Kind::Empty]), Column::Empty);
        assert_eq!(Column::of(&[Kind::Empty, Kind::Other]), Column::Other);
    }
}
