# Architecture — FileBrowser Quantum Mobile

This is a Flutter Android client for a self-hosted FileBrowser Quantum server. For contributor commands and release procedure see [CONTRIBUTING.md](CONTRIBUTING.md); for user-facing behavior see the [English](docs/en/user-guide.md) and [Polish](docs/pl/user-guide.md) guides.

## Structure and data flow

- `lib/main.dart` initializes the app; `lib/src/app.dart` wires providers, lifecycle and the authentication gate.
- `lib/src/auth/` manages credentials, the device-authentication gate, JWT lifetime and source selection. `lib/src/data/` stores non-secret preferences.
- `lib/src/api/` implements the HTTP client, models, authenticated image caching and share-link construction. `lib/src/ui/` contains screens, shared actions and selection logic.
- `lib/src/transfers/` unifies background-downloader tasks and in-process chunked uploads for the transfers UI. `lib/src/update/` checks GitHub releases, downloads APKs and coordinates installation.
- `android/` holds the committed native host, Android configuration and update installation bridge. `lib/l10n/` holds the localization template and generated Dart files. `test/` includes unit, widget and API integration tests; `tool/` contains supporting scripts.

## Authentication and network safety

`AuthController` stores the server URL and credentials through `SecureStore`, then signs in directly and selects a source. On subsequent unlock, a supported device uses Android's biometric/device credential prompt; an unsupported device proceeds without that prompt. A valid cached JWT is reused, otherwise the stored credentials allow direct login. Tokens are refreshed when needed; the API client makes at most one renewal and replay attempt after a 401. A consumed request stream cannot be replayed automatically.

Quantum 2.0.2 and 2.1.0 issue minimal JWTs without file permissions. On login, cached unlock, renewal and source changes, the client reads the first matching source in the current user's `scopes`. The API root `/` already points to that scope, including a nested home directory. The source's `readOnly` flag blocks writes. Missing or invalid grants leave actions disabled until a successful refresh. The server enforces path access on every request.

Within one source, copying requires download and create, moving or renaming requires modify, and deleting requires delete. Uploading requires create. Replacing a destination also requires modify. For copies and moves without an explicit overwrite choice, PATCH uses `rename: true` even if the initial existence check found no collision, so the server can version a target created in the meantime.

`flutter_secure_storage` 11 cannot migrate Android data written with the legacy v9 ciphers or EncryptedSharedPreferences directly. All published releases with the current application ID (starting with v0.5.0) use v10, which migrates legacy data when accessed. Users of custom builds with the current application ID and unmigrated v9 data must first run a v10-based build and access the store before upgrading to v11, or sign in again. The release workflow tests the previous stable APK and the signed candidate on a clean Android 12 emulator. It locks the app before installing the update, so unlock must authenticate with the saved credentials and HTTP consent after the cached token has been cleared.

A missing URL scheme defaults to HTTPS. Explicit HTTP requires consent for the normalized server address; credentials, tokens and files are unencrypted over HTTP. API redirects are rejected to avoid forwarding sensitive headers; image and background-transfer requests do not follow redirects. Android video playback rejects cross-protocol redirects. Changes in these paths require targeted security and device validation.

## Android backup policy

