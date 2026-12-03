//! 겹친 라벨 펼치기 시험. 맥판 Tools/LabelLayout/main.swift 의 1~9번을 그대로 옮겼다(라벨 크기도 맥판 값:
//! 한 글자 18.6, 두 글자 25.2, 세 글자 31.9 × 17.1).

use hanmium_core::label_layout::{self as layout, Item, Placed, Point, Rect, EDGE_GAP};
use std::collections::BTreeSet;

const H: f64 = 17.1;
const SCREEN: Rect = Rect::new(0.0, 0.0, 1920.0, 1080.0);

fn width(chars: usize) -> f64 {
    12.0 + 6.62 * chars as f64
}

fn item(target: Rect, chars: usize) -> Item {
    let p = target.center();
    Item { frame: layout::centered((width(chars), H), p, &SCREEN), anchor: p, target }
}

fn place(items: &[Item]) -> Placed {
    layout::place(items, &[], &SCREEN)
}

/// 서로 조금이라도(0.5 넘게) 겹치는 라벨 쌍
fn overlaps(frames: &[Rect], only: Option<&BTreeSet<usize>>) -> usize {
    let mut n = 0;
    for i in 0..frames.len() {
        for j in i + 1..frames.len() {
            if let Some(only) = only {
                if !only.contains(&i) && !only.contains(&j) {
                    continue;
                }
            }
            if let Some(o) = frames[i].intersection(&frames[j]) {
                if o.w > 0.5 && o.h > 0.5 {
                    n += 1;
                }
            }
        }
    }
    n
}

/// 선의 대상 쪽 끝이 대상 테두리 위에 있는지
fn on_edge(p: Point, r: &Rect) -> bool {
    let in_x = p.x >= r.x - 0.01 && p.x <= r.max_x() + 0.01;
    let in_y = p.y >= r.y - 0.01 && p.y <= r.max_y() + 0.01;
    let edge_y = (p.y - r.y).abs() < 0.01 || (p.y - r.max_y()).abs() < 0.01;
    let edge_x = (p.x - r.x).abs() < 0.01 || (p.x - r.max_x()).abs() < 0.01;
    (in_x && edge_y) || (in_y && edge_x)
}

fn moved_set(r: &Placed) -> BTreeSet<usize> {
    r.leaders.iter().map(|(i, _)| *i).collect()
}

/// 가동률 막대: 폭 1064 에 칸 96개(폭 9.09, 간격 2, 높이 32), 위에 보통 단추 셋 (앞 3개)
fn uptime_bar(y: f64) -> Vec<Item> {
    let mut items = vec![];
    for (n, w) in [70.0, 120.0, 80.0].iter().enumerate() {
        items.push(item(Rect::new(760.0 + n as f64 * 140.0, y - 130.0, *w, 36.0), 2));
    }
    let pitch = (1064.0 + 2.0) / 96.0;
    for d in 0..96 {
        items.push(item(Rect::new(750.0 + d as f64 * pitch, y, pitch - 2.0, 32.0), if d % 3 == 0 { 3 } else { 2 }));
    }
    items
}

/// 1. 겹치지 않는 라벨은 조금도 움직이지 않는다 (값까지 같은 사각형). 무작위 200판(같은 씨앗).
#[test]
fn uncrowded_labels_stay() {
    let mut seed: u64 = 0x2026_1118;
    let mut rnd = move || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        (seed >> 11) as f64 / (1u64 << 53) as f64
    };
    let (mut moved, mut total) = (0, 0);
    for _ in 0..200 {
        let mut items = vec![];
        for gx in 0..40 {
            for gy in 0..20 {
                if rnd() < 0.5 {
                    continue;
                }
                let t = Rect::new(gx as f64 * 30.0 + rnd() * 4.0, gy as f64 * 30.0 + rnd() * 4.0, 20.0, 20.0);
                items.push(item(t, if rnd() < 0.5 { 1 } else { 2 }));
            }
        }
        let r = place(&items);
        total += items.len();
        moved += items.iter().zip(&r.frames).filter(|(a, b)| a.frame != **b).count();
        if r.crowded > 0 {
            moved += 1000;
        }
    }
    assert_eq!(moved, 0, "글자를 가리지 않는 라벨 {total}개: 옮긴 것 {moved}개");
}

/// 2. 가장자리만 조금(5) 겹친 두 라벨은 그대로
#[test]
fn slight_overlap_stays() {
    let a = item(Rect::new(100.0, 100.0, 20.0, 20.0), 2);
    let dx = a.frame.w - 5.0;
    let b = Item { frame: a.frame.offset(dx, 0.0), anchor: Point { x: a.anchor.x + dx, y: a.anchor.y }, target: a.target.offset(dx, 0.0) };
    let r = place(&[a, b]);
    assert_eq!(r.frames, vec![a.frame, b.frame]);
    assert!(r.leaders.is_empty());
}

