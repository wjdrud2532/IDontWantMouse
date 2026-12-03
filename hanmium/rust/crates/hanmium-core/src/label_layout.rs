//! 겹친 라벨 펼치기 (맥판 LabelLayout.swift 를 그대로 옮김, 2026-11-18).
//!
//! 라벨은 대상 가운데에 둔다. 그런데 가동률 막대(폭 9px 칸 96개)처럼 대상이 라벨보다 촘촘하면 라벨끼리 덮어서 글자를 읽을 수
//! 없다. 그런 라벨만 대상 위아래(세로로 촘촘하면 좌우) 빈 줄로 옮기고 가는 선으로 대상과 잇는다.
//!
//! 지키는 것:
//! - 다른 라벨의 글자를 가릴 만큼 겹친 라벨(가로·세로 모두 [`HIDE_OVERLAP`] 이상)만 옮긴다. 나머지는 들어온 자리 그대로다
//!   (같은 값 그대로 돌려준다 — tests/label_layout.rs 가 확인한다).
//! - 옮길 자리는 화면 안에 다 들어가고 다른 라벨·장애물(스크롤 영역 번호)과 겹치지 않는 곳만 쓴다. 그런 자리가 없으면
//!   예전처럼 가운데에 둔다(지금보다 나빠지지 않게).
//! - 누르는 자리는 바꾸지 않는다. 여기서는 그릴 자리만 정한다.
//! 같은 입력에는 늘 같은 결과.
//!
//! 사각형은 맥 CGRect 와 같은 뜻으로 본다: 겹침(intersects)은 변만 닿으면 아니고, 사각형 포함은 변까지, 점 포함은 왼쪽·위
//! 변만 든다. 좌표는 위가 0 (화면 좌표).

use std::collections::{BTreeMap, BTreeSet, HashMap};

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub const fn new(x: f64, y: f64, w: f64, h: f64) -> Rect {
        Rect { x, y, w, h }
    }
    pub fn min_x(&self) -> f64 {
        self.x
    }
    pub fn min_y(&self) -> f64 {
        self.y
    }
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn mid_x(&self) -> f64 {
        self.x + self.w / 2.0
    }
    pub fn mid_y(&self) -> f64 {
        self.y + self.h / 2.0
    }
    pub fn center(&self) -> Point {
        Point { x: self.mid_x(), y: self.mid_y() }
    }
    /// 겹치는 부분. 떨어져 있으면 None (변만 닿으면 폭 0 인 사각형)
    pub fn intersection(&self, o: &Rect) -> Option<Rect> {
        let (x0, y0) = (self.x.max(o.x), self.y.max(o.y));
        let (x1, y1) = (self.max_x().min(o.max_x()), self.max_y().min(o.max_y()));
        (x1 >= x0 && y1 >= y0).then(|| Rect { x: x0, y: y0, w: x1 - x0, h: y1 - y0 })
    }
    /// 넓이가 있게 겹치는지 (변만 닿으면 아니다)
    pub fn intersects(&self, o: &Rect) -> bool {
        self.x < o.max_x() && o.x < self.max_x() && self.y < o.max_y() && o.y < self.max_y()
    }
    /// o 가 이 안에 다 들어가는지 (변까지)
    pub fn contains_rect(&self, o: &Rect) -> bool {
        o.x >= self.x && o.y >= self.y && o.max_x() <= self.max_x() && o.max_y() <= self.max_y()
    }
    /// 점이 안에 있는지 (오른쪽·아래 변은 밖)
    pub fn contains(&self, p: Point) -> bool {
        p.x >= self.x && p.x < self.max_x() && p.y >= self.y && p.y < self.max_y()
    }
    pub fn inset(&self, dx: f64, dy: f64) -> Rect {
        Rect { x: self.x + dx, y: self.y + dy, w: self.w - dx * 2.0, h: self.h - dy * 2.0 }
    }
    pub fn offset(&self, dx: f64, dy: f64) -> Rect {
        Rect { x: self.x + dx, y: self.y + dy, ..*self }
    }
}