The [manifest](android/app/src/main/AndroidManifest.xml) sets `allowBackup="false"`. This opts out on Android 11 and earlier, so there is no separate legacy `fullBackupContent` filter. On [Android 12 and later](https://developer.android.com/about/versions/12/behavior-changes-12#backup-restore), some manufacturers still allow device-to-device migration. The [extraction rules](android/app/src/main/res/xml/data_extraction_rules.xml) exclude `.` in each of Android's [nine domains](https://developer.android.com/identity/data/autobackup#XMLSyntax) for both cloud backup and device transfer. [AOSP BackupAgent](https://android.googlesource.com/platform/frameworks/base/+/android-12.0.0_r1/core/java/android/app/backup/BackupAgent.java) scans the domains separately, so excluding `root` alone misses other traversals.

- `root` covers private downloads in `app_flutter/` (Flutter application documents).
- `file` covers application support storage under `files/`, including `updates/update.apk`. Older downloader versions can leave task records here or in `app_flutter/`.
- `database` covers `databases/com.bbflight.background_downloader.db`. On Android, `background_downloader` 9.8.1 stores task records in this SQLite database by default. Records can contain authorization headers.
- `sharedpref` covers UI preferences and the default `flutter_secure_storage` 11.2.0 files `shared_prefs/FlutterSecureStorage.xml` and `shared_prefs/FlutterSecureKeyStorage.xml` for encrypted values and wrapped key material.
- App-specific `external` and the four device-protected domains are excluded regardless of current use. Android already skips cache and no-backup directories. Shared Downloads and other user exports are outside the app's backup policy.

CI checks the declarations in source and the debug APK. A separate Android 12 fixture exercises the framework backup and restore filters for both operations with synthetic data and a backup-enabled control. The release workflow checks the signed APK before publication, resolving the compiled XML through the resource table even when its filename is shortened. A separate in-place upgrade test checks that the signed update retains all nine markers and a private download. These tests cannot establish how an OEM migrates data to a new device. See [device checks](CONTRIBUTING.md#android-backup-checks).

## Server API

All endpoints are under `/api`. `<S>` is the current source name; paths are
passed as query parameters (not URL segments), and every path-scoped call carries
`source=<S>`.

| Action       | Request                                                                  |
| ------------ | ------------------------------------------------------------------------ |
| Login        | `POST /api/auth/login?username=<u>` , headers `X-Password`, `X-Secret` → JWT text |
| Renew        | `POST /api/auth/renew` → JWT text                                         |
| Account      | `GET /api/users?username=self` → `username`, `permissions`, `scopes[].{name, scope, permissions}` |
| Sources      | `GET /api/settings/sources` → `{ "<S>": { readOnly, private, used, usedAlt, total, … } }`    |
| List dir     | `GET /api/resources?path=<p>&source=<S>` → `{folders[], files[]}`         |
| Checksum     | `GET /api/resources?path=<p>&source=<S>&checksum=<algo>`                  |
| Download     | `GET /api/resources/download?source=<S>&file=<p>` (repeat `file=` + `algo=zip` to bundle) |
| Preview      | `GET /api/resources/preview?source=<S>&path=<p>&size=<small\|large\|original>` |
| Upload       | `POST /api/resources?path=<p>&source=<S>&override=…`, raw bytes as the body |
| Chunked upload | same POST with `X-File-Chunk-Offset` / `X-File-Total-Size` / `X-File-Upload-Session` headers per chunk; server finalizes on the last chunk |
| Pause upload | `POST /api/resources/pause?path=<p>&source=<S>` (preserves the server-side partial for resume) |
| New folder   | `POST /api/resources?path=<p>&source=<S>&isDir=true`                      |
| Delete       | `DELETE /api/resources?path=<p>&source=<S>`                               |
| Move / copy  | `PATCH /api/resources`, JSON `{action, items:[{fromSource,fromPath,toSource,toPath}], overwrite, rename}` |
| Search       | `GET /api/tools/search?query=<q>&sources=<S>&scope=<base/>` → JSON array  |
| Disk usage   | `GET /api/settings/sources` → per-source `usedAlt` / `total`             |
| Shares       | `GET /api/share/list`, `GET/POST /api/share`, `DELETE /api/share?hash=…`  |
| Settings     | `GET /api/settings` (admin-only capabilities/branding; degrades on 403)   |

All authenticated requests send the JWT in the `Authorization: Bearer <jwt>`
header. Token renewal is handled by an interceptor that performs at most one
renew + replay per request. Public share pages are served at
`/public/share/<hash>`.

Video playback uses the authenticated, range-enabled download endpoint and requires download permission.

Folder details reuse directory listings only on demand. A cancellable depth-first walk requests one directory at a time with a 150 ms gap, capped at 100 listings, 10,000 entries and 45 seconds. Closing the sheet or changing the session invalidates results. Both list gestures delegate to the same details and permission-aware action sheets as the buttons.

## Transfers and Android integration

Downloads and small uploads use `background_downloader` and Android foreground-service notifications. Uploads larger than the 10 MiB chunk size use `ChunkedUploadTask` in the app process, with sequential offsets. A graceful pause signals the server to preserve the partial file; a transport error mid-chunk restarts from zero. Process termination can interrupt the chunked path. The transfer record unifies progress for both engines. Android SAF handles destination selection, while intent filters receive shared files and Android's share/open handlers hand files to other apps.

The upload interceptor checks the source revision and current create/modify grants before every chunk, including a replay after renewal. A process-local identity survives a lock but rotates on setup or credential removal. Explicit retries after unlock require this identity, server and source to match. A replacement client starts with a new upload ID and offset zero. Cached-session discovery owns its single direct-login fallback during unlock so the normal expiry handler cannot start another login concurrently.

The application ID is `com.adiker.filebrowser_quantum_mobile`; the Android namespace is separate. `MainActivity` uses `FlutterFragmentActivity` for `local_auth`. The manifest declares network, biometric, notification, foreground-service and package-install permissions, share intent filters and an update `FileProvider`. Android SDK versions and Java configuration are defined in `android/app/build.gradle.kts`.

## Updates and releases

`UpdateController` checks stable GitHub releases during app use, no more than once per 24 hours for automatic checks. `UpdateService` validates release metadata and restricts APK downloads and redirects to HTTPS; Android handles the installation prompt via the native bridge. The user controls download and installation. The update screen also offers an Android shortcut to add the GitHub repository to Obtainium; Obtainium manages its own checks and installations. The manual release workflow builds and validates a signed APK and optionally publishes it. See [CONTRIBUTING.md](CONTRIBUTING.md) and [release.yml](.github/workflows/release.yml) for the exact workflow and compatibility checks.

## Localization, tests and dependencies

`lib/l10n/app_en.arb` is the source template configured in `l10n.yaml`; `flutter gen-l10n` produces the tracked `app_localizations*.dart` files. Widget tests can use `test/support/l10n.dart` to install delegates.

`make ci` runs dependency resolution, analysis and unit/widget tests. `make e2e` runs tagged API tests against the server started by `tool/serve.sh`; CI additionally builds a debug Android APK and publishes coverage. These API tests do not replace physical-device tests for Android storage, media, notifications, sharing or installation. See [CONTRIBUTING.md](CONTRIBUTING.md) for commands and test server configuration.

Flutter dependencies are declared in `pubspec.yaml`. The local `video_player_android` override under `third_party/` is based on version 2.13.0 and disables cross-protocol media redirects; see its [local modification note](third_party/video_player_android/README.local.md) and license before updating it.
