#!/bin/bash
# Time layout and Metal encoding in a headless window. Needs no display and opens nothing.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
exec python3 -B "$root/Benchmarks/layout/run.py" "$@"
