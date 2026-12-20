//! Morning estimate based on danmazzella/open_health, revision ecffab3 (MIT).
//! The weights and curves describe a local estimate. They have no clinical validation.

use super::sleep_score::{causal_baseline, curve, MIN_BASELINE_NIGHTS, MIN_BASELINE_SLEEP_DS};
use super::{civil, days_from_civil, mean, median_of, SLEEP_NEED_DEFAULT_H};
use serde_json::{json, Value};
use std::collections::BTreeMap;

const WINDOW: i64 = 14;
const ACTIVITY_TARGET_KCAL: f64 = 400.0;

fn wake_day(night: &Value) -> Option<i64> {
    let mut parts = night["wake_ymd"].as_str()?.split('-');
    let year = parts.next()?.parse().ok()?;
    let month = parts.next()?.parse().ok()?;
    let day = parts.next()?.parse().ok()?;
    Some(days_from_civil(year, month, day))
}

// Use the measured time of the lowest five-point average. Do not span gaps in the signal.
fn hours_before_wake(night: &Value) -> Option<f64> {
    let end = night["end_unix"].as_f64()?;
    let samples = night["series_t"]["hr"].as_array()?;
    if samples.len() < 10 {
        return None;
    }
    let (_, at) = samples
        .windows(5)
        .filter_map(|window| {
            let span = window[4][0].as_f64()? - window[0][0].as_f64()?;
            if !(0.0..=30.0 * 60.0).contains(&span) {
                return None;
            }
            let total = window.iter().try_fold(0.0, |sum, pair| {
                pair[1].as_f64().filter(|v| *v > 0.0).map(|v| sum + v)
            })?;
            Some((total, window[2][0].as_f64()?))
        })
        .min_by(|a, b| a.0.total_cmp(&b.0))?;
    Some((end - at) / 3600.0)
}

fn sleep_hours(night: &Value) -> Option<f64> {
    night["metrics"]["asleep_min"].as_f64().map(|m| m / 60.0)
}

fn score_day(
    day: i64,
    current: &Value,
    history: &BTreeMap<i64, &Value>,
    activity: &Value,
) -> Option<Value> {
    let prior = |key: &str| {
        history
            .range(day - WINDOW..day)
            .filter_map(|(_, night)| night[key].as_f64())
            .collect::<Vec<_>>()
    };
    let baseline = |key: &str| {
        let values = prior(key);
        if values.len() < MIN_BASELINE_NIGHTS {
            return None;
        }
        median_of(&values)
    };
    let mut parts = Vec::new();

    if let (Some(hr), Some(base)) = (current["rhr"].as_f64(), baseline("rhr")) {
        let points = [(-3., 100.), (0., 92.), (3., 70.), (6., 40.), (10., 10.)];
        parts.push(("resting_hr", 17, curve(hr - base, &points)));
    }
    if let Some(score) = current["sleep_score"]["score"].as_f64() {
        parts.push(("previous_night", 15, score));
    } else if let Some(hours) = sleep_hours(current) {
        let points = [(4., 20.), (6., 60.), (7., 85.), (8., 100.)];
        parts.push(("previous_night", 15, curve(hours, &points)));
    }
    if let Some((base, sd)) = causal_baseline(&prior("hrv_ms")) {
        if let Some(hrv) = current["hrv_ms"].as_f64() {
            let recent: Vec<_> = history
                .range(day - 2..day)
                .filter_map(|(_, n)| n["hrv_ms"].as_f64())
                .chain([hrv])
                .collect();
            let z = (mean(&recent)? - base) / sd.max(1.0);
            let points = [(-2., 20.), (-1., 60.), (-0.3, 85.), (0.3, 100.)];
            parts.push(("hrv_balance", 15, curve(z, &points)));
        }
    }
    if let (Some(temp), Some(base)) = (current["skin_temp"].as_f64(), baseline("skin_temp")) {
        let points = [(0.1, 100.), (0.3, 85.), (0.6, 55.), (1., 20.)];
        parts.push(("temperature", 13, curve((temp - base).abs(), &points)));
    }
    let sleep: Vec<_> = history
        .range(day - WINDOW + 1..=day)
        .filter_map(|(_, n)| sleep_hours(n))
        .collect();
    if sleep.len() >= MIN_BASELINE_NIGHTS && sleep_hours(current).is_some() {
        let points = [(0.6, 20.), (0.8, 60.), (0.9, 85.), (1., 100.)];
        let ratio = mean(&sleep)? / SLEEP_NEED_DEFAULT_H;
        parts.push(("sleep_balance", 12, curve(ratio, &points)));
    }
    if let Some(hours) = hours_before_wake(current) {
        let points = [(0.5, 20.), (2., 50.), (4., 80.), (6., 100.)];
        parts.push(("recovery_index", 10, curve(hours, &points)));
    }
    if parts.is_empty() {
        return None;
    }
    // Activity on the wake date is still incomplete and could change a past morning's score.
    let kcal = |d| {
        let (y, m, d) = civil(d);
        activity[format!("{y:04}-{m:02}-{d:02}")]["active_kcal"].as_f64()
    };
    if let Some(yesterday) = kcal(day - 1) {
        let points = [
            (0., 50.), (0.5, 85.), (0.8, 100.), (1.5, 100.), (2.5, 60.), (4., 30.),
        ];
        let ratio = yesterday / ACTIVITY_TARGET_KCAL;
        parts.push(("previous_day_activity", 10, curve(ratio, &points)));
    }
    let active: Vec<_> = (day - WINDOW..day).filter_map(kcal).collect();
    if active.len() >= MIN_BASELINE_NIGHTS {
        let points = [
            (0.2, 30.), (0.5, 65.), (0.8, 90.), (1., 100.), (2., 100.), (3., 75.),
        ];
        let ratio = mean(&active)? / ACTIVITY_TARGET_KCAL;
        parts.push(("activity_balance", 7, curve(ratio, &points)));
    }
    let mut total = 0.0;
    let mut weights = 0;
    let mut contributors = Vec::with_capacity(parts.len());
    for (key, weight, score) in parts {
        total += f64::from(weight) * score;
        weights += weight;
        contributors.push(json!({"key": key, "weight": weight, "score": score.round() as i32}));
    }
    let count = history.range(day - WINDOW + 1..=day).count();
    Some(json!({
        "date": current["wake_ymd"],
        "score": (total / f64::from(weights)).round() as i32,
        "provisional": count < WINDOW as usize,
        "nights_of_history": count,
        "contributors": contributors,
    }))
}

