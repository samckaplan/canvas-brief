//! The habit loop: streaks with freezes, daily goal rings and awards.
//! Everything is derived from completions and logged study time, including
//! completion facts retained when a task is deleted. Days are local day numbers.

use std::collections::{BTreeMap, HashMap, HashSet};

/// One local day of activity.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(crate) struct Day {
    pub tasks: u32,
    pub minutes: u32,
    /// Linked school tasks finished at least a day before they were due.
    pub ahead: u32,
    /// Tasks finished between 4 and 8 AM (not all-nighters).
    pub early: u32,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, serde::Serialize)]
pub struct DayActivity {
    /// Local day number (days since 1970-01-01).
    pub day: i64,
    pub tasks: u32,
    pub minutes: u32,
    pub active: bool,
    /// A streak freeze covered this day.
    pub frozen: bool,
    pub goal_met: bool,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, serde::Serialize)]
pub struct Award {
    pub id: String,
    pub title: String,
    pub detail: String,
    /// SF Symbol shown until the badge artwork exists.
    pub symbol: String,
    pub earned_day: Option<i64>,
    /// 0…1 towards earning it.
    pub progress: f64,
}

#[cfg_attr(feature = "ffi", derive(uniffi::Record))]
#[derive(Clone, Debug, PartialEq, serde::Serialize)]
pub struct DailyProgress {
    pub streak: u32,
    pub best_streak: u32,
    /// Freezes in reserve (one earned per 7 streak days, at most 2).
    pub freezes: u32,
    pub active_today: bool,
    pub goal_met_today: bool,
    pub today_tasks: u32,
    pub today_minutes: u32,
    /// The last seven days, oldest first.
    pub week: Vec<DayActivity>,
    pub total_tasks: u32,
    pub total_minutes: u32,
    pub awards: Vec<Award>,
}

pub const MAX_FREEZES: u32 = 2;

struct Spec {
    id: &'static str,
    title: &'static str,
    detail: &'static str,
    symbol: &'static str,
    target: u32,
}

const AWARDS: &[Spec] = &[
    Spec { id: "first-task", title: "First Task", detail: "Complete your first task.", symbol: "checkmark.circle.fill", target: 1 },
    Spec { id: "streak-7", title: "Week Streak", detail: "Keep a 7-day streak.", symbol: "flame.fill", target: 7 },
    Spec { id: "streak-30", title: "Month Streak", detail: "Keep a 30-day streak.", symbol: "flame.fill", target: 30 },
    Spec { id: "streak-100", title: "100-Day Streak", detail: "Keep a 100-day streak.", symbol: "flame.fill", target: 100 },
    Spec { id: "perfect-week", title: "Perfect Week", detail: "Close both rings 7 days in a row.", symbol: "star.circle.fill", target: 7 },
    Spec { id: "ahead", title: "Ahead of Schedule", detail: "Finish 5 assignments at least a day early.", symbol: "calendar.badge.checkmark", target: 5 },
    Spec { id: "early-bird", title: "Early Bird", detail: "Finish a task between 4 and 8 AM.", symbol: "sunrise.fill", target: 1 },
    Spec { id: "focus-10", title: "10 Hours of Focus", detail: "Log 10 hours of study time.", symbol: "timer", target: 600 },
    Spec { id: "focus-50", title: "50 Hours of Focus", detail: "Log 50 hours of study time.", symbol: "brain.head.profile", target: 3000 },
    Spec { id: "tasks-100", title: "100 Tasks", detail: "Complete 100 tasks.", symbol: "checklist", target: 100 },
];

