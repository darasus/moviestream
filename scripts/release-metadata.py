"""Set the distributable TMDB read key in a disposable release checkout only."""
import os
from pathlib import Path
import re
import sys

files = {"mac": "apple/Mac/LibraryHost.swift", "windows": "windows/LibraryHost.cs"}
source = Path(__file__).resolve().parents[1] / files[sys.argv[1]]
key = os.environ.get("TMDB_TOKEN", "").strip()
if not re.fullmatch(r"[a-zA-Z0-9._=-]+", key):
    raise SystemExit("Missing or invalid TMDB metadata key")
marker = 'metadataKey = ""'
text = source.read_text()
if text.count(marker) != 1 or os.environ.get('GITHUB_REF') != 'refs/heads/main':
    raise SystemExit("Expected an unmodified release checkout of main")
source.write_text(text.replace(marker, f'metadataKey = "{key}"'))
