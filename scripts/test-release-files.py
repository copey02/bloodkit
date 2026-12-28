#!/usr/bin/python3
"""Check that VERSION, the newest release in CHANGELOG.md and the link in README.md name the same version."""
import re
import sys
from pathlib import Path

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
version = (root / 'VERSION').read_text()
if not re.fullmatch(r'v[0-9]+\.[0-9]+\.[0-9]+\n', version):
    sys.exit(f'VERSION is {version!r}, expected one line like v1.2.3')
version = version.strip()

release = re.search(r'^## \[([0-9]+\.[0-9]+\.[0-9]+)\] - ([0-9]{4}-[0-9]{2}-[0-9]{2})$', (root / 'CHANGELOG.md').read_text(), re.M)
if not release or 'v' + release[1] != version:
    sys.exit(f"VERSION is {version}, but the newest release in CHANGELOG.md is {release[0] if release else 'missing'}")

# GitHub makes the anchor from the heading: no dots or brackets, and a dash for each space.
link = f"[{version}](CHANGELOG.md#{release[1].replace('.', '')}---{release[2]})"
if link not in (root / 'README.md').read_text():
    sys.exit(f'README.md has no link {link}')
print(f'VERSION, CHANGELOG.md and README.md agree on {version}')
