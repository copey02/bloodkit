#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec "$ROOT/scripts/build-ios.sh" --app "$ROOT/examples/rows100k" --name Rows100k --display-name "100k Rows" \
    --bundle-id dev.bloodkit.rows100k --device "$@"
