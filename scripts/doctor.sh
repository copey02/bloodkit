#!/bin/bash
set -e
cd "$(dirname "$0")/.."
# A broken developer directory also prevents Apple's Python shim from starting.
if [[ -n "$DEVELOPER_DIR" ]]; then
    export BK_DOCTOR_DEVELOPER_DIR="$DEVELOPER_DIR"
    unset DEVELOPER_DIR
fi
exec /usr/bin/python3 -B scripts/bk_doctor.py "$@"
