"""UI smoke test on an isolated Android 12 AVD, with only synthetic data."""

import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

APP = "com.adiker.filebrowser_quantum_mobile"
SERVER = Path(os.environ["FB_TEST_WORK_DIR"])
PORT = os.environ["FB_TEST_PORT"]


def adb(*args):
    return subprocess.check_output(["adb", *map(str, args)], timeout=120)


def shell(*args):
    return adb("shell", *args).decode().strip()


def wait_for(description, check, timeout=45):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.5)
    # Only report controls, never text entered in the form, paths or server errors.
    items = nodes()
    labels = ("Connect to File Browser", "Continue", "Connect over HTTP", "Unlock",
              "More options", "Download", "Save download to", "Status", "App updates",
              "Check for updates", "Update failed", "Retry", "Cancel", "Lock (admin)")
    visible = [s for s in labels if any(s in n.get("content-desc", "") for n in items)]
    print("Visible controls:", visible, "UI nodes:", len(items))
    print([(n.get("class").split(".")[-1], n.get("bounds")) for n in items][:22])
    raise RuntimeError(f"Timed out waiting for {description}")


def nodes():
    # Flutter exposes semantics when an accessibility service is attached.
    dump = shell("uiautomator dump /sdcard/quantum-ui.xml")
    if "dumped to" not in dump:
        return []
    return list(ET.fromstring(adb("exec-out", "cat", "/sdcard/quantum-ui.xml")).iter("node"))


def find(label):
    items = nodes()
    if isinstance(label, int):
        fields = [n for n in items if n.get("class") == "android.widget.EditText"]
        matches = fields[label:label + 1]
    else:
        matches = [n for n in items if label in
                   (n.get("text", "") + "\n" + n.get("content-desc", "")).splitlines()]
    if not matches:
        return None
    left, top, right, bottom = map(int, re.findall(r"-?\d+", matches[-1].get("bounds")))
    return (left + right) // 2, (top + bottom) // 2


def tap(label):
    pos = wait_for(label, lambda: find(label))
    shell("input", "tap", *pos)
    time.sleep(0.5)


def launch():
    shell("am", "start", "-W", "-n", APP + "/com.filebrowser_quantum_mobile.MainActivity")


def login_counts():
    # Count only the request method, route and status, never the query or body.
    lines = (SERVER / "server.log").read_text().splitlines()
    posts = [line for line in lines if "POST" in line and "/api/auth/login" in line]
    return len(posts), sum(bool(re.search(r"POST +\| 200 ", line)) for line in posts)


def login_count():
    return login_counts()[1]


def submit_login(credentials):
    before, successes = login_counts()
    try:
        # Flutter changes the set of exposed fields as focus moves. Traverse
        # the real form with the hardware keyboard on both APK versions.
        tap(0)
        shell("input", "text", f"http://127.0.0.1:{PORT}")
        for value in credentials:
            shell("input", "keyevent", "TAB")
            time.sleep(0.5)
            shell("input", "text", value)
        ime = shell("dumpsys input_method | grep -c 'mInputShown=true' || true") != "0"
        fields = [n for n in nodes() if n.get("class") == "android.widget.EditText"]
        print("Login fields visible:", len(fields), "IME shown:", ime)
        if ime:
            shell("input", "keyevent", "BACK")
        if not find("Continue"):
            print("Moving keyboard focus out of the last field")
            shell("input", "keyevent", "TAB")
        tap("Continue")
        tap("Connect over HTTP")
        wait_for("successful form login", lambda: login_count() > successes)
    finally:
        attempts, accepted = login_counts()
        print("Form login requests:", attempts - before, "accepted:", accepted - successes)


def download(name):
    pos = wait_for(name, lambda: find(name))
    shell("input", "swipe", *pos, *pos, 900)
    tap("Download")
    wait_for("save dialog", lambda: find("Save download to"))
    tap("Download")
    path = f"/data/user/0/{APP}/app_flutter/{name}"
    digest = hashlib.sha256((SERVER / "fbdata" / name).read_bytes()).hexdigest()

    def verified():
        return shell(f"sha256sum {path} 2>/dev/null || true").startswith(digest)

    wait_for("verified private download", verified)
    print(f"Private download verified: {name}")
    return verified


def markers():
    # Do not inspect existing private files. Only manage our own marker paths.
    for prefix, base in (("", f"/data/user/0/{APP}"), ("device_", f"/data/user_de/0/{APP}")):
        for domain, directory in (("root", ""), ("file", "files/"),
                                  ("database", "databases/"), ("sharedpref", "shared_prefs/")):
            yield prefix + domain, f"{base}/{directory}quantum-probe.dat"
    yield "external", f"/sdcard/Android/data/{APP}/files/quantum-probe.dat"


