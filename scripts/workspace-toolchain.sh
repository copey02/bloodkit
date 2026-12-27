#!/bin/bash
# Read the SDK pin before creating a new workspace, regardless of the caller's directory.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
pin="$(sed -nE 's/^[[:space:]]*toolchain:[[:space:]]*"([^"]*)".*/\1/p' "$root/workspace.blood")"
if [[ -z "$pin" || "$pin" == *[[:space:]]* ]]; then
    echo "error: expected a single nonempty toolchain pin in $root/workspace.blood" >&2
    exit 1
fi
printf '%s\n' "$pin"
