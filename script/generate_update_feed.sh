#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?usage: $0 version}"
ZIP="$ROOT_DIR/dist/release/Refinery-$VERSION-macOS.zip"
FEED_DIR="$ROOT_DIR/dist/updates"
GENERATOR="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/generate_appcast"
[[ -f "$ZIP" ]] || { echo "Notarized ZIP not found: $ZIP" >&2; exit 1; }
[[ -x "$GENERATOR" ]] || { echo "Build the project to download Sparkle first." >&2; exit 1; }
mkdir -p "$FEED_DIR"
cp "$ZIP" "$FEED_DIR/"
"$GENERATOR" --account app.refinery.macos --maximum-deltas 0 \
  --download-url-prefix "https://github.com/jakeds/refinery-updates/releases/download/v$VERSION/" \
  --link "https://github.com/jakeds/refinery-updates/releases/latest" \
  "$FEED_DIR"
python3 - "$FEED_DIR/appcast.xml" <<'PY'
from pathlib import Path
import re
import sys

feed = Path(sys.argv[1])
text = feed.read_text()
prefix = "https://github.com/jakeds/refinery-updates/releases/download/"
text = re.sub(
    re.escape(prefix) + r"v[^/]+/(Refinery-(\d+\.\d+\.\d+)-macOS\.zip)",
    lambda match: prefix + "v" + match.group(2) + "/" + match.group(1),
    text,
)
def keep_packaged_update(match):
    version = re.search(r"<sparkle:shortVersionString>([^<]+)</sparkle:shortVersionString>", match.group())
    if version and not (feed.parent / f"Refinery-{version.group(1)}-macOS.zip").exists():
        return ""
    return match.group()

text = re.sub(r"\n        <item>.*?</item>", keep_packaged_update, text, flags=re.DOTALL)
feed.write_text(text)
PY
xmllint --noout "$FEED_DIR/appcast.xml"
echo "Feed ready: $FEED_DIR/appcast.xml"
