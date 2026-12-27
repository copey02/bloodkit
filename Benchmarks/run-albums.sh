#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
exec python3 -B "$root/Benchmarks/albums/run.py" "$@"
