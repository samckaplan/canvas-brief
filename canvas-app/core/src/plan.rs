//! Study planner: fits work into free time, earliest deadline first.
//! Pure and deterministic, so it runs on device and is unit-tested.

use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StudyItem {
    pub id: String,
    pub title: String,
    pub list: String,
    /// Deadline, unix seconds.
    pub due: i64,
    pub minutes: u32,
    pub priority: u8,
}

/// A free stretch of time, unix seconds.
#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct StudyWindow {
    pub start: i64,
    pub end: i64,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct StudyBlock {
    pub item_id: String,
    pub title: String,
    pub list: String,
    pub start: i64,
    pub end: i64,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AtRisk {
    pub item_id: String,
    pub title: String,
    pub unscheduled_minutes: u32,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct StudyPlan {
    pub blocks: Vec<StudyBlock>,
    /// Work that does not fit before its deadline inside the planned windows.
    pub at_risk: Vec<AtRisk>,
}

const MIN_SESSION: i64 = 15 * 60;

#[cfg_attr(feature = "ffi", uniffi::export)]
pub fn plan_study(items: Vec<StudyItem>, mut windows: Vec<StudyWindow>, max_session_minutes: u32, break_minutes: u32) -> StudyPlan {
    let horizon = windows.iter().map(|w| w.end).max().unwrap_or(i64::MIN);
    windows.sort_by_key(|w| w.start);
    // Overlapping or touching windows become one span, so no two blocks can overlap.
    let mut spans: Vec<StudyWindow> = Vec::new();
    for w in windows {
        match spans.last_mut() {
            Some(last) if w.start <= last.end => last.end = last.end.max(w.end),
            _ => spans.push(w),
        }
    }
    let max_session = i64::from(max_session_minutes.max(15)) * 60;
    let pause = i64::from(break_minutes) * 60;
    let mut remaining: Vec<i64> = items.iter().map(|i| i64::from(i.minutes) * 60).collect();
    let mut blocks = Vec::new();

    for w in &spans {
        let mut cursor = w.start;
        while w.end - cursor >= MIN_SESSION {
            // Earliest deadline first; higher priority breaks ties.
            let pick = (0..items.len())
                .filter(|&i| remaining[i] > 0 && items[i].due - cursor >= MIN_SESSION)
                .min_by_key(|&i| (items[i].due, std::cmp::Reverse(items[i].priority)));
            let Some(i) = pick else { break };
            let len = remaining[i].min(max_session).min(w.end - cursor).min(items[i].due - cursor);
            if len < MIN_SESSION && remaining[i] > len {
                break;
            }
            blocks.push(StudyBlock {
                item_id: items[i].id.clone(),
                title: items[i].title.clone(),
                list: items[i].list.clone(),
                start: cursor,
                end: cursor + len,
            });
            remaining[i] -= len;
            cursor += len + pause;
        }
    }

    let at_risk = items
        .iter()
        .zip(&remaining)
        .filter(|(item, left)| **left > 0 && item.due <= horizon)
        .map(|(item, left)| AtRisk {
            item_id: item.id.clone(),
            title: item.title.clone(),
            unscheduled_minutes: (*left / 60) as u32,
        })
        .collect();
    StudyPlan { blocks, at_risk }
}

#[cfg(test)]
mod tests {
    use super::*;

    const H: i64 = 3600;

    fn item(id: &str, due: i64, minutes: u32) -> StudyItem {
        StudyItem { id: id.into(), title: id.into(), list: "BIO 201".into(), due, minutes, priority: 0 }
    }

    #[test]
    fn earliest_deadline_first_with_breaks_and_splitting() {
        // Two evenings of 2 h each.
        let windows = vec![StudyWindow { start: 24 * H, end: 26 * H }, StudyWindow { start: 0, end: 2 * H }];
        let plan = plan_study(vec![item("essay", 30 * H, 120), item("lab", 3 * H, 60)], windows, 50, 10);
        // Lab is due first, so it goes first and is split into 50 + 10 min.
        assert_eq!(plan.blocks[0].item_id, "lab");
        assert_eq!(plan.blocks[0].end - plan.blocks[0].start, 50 * 60);
        assert_eq!(plan.blocks[1].item_id, "lab");
        assert_eq!(plan.blocks[1].start, 60 * 60); // 50 min + 10 min break
        assert_eq!(plan.blocks[1].end - plan.blocks[1].start, 10 * 60);
        let essay: i64 = plan.blocks.iter().filter(|b| b.item_id == "essay").map(|b| b.end - b.start).sum();
        assert_eq!(essay, 120 * 60);
        assert!(plan.at_risk.is_empty());
        // Never overlapping, never past a deadline.
        for pair in plan.blocks.windows(2) {
            assert!(pair[0].end <= pair[1].start);
        }
    }

    #[test]
    fn reports_work_that_cannot_fit() {
        let plan = plan_study(vec![item("exam", 2 * H, 240)], vec![StudyWindow { start: 0, end: 2 * H }], 60, 0);
        assert_eq!(plan.at_risk, vec![AtRisk { item_id: "exam".into(), title: "exam".into(), unscheduled_minutes: 120 }]);
        assert!(plan.blocks.iter().all(|b| b.end <= 2 * H));
    }

    #[test]
    fn overlapping_windows_do_not_double_book() {
        let windows = vec![StudyWindow { start: 0, end: 2 * H }, StudyWindow { start: H, end: 3 * H }];
        let plan = plan_study(vec![item("A", 10 * H, 120), item("B", 10 * H, 60)], windows, 60, 0);
        assert_eq!(plan.blocks.len(), 3);
        for pair in plan.blocks.windows(2) {
            assert!(pair[0].end <= pair[1].start, "{:?}", plan.blocks);
        }
        assert!(plan.at_risk.is_empty());
    }

    #[test]
    fn work_due_before_the_latest_window_end_is_at_risk() {
        // The later-starting window ends first; the horizon is still the 10 h window's end.
        let windows = vec![StudyWindow { start: 0, end: 10 * H }, StudyWindow { start: H, end: 2 * H }];
        let plan = plan_study(vec![item("long", 5 * H, 600)], windows, 60, 0);
        assert_eq!(plan.at_risk, vec![AtRisk { item_id: "long".into(), title: "long".into(), unscheduled_minutes: 300 }]);
    }

    #[test]
    fn work_due_after_the_horizon_is_not_at_risk() {
        let plan = plan_study(vec![item("paper", 100 * H, 600)], vec![StudyWindow { start: 0, end: H }], 60, 0);
        assert_eq!(plan.blocks.len(), 1);
        assert!(plan.at_risk.is_empty());
    }
}
