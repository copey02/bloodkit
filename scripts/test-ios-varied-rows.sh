#!/usr/bin/env bash
# The app of test-mac-varied-rows.sh in the UIKit host, with tiled scroll and without: rows as high as their text, pictures
# of 44 pt, and scrolling to a row. Takes the options of test-ios-tiled-jumps.sh:
#   ./scripts/test-ios-varied-rows.sh --mac [--out DIR]     on this Mac (Mac Catalyst, in the background)
#   ./scripts/test-ios-varied-rows.sh [--udid UDID]         on a simulator
exec "$(dirname "$0")/test-ios-tiled-jumps.sh" --kit varied-rows "$@"