def play():
    tap("clip.mp4")
    colors = set()

    def frames():
        # Two different rendered colors prove progress beyond a static thumbnail.
        image = adb("exec-out", "screencap", "-p")
        rgb = subprocess.check_output([
            "ffmpeg", "-v", "error", "-i", "pipe:0", "-vf",
            "crop=48:48:iw/4:ih/2,scale=1:1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"
        ], input=image)
        r, g, b = rgb
        if r > 160 and g < 90 and b < 90:
            colors.add("red")
        if b > 160 and g < 90 and r < 90:
            colors.add("blue")
        return len(colors) == 2

    wait_for("red and blue playback frames", frames, 30)
    print("Video playback verified on device")


def update_result():
    # Report only known categories. A parsing, certificate or unexpected
    # error is fatal. No UI text, remote response or request details in logs.
    items = nodes()
    labels = [n.get("text", "") + "\n" + n.get("content-desc", "") for n in items]
    for text in labels:
        if "Update failed" not in text:
            continue
        status = re.search(r"GitHub HTTP ([0-9]{3})", text)
        if status:
            code = int(status[1])
            if code in (403, 429) or 500 <= code < 600:
                return f"HTTP {code}"
            raise RuntimeError(f"Update check HTTP {code}")
        if "HandshakeException" in text or "CERTIFICATE" in text:
            raise RuntimeError("Update check TLS failure")
        if "TimeoutException" in text or "SocketException" in text:
            return "transport failure"
        if any(term in text for term in ("FormatException", "Invalid ", "Not a stable", "Missing ")):
            raise RuntimeError("Update check response parsing or validation failed")
        raise RuntimeError("Update check failed with unclassified error")
    if any("You have the latest version." in text.splitlines() for text in labels):
        return "latest"
    return None


def check_updater():
    tap("More options")
    tap("Status")
    width, height = map(int, shell("wm", "size").split()[-1].split("x"))
    shell("input", "swipe", width // 2, height * 4 // 5, width // 2, height // 5, 350)
    tap("App updates")
    wait_for("installed candidate version", lambda: find(os.environ["TAG"][1:]))
    # The live GitHub request can be rate limited on a shared runner.
    # Retry transient failures through the UI and still require real success.
    for delay in (0, 60, 120):
        time.sleep(delay)
        tap("Check for updates")
        result = wait_for("update check result", update_result)
        if result == "latest":
            break
        print("Manual update check:", result)
    else:
        raise RuntimeError("Manual update check did not succeed")
    print("Manual update check verified on device")
    shell("input", "keyevent", "BACK")
    time.sleep(0.6)
    shell("input", "keyevent", "BACK")


def main(previous, candidate):
    if os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted" or shell("getprop ro.kernel.qemu") != "1":
        raise RuntimeError("This test requires the disposable CI emulator")
    if shell("pm", "list", "packages", APP):
        raise RuntimeError("Expected a clean emulator")
    print("Installing previous stable release")
    adb("install", "--no-incremental", previous)
    launch()
    config = (SERVER / "config.yaml").read_text()
    credentials = [re.search(rf'{key}: "([^"]+)"', config)[1]
                   for key in ("adminUsername", "adminPassword")]
    submit_login(credentials)
    print("Login with synthetic credentials and HTTP consent verified")
    retained = download("readme.txt")
    # Lock explicitly clears the JWT. Unlock must read the v10 credentials,
    # recover the saved HTTP consent and perform a new authenticated login.
    tap("More options")
    tap("Lock (admin)")
    wait_for("lock screen", lambda: find("Unlock"))
    before = login_count()
    for name, path in markers():
        shell(f"mkdir -p {Path(path).parent} && echo {name} > {path}")
    print("Installing signed candidate in place with adb install -r")
    adb("install", "--no-incremental", "-r", candidate)
    for name, path in markers():
        if shell("cat", path) != name:
            raise RuntimeError(f"Missing {name} marker")
    if not retained():
        raise RuntimeError("Lost downloaded file")
    print("Retained all nine synthetic markers and private download")
    launch()
    tap("Unlock")
    wait_for("credential-based re-login", lambda: login_count() > before)
    print("Saved credentials and consent worked without re-entry")
    download("after.bin")
    check_updater()
    play()


if __name__ == "__main__":
    main(*sys.argv[1:])