/// 3. 가동률 막대 96칸: 모두 옮기고, 단추 셋은 그대로, 겹침 없음, 선은 칸 테두리에서, 첫 칸은 바로 위 줄, 같은 입력 같은 결과,
///    라벨이 줄면 다시 가운데
#[test]
fn uptime_bar_spreads() {
    let bar = uptime_bar(560.0);
    let r = place(&bar);
    assert_eq!((r.crowded, r.moved(), r.stuck), (96, 96, 0));
    assert!((0..3).all(|i| r.frames[i] == bar[i].frame), "막대 위 보통 단추 셋: 그대로");
    assert_eq!(overlaps(&r.frames, None), 0, "펼친 뒤 겹치는 라벨 쌍");
    assert!(r.leaders.iter().all(|(i, l)| on_edge(l.to, &bar[*i].target)), "선이 모두 제 칸의 테두리에서 끝남");
    assert!(r.leaders.iter().all(|(i, _)| SCREEN.contains_rect(&r.frames[*i])), "옮긴 라벨이 모두 화면 안");
    assert_eq!(r.frames[3].max_y(), bar[3].target.y - EDGE_GAP, "첫 칸 라벨은 바로 위 줄");
    assert_eq!(place(&bar).frames, r.frames, "같은 입력이면 같은 자리");
    // 첫 글자를 친 뒤처럼 라벨이 12개 중 하나꼴로 줄면 다시 가운데로
    let few: Vec<Item> = bar.iter().enumerate().filter(|(i, _)| *i < 3 || (i - 3) % 12 == 0).map(|(_, x)| *x).collect();
    let rf = place(&few);
    assert_eq!(rf.moved(), 0);
    assert_eq!(rf.frames, few.iter().map(|i| i.frame).collect::<Vec<_>>());
}

/// 4. 화면 맨 위의 촘촘한 줄은 아래로만
#[test]
fn top_row_goes_down() {
    let items: Vec<Item> = (0..20).map(|i| item(Rect::new(600.0 + i as f64 * 14.0, 0.0, 12.0, 24.0), 2)).collect();
    let r = place(&items);
    assert_eq!(r.stuck, 0);
    assert!(r.leaders.iter().all(|(i, _)| r.frames[*i].y >= items[*i].target.max_y()));
    assert_eq!(overlaps(&r.frames, None), 0);
}

/// 5. 화면 맨 아래(작업 표시줄 같은 곳)는 위로만
#[test]
fn bottom_row_goes_up() {
    let items: Vec<Item> = (0..20).map(|i| item(Rect::new(600.0 + i as f64 * 14.0, 1056.0, 12.0, 24.0), 2)).collect();
    let r = place(&items);
    assert_eq!(r.stuck, 0);
    assert!(r.leaders.iter().all(|(i, _)| r.frames[*i].max_y() <= items[*i].target.y));
}

/// 6. 붙은 단추 둘: 둘 다 옮겨 겹침 없음
#[test]
fn two_adjacent_buttons() {
    let a = item(Rect::new(300.0, 300.0, 16.0, 16.0), 2);
    let b = item(Rect::new(312.0, 300.0, 16.0, 16.0), 2);
    let r = place(&[a, b]);
    assert_eq!(r.moved(), 2);
    assert_eq!(overlaps(&r.frames, None), 0);
}

/// 7. 세로로 촘촘한 목록(줄 간격 9 30줄): 옮긴 라벨은 다른 라벨과 겹치지 않음
#[test]
fn dense_vertical_list() {
    let items: Vec<Item> = (0..30).map(|i| item(Rect::new(900.0, 300.0 + i as f64 * 9.0, 160.0, 8.0), 2)).collect();
    let r = place(&items);
    assert_eq!(overlaps(&r.frames, Some(&moved_set(&r))), 0);
}

/// 8. 스크롤 영역 번호(장애물)는 피한다
#[test]
fn avoids_obstacles() {
    let bar = uptime_bar(560.0);
    let badge = Rect::new(740.0, 515.0, 40.0, 23.0);
    let r = layout::place(&bar, &[badge], &SCREEN);
    assert!(r.leaders.iter().all(|(i, _)| !r.frames[*i].intersects(&badge)));
}

/// 9. 2차원 격자(7 × 40, 칸 10 + 간격 3): 못 놓은 라벨은 예전처럼 가운데, 옮긴 라벨은 겹치지 않음
#[test]
fn grid() {
    let mut items = vec![];
    for row in 0..7 {
        for col in 0..40 {
            items.push(item(Rect::new(500.0 + col as f64 * 13.0, 400.0 + row as f64 * 13.0, 10.0, 10.0), 2));
        }
    }
    let r = place(&items);
    let moved = moved_set(&r);
    assert_eq!(overlaps(&r.frames, Some(&moved)), 0);
    assert!((0..items.len()).filter(|i| !moved.contains(i)).all(|i| r.frames[i] == items[i].frame));
    println!("격자: 옮김 {} · 그대로 {}", r.moved(), r.stuck);
}