pub(super) fn score_days(nights: &[Value], activity: &Value) -> Vec<Value> {
    let duration = |n: &Value| -> Option<i64> {
        Some(n["end_ds"].as_i64()? - n["start_ds"].as_i64()?)
    };
    let mut main = BTreeMap::<i64, &Value>::new();
    for night in nights {
        if night["sleep_kind"].as_str().is_some_and(|kind| kind != "main")
            || night["is_nap"].as_bool() == Some(true)
        {
            continue;
        }
        let Some(day) = wake_day(night) else {
            continue;
        };
        let Some(span) = duration(night) else {
            continue;
        };
        if span < MIN_BASELINE_SLEEP_DS {
            continue;
        }
        if sleep_hours(night).is_none()
            && night["sleep_score"]["score"].is_null()
            && night["rhr"].is_null()
            && night["hrv_ms"].is_null()
            && night["skin_temp"].is_null()
        {
            continue;
        }
        let selected = main.entry(day).or_insert(night);
        if Some(span) > duration(selected) {
            *selected = night;
        }
    }
    main.iter()
        .filter_map(|(&day, night)| score_day(day, night, &main, activity))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn night(day: i64) -> Value {
        json!({
            "wake_ymd": format!("2026-03-{day:02}"),
            "start_ds": 1000, "end_ds": 289000,
            "rhr": 54, "hrv_ms": 60, "skin_temp": 34.8,
            "metrics": {"asleep_min": 450},
            "sleep_score": {"score": 83},
        })
    }

    #[test]
    fn only_observed_inputs_score_the_longest_sleep_per_wake_day() {
        let activity = json!({"2026-02-28": {"active_kcal": 400}});
        let window = json!({"wake_ymd":"2026-03-01", "start_ds":0, "end_ds":288000});
        assert!(score_days(&[window], &activity).is_empty());
        let mut nap = night(2);
        nap["end_ds"] = json!(36000);
        let mut shorter = night(1);
        shorter["end_ds"] = json!(150000);
        shorter["sleep_score"]["score"] = json!(20);
        let scores = score_days(&[shorter, nap, night(1)], &activity);
        assert_eq!(scores.len(), 1);
        assert_eq!(scores[0]["date"], "2026-03-01");
        assert_eq!(scores[0]["provisional"], true);
        assert_eq!(scores[0]["score"], 90);
        assert_eq!(scores[0]["contributors"].as_array().unwrap().len(), 2);
    }

    #[test]
    fn baselines_exclude_today_and_later_input_never_changes_a_score() {
        let mut nights: Vec<_> = (1..=14).rev().map(night).collect();
        let activity = json!({});
        let before = score_days(&nights, &activity);
        assert_eq!(before[0]["score"], 83);
        assert_eq!(before[2]["contributors"].as_array().unwrap().len(), 2);
        assert_eq!(before[3]["contributors"].as_array().unwrap().len(), 5);
        assert_eq!(before[13]["provisional"], false);
        assert_eq!(before[13]["nights_of_history"], 14);
        let mut next = night(15);
        next["rhr"] = json!(68);
        next["hrv_ms"] = json!(30);
        next["skin_temp"] = json!(35.9);
        nights.push(next);
        let after = score_days(&nights, &json!({"2026-03-14": {"active_kcal": 350}}));
        assert_eq!(before.as_slice(), &after[..14]);
        assert!(after[14]["score"].as_i64().unwrap() < before[13]["score"].as_i64().unwrap());
    }

    #[test]
    fn recovery_uses_timed_heart_rates_and_skips_sparse_intervals() {
        let mut n = night(1);
        n["end_unix"] = json!(30000);
        let hr: Vec<_> = (0..10).map(|i| [300 * i, 60 - i]).collect();
        n["series_t"] = json!({"hr": hr});
        assert_eq!(hours_before_wake(&n), Some((30000. - 2100.) / 3600.));
        let sparse: Vec<_> = (0..10).map(|i| [3000 * i, 60 - i]).collect();
        n["series_t"] = json!({"hr": sparse});
        assert_eq!(hours_before_wake(&n), None);
    }

    #[test]
    fn every_contributor_uses_available_measurements() {
        let mut nights: Vec<_> = (1..=4).map(night).collect();
        let hr: Vec<_> = (0..10).map(|i| [300 * i, 60 - i]).collect();
        nights[3]["end_unix"] = json!(28800);
        nights[3]["series_t"] = json!({"hr": hr});
        let activity = json!({
            "2026-03-01": {"active_kcal": 300},
            "2026-03-02": {"active_kcal": 400},
            "2026-03-03": {"active_kcal": 500},
        });
        let scores = score_days(&nights, &activity);
        let parts = scores[3]["contributors"].as_array().unwrap();
        assert_eq!(parts.len(), 8);
        assert_eq!(parts.iter().map(|p| p["weight"].as_i64().unwrap()).sum::<i64>(), 99);
        assert!(parts.iter().all(|p| (0..=100).contains(&p["score"].as_i64().unwrap())));
    }
}
