use super::{
    hypnogram, Demographics, Night, RingClock, EPOCH_ALIGNMENT_SLACK_S, MAX_SLEEP_SUPPORT_GAP_DS,
    MIN_DERIVED_BED_DS,
};
use oura_analysis::ported::sleepstaging::{events, pipeline};
use serde_json::{json, Value};
use std::collections::{hash_map::DefaultHasher, BTreeMap, HashMap};
use std::hash::{Hash, Hasher};
use std::path::Path;
use std::time::{Duration, Instant};

type Event = (i64, u8, String, i64);
type Prediction = (i64, Vec<i64>);
type Cache = BTreeMap<u64, Option<Prediction>>;
const EPOCH_MS: i64 = 30_000;
const BEATS: u8 = 1;
const MOTION: u8 = 2;
const TEMPERATURE: u8 = 4;

#[derive(Default)]
pub(super) struct SignalCoverage {
    start: i64,
    end: i64,
    first: i64,
    slots: Vec<u8>,
}

impl SignalCoverage {
    pub(super) fn new(start: f64, end: f64) -> Self {
        let start = (start * 1000.0).round() as i64;
        let end = (end * 1000.0).round() as i64;
        if end <= start || end - start > 48 * 3600 * 1000 {
            return Self::default();
        }
        let first = start.div_euclid(EPOCH_MS);
        let count = (end - 1).div_euclid(EPOCH_MS) - first + 1;
        Self { start, end, first, slots: vec![0; count as usize] }
    }

    fn mark(&mut self, time: i64, signal: u8) {
        if (self.start..self.end).contains(&time) {
            self.slots[(time.div_euclid(EPOCH_MS) - self.first) as usize] |= signal;
        }
    }

    pub(super) fn record(&mut self, unix: f64, tag: u8, packet: &Value) {
        let mut time = (unix * 1000.0).round() as i64;
        match tag {
            0x60 => {
                if let Some(intervals) = packet["ibi_ms"].as_array() {
                    for interval in intervals.iter().rev().filter_map(Value::as_u64) {
                        if interval > 0 && interval <= u16::MAX as u64 {
                            time -= interval as i64;
                            self.mark(time, BEATS);
                        }
                    }
                }
            }
            0x72 if packet["acm_mad"].as_array().is_some_and(|a| a.len() >= 6) => {
                self.mark(time, MOTION);
            }
            0x75 => {
                if let Some(temps) = packet["temps_c"].as_array() {
                    for temp in temps.iter().rev() {
                        if temp.as_f64().is_some_and(|c| c >= 10.0) {
                            self.mark(time, TEMPERATURE);
                        }
                        time -= EPOCH_MS;
                    }
                }
            }
            _ => {}
        }
    }

    pub(super) fn missing_seconds(&self) -> Option<Value> {
        if self.slots.is_empty() {
            return None;
        }
        let missing = |signal| {
            let mut ms = 0;
            for (i, flags) in self.slots.iter().enumerate() {
                if flags & signal == 0 {
                    let at = (self.first + i as i64) * EPOCH_MS;
                    ms += (at + EPOCH_MS).min(self.end) - at.max(self.start);
                }
            }
            (ms + 500) / 1000
        };
        Some(json!({
            "beats": missing(BEATS), "motion": missing(MOTION), "temperature": missing(TEMPERATURE),
        }))
    }

    fn mask_gaps(&self, first_ms: i64, stages: &mut [i64]) {
        let offset = first_ms.div_euclid(EPOCH_MS) - self.first;
        for (i, stage) in stages.iter_mut().enumerate() {
            let index = (i as i64 + offset) as usize;
            if self.slots.get(index).copied() != Some(BEATS | MOTION | TEMPERATURE) {
                *stage = 0;
            }
        }
    }
}

