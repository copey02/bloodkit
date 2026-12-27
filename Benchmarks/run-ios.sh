#!/bin/bash
# Build once and use a fresh UIKit control for each BloodKit run in each mode.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$HOME/.blood/bin:/opt/homebrew/bin:$PATH"
exec /bin/bash "$root/scripts/bench-ios-scenarios.sh" "$@" --tiles both
