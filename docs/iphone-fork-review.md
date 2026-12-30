# iPhone fork review

On 20 December 2026, we checked 65 other public forks for Oura Ring 4 and Apple Health.
We compared branch histories and inspected selected changes. The test results below cover this fork only.

## Ring 4 firmware updates

**High priority (P1). The app saves a target version. Installation and rollback remain unavailable.**

```mermaid
flowchart LR
    A[Sync the ring] --> B[Read the model and version locally]
    B --> C[Check Ring 4 firmware]
    D[Oura release notes] -->|On request| C
    C --> E[Show published versions]
    E --> I[Choose a target version]
    B --> I
    I --> J[Save the choice on this iPhone]
    J --> K[Check local firmware files]
    B --> F[Save a checked backup]
    F --> G[Sync after a firmware change]
    G --> H[Compare saved events with the local database]
```

1. Complete a sync after you install this app version.
2. Under **Device**, select **Check Ring 4 firmware** to load public releases.
3. Select **Choose firmware version**. Check the hardware revision and the last known version.
4. Choose version 2.6.7 or later. To cancel, select the last known version or use **Clear target**.
5. Before any update, sync again and select **Save a checked backup** under **Ring history**.
6. Choose **On My iPhone** in Files to keep the copy local.
7. After a firmware change, sync again. Select **Compare with a backup** and choose the previous file.
8. If **Recents** is empty, select **Browse > On My iPhone**.
9. If events are missing, keep the backup. Repeat the sync and comparison before you consider a restore.