pub(super) fn estimate(
    db: &Path,
    events: &[Event],
    clock: &RingClock,
    profile: &Demographics,
    nights: &mut [Night],
    results: &mut HashMap<(i64, i64), Value>,
) {
    let mut pending: Vec<_> = nights
        .iter_mut()
        .filter(|n| {
            let key = (n.start_ds, n.captured_unix);
            // A partial ring report has no efficiency value.
            results.get(&key).is_none_or(|h| h["efficiency_pct"].is_null())
        })
        .collect();
    if pending.is_empty() {
        return;
    }
    pending.sort_by(|a, b| {
        clock.unix_s(b.end_ds, b.captured_unix)
            .total_cmp(&clock.unix_s(a.end_ds, a.captured_unix))
    });
    let mut index: Vec<_> = (0..events.len())
        .filter(|&i| matches!(events[i].1, 0x60 | 0x72 | 0x75))
        .collect();
    index.sort_unstable_by_key(|&i| events[i].0);
    let scalars =
        events::profile_scalars(profile.age, profile.height_m, profile.weight_kg, profile.sex);
    let path = db.with_added_extension("xgb.json");
    let saved = read_cache(&path);
    let can_write = saved.is_some();
    let mut cache = saved.unwrap_or_default();
    let mut current = Cache::new();
    let mut changed = false;
    // Both foreground and background refreshes can request this summary.
    let deadline = Instant::now() + Duration::from_secs(2);
    for night in pending {
        let Some((key, rows)) = window(events, &index, clock, night, scalars) else {
            night.staging_issue = Some("no_dated_signals");
            continue;
        };
        let has = |tag| rows.iter().any(|&i| events[i].1 == tag);
        night.staging_issue = if !has(0x60) {
            Some("missing_beats")
        } else if !has(0x72) {
            Some("missing_motion")
        } else if !has(0x75) {
            Some("missing_temperature")
        } else {
            None
        };
        if night.staging_issue.is_some() {
            continue;
        }
        let valid = |result: &Prediction| {
            let (first_ms, stages) = result;
            let expected = (night.end_ds - night.start_ds) as f64 / 300.0;
            let start = clock.unix_s(night.start_ds, night.captured_unix);
            let end = clock.unix_s(night.end_ds, night.captured_unix);
            let last_end = *first_ms as f64 / 1000.0 + stages.len() as f64 * 30.0;
            (*first_ms as f64 / 1000.0 - start).abs() <= 30.0
                && (last_end - end).abs() <= 30.0
                && !stages.is_empty()
                && (stages.len() as f64 - expected).abs() <= 2.0
                && stages.iter().all(|s| (0..=4).contains(s))
                && stages.iter().any(|&s| s != 0)
        };
        let cached = cache.remove(&key).filter(|v| v.as_ref().is_none_or(valid));
        let prediction = if let Some(saved) = cached {
            saved
        } else if Instant::now() < deadline {
            changed = true;
            let signals: Vec<_> = rows.into_iter().map(|i| events[i].clone()).collect();
            classify(&signals, clock, night, scalars).filter(valid)
        } else {
            night.staging_issue = Some("pending");
            continue;
        };
        if let Some((first_ms, stages)) = &prediction {
            let mut covered = stages.clone();
            night.coverage.mask_gaps(*first_ms, &mut covered);
            let key = (night.start_ds, night.captured_unix);
            let recorded = results.get(&key)
                .and_then(|h| h["stages"].as_array())
                .map_or(0, |s| s.iter().filter(|v| v.as_i64().is_some_and(|c| (1..=4).contains(&c))).count());
            let known = covered.iter().filter(|&&c| c != 0).count();
            if known < stages.len() {
                night.staging_issue = Some("signal_gaps");
            }
            if known > recorded {
                let mut report = hypnogram(night.start_ds, &covered, "xgb");
                report["stages_t0_unix"] = json!(*first_ms as f64 / 1000.0);
                results.insert(key, report);
            }
        } else {
            night.staging_issue = Some("no_prediction");
        }
        current.insert(key, prediction);
    }
    if can_write && (changed || !cache.is_empty()) {
        if let Err(error) = save_cache(&path, &current) {
            eprintln!("Cannot save the sleep cache. Check the available storage. {error}");
        }
    }
}

