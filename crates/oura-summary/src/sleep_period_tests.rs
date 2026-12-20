use super::*;
use std::collections::HashMap;

fn period(start_min: i64, end_min: i64) -> Night {
    Night {
        start_ds: start_min * 600,
        end_ds: end_min * 600,
        ..Default::default()
    }
}

fn unix(ds: i64, captured: i64) -> f64 {
    ds as f64 / 10.0 + captured as f64
}

#[test]
fn rest_never_becomes_main_and_missing_stages_do_not_mean_wake() {
    let mut nights = [period(60, 74), period(180, 480), period(660, 675)];
    let mut stages = HashMap::new();
    stages.insert((nights[1].start_ds, 0), json!({"stages": [4, 4]}));
    stages.insert((nights[2].start_ds, 0), json!({"stages": [4, 0]}));
    let kinds = |n: &[Night]| sleep_kinds(n, &stages, unix, 0.0, (5.0, 22.0));
    assert_eq!(kinds(&nights[..2]), ["rest", "rest"]);
    assert_eq!(kinds(&nights), ["rest", "rest", "main"]);
    nights[1].captured_unix = 86_400;
    assert_eq!(kinds(&nights), ["rest", "main", "main"]);
}

#[test]
fn daytime_can_cross_midnight_and_uses_local_time() {
    let empty = HashMap::new();
    let nights = [period(-90, 30), period(360, 660), period(900, 960)];
    assert_eq!(
        sleep_kinds(&nights, &empty, unix, 1.0, (20.0, 7.0)),
        ["nap", "main", "other"]
    );
    let nights = [period(60, 180), period(480, 960), period(1080, 1170)];
    assert_eq!(
        sleep_kinds(&nights, &empty, unix, 0.0, (5.0, 22.0)),
        ["other", "main", "nap"]
    );
    assert_eq!(daytime_window(&json!({"daytime_start_hour": 22})), (5.0, 22.0));
    assert_eq!(daytime_window(&json!({"daytime_end_hour": 25})), (5.0, 22.0));
}

#[test]
fn readiness_ignores_longer_secondary_periods() {
    let main = json!({
        "wake_ymd": "2026-03-01", "sleep_kind": "main",
        "start_ds": 0, "end_ds": 144000, "sleep_score": {"score": 75}
    });
    for kind in ["nap", "other", "rest"] {
        let secondary = json!({
            "wake_ymd": "2026-03-01", "sleep_kind": kind,
            "start_ds": 180000, "end_ds": 480000, "sleep_score": {"score": 10}
        });
        let scores = readiness::score_days(&[secondary, main.clone()], &json!({}));
        assert_eq!(scores[0]["score"], 75);
    }
}

#[test]
fn summary_reclassifies_manual_changes_and_preserves_shift_hours() {
    let nonce = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
    let dir = std::env::temp_dir().join(format!("open-health-periods-{nonce}"));
    std::fs::create_dir(&dir).unwrap();
    let db = dir.join("oura.db");
    drop(Store::open(&db).unwrap());
    let conn = rusqlite::Connection::open(&db).unwrap();
    let insert = |tag: u8, ds: i64, body: Value| {
        conn.execute(
            "INSERT INTO events (serial, tag, name, ring_timestamp, body, decoded_json, captured_unix)
             VALUES ('S1', ?1, 'sample', ?2, X'01', ?3, 1709337600)",
            rusqlite::params![tag, ds, body.to_string()],
        ).unwrap();
    };
    insert(0x42, 0, json!({"unix_time": 1709251200}));
    for (start, end) in [(60, 300), (600, 960), (1080, 1090), (1350, 1390)] {
        insert(0x76, end * 600, json!({"bedtime_start_ds": start * 600, "bedtime_end_ds": end * 600}));
    }
    drop(conn);
    let summary = || build_summary(&db, 0, &NoModelRunner).unwrap();
    let initial = summary();
    let nights = initial["nights"].as_array().unwrap();
    assert_eq!(nights.len(), 4);
    assert_eq!(nights[0]["sleep_kind"], "other");
    assert_eq!(nights[1]["sleep_kind"], "rest");
    assert_eq!(nights[2]["sleep_kind"], "nap");
    assert_eq!(nights[2]["is_nap"], true);
    assert_eq!(nights[3]["sleep_kind"], "main");
    std::fs::write(
        bedtime_overrides_path(&db),
        br#"{"36000":{"start_ds":36000,"end_ds":72000}}"#,
    ).unwrap();
    let changed = summary();
    assert_eq!(changed["nights"][3]["bedtime_manual"], true);
    assert_eq!(changed["nights"][3]["sleep_kind"], "other");
    assert_eq!(changed["nights"][2]["sleep_kind"], "main");
    write_profile(&db, &json!({"daytime_start_hour": 21.5, "daytime_end_hour": 7.0})).unwrap();
    write_profile(&db, &json!({"age": 31})).unwrap();
    let shifted = summary();
    assert_eq!(shifted["profile"]["daytime_start_hour"], 21.5);
    assert_eq!(shifted["nights"][3]["sleep_kind"], "nap");
    assert_eq!(shifted["nights"][2]["sleep_kind"], "main");
    std::fs::remove_dir_all(&dir).unwrap();
}
