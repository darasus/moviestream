"""Convert and stream a test movie using only the installed server and media tools."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import urllib.request

tools = Path(sys.argv[1]).resolve()
suffix = ".exe" if os.name == "nt" else ""
env = dict(os.environ, PATH=str(tools), TMDB_TOKEN="", NoDefaultCurrentDirectoryInExePath="1")

with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    media = root / "Movies"
    media.mkdir()
    subprocess.run([
        tools / ("ffmpeg" + suffix), "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=10",
        "-f", "lavfi", "-i", "anullsrc", "-t", "2", "-c:v", "mpeg4", "-c:a", "pcm_s16le",
        media / "Test Movie.mkv"
    ], check=True, env=env, timeout=30)
    (media / "Test Movie.en.srt").write_text("1\n00:00:00,000 --> 00:00:01,000\nTest\n")
    with subprocess.Popen([
        tools / ("moviestream-server" + suffix), "-loopback", "-port", "0", "-report-ready",
        "-stop-with-stdin", "-data", root / "data", "-cache", root / "cache", media
    ], env=env, cwd=root, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as host:
        try:
            port = int(host.stdout.readline().split()[0])
            origin = f"http://127.0.0.1:{port}"

            def request(path, data=None):
                with urllib.request.urlopen(origin + path, data=data, timeout=10) as response:
                    return response.read()

            movie, = json.loads(request("/api/movies"))
            path = "/api/movies/" + movie["id"]
            movie = json.loads(request(path + "/prepare", b""))
            for _ in range(120):
                if movie["status"] in ("ready", "failed"):
                    break
                time.sleep(0.25)
                movie = json.loads(request(path))
            assert movie["status"] == "ready", movie
            output = root / "stream.mp4"
            output.write_bytes(request(movie["streamURL"]))
            result = subprocess.check_output([
                tools / ("ffprobe" + suffix), "-v", "error", "-show_streams", "-of", "json", output
            ], env=env, timeout=10)
            codecs = {s["codec_name"] for s in json.loads(result)["streams"]}
            assert {"h264", "aac", "mov_text"} <= codecs, codecs
            print("Verified bundled video, audio and subtitle conversion and streaming.")
        finally:
            host.stdin.close()
            try:
                host.wait(timeout=10)
            except subprocess.TimeoutExpired:
                host.kill()
                raise
