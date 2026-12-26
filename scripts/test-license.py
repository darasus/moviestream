"""Smoke-test the installed companion against a disposable library."""
import datetime
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.request


def trial(root):
    with subprocess.Popen([
        sys.argv[1], "-loopback", "-port", "0", "-report-ready", "-stop-with-stdin",
        "-advertise=false", "-data", str(root / "profile"), "-cache", str(root / "cache"),
        str(root / "media")
    ], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as host:
        try:
            port = int(host.stdout.readline().split()[0])
            origin = f"http://127.0.0.1:{port}"
            with urllib.request.urlopen(origin + "/license", timeout=10) as page:
                assert b"Library license" in page.read()
            with urllib.request.urlopen(origin + "/api/license", timeout=10) as response:
                state = json.load(response)
            assert state["site"] == "https://getmoviestream.com" and not state["licensed"]
            end = datetime.datetime.fromisoformat(state["trialEnd"].replace("Z", "+00:00"))
            seconds = (end - datetime.datetime.now(datetime.timezone.utc)).total_seconds()
            assert 14 * 86400 - 120 < seconds <= 14 * 86400
            return end
        finally:
            host.stdin.close()
            try:
                host.wait(timeout=10)
            except subprocess.TimeoutExpired:
                host.kill()
                raise


with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "media").mkdir()
    assert trial(root) == trial(root)
    print("Verified production license URL and persistent 14-day trial.")
