#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?usage: $0 version}"
FEED_URL="https://raw.githubusercontent.com/jakeds/refinery-updates/main/appcast.xml"
FEED_FILE="$(mktemp)"
trap 'rm -f "$FEED_FILE"' EXIT

for sample in 1 2 3; do
  curl --fail --location --silent --show-error "$FEED_URL" --output "$FEED_FILE"
  xmllint --noout "$FEED_FILE"
  python3 - "$FEED_FILE" "$VERSION" <<'PY'
import sys
import xml.etree.ElementTree as ET

feed_file, expected_version = sys.argv[1:]
root = ET.parse(feed_file).getroot()
sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
item = root.find("./channel/item")
if item is None or item.findtext(f"{sparkle}shortVersionString") != expected_version:
    raise SystemExit(f"Public feed does not list {expected_version} as its latest update")
enclosure = item.find("enclosure")
if enclosure is None or f"/v{expected_version}/Refinery-{expected_version}-macOS.zip" not in enclosure.get("url", ""):
    raise SystemExit(f"Public feed has no ZIP for {expected_version}")
if not enclosure.get(f"{sparkle}edSignature"):
    raise SystemExit(f"Public feed has no Sparkle signature for {expected_version}")
PY
done
echo "Public Sparkle feed is valid and lists $VERSION (3 checks)"