fn window(
    events: &[Event],
    index: &[usize],
    clock: &RingClock,
    night: &Night,
    scalars: [f32; 3],
) -> Option<(u64, Vec<usize>)> {
    if night.end_ds <= night.start_ds {
        return None;
    }
    let mut hash = DefaultHasher::new();
    ("xgb-v3", night.captured_unix, scalars.map(f32::to_bits)).hash(&mut hash);
    for ds in [night.start_ds, night.end_ds] {
        let time = clock.resolve(ds, night.captured_unix);
        if !time.source.is_dated() {
            return None;
        }
        (ds, time.unix.to_bits()).hash(&mut hash);
    }
    // A packet near the end can contain earlier samples. The collector uses ten minutes.
    let start = index.partition_point(|&i| events[i].0 < night.start_ds - 6000);
    let end = index.partition_point(|&i| events[i].0 <= night.end_ds + 6000);
    let mut rows = index[start..end].to_vec();
    rows.sort_unstable();
    rows.retain(|&i| {
        let (ds, _, _, captured) = events[i];
        let time = clock.resolve(ds, captured);
        if !time.source.is_dated()
            || (time.unix - clock.unix_s(ds, night.captured_unix)).abs() > EPOCH_ALIGNMENT_SLACK_S
        {
            return false;
        }
        events[i].hash(&mut hash);
        time.unix.to_bits().hash(&mut hash);
        true
    });
    (!rows.is_empty()).then(|| (hash.finish(), rows))
}

fn covers_window(data: &events::StagerInputs, times: impl Iterator<Item = i64>) -> bool {
    let max_gap = MAX_SLEEP_SUPPORT_GAP_DS * 100;
    let mut previous = data.start_ms;
    let mut samples = 0;
    for time in times {
        if time - previous > max_gap {
            return false;
        }
        if samples == 0 || time > previous {
            previous = time;
            samples += 1;
        }
    }
    samples >= 2 && data.end_ms - previous <= max_gap
}

fn has_coverage(data: &events::StagerInputs) -> bool {
    // The model rounds temperatures to the nearest epoch and excludes the final boundary.
    let end = data.end_ms.div_euclid(EPOCH_MS) * EPOCH_MS;
    let temperatures = data.temp.iter().filter_map(|&(t, c)| {
        (c >= 10.0 && t + EPOCH_MS / 2 < end).then_some(t)
    });
    let beats = data.beats.iter().filter_map(|&(t, _, _, valid)| (valid == 1.0).then_some(t));
    data.end_ms - data.start_ms >= EPOCH_MS
        && covers_window(data, data.acm.iter().map(|row| row.0))
        && covers_window(data, temperatures)
        && covers_window(data, beats)
}

fn classify(
    signals: &[Event],
    clock: &RingClock,
    night: &Night,
    scalars: [f32; 3],
) -> Option<Prediction> {
    // Use the summary clock for each signal so that repeated counters cannot mix two boots.
    let data = events::collect(
        signals,
        &|ds, captured| clock.unix_s(ds, captured),
        night.start_ds,
        night.end_ds,
        night.captured_unix,
        scalars,
    )
    .ok()?;
    if has_coverage(&data) {
        return stage(data);
    }
    stage_sections(&data, &night.coverage)
}

fn stage_sections(data: &events::StagerInputs, coverage: &SignalCoverage) -> Option<Prediction> {
    // Keep the original time grid. Never run the model across a long sensor gap.
    let first = coverage.first * EPOCH_MS;
    let mut supported = vec![false; coverage.slots.len()];
    for &(time, _, _, valid) in &data.beats {
        let i = (time.div_euclid(EPOCH_MS) - coverage.first) as usize;
        if valid == 1.0 && coverage.slots.get(i) == Some(&(BEATS | MOTION | TEMPERATURE)) {
            supported[i] = true;
        }
    }
    let mut stages = vec![0; supported.len()];
    let mut indices = (0..supported.len()).filter(|&i| supported[i]).peekable();
    while let Some(start) = indices.next() {
        let mut last = start;
        while let Some(&next) = indices.peek() {
            if (next - last) as i64 * EPOCH_MS > MAX_SLEEP_SUPPORT_GAP_DS * 100 {
                break;
            }
            last = next;
            indices.next();
        }
        let start_ms = (first + start as i64 * EPOCH_MS).max(data.start_ms);
        let end_ms = (first + (last + 1) as i64 * EPOCH_MS).min(data.end_ms);
        if end_ms - start_ms < MIN_DERIVED_BED_DS * 100 {
            continue;
        }
        let window = start_ms..end_ms;
        let beats: Vec<_> = data.beats.iter().copied().filter(|b| window.contains(&b.0)).collect();
        let section = events::StagerInputs {
            start_ms,
            end_ms,
            raw_beats: beats.len(),
            beats,
            acm: data.acm.iter().copied().filter(|m| window.contains(&m.0)).collect(),
            temp: data.temp.iter().copied().filter(|t| window.contains(&t.0)).collect(),
            scalars: data.scalars,
        };
        if !has_coverage(&section) {
            continue;
        }
        let Some((at, values)) = stage(section) else { continue };
        if at != first + start as i64 * EPOCH_MS || values.len() > last + 1 - start {
            continue;
        }
        for (i, code) in (start..=last).zip(values) {
            if supported[i] {
                stages[i] = code;
            }
        }
    }
    stages.iter().any(|&s| s != 0).then_some((first, stages))
}

