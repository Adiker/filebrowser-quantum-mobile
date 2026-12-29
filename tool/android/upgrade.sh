#!/usr/bin/env bash
# Exercise the signed artifacts on a freshly created API 31 emulator.
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" = github-hosted && "${ANDROID_SERIAL:-}" = emulator-5554 ]]
[[ "$(adb shell getprop ro.kernel.qemu)" = 1 && "$(adb shell getprop ro.build.version.sdk)" = 31 ]]
export FB_TEST_RELEASE="${FB_TEST_RELEASE:-v2.1.0-stable}"
export FB_TEST_WORK_DIR="$RUNNER_TEMP/quantum"
export FB_TEST_PORT=18081
./tool/serve.sh setup
printf "synthetic post-upgrade download\n" > "$FB_TEST_WORK_DIR/fbdata/after.bin"
sed -i '/^http:/a\  listen: "127.0.0.1"' "$FB_TEST_WORK_DIR/config.yaml"
ffmpeg -v error -f lavfi -i 'color=red:s=160x96:r=8:d=30' \
  -vf "drawbox=color=blue:t=fill:enable='lt(mod(t,2),1)'" \
  -c:v libx264 -profile:v baseline -pix_fmt yuv420p -movflags +faststart \
  "$FB_TEST_WORK_DIR/fbdata/clip.mp4"
./tool/serve.sh run > "$FB_TEST_WORK_DIR/server.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for i in {1..30}; do
    if curl -fsS -o /dev/null "http://127.0.0.1:$FB_TEST_PORT/" 2>/dev/null; then break; fi
    sleep 1
done
curl -fsS -o /dev/null "http://127.0.0.1:$FB_TEST_PORT/"
adb root
adb wait-for-device
[[ "$(adb shell id -u)" = 0 ]]
adb reverse "tcp:$FB_TEST_PORT" "tcp:$FB_TEST_PORT"
python3 -u tool/android/upgrade.py "$@"

# upgrade.py requires a clean, disposable emulator and has just verified the
# admin profile. Repeat the upgrade with restricted synthetic accounts only.
adb uninstall com.adiker.filebrowser_quantum_mobile
python3 tool/permission_fixture.py python3 -u tool/android/permissions.py "$2" "$1"
