//! 검색 모드의 찾기 (맥판 ClickMode 검색과 같은 뜻): 대상의 글자들(이름·설명·값)에서 친 글자를 찾는다.
//! 완전 일치 3, 앞부분 일치 2, 포함 1. 대소문자는 가리지 않는다. 점수가 높은 것부터, 같으면 위·왼쪽부터.

/// 한 대상의 점수. 맞는 글자가 없으면 None.
pub fn score<S: AsRef<str>>(texts: &[S], query: &str) -> Option<u8> {
    let q = query.trim().to_lowercase();
    if q.is_empty() {
        return None;
    }
    let mut best = 0;
    for t in texts {
        let t = t.as_ref().trim().to_lowercase();
        if t.is_empty() {
            continue;
        }
        if t == q {
            return Some(3);
        }
        if t.starts_with(&q) {
            best = best.max(2);
        } else if t.contains(&q) {
            best = best.max(1);
        }
    }
    (best > 0).then_some(best)
}

/// 맞는 대상들의 번호를 차례대로. items: (글자들, 위치 (y, x))
pub fn rank<S: AsRef<str>>(items: &[(Vec<S>, (f64, f64))], query: &str) -> Vec<usize> {
    let mut hits: Vec<(usize, u8)> = items.iter().enumerate().filter_map(|(i, (t, _))| Some((i, score(t, query)?))).collect();
    hits.sort_by(|a, b| {
        b.1.cmp(&a.1).then_with(|| {
            let (pa, pb) = (items[a.0].1, items[b.0].1);
            pa.partial_cmp(&pb).unwrap_or(std::cmp::Ordering::Equal)
        })
    });
    hits.into_iter().map(|(i, _)| i).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn scores() {
        assert_eq!(score(&["새 탭"], "새 탭"), Some(3));
        assert_eq!(score(&["New Tab"], "new"), Some(2));
        assert_eq!(score(&["Open new tab"], "NEW"), Some(1));
        assert_eq!(score(&["설정", "Settings"], "set"), Some(2));
        assert_eq!(score(&["저장"], "열기"), None);
        assert_eq!(score(&["저장"], "  "), None);
        assert_eq!(score::<&str>(&[], "a"), None);
    }

    #[test]
    fn ranking() {
        let items = vec![
            (vec!["Open new tab"], (10.0, 0.0)), // 포함
            (vec!["new"], (50.0, 0.0)),          // 완전
            (vec!["News"], (30.0, 5.0)),         // 앞부분
            (vec!["Newsletter"], (30.0, 1.0)),   // 앞부분, 더 왼쪽
            (vec!["저장"], (0.0, 0.0)),          // 없음
        ];
        assert_eq!(rank(&items, "new"), vec![1, 3, 2, 0]);
    }
}
