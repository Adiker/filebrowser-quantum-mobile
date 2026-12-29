"""Run a command against an isolated local Quantum server with restricted users."""

import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request as http


class NoRedirect(http.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def configure(work, env):
    subprocess.run(["./tool/serve.sh", "setup"], check=True, env=env)
    cfg = work / "config.yaml"
    config = cfg.read_text().replace("http:\n", 'http:\n  listen: "127.0.0.1"\n')
    # 2.0.2 applies global defaults to new accounts even on explicit false.
    config = config.replace("admin: true", "admin: false")
    block = config[config.index("    - path:"):config.index("auth:")]
    for name in ("vault", "frozen"):
        (work / name).mkdir()
        extra = block.replace("fbdata", name).replace('"files"', f'"{name}"')
        if name == "frozen":
            extra = extra.replace("      config:", "      config:\n        readOnly: true")
        config = config.replace("auth:", extra + "auth:")
    cfg.write_text(config)


def seed(url):
    opener = http.build_opener(http.ProxyHandler({}), NoRedirect())
    def request(endpoint, token=None, data=None, method=None):
        headers = {}
        if data or not token:
            headers["X-Password"] = "admin12345"
        if token:
            headers["Authorization"] = "Bearer " + token
        if data:
            headers["Content-Type"] = "application/json"
        req = http.Request(url + "/api/" + endpoint, headers=headers,
                           data=json.dumps(data).encode() if data else None,
                           method=method or ("POST" if data or not token else "GET"))
        with opener.open(req, timeout=30) as response:
            return response.read()

    def login(name):
        return request("auth/login?username=" + name).decode().strip()

    started = time.monotonic()
    admin = login("admin")
    users = {
        "writer": ("create", "modify", "delete"),
        "reader": (),
        "creator": ("create",),
        "renamer": ("modify",),
        "eraser": ("delete",),
        "nodownload": ("create",),
    }
    for name, grants in users.items():
        def scope(source, path, writes):
            flags = {op: op in writes for op in ("create", "modify", "delete")}
            flags.update(view=True, download=name != "nodownload", configured=True)
            return dict(name=source, scope=path, permissions=flags)
        scopes = [scope("files", "/Documents", grants), scope("vault", "/", ()),
                  scope("frozen", "/", grants)]
        account = dict(username=name, loginMethod="password", password="admin12345",
                       permissions=dict(admin=False, share=False, api=False, realtime=False),
                       scopes=scopes)
        request("users", admin, {"data": account})
        # 2.0.2 also applies source defaults at creation. Set the exact
        # fixture permissions using the supported administrator edit API.
        request("users?username=" + name, admin, {
            "which": ["scopes"], "data": {"scopes": scopes}
        }, method="PATCH")
        actual = json.loads(request("users?username=" + name, admin))
        if actual["permissions"]["admin"]:
            raise RuntimeError("Expected non-admin account: " + name)
        for expected in scopes:
            current = next(s for s in actual["scopes"] if s["name"] == expected["name"])
            if current["scope"] != expected["scope"] or any(
                current["permissions"][key] != value
                for key, value in expected["permissions"].items() if key != "configured"
            ):
                raise RuntimeError("Unexpected grants for " + name + " on " + expected["name"])
        print("Verified scoped account", name, flush=True)
    # The integration suite uses the eight allowed initial sign-ins. Let
    # the setup login refill before handing the fixture to the tests.
    time.sleep(max(0, 6.1 - (time.monotonic() - started)))


def run(command):
    with tempfile.TemporaryDirectory(prefix="quantum-permissions-") as tmp:
        work = Path(tmp)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        url = f"http://127.0.0.1:{port}"
        env = dict(os.environ, FB_TEST_URL=url, FB_TEST_WORK_DIR=tmp,
                   FB_TEST_PORT=str(port), FB_TEST_PERMISSIONS="1")
        configure(work, env)
        with (work / "server.log").open("wb") as log:
            server = subprocess.Popen(["./tool/serve.sh", "run"], env=env,
                                      stdout=log, stderr=subprocess.STDOUT)
            try:
                for _ in range(300):
                    if server.poll() is not None:
                        raise RuntimeError("Test server exited during startup")
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=1):
                            break
                    except OSError:
                        time.sleep(0.3)
                else:
                    raise RuntimeError("Test server did not start")
                seed(url)
                return subprocess.run(command, env=env).returncode
            finally:
                server.terminate()
                server.wait(timeout=15)


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:]))
