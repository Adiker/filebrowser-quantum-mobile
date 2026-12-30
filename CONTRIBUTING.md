# Contributing

Thanks for improving the FileBrowser Quantum Android client. Please describe the problem and include relevant tests and documentation with behavior changes.

## Setup and checks

CI uses Flutter 3.50.1 (Dart 3.14) and an Android SDK. The Android project is committed; no `flutter create` is needed. `Makefile` finds Flutter on `PATH`, or falls back to `~/flutter/bin/flutter`.

```bash
make get       # flutter pub get
make analyze   # flutter analyze
make test      # unit and widget tests; no server needed
make ci        # get, analyze and test
flutter run    # connected device or emulator
flutter build apk --debug
```

Format changed Dart files with `dart format` and keep `flutter analyze` clean. Add or update tests for changed behavior. CI runs analysis and unit/widget tests with coverage, an Android debug APK build, and API integration tests. Device-dependent flows also need testing on an Android device when affected.

## Android backup checks

Run `python3 tool/check_android_backup.py` for the source policy and `python3 -m unittest discover -s tool -p test_android_backup.py` for the checker tests. Pass a debug or release APK path to the checker to verify its packaged manifest, resource reference and exclusions. Set `ANDROID_HOME` to the SDK with command-line tools and build tools installed. The release workflow checks the signed APK and records its SHA-256 before publication.

The CI job `android-backup` runs a standalone, backup-enabled test app on an isolated Android 12 emulator. It compares the framework’s cloud and transfer filters with an unrestricted control, the legacy policy and a split policy that distinguishes the two operations. The helper invokes Android 12 framework test interfaces only in that fixture. It has no access to release signing material.

On disposable Android 12+ test devices, use synthetic files and preferences only. Place a distinct marker in each of the nine [domains](ARCHITECTURE.md#android-backup-policy). Check that an in-place install of a higher-version APK signed with the same test key retains them. Separately test cloud restore and device transfer to clean destinations. Verify that transfer works for a backup-enabled control app and that none of the excluded markers arrive. A skipped backup alone cannot verify the rules or another manufacturer's migration tool. Never use a real account or release key for these checks.

## Integration tests

`test/integration/quantum_api_test.dart` tests the API client against a real Quantum server without an emulator. Integration tests are skipped by default.

```bash
make serve     # run the test server in the foreground
make e2e       # start the server, run integration tests, stop it
```

`tool/serve.sh` downloads Quantum `v2.0.2-stable` by default and stores generated data in `.quantum-test/`. Set `FB_TEST_RELEASE` to choose another release, `FB_TEST_WORK_DIR` to isolate its data, and `FB_TEST_URL` / `FB_TEST_PORT` when configuring the endpoint and server port. The harness seeds test credentials and data; use it only as a test server. For an already-running server, use `FB_TEST_URL=... flutter test --tags integration --run-skipped`.

For the full permission suite, run the following from the project root. The fixture starts a temporary loopback server with synthetic accounts and three sources, then removes its data. CI also drives a debug build through the Android 12 login screen and system file picker on a disposable emulator.

```bash
FB_TEST_RELEASE=v2.0.2-stable python3 tool/permission_fixture.py flutter test --tags integration --run-skipped
FB_TEST_RELEASE=v2.1.0-stable python3 tool/permission_fixture.py flutter test --tags integration --run-skipped
```

## Localization and documentation

Edit `lib/l10n/app_en.arb`, preserving placeholders, then run `flutter gen-l10n` and include the generated localization files. New locales need an appropriate ARB file and translations. Update the English and Polish user guides together for user-facing changes; update [ARCHITECTURE.md](ARCHITECTURE.md) for technical changes and [CHANGELOG.md](CHANGELOG.md) for user-visible changes. See [AGENTS.md](AGENTS.md) for project-specific guardrails.

## Releases (maintainers)

Update `version: X.Y.Z+build` in `pubspec.yaml` and add a matching `## X.Y.Z` section to `CHANGELOG.md`. Increasing the build number alone does not create a new release version. Run the GitHub Actions **Release** workflow manually on the intended commit. It validates, builds and uploads a signed APK artifact. Select **publish** only after a successful rehearsal to create the `vX.Y.Z` tag and GitHub Release. If the tag already exists, a publish run skips the build and release steps.

Rehearse with **publish** off. Both modes download the previous stable APK and the current run’s signed artifact on separate disposable Android 12 runners. The tests install the new APK in place against local Quantum 2.0.2 and 2.1.0 servers. Each server version gets independent jobs for a locked account and for cached sessions with saved source selections. All four jobs must pass. Restricted accounts verify file permissions and upload conflicts in both transfer engines. They check marker retention, private downloads, the update screen and video playback. These checks require a GitHub-hosted Linux runner with KVM. A publish run builds again and repeats these checks on its own artifact. Only the publication job can write a release, and it verifies the tested APK digest again before upload.

The workflow requires the four Android signing secrets listed in [release.yml](.github/workflows/release.yml). It checks the application ID, release signature and compatibility with the previous stable release. Preserve the signing key and increase `versionCode` for in-place updates. Local release builds without configured signing fall back to the debug key; never distribute a debug-signed APK. Do not commit keystores, passwords or `android/key.properties`.
