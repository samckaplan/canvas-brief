//! Study-time estimator that learns from the time you log.
//!
//! A one-layer network (a linear model on log-minutes) over sparse features of
//! the task: title words, list/course and a bias. It starts from a rule-based
//! prior so the first guess is sensible, and every task you complete with
//! logged time is one gradient step. Deliberately small: a few dozen personal
//! samples would overfit anything deeper.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::store::tokens;

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
pub struct Estimator {
    weights: HashMap<String, f64>,
    pub samples: u32,
}

/// Rule-based first guess, in minutes, from the task's wording.
pub fn prior_minutes(title: &str, priority: u8) -> f64 {
    // Letters and digits split apart so "HW3" and "Midterm2" still read as "hw" and "midterm".
    let spaced: String = title
        .to_lowercase()
        .chars()
        .fold(String::new(), |mut acc, c| {
            if acc.chars().last().is_some_and(|p| p.is_alphabetic() != c.is_alphabetic()) {
                acc.push(' ');
            }
            acc.push(c);
            acc
        });
    let words: Vec<String> =
        spaced.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(str::to_string).collect();
    let phrase = format!(" {} ", words.join(" "));
    // Whole words, allowing a plural, -ing or -ed ("tests", "readings", "quizzes", "tested"): "latest" is not "test", "ready" is not "read".
    let has = |keys: &[&str]| {
        keys.iter().any(|k| {
            if k.contains(' ') {
                phrase.contains(&format!(" {k} "))
            } else {
                words.iter().any(|w| w.strip_prefix(k).is_some_and(|rest| matches!(rest, "" | "s" | "es" | "zes" | "ing" | "ings" | "ed")))
            }
        })
    };
    let base = if has(&["exam", "midterm", "final", "test"]) {
        240.0
    } else if has(&["essay", "paper", "report", "project", "presentation"]) {
        180.0
    } else if has(&["problem set", "pset", "homework", "hw", "assignment"]) {
        120.0
    } else if has(&["quiz"]) {
        90.0
    } else if has(&["read", "chapter", "review"]) {
        60.0
    } else {
        45.0
    };
    base + if priority >= 3 { 30.0 } else { 0.0 }
}

fn features(title: &str, list: &str) -> Vec<String> {
    let mut f: Vec<String> = tokens(title).into_iter().map(|t| format!("w:{t}")).collect();
    f.sort();
    f.push(format!("list:{}", list.to_lowercase()));
    f.push("bias".into());
    f
}

const LEARNING_RATE: f64 = 0.5;

impl Estimator {
    fn adjustment(&self, f: &[String]) -> f64 {
        f.iter().filter_map(|k| self.weights.get(k)).sum()
    }

    pub fn predict(&self, title: &str, list: &str, priority: u8) -> f64 {
        let f = features(title, list);
        (prior_minutes(title, priority).ln() + self.adjustment(&f)).exp().clamp(10.0, 1_200.0)
    }

    /// One SGD step on squared error in log space: moves this task's own
    /// prediction halfway to what it really took, and similar tasks partway.
    pub fn train(&mut self, title: &str, list: &str, priority: u8, actual_minutes: f64) {
        if actual_minutes < 1.0 {
            return;
        }
        let f = features(title, list);
        let error = actual_minutes.ln() - (prior_minutes(title, priority).ln() + self.adjustment(&f));
        let step = LEARNING_RATE * error / f.len() as f64;
        for k in f {
            *self.weights.entry(k).or_insert(0.0) += step;
        }
        self.samples += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prior_reads_the_wording() {
        assert_eq!(prior_minutes("Midterm review", 0), 240.0);
        assert_eq!(prior_minutes("Read chapter 12", 0), 60.0);
        assert_eq!(prior_minutes("Buy milk", 3), 75.0);
        assert_eq!(prior_minutes("Ready the slides", 0), 45.0);
        assert_eq!(prior_minutes("Latest news", 0), 45.0);
        assert_eq!(prior_minutes("Finalize budget", 0), 45.0);
        assert_eq!(prior_minutes("Reading and tests", 0), 240.0);
        assert_eq!(prior_minutes("Problem set 7", 0), 120.0);
    }

    #[test]
    fn learns_from_logged_time_and_generalises_to_similar_tasks() {
        let mut m = Estimator::default();
        assert_eq!(m.predict("Problem set 4", "CS 161", 0).round(), 120.0);

        m.train("Problem set 3", "CS 161", 0, 240.0);
        let similar = m.predict("Problem set 4", "CS 161", 0);
        let unrelated = m.predict("Buy milk", "Errands", 0);
        assert!(similar > 140.0, "similar task should move up, got {similar}");
        assert!(unrelated < 55.0, "unrelated task should barely move, got {unrelated}");

        for n in 4..10 {
            m.train(&format!("Problem set {n}"), "CS 161", 0, 240.0);
        }
        let learned = m.predict("Problem set 10", "CS 161", 0);
        assert!((200.0..=260.0).contains(&learned), "should converge near 240, got {learned}");
        assert_eq!(m.samples, 7);
    }

    #[test]
    fn prior_handles_common_phrasings() {
        for (t, m) in [("Do the readings", 60.0), ("Quizzes Friday", 90.0), ("HW3", 120.0), ("pset7", 120.0), ("Midterm2", 240.0), ("tested", 240.0)] {
            assert_eq!(prior_minutes(t, 1), m, "{t}");
        }
        assert_eq!(prior_minutes("latest news", 1), 45.0);
    }
}