The app reads the [public release notes](https://support.ouraring.com/hc/en-us/articles/34036777934227-Oura-Device-Firmware-Versions) without an account.
The request contains no ring details or health records. Oura can see the network address of the request.
The app reads the Ring 4 section only. If the page format changes, the check can fail.
The public list cannot confirm that a specific ring can receive an update.

The app saves the target and observed versions separately for each serial number and hardware revision.
The minimum target is 2.6.7 for public releases, ring records, backup versions and saved choices.
The app discards an older target. It can still display older versions as historical facts.
It reads previous versions from local ring startup records and can show a version from a checked backup.
The [direct readings](#direct-readings) show whether the ring confirmed the version during the last sync.
The target stays available offline. A target selection never downloads a package or sends a command to the ring.

**Returning to 2.6.7.** An [ORE_07 owner](https://github.com/Th0rgal/open_health/issues/70) reported this version. The public release list omits it.
The app includes 2.6.7 as a reported version even without local history.
An older target means a requested rollback. We found no verified 2.6.7 package or documented rollback procedure for Ring 4.
[Ringverse](https://github.com/ringverse/protocol/blob/main/oura/BLE.md#dfu-status-uint8) documents a possible refusal to install an older version.
This does not establish whether a specific ring accepts a return from 2.14.0 to 2.6.7.
If you must keep access to 2.6.7, keep it installed. A data backup cannot restore firmware.

The copy contains private data from the local database. The app checks SQLite integrity, the serial number and the firmware version.
It also checks for a sync record and at least one event from that ring.
The copy excludes the pairing key and records that remain only on the ring.
The app removes the temporary copy when you close Files. If the app stops early, it removes the copy at the next launch.
Both history actions work without a release check. The comparison reads both files without restoring or changing either database.
It matches each saved event by serial number, tag, ring timestamp and raw data. New records cannot hide missing records.
The result covers local ring events only. It cannot confirm pairing, unsynced data or Apple Health writes.

### Direct readings

```mermaid
flowchart TD
    A[Sync finishes] --> B{Serial, hardware and version from this sync?}
    B -->|Yes| C[Save the observation for this ring]
    B -->|No| D[Keep previous readings]
    C --> E{Did the version change?}
    E -->|Yes| F[Keep the last two versions and their sync dates]
    E -->|No| G[Update the last sync date for this version]
```

Under **Device**, check the message above **Choose firmware version**.
The [device store](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/crates/oura-store/src/storage.rs) keeps the last known version if the ring does not reply.
The app only confirms a version when the last complete sync returned matching details for this ring.
If the app shows a saved version, sync again. No extra Bluetooth request is necessary.

Select **Choose firmware version** to see **Direct readings** after the first complete reading.
The app saves the last two observed versions per ring and hardware revision in local preferences.
The dates show when each sync finished. They do not identify the installation time.
The app can miss an intermediate version between syncs. Observations cannot prove that the ring accepts a direct update or rollback.
Resetting the local database clears these dated readings. Choosing a target or running a simulation never adds a reading.

### Check local firmware files

```mermaid
flowchart LR
    A[Select two local files] --> B[Read the JSON manifest]
    B --> C[Check any declared version and hardware]
    C --> D[Compare filename, size and SHA-256]
    D --> E[Show the result without sending data to the ring]
```

1. If you have a firmware file and its JSON manifest, select the matching target.
2. Expand **Check local firmware files**. Select **Choose two files**.
3. In Files, select the manifest and its original firmware file together.

The [project manifest format](../tools/oura_firmware_download.py#L10) lists the filename, size in bytes and SHA-256 checksum.
The app requires all three fields. It ignores download links and never requests credentials.
It rejects a conflicting version, hardware ID or package type when the manifest includes those fields.
The app never infers a version from a filename. It displays **Not listed** for missing version or hardware fields.

Matching files only establish that the package agrees with the manifest.
This does not verify the publisher, a manufacturer signature, compatibility or the right to install an older version.
Changing the target clears the result. The app does not import, store or install the package.

### Review and simulate an update

```mermaid
flowchart TD
    A[Review the selected target] --> B[Start a simulation]
    B -->|Rollback denied| C[Stop before transfer]
    B --> D[Send test blocks in memory]
    D -->|Connection lost| E[Reconnect the test ring]
    E -->|Saved blocks match| D
    E -->|Missing blocks| F[Stop and start a new test]
    D -->|All blocks sent| G[Compare test data and reported version]
    G -->|Both match| H[Simulation complete]
    G -->|Mismatch| F
```

1. Under **Device**, choose a target that differs from the last known version.
2. Select **Review firmware update**. Check the last charge reading, sync status, backup comparison and file checks.
3. Select **Open update simulator**. Choose a scenario and select **Start simulation**.
4. If the test loses its connection, select **Reconnect test ring**.
5. To stop an active test, select **Cancel simulation**.

The review uses local records. It does not check the ring in real time.
The simulator uses 20 test blocks in memory. It never uses Bluetooth, a selected package or Apple Health.
Closing the simulator discards the test. The app keeps the selected target.

| Scenario | Expected result |
|---|---|
| Connection loss | The test pauses halfway. After reconnection, it verifies the saved blocks and continues. |
| Connection loss with lost progress | The test stops when the saved blocks do not match. A new attempt starts at zero. |
| Damaged file | All blocks arrive. The data check fails. |
| Version did not change | The data matches. The test ring reports its original version. |
| Rollback denied | Only an older target offers this test. The test ring refuses the request before the first block. |
| No interruptions | Both checks pass. Only the test ring reports the new version. |

[Oura](https://support.ouraring.com/hc/en-us/articles/21731516766099-Enable-Automatic-Firmware-Updates) describes automatic recovery when the ring returns to Bluetooth range during an automatic update.
The simulator models possible outcomes. It cannot confirm recovery, transfer speed or rollback support on real hardware.

### Compatibility evidence on 30 December 2026

The [protocol project](https://github.com/Th0rgal/open_oura#readme) reports live tests of pairing, authentication and event sync on Ring 3 Horizon and Ring 5.
Its Ring 4 evidence comes from individual contributors. The tests cover different clients and hardware revisions.

| Ring 4 firmware | Evidence from the project | Limit |
|---|---|---|
| 2.6.7 | A [user with ORE_07](https://github.com/Th0rgal/open_health/issues/70) reports pairing and sync. [OpenRing](https://github.com/jubilant-slips/OpenRing#readme) lists a Ring 4 test on Android. | Neither report confirms a rollback. |
| 2.8.9 | A [user with ORE_06](https://github.com/Th0rgal/open_oura/issues/18) could connect. | [History sync still failed](https://github.com/Th0rgal/open_oura/issues/18#issuecomment-6374996019) after a live pulse fix. |
| 2.9.2 | [Oura lists battery improvements](https://support.ouraring.com/hc/en-us/articles/34036777934227-Oura-Device-Firmware-Versions). | We found no specific test in the Open Health or Open Oura repositories. |
| 2.9.8 | [RingScope](https://github.com/adhikary97/RingScope#connect-an-oura-ring-4) tested local registration and sensor readings on an iPhone. | The ring kept its original firmware. This test cannot confirm pairing after an update. |
| 2.10.4 | A [contributor](https://github.com/Th0rgal/open_oura/issues/8#issuecomment-7933092671) took a single oxygen reading. | No automatic overnight test. |
| 2.11.0 | The [upstream team](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/docs/firmware-update.md) downloaded a package and checked its integrity. | No evidence of installation on the ring. |
| 2.12.0 | A contributor tested a [separate iPhone client](https://github.com/Th0rgal/open_oura/pull/3) with ORE_06 and iOS 26. | The project closed that proposal without merging it. |
| 2.12.3 | A contributor [paired ORE_06](https://github.com/Th0rgal/open_oura/pull/12) and recorded real events. | A [clock issue](https://github.com/Th0rgal/open_health/pull/7) affected dates after battery loss. |
| 2.12.5 | A [test on Ring 4](https://github.com/Th0rgal/open_oura/pull/21) recorded 33 beats in 60 seconds after a [live pulse fix for ORE_07](https://github.com/Th0rgal/open_oura/issues/20). | A [macOS user](https://github.com/Th0rgal/open_oura/issues/40) reported a sync stall after connection loss. |
| 2.13.x and 2.14.0 | [Open Health issue 70](https://github.com/Th0rgal/open_health/issues/70) asks about pairing and sync after a reset. | No replies at the time of this review. A reset cannot test whether an upgrade keeps the original pairing. |

Oura lists 2.14.0 for Ring 4, dated 18 December 2026.
Our synthetic Bluetooth test reads 2.6.7 and 2.14.0 in sequence. The local sync position stays the same.
No test above demonstrates an upgrade from 2.6.7 to 2.14.0 with the original pairing and all Apple Health records intact.

Additional owner reports have limits.

- [One owner](https://www.reddit.com/r/ouraring/comments/1oqbfxc/new_firmware_289/) reported 2.8.9, 2.9.0 and 2.9.2 in sequence. The public list omits 2.9.0.
- [Another owner](https://www.reddit.com/r/ouraring/comments/1ys7oqv/battery_drain/) reported 2.14.0 without a previous version.
- [Oura Social Care](https://www.reddit.com/r/ouraring/comments/1n0yl2o/comment/nausgar/) recommended technical support when a user asked about rollback. The reply gave no rollback steps.

### Before we enable installation

[Oura documents its own update process](https://support.ouraring.com/hc/en-us/articles/21731516766099-Enable-Automatic-Firmware-Updates).
The [public API](https://support.ouraring.com/hc/en-us/articles/4415266939155-The-Oura-API) covers access to ring data.
Oura manages a stable firmware version for each [Research App study](https://resources.ouraring.com/hubfs/OURA%20Resource%20Hub/OURA%20Resource%20Hub%20-%20Documents/FINAL_%20Oura%20Science%20Year%20in%20Review%2012.16.2026.pdf?hsLang=en#page=42).
This service does not document a way for owners to download a specific version.
We found no public manufacturer packages for 2.6.7, 2.9.2 or 2.14.0 in the sources above.
The [upstream research](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/docs/firmware-update.md) does not establish a tested installation and recovery path for this ring.

1. Test pairing, repeated sync and sleep data on a separate Ring 4 with 2.14.0.
2. Confirm an official source for the selected version and compatible hardware revisions.
3. Verify package authenticity and integrity before transfer. Require explicit owner approval.
4. Check whether the manufacturer supports each direction separately, including a return to 2.6.7.
5. Test interruptions and recovery on a spare ring without a factory reset.
6. Verify the original pairing, local records and pending ring events after each change.
7. Compare Apple Health records before and after two syncs. Check for missing or duplicate samples.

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
- The model requires all three signals. A gap over 30 minutes in any required signal can prevent a prediction.
- The report counts 30-second intervals without readings. Its totals include only the time inside the sleep period.
- The app leaves estimated stages blank during missing intervals. Complete ring stages still take priority.
- The app scores recent nights first. It can process older nights during later syncs.
- The app keeps the results in a local cache. A database reset clears that cache.
- The app maps light sleep to Core. It exports Deep, REM and Awake separately. Unknown intervals stay empty.
- Apple Health can receive time in bed before stages arrive. The app checks prior intervals again when it opens.
- Readiness uses the main sleep if it lasts at least three hours. The score stays in Open Oura.

[Apple documents the sleep categories](https://developer.apple.com/documentation/healthkit/hkcategoryvaluesleepanalysis).
[iOS chooses the actual start time](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate) for each background request.

The [alternate sideload build](https://github.com/ProtsakArtem/open_health/blob/7c52dc0fdb272d907b67949497e303e240b950ab/apps/ios/OuraApp/HealthExport.swift) disables Apple Health for that configuration.
Keep the [signed iPhone release procedure](../apps/ios/PHONE_RELEASE.md) for this fork.

## Six changes from other forks

| Area | Idea and source | How this fork uses it |
| --- | --- | --- |
| 1 | [Show signal coverage and gaps](https://github.com/richardmeyer2003/open_health/commit/3c77f785f1f570ccd136a685edcdf6fbd22e5abe) | **Time without sensor readings** shows the missing duration for heartbeat intervals, motion and temperature. Charts and Apple Health use the same stage times. |
| 2 | [Recover dates after battery loss](https://github.com/sammcgeown/open_health/commit/d76ba30ba3431f08c0fca3dbe7466fa183b724e2) | A restart within one minute after a new clock reference can explain an earlier gap. The app preserves sleep dates before that gap. |
| 3 | [Separate naps and main sleep](https://github.com/dre-calderon/open_health/commit/1e2a5f7822e5bb35ec4f7fc2d1ac13f9e9df0110) | The sleep report lists each period. The default daytime window runs from 05:00 to 22:00. Shift workers can select hours across midnight. |
| 4 | [Sync Ring in Shortcuts](https://github.com/richardmeyer2003/open_health/commit/9091bdfa93a7ff5ed239db8963a0250583080692) | The action checks for a paired ring and an active sync. It uses existing Apple Health permissions. |
| 5 | [Battery and recording alerts](https://github.com/hsu3046/open_health/commit/346513b67dd916f4d4bb1c8302ea361eb9246a61) | The home screen shows recent alerts. Device shows 14 days. The app reports 0% readings and possible gaps without inferring the cause. |
| 6 | [Shorter Bluetooth sync](https://github.com/Archetypically/open_health/commit/3353b5704c41865191f2b7d8388759ad466c9438) | The app removes one duplicate request. The [ring client](https://github.com/Th0rgal/open_oura/blob/ef5d6c3ac1b22e320a096dcfe4480fc10907ef6f/crates/oura-link/src/client.rs#L503-L655) still checks for late events. |

### Sleep periods

The app groups sleep by wake date. It prefers the longest sleep outside the daytime window that lasts at least three hours.
Otherwise, it selects the longest sleep on that day. Remaining periods inside the daytime window count as naps.
The report labels other sleep separately. Periods under 15 minutes or with only awake stages count as rest.

The app includes naps and other sleep in Apple Health. It skips new sleep entries for rest.
If a later edit changes a sleep period to rest, the app keeps earlier Health entries.
When a clock correction moves a full recording, the app checks its source before replacing intervals.
Older entries without a matching source can keep their previous times.

### Sync after an alarm

```mermaid
flowchart LR
    A[Stop alarm] --> B[Personal automation]
    B --> C[Sync Ring]
    C --> D[Paired ring]
    D --> E[Local analysis]
    E -->|With permission| F[Apple Health]
```

1. Open Open Oura and sync the paired ring once.
2. To allow sync while locked, enable **Background sync**. Unlock the phone once after each restart.
3. In Shortcuts, create a personal automation. Choose **Alarm** and **Is Stopped**.
4. Select the wake alarm. Choose **Run Immediately** if available.
5. Add **Open Oura > Sync Ring**. Save the automation.
6. Stop the selected alarm and check the last sync time in Open Oura.

The shortcut has a 25-second time limit. If the first sync needs longer, open the app and sync again.
See [Apple alarm triggers](https://support.apple.com/guide/shortcuts/apd932ff833f/ios) and [automatic execution](https://support.apple.com/guide/shortcuts/apd602971e63/ios).

## Verification

- The Rust tests cover complete and partial ring stages, missing inputs, cache reuse, oxygen packets and readiness history.
- The iOS simulator test uses eight synthetic hours. It checks 960 intervals, HealthKit sample duration, oxygen and readiness.
- A second test removes five minutes of motion readings. The corresponding 300 seconds stay empty in the exported stages.
- The test ring returns a late sleep event after it reports zero remaining bytes. The local store retains the event.
- The firmware tests reject other ring models, unexpected responses, invalid versions and backups without matching records.
- Direct reading tests cover missing replies, different rings, repeated versions and a return to a previous version.
- The manual sync test checks that new device details refresh the summary even when the ring sends no new events.
- An iPhone UI test used synthetic sync reports for 2.6.7 and 2.14.0. It verified the saved version warning after a later sync timestamp.
- The version tests isolate choices by serial number and hardware revision. They ignore invalid boot records and records from other rings.
- The live check on 30 December 2026 returned 17 public versions above the minimum. The reported 2.6.7 version made 18 choices.
- The package tests use synthetic files. They cover missing fields, wrong hardware, wrong versions, changed file size and checksum mismatches.
- On the simulator, we selected 2.14.0 and then 2.6.7 for a test ring on 2.12.3.
- We selected two synthetic files in Files. The app confirmed that the filename, size and SHA-256 checksum matched the manifest.
- After an app restart, the target remained 2.6.7. The local device record still showed 2.12.3. This test transferred no firmware.
- The simulator tests cover all six scenarios and cancellation during transfer, connection loss and verification.
- An iPhone UI test resumed after 10 of 20 blocks, cancelled another test and confirmed that a refused rollback sent zero blocks.
- A second UI test selected an invalid backup. The review showed the same error as the main screen.
- On 30 December 2026, an iPhone simulator read 2.14.0 from Oura. We cancelled one export and saved another in Files.
- SQLite reported no errors in the saved copy. It contained both synthetic events and the original 2.6.7 version.
- The simulator compared the saved copy with a synthetic 2.14.0 database. It detected one missing event even when both databases contained two events.
- Actual Bluetooth timing, alarm triggers and Ring 4 behavior after battery loss still require a physical device.
- The motion test uses three synthetic packet pairs. It checks nine output rows with eleven finite values each.
- The standard iPhone build excludes the external motion decoder. The test does not establish compatibility with a specific Ring 4.
- The simulator constructs HealthKit samples. A physical phone must verify actual writes, background timing and overnight sensor coverage.

## First check on a phone

1. In Profile, enable **Write ring data to Apple Health**. Allow sleep and blood oxygen if you want both.
2. Leave **Extra sync while charging overnight** off for the first night to test the regular schedule.
3. After waking, open the sleep report. Check the stage source or the message about missing signals.
4. Compare the intervals with Open Oura entries in Apple Health. Sync again and check for duplicate intervals.
5. If the night has no stages, note the missing signal. Keep raw health records on the phone.