/// 이만큼 가로·세로 모두 겹치면 글자를 가린다고 본다. 가장자리가 조금 닿는 것은 그대로 둔다.
pub const HIDE_OVERLAP: f64 = 6.0;
/// 옮긴 라벨 사이·대상과의 틈
pub const GAP: f64 = 2.0;
pub const EDGE_GAP: f64 = 4.0;
pub const ROW_GAP: f64 = 3.0;
/// 위아래로 몇 줄까지 쓸지 (그다음 좌우 2줄)
pub const ROWS: usize = 3;
pub const SIDE_ROWS: usize = 2;
/// 큰 대상(카드 등)은 라벨 점 근처만 대상으로 본다: 이보다 멀리 떨어진 줄에 라벨을 놓지 않게
pub const REACH: f64 = 24.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Item {
    /// 지금 방식의 라벨 자리(대상 가운데, 화면 안으로 민 것)
    pub frame: Rect,
    /// 라벨이 가리키는 점(대상 가운데)
    pub anchor: Point,
    /// 대상의 보이는 영역. 옮긴 라벨은 이 테두리 바깥 줄에 놓고 선을 이 테두리까지 긋는다.
    pub target: Rect,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Leader {
    pub from: Point,
    pub to: Point,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Placed {
    pub frames: Vec<Rect>,
    /// 옮긴 라벨마다 하나 (frames 의 번호, 선)
    pub leaders: Vec<(usize, Leader)>,
    /// 글자를 가릴 만큼 겹친 라벨 수
    pub crowded: usize,
    /// 그중 빈 자리가 없어 가운데에 그대로 둔 수
    pub stuck: usize,
}

impl Placed {
    pub fn moved(&self) -> usize {
        self.leaders.len()
    }
}

/// 대상 가운데(center)에 둔 라벨 자리. 화면(bounds) 밖으로 나가지 않게 민다 (맥판 Draw.pillFrame).
pub fn centered(size: (f64, f64), center: Point, bounds: &Rect) -> Rect {
    let (w, h) = size;
    let mut r = Rect { x: center.x - w / 2.0, y: center.y - h / 2.0, w, h };
    r.x = r.x.max(bounds.x).min(bounds.max_x() - w);
    r.y = r.y.max(bounds.y).min(bounds.max_y() - h);
    r
}

pub fn place(items: &[Item], obstacles: &[Rect], bounds: &Rect) -> Placed {
    let frames: Vec<Rect> = items.iter().map(|i| i.frame).collect();
    let crowded = crowded_indices(&frames);
    if crowded.is_empty() {
        return Placed { frames, leaders: vec![], crowded: 0, stuck: 0 };
    }
    // 읽는 순서(위 → 아래, 왼쪽 → 오른쪽). 가로 한 줄이면 왼쪽부터 위·아래 줄을 번갈아 채운다.
    let mut order: Vec<usize> = crowded.iter().copied().collect();
    order.sort_by(|&a, &b| {
        let (ya, yb) = ((items[a].anchor.y / 4.0).round(), (items[b].anchor.y / 4.0).round());
        if ya != yb { ya.total_cmp(&yb) } else { items[a].anchor.x.total_cmp(&items[b].anchor.x) }
    });
    // 빈 자리가 없어 가운데에 남는 라벨은 처음부터 장애물로 두고 다시 놓는다(나중에 남은 라벨 위에 옮긴 라벨이 앉지 않게).
    // 촘촘한 격자처럼 남는 것이 많으면 몇 번 되풀이한다.
    let mut fixed = BTreeSet::new();
    let mut attempt = arrange(items, &order, &fixed, obstacles, bounds);
    for _ in 0..4 {
        if attempt.2.is_subset(&fixed) {
            break;
        }
        fixed.extend(attempt.2.iter().copied());
        attempt = arrange(items, &order, &fixed, obstacles, bounds);
    }
    // 그래도 옮긴 라벨이 가운데 남은 라벨을 덮으면 그 옮긴 라벨도 가운데로 돌린다: 옮긴 라벨은 어떤 라벨도 가리지 않는다
    let (mut frames, mut moved, _) = attempt;
    let mut changed = true;
    while changed {
        changed = false;
        let kept: Vec<usize> = (0..items.len()).filter(|i| !moved.contains_key(i)).collect();
        let back: Vec<usize> =
            moved.keys().copied().filter(|&i| kept.iter().any(|&k| frames[k].intersects(&frames[i]))).collect();
        for i in back {
            moved.remove(&i);
            frames[i] = items[i].frame;
            changed = true;
        }
    }
    let leaders: Vec<(usize, Leader)> = moved.into_iter().collect();
    let stuck = crowded.len() - leaders.len();
    Placed { frames, leaders, crowded: crowded.len(), stuck }
}

/// 한 번 놓아 본다. fixed 는 가운데에 그대로 둘 라벨.
fn arrange(items: &[Item], order: &[usize], fixed: &BTreeSet<usize>, obstacles: &[Rect], bounds: &Rect)
    -> (Vec<Rect>, BTreeMap<usize, Leader>, BTreeSet<usize>) {
    let mut frames: Vec<Rect> = items.iter().map(|i| i.frame).collect();
    let crowded: BTreeSet<usize> = order.iter().copied().collect();
    let mut grid = Grid::new(40.0);
    for f in obstacles {
        grid.insert(*f);
    }
    for i in 0..items.len() {
        if !crowded.contains(&i) || fixed.contains(&i) {
            grid.insert(frames[i]);
        }
    }
    let mut moved = BTreeMap::new();
    let mut stuck = BTreeSet::new();
    for &i in order {
        if fixed.contains(&i) {
            continue;
        }
        let item = &items[i];
        let base = core(item);
        let chosen = slots((item.frame.w, item.frame.h), &base, item.anchor)
            .into_iter()
            .find(|(slot, _)| bounds.contains_rect(slot) && !grid.hits(&slot.inset(-GAP / 2.0, -GAP / 2.0)));
        if let Some((frame, line)) = chosen {
            frames[i] = frame;
            moved.insert(i, line);
        } else {
            stuck.insert(i);
        }
        grid.insert(frames[i]);
    }
    stuck.extend(fixed.iter().copied());
    (frames, moved, stuck)
}

/// 다른 라벨의 글자를 가릴 만큼 겹친 라벨들 (왼쪽 끝으로 정렬해 훑는다)
pub fn crowded_indices(frames: &[Rect]) -> BTreeSet<usize> {
    let mut by_x: Vec<usize> = (0..frames.len()).collect();
    by_x.sort_by(|&a, &b| frames[a].x.total_cmp(&frames[b].x));
    let mut out = BTreeSet::new();
    for (n, &i) in by_x.iter().enumerate() {
        let a = frames[i];
        for &j in &by_x[n + 1..] {
            let b = frames[j];
            if b.x > a.max_x() - HIDE_OVERLAP {
                break;
            }
            if let Some(o) = a.intersection(&b) {
                if o.w >= HIDE_OVERLAP && o.h >= HIDE_OVERLAP {
                    out.insert(i);
                    out.insert(j);
                }
            }
        }
    }
    out
}

/// 대상 중 라벨 점 근처(위아래·좌우 REACH 안). 라벨 점이 대상 밖이면 라벨 자리.
fn core(item: &Item) -> Rect {
    let near = Rect::new(item.anchor.x - REACH, item.anchor.y - REACH, REACH * 2.0, REACH * 2.0);
    match item.target.intersection(&near) {
        Some(c) if c.w > 0.0 && c.h > 0.0 && (c.contains(item.anchor) || item.target.contains(item.anchor)) => c,
        _ => item.frame,
    }
}

/// 놓아 볼 자리: 위 1줄, 아래 1줄, 위 2줄, 아래 2줄 … 그다음 왼쪽·오른쪽. 선은 라벨 가장자리 → 대상 테두리.
fn slots(size: (f64, f64), base: &Rect, anchor: Point) -> Vec<(Rect, Leader)> {
    let (w, h) = size;
    let (x, y) = (anchor.x - w / 2.0, anchor.y - h / 2.0);
    let ax = anchor.x.max(base.x).min(base.max_x());
    let ay = anchor.y.max(base.y).min(base.max_y());
    let mut out = vec![];
    for r in 0..ROWS {
        let step = r as f64 * (h + ROW_GAP);
        let up = Rect::new(x, base.y - EDGE_GAP - h - step, w, h);
        out.push((up, Leader { from: Point { x: up.mid_x(), y: up.max_y() }, to: Point { x: ax, y: base.y } }));
        let down = Rect::new(x, base.max_y() + EDGE_GAP + step, w, h);
        out.push((down, Leader { from: Point { x: down.mid_x(), y: down.y }, to: Point { x: ax, y: base.max_y() } }));
    }
    for r in 0..SIDE_ROWS {
        let step = r as f64 * (w + ROW_GAP);
        let left = Rect::new(base.x - EDGE_GAP - w - step, y, w, h);
        out.push((left, Leader { from: Point { x: left.max_x(), y: left.mid_y() }, to: Point { x: base.x, y: ay } }));
        let right = Rect::new(base.max_x() + EDGE_GAP + step, y, w, h);
        out.push((right, Leader { from: Point { x: right.x, y: right.mid_y() }, to: Point { x: base.max_x(), y: ay } }));
    }
    out
}

/// 놓은 사각형을 칸으로 나눠 두고 겹치는지 빨리 본다
struct Grid {
    cell: f64,
    cells: HashMap<(i64, i64), Vec<Rect>>,
}

impl Grid {
    fn new(cell: f64) -> Grid {
        Grid { cell, cells: HashMap::new() }
    }

    fn keys(&self, r: &Rect) -> Vec<(i64, i64)> {
        let (x0, x1) = ((r.x / self.cell).floor() as i64, (r.max_x() / self.cell).floor() as i64);
        let (y0, y1) = ((r.y / self.cell).floor() as i64, (r.max_y() / self.cell).floor() as i64);
        let mut out = vec![];
        for x in x0..=x1 {
            for y in y0..=y1 {
                out.push((x, y));
            }
        }
        out
    }

    fn insert(&mut self, r: Rect) {
        if r.w <= 0.0 || r.h <= 0.0 {
            return;
        }
        for k in self.keys(&r) {
            self.cells.entry(k).or_default().push(r);
        }
    }

    fn hits(&self, r: &Rect) -> bool {
        self.keys(r).iter().any(|k| self.cells.get(k).is_some_and(|v| v.iter().any(|o| o.intersects(r))))
    }
}