pub(crate) fn compute(days: &BTreeMap<i64, Day>, today: i64, goal_tasks: u32, goal_minutes: u32) -> DailyProgress {
    let goal_tasks = goal_tasks.max(1);
    let met = |d: &Day| d.tasks >= goal_tasks && d.minutes >= goal_minutes;
    let first = days.keys().next().copied().unwrap_or(today).min(today);

    let (mut streak, mut best, mut freezes) = (0u32, 0u32, 0u32);
    let (mut goal_run, mut best_goal_run) = (0u32, 0u32);
    let (mut tasks, mut minutes, mut ahead, mut early) = (0u32, 0u32, 0u32, 0u32);
    let mut frozen = HashSet::new();
    let mut earned: HashMap<&str, i64> = HashMap::new();

    for d in first..=today {
        let day = days.get(&d).copied().unwrap_or_default();
        if day.tasks > 0 || day.minutes > 0 {
            streak += 1;
            if streak % 7 == 0 && freezes < MAX_FREEZES {
                freezes += 1;
            }
        } else if d < today {
            // Today isn't over yet, so only past days can break the streak.
            if streak > 0 && freezes > 0 {
                freezes -= 1;
                frozen.insert(d);
            } else {
                streak = 0;
            }
        }
        best = best.max(streak);
        if met(&day) {
            goal_run += 1;
        } else if d < today {
            goal_run = 0;
        }
        best_goal_run = best_goal_run.max(goal_run);
        tasks += day.tasks;
        minutes += day.minutes;
        ahead += day.ahead;
        early += day.early;

        for s in AWARDS {
            let value = value_of(s.id, best, best_goal_run, tasks, minutes, ahead, early);
            if value >= s.target {
                earned.entry(s.id).or_insert(d);
            }
        }
    }

    let today_day = days.get(&today).copied().unwrap_or_default();
    let week = (today - 6..=today)
        .map(|d| {
            let day = days.get(&d).copied().unwrap_or_default();
            DayActivity {
                day: d,
                tasks: day.tasks,
                minutes: day.minutes,
                active: day.tasks > 0 || day.minutes > 0,
                frozen: frozen.contains(&d),
                goal_met: met(&day),
            }
        })
        .collect();
    let awards = AWARDS
        .iter()
        .map(|s| {
            let value = value_of(s.id, best, best_goal_run, tasks, minutes, ahead, early);
            Award {
                id: s.id.into(),
                title: s.title.into(),
                detail: s.detail.into(),
                symbol: s.symbol.into(),
                earned_day: earned.get(s.id).copied(),
                progress: (f64::from(value) / f64::from(s.target)).min(1.0),
            }
        })
        .collect();

    DailyProgress {
        streak,
        best_streak: best,
        freezes,
        active_today: today_day.tasks > 0 || today_day.minutes > 0,
        goal_met_today: met(&today_day),
        today_tasks: today_day.tasks,
        today_minutes: today_day.minutes,
        week,
        total_tasks: tasks,
        total_minutes: minutes,
        awards,
    }
}

fn value_of(id: &str, best: u32, goal_run: u32, tasks: u32, minutes: u32, ahead: u32, early: u32) -> u32 {
    match id {
        "first-task" | "tasks-100" => tasks,
        "streak-7" | "streak-30" | "streak-100" => best,
        "perfect-week" => goal_run,
        "ahead" => ahead,
        "early-bird" => early,
        _ => minutes,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn history(active: &[i64]) -> BTreeMap<i64, Day> {
        active.iter().map(|&d| (d, Day { tasks: 1, ..Default::default() })).collect()
    }

    #[test]
    fn empty_history() {
        let p = compute(&BTreeMap::new(), 100, 3, 30);
        assert_eq!((p.streak, p.best_streak, p.freezes, p.active_today), (0, 0, 0, false));
        assert_eq!(p.week.len(), 7);
        assert!(p.awards.iter().all(|a| a.earned_day.is_none()));
    }

    #[test]
    fn today_not_done_keeps_streak() {
        let p = compute(&history(&[97, 98, 99]), 100, 1, 0);
        assert_eq!(p.streak, 3);
        assert!(!p.active_today);
    }

    #[test]
    fn missed_day_breaks_without_freeze() {
        let p = compute(&history(&[95, 96, 98, 99, 100]), 100, 1, 0);
        assert_eq!((p.streak, p.best_streak), (3, 3));
    }

    #[test]
    fn freeze_earned_after_seven_days_covers_one_miss() {
        let days: Vec<i64> = (1..=7).chain(9..=10).collect();
        let p = compute(&history(&days), 10, 1, 0);
        assert_eq!(p.streak, 9, "day 8 was frozen, not counted, and did not break the streak");
        assert_eq!(p.freezes, 0);
        assert!(p.week.iter().any(|d| d.day == 8 && d.frozen));
        assert_eq!(p.awards.iter().find(|a| a.id == "streak-7").unwrap().earned_day, Some(7));
    }

    #[test]
    fn freezes_cap_at_two() {
        let days: Vec<i64> = (1..=30).collect();
        assert_eq!(compute(&history(&days), 30, 1, 0).freezes, MAX_FREEZES);
    }

    #[test]
    fn goal_needs_both_rings() {
        let mut days = BTreeMap::new();
        days.insert(10, Day { tasks: 3, minutes: 20, ..Default::default() });
        assert!(!compute(&days, 10, 3, 30).goal_met_today);
        days.insert(10, Day { tasks: 3, minutes: 30, ..Default::default() });
        assert!(compute(&days, 10, 3, 30).goal_met_today);
    }

    #[test]
    fn award_progress() {
        let mut days = BTreeMap::new();
        days.insert(5, Day { tasks: 2, minutes: 300, ahead: 1, early: 1 });
        let p = compute(&days, 5, 1, 0);
        let get = |id: &str| p.awards.iter().find(|a| a.id == id).unwrap().clone();
        assert_eq!(get("first-task").earned_day, Some(5));
        assert_eq!(get("early-bird").earned_day, Some(5));
        assert_eq!(get("focus-10").progress, 0.5);
        assert_eq!(get("ahead").progress, 0.2);
        assert!(get("tasks-100").earned_day.is_none());
    }
}