fn stage(data: events::StagerInputs) -> Option<Prediction> {
    let (motion_time, motion): (Vec<_>, Vec<_>) = data.acm.into_iter().unzip();
    let (temp_time, temp): (Vec<_>, Vec<_>) = data.temp.into_iter().unzip();
    let (beat_time, beats): (Vec<_>, Vec<_>) = data
        .beats
        .into_iter()
        .map(|(time, interval, amplitude, valid)| (time, [interval, amplitude, valid]))
        .unzip();
    let input = pipeline::Inputs {
        acm_values: &motion,
        acm_timestamps: &motion_time,
        ibi_values: &beats,
        ibi_timestamps: &beat_time,
        temp_values: &temp,
        temp_timestamps: &temp_time,
        scalars: data.scalars,
        bedtime: [data.start_ms, data.end_ms],
    };
    let output = pipeline::stage_night_default(&input, true, true).ok()?;
    let first = *output.timestamps_ms.first()?;
    if output.timestamps_ms.windows(2).any(|p| p[1] - p[0] != EPOCH_MS) {
        return None;
    }
    let stages = output.stages.col(0).into_iter().map(|s| s as i64).collect();
    Some((first, stages))
}

fn read_cache(path: &Path) -> Option<Cache> {
    match std::fs::read(path) {
        Ok(bytes) => match serde_json::from_slice(&bytes) {
            Ok(cache) => return Some(cache),
            Err(error) => eprintln!("Cannot read the sleep cache. The app will rebuild it. {error}"),
        },
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => {
            eprintln!("Cannot open the sleep cache. Check file access. {error}");
            return None;
        }
    }
    Some(Cache::new())
}

