#!/bin/bash
# Build the actual Mac host in a temporary directory, with or without timing probes.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -B "$root/Benchmarks/mac/run.py" "$@"
