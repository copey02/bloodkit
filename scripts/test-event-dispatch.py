#!/usr/bin/python3
"""Check native event dispatch and unique UI effect IDs.

This source check proves only that dispatchers or helpers compare event kinds, not end-to-end behavior.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "bloodkit"
src = root / "src"


def code(path):
    # Comments and example strings are not dispatch decisions.
    def blank(match):
        return ' ' + '\n' * match[0].count('\n')

    return re.sub(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"', blank, path.read_text(), flags=re.S)


def function(file, name):
    match = re.search(r'\bfn ' + name + r'\b.*?^}', code(src / (file + '.blood')), re.M | re.S)
    if not match:
        sys.exit(f"Missing dispatcher {name} in {file}")
    return match.group()


def handled(body):
    return set(re.findall(r'\b(?:ev|evs\[ei\])\.kind\s*(?:==|!=)\s*(EV_\w+)', body))


files = {path.relative_to(src): code(path) for path in sorted(src.rglob('*.blood'))}
sources = '\n'.join(files.values())
declarations = re.findall(r'\bconst\s+(EV_\w+)', sources)
events = set(declarations)
mac = function('ui_runtime_events', 'ui_ingest_events')
ios = function('ui_runtime_ios_run', 'ui_ios_collect_inputs')
frame = function('ui_runtime_ios_run', 'ui_ios_frame')


def delegated(body, file, name):
    if not re.search(r'\b' + name + r'\(', body):
        sys.exit(f"Missing call to {name}")
    return handled(function(file, name))


def dispatch(body):
    return (handled(body) | delegated(body, 'ui_media', 'ui_ingest_media_event')
            | delegated(body, 'ui_runtime_photos', 'ui_take_photo_retry'))


mac_events = dispatch(mac) | delegated(mac, 'app', 'app_route_event') | delegated(mac, 'ui_keys', 'ui_keys_event')
ios_events = dispatch(ios) | handled(frame) | delegated(frame, 'ios', 'ios_host_route_system_event')

# Native-only notifications, low-level input and events unavailable on the other host.
ignored = set("""
    EV_NONE EV_FRAME_TICK EV_COLOR_CHANGED EV_BIOMETRIC_RESULT EV_NET_PROGRESS
    EV_KEY_UP EV_IME_MARKED EV_RIGHT_MOUSE_UP EV_SCROLL EV_TRACKPAD_SWIPE
    EV_MAGNIFY EV_SMART_MAGNIFY EV_ROTATE EV_PINCH EV_STATUS_BAR_TAP EV_TOUCH_BEGAN EV_TOUCH_MOVED
""".split())
mac_ignored = ignored | {'EV_LAYOUT_REGIONS_CHANGED'}
ios_ignored = ignored | set("""
    EV_AX_DECREMENT EV_AX_INCREMENT EV_AX_SHOW_MENU EV_CLOSE_REQUESTED EV_FOCUS_CHANGED
    EV_IME_COMMAND EV_IME_INSERT EV_KEYS_MOVED EV_LIFECYCLE EV_NATIVE_TEXT_FOCUSED
    EV_MOUSE_DOWN EV_MOUSE_DRAGGED EV_MOUSE_EXITED EV_MOUSE_MOVE EV_RIGHT_MOUSE_DOWN
    EV_REOPEN EV_SHEET_ACTION EV_TOUCH_CANCELLED
""".split())
# Sent by the hosts but dropped by the declarative layer. iOS skips open URLs.
# Mac compares both kinds (file drops can exit early), but ACTION_OPEN_URL and
# ACTION_FILE_DROP have no declarative reader. Keep requiring those comparisons.
ios_dropped = {'EV_OPEN_URL'}
mac_dropped = {'EV_OPEN_URL', 'EV_FILE_DROP'}
errors = []
for name in sorted(mac_dropped - events):
    errors.append(f'Mac: stale dropped event {name}')

for platform, routed, skipped in [
    ('Mac', mac_events, mac_ignored),
    ('iOS', ios_events, ios_ignored | ios_dropped),
]:
    for name in sorted(events - routed - skipped):
        errors.append(f'{platform}: unhandled {name}')
    for name in sorted(skipped - (events - routed)):
        errors.append(f'{platform}: stale ignore for {name}')

# Both sides of the wire must declare each event exactly once with the same ID.
ids = dict(re.findall(r'\bconst\s+(EV_\w+)\s*:\s*u32\s*=\s*(\d+)u32\b', sources))
if len(events) != len(declarations):
    errors.append('Duplicate EV_* declaration in Blood')
header = code(root / 'mac/bloodkit_abi.h')
abi = {}
for name, value in re.findall(r'\bBK_(EV_\w+)\s*=\s*([0-9]+)\s*(?=[,};])', header):
    if name in abi:
        errors.append(f'bloodkit_abi.h: duplicate BK_{name}')
    abi[name] = value
for name in sorted(set(re.findall(r'\bBK_(EV_\w+)', header)) - abi.keys()):
    errors.append(f'bloodkit_abi.h: expected explicit decimal ID for BK_{name}')
for name in sorted(abi.keys() | ids.keys()):
    if abi.get(name) != ids.get(name):
        errors.append(f"Event mismatch: bloodkit_abi.h BK_{name}={abi.get(name, 'missing')}, "
                      f"Blood {name}={ids.get(name, 'missing')}")

# The dev hook can use one comparison only while the wire IDs are dense.
hook = code(root / 'dev/dev_hooks.blood.in')
bound = re.search(r'\bkind > (EV_\w+)', hook)
if (ids.keys() != events or sorted(map(int, ids.values())) != list(range(len(events)))
        or not bound or ids.get(bound[1]) != str(len(events) - 1)):
    errors.append('Check event numbering and the upper bound in ui_dev_event')

# Effect IDs may have gaps, but each must identify exactly one effect.
effect_names = {}
effect_ids = {}
for path, source in files.items():
    for match in re.finditer(r'\bconst\s+(UI_FX_\w+)\b', source):
        name = match[1]
        line = source.count('\n', 0, match.start(1)) + 1
        location = f'{path}:{line}'
        if name in effect_names:
            errors.append(f'{location}: duplicate declaration of {name} (first at {effect_names[name]})')
        else:
            effect_names[name] = location
        value = re.match(r'\s*:\s*u32\s*=\s*(\d+)u32[ \t]*$', source[match.end():], re.M)
        if not value:
            errors.append(f'{location}: expected explicit decimal u32 ID for {name}')
            continue
        number = int(value[1])
        if number in effect_ids:
            errors.append(f'{location}: ID {number} collision between {effect_ids[number]} and {name}')
        else:
            effect_ids[number] = f'{name} ({location})'
if not effect_names:
    errors.append('bloodkit/src: no UI_FX_* declarations found')

if errors:
    sys.exit('\n'.join(errors))
print(f'{len(events)} event kinds accounted for on Mac and iOS, {len(effect_ids)} unique UI_FX_* effect IDs')
