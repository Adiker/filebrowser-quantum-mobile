"""Exercise file permissions on a fresh debug install or a signed in-place upgrade."""

import os
import re
import sys
import time

from upgrade import (APP, PORT, SERVER, adb, find, launch, login_count, nodes,
                     shell, tap, wait_for)

ROOT = SERVER / "fbdata" / "Documents"


def visible(label):
    wait_for(label, lambda: find(label))


def back():
    shell("input", "keyevent", "BACK")
    time.sleep(0.6)


def login(name):
    launch()
    tap(0)
    shell("input", "text", "http://127.0.0.1:" + PORT)
    for value in (name, "admin12345"):
        shell("input", "keyevent", "TAB")
        time.sleep(0.5)
        shell("input", "text", value)
    tap("Continue")
    tap("Connect over HTTP")
    tap("files")
    visible("alpha.txt")
    print("Logged in through the form with nested source root:", name)


def status(label):
    tap("More options")
    tap("Status")
    visible(label)
    print("Verified Status:", label)
    back()


def upload(name):
    # The upload snackbar moves the floating button as it disappears.
    # Wait for a stable frame, and re-locate it if that tap missed.
    time.sleep(5)
    tap("Create")
    if not find("Upload files") and find("More options") and find("Create"):
        tap("Create")
    tap("Upload files")
    # DocumentsUI initially shows Recents. Switch to Downloads if needed.
    time.sleep(1)
    if not find(name) and find("Show roots"):
        tap("Show roots")
        tap("Downloads")
    tap(name)
    # A multi-select picker may await explicit confirmation.
    if "documentsui" in shell("dumpsys window | grep mCurrentFocus || true") and find("Open"):
        tap("Open")
    # The caller waits for the server bytes or the conflict modal.
    # A modal hides the browser toolbar from accessibility.
    print("Selected file from Android picker:", name)


def install_profile(name, apk, previous):
    adb("install", "--no-incremental", "-g", previous or apk)
    login(name)
    if not previous:
        return
    if os.environ["PREVIOUS"] == "v0.7.2":
        # The old parser reports read-only for both writable accounts.
        status("Read-only")
    # Unlike explicit Lock, updating while signed in preserves the JWT.
    # This also requires the selected source to survive in preferences.
    before = login_count()
    adb("install", "--no-incremental", "-r", apk)
    launch()
    tap("Unlock")
    visible("alpha.txt")
    if login_count() != before:
        raise AssertionError("Expected reuse of the valid saved session")
    print("Verified signed upgrade with cached session and saved source:", name)


def read_only_source(name):
    tap("More options")
    tap("Change source")
    tap(name)
    status("Read-only")
    visible("More options")
    if find("Create"):
        raise AssertionError("Unexpected create action on read-only source")
    print("Read-only source has no Create button:", name)


def run(apk, previous=None):
    adb("reverse", "tcp:" + PORT, "tcp:" + PORT)
    samples = {"alpha.txt": b"replacement\n", "tiny.txt": b"small binary POST\n",
               "large.bin": b"Q" * (10 * 1024 * 1024 + 137)}

    def stage_file(name, data):
        local = SERVER / name
        local.write_bytes(data)
        remote = "/sdcard/Download/" + name
        adb("push", local, remote)
        shell("am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE",
              "-d", "file://" + remote)

    for name, data in samples.items():
        stage_file(name, data)

    install_profile("creator", apk, previous)
    status("Permissions: create")
    before = login_count()
    tap("More options")
    tap("Lock (creator)")
    tap("Unlock")
    visible("alpha.txt")
    wait_for("new login after Lock", lambda: login_count() > before)
    status("Permissions: create")
    print("Saved login and source retained the create-only grant after unlock")
    tap("Create")
    tap("New folder")
    tap(0)
    shell("input", "text", "CreatedByUI")
    tap("Create")
    wait_for("new folder on server", (ROOT / "CreatedByUI").is_dir)
    print("Created a folder under the scoped root")

    for name in ("tiny.txt", "large.bin"):
        upload(name)
        path = ROOT / name
        wait_for("verified " + name, lambda: path.is_file() and path.read_bytes() == samples[name])
        visible(name)
        print("Verified uploaded bytes:", name)

    # Present different bytes under both existing names. Exercise the
    # conflict choices before dispatching to the two upload engines.
    samples["large.bin"] = b"R" * len(samples["large.bin"])
    stage_file("large.bin", samples["large.bin"])

    def resource_posts():
        return sum("POST" in line and '"/api/resources?' in line
                   for line in (SERVER / "server.log").read_text().splitlines())

    before = resource_posts()
    for name in ("alpha.txt", "large.bin"):
        path = ROOT / name
        original = path.read_bytes()
        if original == samples[name]:
            raise AssertionError("Expected distinct replacement bytes")
        upload(name)
        visible("Keep both")
        if find("Overwrite"):
            raise AssertionError("Unexpected overwrite option for create-only account")
        tap("Skip")
        visible("More options")
        if path.read_bytes() != original or resource_posts() != before:
            raise AssertionError("Skip must leave the original untouched without a POST")
        print("Create-only conflict omitted Overwrite and preserved the original:", name)

    read_only_source("vault")  # read-only profile grant

    # Start from a clean second profile, including the previous APK for release tests.
    adb("uninstall", APP)
    install_profile("writer", apk, previous)
    status("Permissions: create, modify, delete")
    for name in ("alpha.txt", "large.bin"):
        upload(name)
        tap("Overwrite")
        path = ROOT / name
        wait_for("verified overwrite of " + name,
                 lambda: path.is_file() and path.read_bytes() == samples[name])
        print("Verified explicit overwrite on writable account:", name)
    read_only_source("frozen")  # writable profile masked by source.readOnly


if __name__ == "__main__":
    if (os.getenv("RUNNER_ENVIRONMENT") != "github-hosted" or
            os.getenv("ANDROID_SERIAL") != "emulator-5554" or
            os.getenv("FB_TEST_PERMISSIONS") != "1" or
            shell("getprop ro.kernel.qemu") != "1" or
            shell("pm", "list", "packages", APP)):
        raise RuntimeError("Expected a fresh disposable CI emulator and synthetic server")
    try:
        run(*sys.argv[1:])
    except Exception:
        # Diagnostic labels are synthetic and allowlisted, never dump a form.
        labels = ["Create", "New folder", "Overwrite", "Upload files", "Allow",
                  "Downloads", "Recent", "Show roots", "alpha.txt", "tiny.txt",
                  "large.bin", "Open", "Select", "files", "vault", "Read-only",
                  "Permissions unavailable", "Choose a source", "Keep both"]
        # Restrict diagnostics to HTTP methods, status codes, and known
        # routes/symptoms. No headers, query strings or raw log output.
        log = (SERVER / "server.log").read_text()
        print("Server requests:", re.findall(
            r'(GET|POST|PATCH|DELETE) +\| (\d{3}) .+?"/api/(resources|users|settings/sources)', log)[-16:])
        print("Test file sizes:", [(n, (ROOT / n).stat().st_size) for n in
              ("tiny.txt", "large.bin", "alpha.txt") if (ROOT / n).is_file()])
        ui = nodes()
        print("Test controls:", [k for k in labels if any(
            k in (n.get("text", "") + n.get("content-desc", "")) for n in ui)])
        raise