fn save_cache(path: &Path, cache: &Cache) -> std::io::Result<()> {
    use std::io::Write;
    let tmp = path.with_extension("tmp");
    let mut options = std::fs::OpenOptions::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.create(true).write(true).truncate(true).open(&tmp)?;
    file.write_all(&serde_json::to_vec(cache)?)?;
    std::fs::rename(tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{build_summary, build_summary_with_sleep, NoModelRunner, Store};

    #[test]
    fn coverage_counts_partial_edges_and_packed_measurements() {
        let mut coverage = SignalCoverage::new(5.0, 95.0);
        coverage.record(60.0, 0x75, &json!({"temps_c":[34.0, 34.2]}));
        coverage.record(60.0, 0x72, &json!({"acm_mad":[1,2,3,4,5,6]}));
        coverage.record(61.0, 0x60, &json!({"ibi_ms":[1000,1000]}));
        coverage.record(95.0, 0x72, &json!({"acm_mad":[1,2,3,4,5,6]}));
        assert_eq!(coverage.missing_seconds(), Some(json!({
            "beats": 30, "motion": 60, "temperature": 30
        })));
        let mut stages = [1, 2, 3, 4];
        coverage.mask_gaps(0, &mut stages);
        assert_eq!(stages, [0, 0, 3, 0]);
    }

    #[test]
    fn coverage_checks_valid_samples_and_both_ends_of_the_window() {
        let gap = MAX_SLEEP_SUPPORT_GAP_DS * 100;
        let times = [0, gap, 2 * gap - EPOCH_MS];
        let mut data = events::StagerInputs {
            start_ms: 0,
            end_ms: 2 * gap,
            beats: times.map(|t| (t, 1000.0, 120.0, 1.0)).to_vec(),
            acm: times.map(|t| (t, [0.0; 6])).to_vec(),
            temp: times.map(|t| (t, 34.0)).to_vec(),
            scalars: [30.0, 22.0, 1.0],
            raw_beats: times.len(),
        };
        assert!(has_coverage(&data));
        data.beats[1].3 = 0.0;
        assert!(!has_coverage(&data));
        data.beats[1].3 = 1.0;
        data.temp[1].1 = 9.9;
        assert!(!has_coverage(&data));
        data.temp[1].1 = 34.0;
        assert!(!covers_window(&data, [gap + 1, 2 * gap - 1].into_iter()));
        assert!(!covers_window(&data, [0, gap - 1].into_iter()));

        data.end_ms = 2 * EPOCH_MS;
        data.beats.truncate(2);
        data.beats[1].0 = EPOCH_MS;
        data.acm.truncate(2);
        data.acm[1].0 = EPOCH_MS;
        data.temp = vec![(0, 34.0), (EPOCH_MS, 34.0)];
        assert!(has_coverage(&data));
        data.temp[1].0 = data.end_ms - EPOCH_MS / 2;
        assert!(!has_coverage(&data));
    }

    #[test]
    fn long_sensor_gaps_leave_only_the_unsupported_intervals_empty() {
        let start = 1_709_330_400;
        let mut events = vec![(0, 0x42, json!({"unix_time": start}).to_string(), start)];
        let mut nights = Vec::new();
        for day in 0..4 {
            let first = day * 864_000;
            let captured = start + first / 10 + 14_400;
            let mut night = Night {
                start_ds: first,
                end_ds: first + 144_000,
                captured_unix: captured,
                coverage: SignalCoverage::new((captured - 14_400) as f64, captured as f64),
                ..Default::default()
            };
            let mut insert = |ds: i64, tag: u8, value: Value| {
                night.coverage.record(start as f64 + ds as f64 / 10.0, tag, &value);
                events.push((ds, tag, value.to_string(), captured));
            };
            for epoch in 0..480 {
                let at = first + epoch * 300;
                if day != 3 && !(day == 1 && (180..270).contains(&epoch)) {
                    insert(at, 0x72, json!({"acm_mad":[0.1,0.02,0.1,0.01,0.02,0.01]}));
                }
                if day != 2 || (90..390).contains(&epoch) {
                    insert(at, 0x75, json!({"temps_c":[34.1]}));
                }
                for n in 1..=5 {
                    insert(at + n * 60, 0x60, json!({
                        "ibi_ms":[990,1010,990,1010,990,1010], "amplitude":[120,120,120,120,120,120]
                    }));
                }
            }
            nights.push(night);
        }
        let clock = RingClock::from_events(&events);
        let dir = std::env::temp_dir().join(format!("open-oura-gap-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let db = dir.join("oura.db");
        let profile = Demographics::default();
        let run = |nights: &mut [Night]| {
            let mut reports = HashMap::new();
            estimate(&db, &events, &clock, &profile, nights, &mut reports);
            reports
        };
        let mut results = run(&mut nights);
        for _ in 0..2 {
            if !nights.iter().any(|n| n.staging_issue == Some("pending")) {
                break;
            }
            results = run(&mut nights);
        }
        let cached = run(&mut nights);
        std::fs::remove_file(db.with_added_extension("xgb.json")).unwrap();
        std::fs::remove_dir(dir).unwrap();
        assert_eq!(nights[3].staging_issue, Some("missing_motion"));
        assert_eq!(results.len(), 3);
        assert_eq!(results, cached);
        for (day, night) in nights[..3].iter().enumerate() {
            let report = &results[&(night.start_ds, night.captured_unix)];
            let stages = report["stages"].as_array().unwrap();
            assert_eq!(stages.len(), 480);
            assert_eq!(report["stages_t0_unix"], (start + day as i64 * 86400) as f64);
            assert_eq!(report["efficiency_pct"].is_null(), day > 0);
            for (i, stage) in stages.iter().enumerate() {
                let missing = day == 1 && (180..270).contains(&i) || day == 2 && !(90..390).contains(&i);
                assert_eq!(stage == 0, missing, "day {day}, epoch {i}");
            }
        }
    }

    #[test]
    fn summary_uses_the_model_only_when_ring_stages_are_missing_or_partial() {
        let nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("open-health-stages-{nonce}"));
        std::fs::create_dir(&dir).unwrap();
        let db = dir.join("oura.db");
        let cache = db.with_added_extension("xgb.json");
        drop(Store::open(&db).unwrap());
        let conn = rusqlite::Connection::open(&db).unwrap();
        let insert = |ds: i64, tag: u8, data: Value| {
            conn.execute(
                "INSERT INTO events (serial, tag, name, ring_timestamp, body, decoded_json, captured_unix)
                 VALUES ('S1', ?1, 'sample', ?2, X'01', ?3, 1709334000)",
                rusqlite::params![tag, ds, data.to_string()],
            )
            .unwrap();
        };
        conn.execute_batch("BEGIN").unwrap();
        insert(0, 0x42, json!({"unix_time": 1709330400}));
        for n in 0..120 {
            let delta = 10 + n % 23;
            let intervals = [1000 + delta, 1000 - delta].repeat(3);
            let motion = (n % 11) as f64 / 100.0;
            insert(n * 300, 0x72, json!({"acm_mad": [0.1, motion, 0.1, 0.01, motion, 0.01]}));
            insert(n * 300, 0x75, json!({"temps_c": [34.0 + motion]}));
            for packet in 1..=5 {
                insert(
                    n * 300 + packet * 60,
                    0x60,
                    json!({"ibi_ms": intervals, "amplitude": vec![120; 6]}),
                );
            }
        }
        insert(36_000, 0x76, json!({"bedtime_start_ds": 0, "bedtime_end_ds": 36_000}));
        conn.execute_batch("COMMIT").unwrap();
        let night = || build_summary_with_sleep(&db, 0).unwrap()["nights"][0].clone();
        let original = build_summary(&db, 0, &NoModelRunner).unwrap();
        assert!(original["nights"][0]["staging_source"].is_null());
        let model = night();
        assert_eq!(model["staging_source"], "xgb");
        assert!(model["staging_issue"].is_null());
        assert_eq!(model["stages_full"].as_array().unwrap().len(), 120);
        assert_eq!(model["staging_complete"], true);
        assert_eq!(model["stages_t0_unix"], 1_709_330_400.0);
        let saved = read_cache(&cache).unwrap();
        assert_eq!(saved.len(), 1);
        assert_eq!(night()["stages_full"], model["stages_full"]);
        insert(36_000, 0x5a, json!({"header": 0, "phases": ["light"]}));
        assert_eq!(night()["staging_source"], "xgb");
        conn.execute("DELETE FROM events WHERE tag = 90", []).unwrap();
        insert(36_000, 0x5a, json!({"header": 0, "phases": vec!["light"; 120]}));
        let full = night();
        assert_eq!(full["staging_source"], "ring");
        assert_eq!(full["stages_full"], json!(vec![2; 120]));
        conn.execute("DELETE FROM events WHERE tag = 90", []).unwrap();
        insert(36_000, 0x5a, json!({"header": 0, "phases": ["light"]}));
        conn.execute("DELETE FROM events WHERE tag = 117", []).unwrap();
        let partial = night();
        assert_eq!(partial["staging_source"], "ring");
        assert_eq!(partial["staging_complete"], false);
        assert_eq!(partial["staging_issue"], "missing_temperature");
        assert!(partial["efficiency"].is_null());
        assert_ne!(saved, read_cache(&cache).unwrap());
        conn.execute("DELETE FROM events WHERE tag = 90", []).unwrap();
        assert!(night()["staging_source"].is_null());
        conn.execute("DELETE FROM events WHERE tag = 114", []).unwrap();
        assert_eq!(night()["staging_issue"], "missing_motion");
        conn.execute("DELETE FROM events WHERE tag = 96", []).unwrap();
        assert_eq!(night()["staging_issue"], "no_dated_signals");
        insert(0, 0x75, json!({"temps_c": [34.0]}));
        assert_eq!(night()["staging_issue"], "missing_beats");
        drop(conn);
        std::fs::remove_file(db).unwrap();
        std::fs::remove_file(cache).unwrap();
        std::fs::remove_dir(dir).unwrap();
    }
}
