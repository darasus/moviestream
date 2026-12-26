"""Install a verified MovieStream companion executable for a desktop app build."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile


RELEASE = "https://github.com/darasus/moviestream/releases/download/server-0.8.4"
# Pin the independently published companion archives for each desktop target.
PACKAGES = {
    "arm64": ("moviestream-darwin-arm64.tar.gz",
              "9166ffbdcb62850ac17150e8e46cad01b1f50d65d78da1a9872d3a731109525c"),
    "x86_64": ("moviestream-darwin-amd64.tar.gz",
               "4dc49d125d96315e18886fedab26a8073887fc5aba916e8851653465bb6a30bd"),
    "windows-x64": ("moviestream-windows-amd64.tar.gz",
                    "dbf90223c509749d9815a6d3a268a5c9a7e33508a865e4a490422f8f44a0e4b4"),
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
        member = "moviestream-server.exe" if target == "windows-x64" else "moviestream"
        with tarfile.open(archive) as tar:
            output.write_bytes(tar.extractfile(member).read())
    output.chmod(0o755)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=PACKAGES)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    install(args.target, args.output)
