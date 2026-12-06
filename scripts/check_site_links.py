#!/usr/bin/env python3
"""Check local href/src targets in index.html. External URLs are skipped."""
import os
import re
import sys
from urllib.parse import unquote, urlparse

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
html = os.path.join(root, "index.html")
missing = []
checked = 0

with open(html, "r", encoding="utf-8") as handle:
    text = handle.read()

for attr in ("href", "src"):
    for raw in re.findall(rf'{attr}="([^"]+)"', text):
        value = raw.strip()
        if not value or value.startswith(("#", "http://", "https://", "mailto:", "data:", "javascript:")):
            continue
        parsed = urlparse(value)
        if parsed.scheme or parsed.netloc:
            continue
        path = unquote(parsed.path)
        if not path:
            continue
        target = os.path.normpath(os.path.join(root, path.lstrip("/")))
        checked += 1
        if not os.path.exists(target):
            missing.append(f"{attr}={value} -> {os.path.relpath(target, root)}")

print(f"checked {checked} local site references")
if missing:
    for item in missing:
        print(f"MISSING {item}")
    sys.exit(1)
print("all local site references exist")
