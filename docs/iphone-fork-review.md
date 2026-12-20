# iPhone fork review

On 20 December 2026, we checked 65 other public forks for Oura Ring 4 and Apple Health.
We compared branch histories and inspected selected changes. The test results below cover this fork only.

## What this fork uses

```mermaid
flowchart TD
    A[Recorded sleep period] --> B{Complete ring stages?}
    B -->|Yes| C[Keep ring stages]
    B -->|No| D{Enough timed signals?}
    D -->|Yes| E[Estimate 30-second stages on iPhone]
    D -->|No| F[Keep available data and show the reason]
    C --> G[Sleep report]
    E --> G
    F --> G
    G -->|With permission| H[Apple Health]
```

| Area | Source | Decision in this fork |
| --- | --- | --- |
| Sleep stages | [manueldeprada](https://github.com/manueldeprada/open_health/blob/7b13ff54c1d0df7bd94661b9fdaedb8dbce288f1/crates/oura-summary/src/sleep_stager.rs) and [upstream proposal 27](https://github.com/Th0rgal/open_health/pull/27) | Use the community model in the existing Rust dependency. Keep the vendor classifier out of the build. |
| Missing stages | [HJzaz](https://github.com/HJzaz/open_health/commit/3721483678ac1d6b20c2886fd85149368c3d2768) | Show why the app cannot estimate a night. Check heartbeat intervals, sleep movement, temperature and timestamps. |
| Background sync | [cakirmehmete](https://github.com/cakirmehmete/open_health/blob/df1e118e7bdfc23009f3f2ab5e6af53d694bd0e5/apps/ios/OuraApp/BackgroundSync.swift) and [KenWuqianghao](https://github.com/KenWuqianghao/open_health/blob/1b6759305e73b679666f7a297fa0f3bd51a7944b/docs/ios-background-sync.md) | Keep the four local requests. Retry discovery only for the paired ring if direct connection fails. |
| Overnight sync | [Archetypically](https://github.com/Archetypically/open_health/blob/3e221ed05f3cc4f1ca2b3cda0ca8d8a6e2438887/apps/ios/OuraApp/OvernightSync.swift) | Offer an optional task during charging from 22:00 to 06:00. Leave it off by default. |
| Blood oxygen | [danmazzella](https://github.com/danmazzella/open_health/blob/ecffab356d398adf94548f4ff9d5d5291d63f04d/crates/oura-summary/src/lib.rs#L2401) and the [packet decoder](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/crates/oura-protocol/src/events.rs#L395-L410) | Prefer direct percentages within each night. Export one mean per dated packet of type `0x6f`. Keep estimates from `0x8b` in the app. |
| Readiness | [danmazzella](https://github.com/danmazzella/open_health/blob/ecffab356d398adf94548f4ff9d5d5291d63f04d/crates/oura-summary/src/readiness.rs) | Adapt the scoring curves. Use up to eight factors and earlier nights for personal comparisons. Show the factors in the sleep report. |
| Motion decoder | [soispoke](https://github.com/soispoke/open_health/tree/d5bf8338b5e462e8ebcbb4935e24ec96a6711cf6/notes/models/mobile) | Test the decoder separately. The app still needs compatible packets and a separate activity classifier for workout recognition. |

## Sleep and Apple Health

The [community model](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/crates/oura-analysis/src/ported/sleepstaging/bundled.rs) uses simulated training nights.
Its author compared results with the Oura app for one person. This comparison does not establish accuracy for other people.

- The model needs timed heartbeat intervals and amplitudes (`0x60`), motion (`0x72`) and temperature (`0x75`).
- The app checks each signal for gaps over 30 minutes. Shorter gaps can affect the estimate, especially near bedtime and waking.
- The app scores recent nights first. It can process older nights during later syncs.
- The app keeps the results in a local cache. A database reset clears that cache.
- The app maps light sleep to Core. It exports Deep, REM and Awake separately. Unknown intervals stay empty.
- Apple Health can receive time in bed before stages arrive. The app checks prior intervals again when it opens.
- Readiness uses the longest qualifying sleep of at least three hours per wake date. The score stays in Open Oura.

[Apple documents the sleep categories](https://developer.apple.com/documentation/healthkit/hkcategoryvaluesleepanalysis).
[iOS chooses the actual start time](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate) for each background request.

The [alternate sideload build](https://github.com/ProtsakArtem/open_health/blob/7c52dc0fdb272d907b67949497e303e240b950ab/apps/ios/OuraApp/HealthExport.swift) disables Apple Health for that configuration.
Keep the [signed iPhone release procedure](../apps/ios/PHONE_RELEASE.md) for this fork.

## Recommended next changes

| Rank | Idea and source | What to verify before adoption |
| --- | --- | --- |
| 1 | [Show signal coverage and gaps](https://github.com/richardmeyer2003/open_health/commit/3c77f785f1f570ccd136a685edcdf6fbd22e5abe) | Show missing minutes for each signal. Check that the chart and Apple Health agree at the edges of a partial night. |
| 2 | [Recover correct dates after battery loss](https://github.com/sammcgeown/open_health/commit/d76ba30ba3431f08c0fca3dbe7466fa183b724e2) | Test sleep on both sides of a ring restart. Verify dates and duplicate prevention before changing saved records. |
| 3 | [Separate naps and main sleep](https://github.com/dre-calderon/open_health/commit/1e2a5f7822e5bb35ec4f7fc2d1ac13f9e9df0110) | Test naps, split nights and shift work. Keep short rest periods out of the readiness baseline. |
| 4 | [Add a Sync Ring action to Shortcuts](https://github.com/richardmeyer2003/open_health/blob/3c77f785f1f570ccd136a685edcdf6fbd22e5abe/apps/ios/OuraApp/SyncRingIntent.swift) | Try a wake alarm automation. Check locked phone behavior and overlap with a scheduled sync. |
| 5 | [Warn about battery and recording gaps](https://github.com/hsu3046/open_health/commit/346513b67dd916f4d4bb1c8302ea361eb9246a61) | Check Ring 4 events first. The original report concerns a Gen 3 ring. |
| 6 | [Shorten Bluetooth sync](https://github.com/Archetypically/open_health/commit/3353b5704c41865191f2b7d8388759ad466c9438) | Compare event counts and elapsed time on Ring 4. Reject changes that lose late packets. |

## Verification

- The Rust tests cover complete and partial ring stages, missing inputs, cache reuse, oxygen packets and readiness history.
- The iOS simulator test uses eight synthetic hours. It checks 960 intervals, HealthKit sample duration, oxygen and readiness.
- The motion test uses three synthetic packet pairs. It checks nine output rows with eleven finite values each.
- The standard iPhone build excludes the external motion decoder. The test does not establish compatibility with a specific Ring 4.
- The simulator constructs HealthKit samples. A physical phone must verify actual writes, background timing and overnight sensor coverage.

## First check on a phone

1. In Profile, enable **Write ring data to Apple Health**. Allow sleep and blood oxygen if you want both.
2. Leave **Extra sync while charging overnight** off for the first night to test the regular schedule.
3. After waking, open the sleep report. Check the stage source or the message about missing signals.
4. Compare the intervals with Open Oura entries in Apple Health. Sync again and check for duplicate intervals.
5. If the night has no stages, note the missing signal. Keep raw health records on the phone.
