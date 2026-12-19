# Direct iPhone releases

```mermaid
flowchart LR
    A[Prepare the version commit] --> B[Build and test that commit]
    B --> C[Install the signed app]
    C --> D[Verify the installed version]
    D --> E[Publish and verify the tag]
    E --> F[Update the main branch]
```

Use this procedure for each direct iPhone release from this fork.
Simulator tests and local test builds do not need a new number.
TestFlight uses its own workflow.

## Prepare the build

1. Run `git remote get-url fork` and check that it names your fork.
2. Commit the intended changes. Keep signing settings, health data and reports outside Git.
3. From the repository root, run `python apps/ios/phone_release.py prepare`.
4. Save the full commit ID that the command prints.
5. Use that exact revision on the Mac. Regenerate the personal XcodeGen settings and the Xcode project.
6. Build and test the app. Check the signature, app identity and target iPhone before installation.

The command increments `CURRENT_PROJECT_VERSION` in both XcodeGen files and commits them together.
It preserves `MARKETING_VERSION`. A retry uses the pending number until the fork has a verified tag.

## Verify and publish

1. Install the signed app on the target iPhone.
2. Run `xcrun devicectl device info apps` with that device and check the installed app.
3. Use the local verification reports below. Keep them outside the repository.
4. Replace `COMMIT` and the two paths in this command. Run it from the original release checkout.

```sh
python apps/ios/phone_release.py record COMMIT ../signing.json ../install.json
```

| Report | Required fields |
| --- | --- |
| Signing | `matched_device`, `app_id` with team prefix, `version`, `build` |
| Installation | `matchesTargetDevice`, `bundleIdentifier`, `version`, `bundleVersion`, `source` |

Both device checks must be true. The installation source must be `devicectl device info apps`.
The command checks the reports against both projects and verifies the commit ID.
It creates an annotated tag such as `ios-v0.1.3-build-45` and verifies it on the fork before updating `main`.
If the push fails, resolve the error and repeat `record` with the same commit and reports.
Never move a published tag or install a new build while publication remains incomplete.
