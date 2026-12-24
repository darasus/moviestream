"""Select the next stable release from Git tags, with a configurable version floor."""
from pathlib import Path
import re
import subprocess


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def version(value):
    if not re.fullmatch(r"(0|[1-9]\d*)(\.(0|[1-9]\d*)){2}", value):
        raise ValueError(f"Invalid release version {value}")
    return tuple(map(int, value.split(".")))


def next_version(floor, tags):
    published = [version(tag[1:]) for tag in tags if re.fullmatch(r"v\d+\.\d+\.\d+", tag)]
    if not published or floor > max(published):
        return floor
    major, minor, patch = max(published)
    return major, minor, patch + 1


if __name__ == "__main__":
    floor = version(Path("desktop/Version.xcconfig").read_text().split("=")[1].strip())
    tags = git("tag", "--list").splitlines()
    current = [tag for tag in git("tag", "--points-at", "HEAD").splitlines()
               if re.fullmatch(r"v\d+\.\d+\.\d+", tag)]
    target = version(current[0][1:]) if current else next_version(floor, tags)
    print("version=" + ".".join(map(str, target)))
    print("published=" + ("true" if current else "false"))
    major, minor, patch = target
    if minor >= 1000 or patch >= 1000:
        raise ValueError("Raise the version floor to the next major or minor release")
    print(f"code={major * 1000000 + minor * 1000 + patch}")
