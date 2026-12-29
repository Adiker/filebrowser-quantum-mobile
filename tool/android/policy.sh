#!/usr/bin/env bash
# Test BackupAgent itself, independent of the manifest's backup opt-out.
set -euo pipefail
[[ "${RUNNER_ENVIRONMENT:-}" = github-hosted && "${ANDROID_SERIAL:-}" = emulator-5554 ]]
[[ "$(adb shell getprop ro.kernel.qemu)" = 1 && "$(adb shell getprop ro.build.version.sdk)" = 31 ]]
export PATH="$(find "$ANDROID_HOME/build-tools" -name aapt2 | sort -V | tail -1 | xargs dirname):$PATH"
jar="$(find "$ANDROID_HOME/platforms" -name android.jar | sort -V | tail -1)"
rules="$PWD/android/app/src/main/res/xml/data_extraction_rules.xml"
work="$(mktemp -d)"
mkdir -p "$work/dex" "$work/classes"
javac --release 11 -cp "$jar" -d "$work/classes" tool/android/Probe.java
cd "$work"
d8 --min-api 31 --lib "$jar" --output dex classes/local/qprobe/*.class
keytool -genkeypair -alias probe -keyalg RSA -keysize 2048 -validity 1 -dname 'CN=Emulator Fixture' \
  -keystore probe.keystore -storepass testonly
for mode in control legacy current split; do
  echo "BackupAgent fixture: $mode"
  pkg=local.qprobe.policy
  code=2
  mkdir -p "$mode/res/xml"
  xml="$mode/res/xml/data_extraction_rules.xml"
  case "$mode" in
    control)
      pkg=local.qprobe.control
      echo '<data-extraction-rules><cloud-backup/><device-transfer/></data-extraction-rules>' > "$xml"
      ;;
    legacy)
      code=1
      sed '/<exclude/ { /domain="root"/!d; }' "$rules" > "$xml"
      ;;
    current) cp "$rules" "$xml" ;;
    split)
      pkg=local.qprobe.split
      sed '/<cloud-backup>/,/<\/cloud-backup>/c\    <cloud-backup/>' "$rules" > "$xml"
      ;;
  esac
  cat > "$mode/AndroidManifest.xml" <<EOF
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$pkg" android:versionCode="$code">
  <uses-sdk android:minSdkVersion="31" android:targetSdkVersion="36"/>
  <application android:debuggable="true" android:allowBackup="true" android:dataExtractionRules="@xml/data_extraction_rules"/>
  <instrumentation android:name="local.qprobe.Probe" android:targetPackage="$pkg"/>
</manifest>
EOF
  aapt2 compile --dir "$mode/res" -o "$mode/compiled.zip"
  aapt2 link -I "$jar" --manifest "$mode/AndroidManifest.xml" -o "$mode/base.apk" "$mode/compiled.zip"
  zip -jq "$mode/base.apk" dex/classes.dex
  apksigner sign --ks probe.keystore --ks-pass pass:testonly --out "$mode/probe.apk" "$mode/base.apk"
  adb install --no-incremental -r "$mode/probe.apk"
  # Allow this synthetic test process to invoke the API 31 framework constructors.
  stage=seed
  if [[ "$mode" = current ]]; then stage=upgrade; fi
  adb shell am instrument -w -r --no-hidden-api-checks -e mode "$stage" "$pkg/local.qprobe.Probe" | tee results
  grep -q '^INSTRUMENTATION_CODE: -1' results
  grep -q 'markers=9$' results
  case "$mode" in
    control) cloud=9; d2d=9 ;;
    legacy) grep -q 'cloudExport=8$' results; grep -q 'd2dExport=8$' results; continue ;;
    current) cloud=0; d2d=0 ;;
    split) cloud=9; d2d=0 ;;
  esac
  for action in Export Restore; do
    grep -q "cloud${action}=$cloud$" results
    grep -q "d2d${action}=$d2d$" results
  done
done
