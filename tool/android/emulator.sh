#!/usr/bin/env bash
# Only run on a disposable Linux runner with an Android SDK and KVM.
set -euo pipefail
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export ANDROID_SERIAL=emulator-5554
export ANDROID_AVD_HOME="$RUNNER_TEMP/avd"
mkdir -p "$ANDROID_AVD_HOME"
[[ "${RUNNER_ENVIRONMENT:-}" == github-hosted && -c /dev/kvm ]]
sudo chgrp "$(id -gn)" /dev/kvm
sudo chmod g+rw /dev/kvm
image='system-images;android-31;default;x86_64'
sdkmanager "$image" "emulator" > "$RUNNER_TEMP/sdk-install.log"
echo no | avdmanager create avd -n quantum -k "$image" -d pixel_2
cat >> "$ANDROID_AVD_HOME/quantum.avd/config.ini" <<'EOF'
hw.keyboard=yes
hw.lcd.width=720
hw.lcd.height=1280
hw.lcd.density=280
EOF
adb start-server
emulator -avd quantum -port 5554 -accel on -no-window -no-snapshot -no-audio \
    -no-boot-anim -gpu swiftshader_indirect -cores 2 -memory 2048 \
    -camera-back none -camera-front none -feature -Vulkan > "$RUNNER_TEMP/emulator.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for i in {1..120}; do
    kill -0 "$pid" || { tail -30 "$RUNNER_TEMP/emulator.log"; exit 1; }
    if [[ "$(adb shell getprop sys.boot_completed 2>/dev/null || true)" = 1 ]]; then break; fi
    sleep 2
done
[[ "$(adb shell getprop sys.boot_completed)" = 1 ]]
[[ "$(adb shell getprop ro.kernel.qemu)" = 1 ]]
[[ "$(adb shell getprop ro.build.version.sdk)" = 31 ]]
adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0
adb shell settings put secure show_ime_with_hard_keyboard 0
adb shell settings put system screen_off_timeout 1800000
adb shell wm dismiss-keyguard
adb shell wm size
adb shell wm density
"$@"
