"""Install a verified MovieStream companion executable for a desktop app build."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import zipfile


RELEASE = "https://github.com/darasus/moviestream/releases/download/v0.8.1"
# Pin the archive, including the Windows update package containing the companion.
PACKAGES = {
    "arm64": ("moviestream-darwin-arm64.tar.gz",
              "3cf0c03bddc98f8e46d02ca985024b4a95482631aa4b57f6ad302a10d1b089bb"),
    "x86_64": ("moviestream-darwin-amd64.tar.gz",
               "9cd35a0c38957435b71d63e682a6652722d2ac30a44729a014df8721e722c034"),
    "windows-x64": ("MovieStream-0.8.1-full.nupkg",
                    "bd71cf9f4ed785f98577d9d13ad45019c37ac33f69057989373a955d8f9c9f97"),
}


def verified(path, digest):
    if not path.is_file():
        return False
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest() == digest


def package(target):
    name, digest = PACKAGES[target]
    cache = Path(__file__).resolve().parents[1] / "build" / "downloads"
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / name
    if not verified(archive, digest):
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            download = Path(tmp) / name
            subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error",
                            "--retry", "3", "--proto", "=https", "--output", str(download),
                            f"{RELEASE}/{name}"], check=True)
            if not verified(download, digest):
                raise SystemExit(f"SHA-256 mismatch for {name}")
            download.replace(archive)
    return archive


def install(target, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    override = os.environ.get("MOVIESTREAM_SERVER_BINARY")
    if override:
        shutil.copyfile(override, output)
    else:
        archive = package(target)
        if target == "windows-x64":
            with zipfile.ZipFile(archive) as z, z.open("lib/app/moviestream-server.exe") as src:
                output.write_bytes(src.read())
        else:
            with tarfile.open(archive) as tar:
                output.write_bytes(tar.extractfile("moviestream").read())
    output.chmod(0o755)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=PACKAGES)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    install(args.target, args.output)
