#!/bin/bash
# The daily loop: builds the app, starts it in the background, and does it again on every save. The app keeps
# its page, selection, sort order, search, scroll positions and inspector. A failed build shows on top of the
# running app, which goes on working.
#
#   ./scripts/dev.sh mac
#   ./scripts/dev.sh ios [--udid SIM_UDID]
#   ./scripts/dev.sh mac --app examples/rows100k --name Rows100k --bundle-id dev.bloodkit.rows100k
#
# Everything is in dev_loop.py. This file only starts it, with the Python that comes with Xcode's tools.
exec /usr/bin/python3 -B -u "$(cd "$(dirname "$0")" && pwd)/dev_loop.py" "$@"
