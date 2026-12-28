#!/usr/bin/python3
"""Find Apple APIs that BloodKit's privacy manifest doesn't declare, in the native source instead of a finished archive.

test-ios-archive.sh looks for them in the linked app, minutes later. The lists come from that script, so both agree.
Usage: scripts/test-privacy-apis.py [FOLDER]     (bloodkit/ if you name none)
"""
import re
import sys
from pathlib import Path

scripts = Path(__file__).resolve().parent
SUFFIXES = {'.c', '.h', '.m', '.mm', '.inc'}

archive = (scripts / 'test-ios-archive.sh').read_text()
symbols = re.search(r"""grep -E '_\((.+)\)\$' "\$TMP/imports";""", archive)
methods = re.search(r"""grep -xE '([\w|]+)' "\$TMP/strings";""", archive)
if not symbols or not methods:
    sys.exit("test-ios-archive.sh no longer lists the APIs it refuses the way this check reads them. Change both.")
api = re.compile(rf'(?<!\w)(?:{symbols[1]}|{methods[1]})(?!\w)')
method = re.compile(methods[1])

# A quote after a digit or letter separates digits, as in 1'000.
skipped = re.compile(r'''//(?:\\\n|[^\n])*|/\*.*?\*/|"((?:\\.|[^"\\\n])*)"|(?<!\w)'(?:\\.|[^'\\\n])*\'''', re.S)


def code(text):
    def blank(match):
        # The name of a method alone in a string is a selector, and the archive check refuses that string too.
        if match[1] and method.fullmatch(match[1]):
            return match[1]
        return ' ' + '\n' * match[0].count('\n')

    return skipped.sub(blank, text)


def scan(text):
    text = code(text)
    return [(text.count('\n', 0, m.start()) + 1, m[0]) for m in api.finditer(text)]


# The check itself, on source that must and must not pass
for source, expected in [
    ('double t = NSProcessInfo.processInfo.systemUptime;', [(1, 'systemUptime')]),
    ('/* two\nlines */ uint64_t t = mach_absolute_time();', [(2, 'mach_absolute_time')]),
    ('x = [UITextInputMode activeInputModes]; // why', [(1, 'activeInputModes')]),
    ('d = attrs.fileModificationDate;\nd = attrs[NSFileModificationDate];',
     [(1, 'fileModificationDate'), (2, 'NSFileModificationDate')]),
    ('NSSelectorFromString(@"systemUptime")', [(1, 'systemUptime')]),
    ('statfs(p, &s); fstatvfs(f, &v); getattrlistbulk(f);', [(1, 'statfs'), (1, 'fstatvfs'), (1, 'getattrlistbulk')]),
    ('char q = \'"\'; t = p.systemUptime; char r = \'"\';', [(1, 'systemUptime')]),
    ("n = 1'000; t = p.systemUptime; m = 2'000;", [(1, 'systemUptime')]),
    ('url = @"http://x"; t = p.systemUptime;', [(1, 'systemUptime')]),
    ('// systemUptime\n/* mach_absolute_time() */ log("no systemUptime here \\" activeInputModes");', []),
    ('stat(p, &s); fstat(f, &s); mySystemUptime(); systemUptimeSeconds = 1;', []),
]:
    if scan(source) != expected:
        sys.exit(f'test-privacy-apis.py is broken: {source!r} gave {scan(source)}, expected {expected}')

if len(sys.argv) > 2:
    sys.exit(__doc__)
root = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else scripts.parent / 'bloodkit'
files = sorted(p for p in root.rglob('*') if p.suffix in SUFFIXES and p.is_file())
if not files:
    sys.exit(f'No native source in {root}')
found = [f'{path.relative_to(root.parent)}:{line}: {name}'
         for path in files for line, name in scan(path.read_text())]
if found:
    sys.exit('\n'.join(found) + "\nThese need a reason in bloodkit/ios/PrivacyInfo.xcprivacy that BloodKit doesn't declare, and break "
             'test-ios-archive.sh. Use another API: CACurrentMediaTime() for time, or stat() for a file.')
print(f'{len(files)} native files use no API that the privacy manifest leaves out')
