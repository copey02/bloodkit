#!/usr/bin/python3
"""Run the scripts inside .github/workflows/ci.yml that decide what a pull request needs, and whether it passed.

It takes them out of the workflow itself, gives the first one real git changes and the last one every kind of result.
Usage: scripts/test-ci-workflow.py [--print]     (--print shows how each change is classified)
"""
import itertools
import os
import re
import subprocess
import sys
import tempfile
import textwrap
from pathlib import Path

root = Path(__file__).resolve().parents[1]
ci = (root / '.github/workflows/ci.yml').read_text()
retry = (root / '.github/workflows/retry-runner-timeout.yml').read_text()
FLAGS = ['run_shaders', 'run_ios_packaging', 'run_starter_builds', 'run_examples_build']
errors = []


def script(workflow, start):
    """The block after the first `run: |` that follows `start`."""
    match = re.search(re.escape(start) + r'\n(?:.*\n)*?( +)run: \|\n((?:\1  .*\n|\s*\n)+)', workflow)
    if not match:
        sys.exit(f'No script after {start!r}')
    return textwrap.dedent(match[2])


def bash(text, cwd, **env):
    path = {'PATH': os.environ['PATH'], 'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1'}
    return subprocess.run(['bash', '--noprofile', '--norc', '-eo', 'pipefail', '-c', text], cwd=cwd, env={**path, **env},
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)


jobs = re.findall(r'^  ([\w-]+):\n', ci[ci.index('\njobs:\n'):], re.M)
known = re.search(r'KNOWN_JOBS = \{(.*?)\}', retry)
if jobs != ['changes', 'check', 'ci-ok'] or not known or not set(jobs) <= set(re.findall(r'"([^"]+)"', known[1])):
    errors.append(f'KNOWN_JOBS in retry-runner-timeout.yml, ci-ok and this test must know the jobs in ci.yml: {jobs}')
compile(script(retry, '      - name: Retry only confirmed runner acquisition failures'), 'retry-runner-timeout.yml', 'exec')

classify = script(ci, '      - id: diff')
tmp = tempfile.TemporaryDirectory()
repo = Path(tmp.name, 'repo')
repo.mkdir()


def git(*args):
    return subprocess.run(['git', '-c', 'user.name=ci', '-c', 'user.email=ci@localhost', '-c', 'commit.gpgsign=false', *args],
                          cwd=repo, check=True, stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()


git('init', '-q')
git('commit', '-q', '--allow-empty', '-m', 'base')
base = git('rev-parse', 'HEAD')


def outputs(event, paths=(), rename=None):
    """What the first job hands on for a pull request with these paths, or for another event."""
    git('checkout', '-q', '--detach', base)
    start = base
    if rename:
        (repo / rename[0]).parent.mkdir(parents=True, exist_ok=True)
        (repo / rename[0]).write_text('the same text\n')
        git('add', '-A')
        git('commit', '-q', '-m', 'before')
        start = git('rev-parse', 'HEAD')
        (repo / rename[1]).parent.mkdir(parents=True, exist_ok=True)
        git('mv', *rename)
    for path in paths:
        (repo / path).parent.mkdir(parents=True, exist_ok=True)
        (repo / path).write_text('changed\n')
    git('add', '-A')
    git('commit', '-q', '--allow-empty', '-m', 'change')
    out = Path(tmp.name, 'out')
    out.write_text('')
    done = bash(classify, repo, GITHUB_EVENT_NAME=event, BASE_SHA=start, HEAD_SHA=git('rev-parse', 'HEAD'),
                RUNNER_TEMP=tmp.name, GITHUB_OUTPUT=str(out))
    if done.returncode:
        sys.exit(f'The classifier failed for {paths}:\n{done.stdout}')
    return dict(line.split('=', 1) for line in out.read_text().splitlines())


def expect(name, got, mode, flags=''):
    """flags has a letter for each check that must run: s(haders), i(OS packaging), b(uild the starter), e(xamples)."""
    on = ''.join(letter for letter, flag in zip('sibe', FLAGS) if got.get(flag) == 'true')
    if '--print' in sys.argv:
        print(f"{name:<62} {got.get('mode'):<6} {on or '-'}")
    if set(got) != {'mode', *FLAGS} or not all(got[f] in ('true', 'false') for f in FLAGS) or (got['mode'], on) != (mode, flags):
        errors.append(f'{name}: got {got}, expected {mode} with [{flags}]')


for paths, mode, flags in [
    (['prototypes/slider/core/src/input.blood', 'prototypes/slider/web/slider.js'], 'prototype', ''),
    (['prototypes/composer/Headlands.jpg', 'prototypes/slider/apple/lens.metal'], 'prototype', ''),
    (['prototypes/slider/README.md', 'README.md'], 'code', ''),
    (['prototypes/slider/build.py', 'bloodkit/src/ui.blood'], 'code', 'b'),
    (['prototypes/slider/build.py', 'workspace.blood'], 'code', 'ibe'),
    (['prototypes/slider/build.py', '.github/workflows/ci.yml'], 'code', 'sibe'),
    (['prototypes-old/slider/build.py'], 'code', ''),
    (['README.md', 'docs/API.md', 'skills/bloodkit/SKILL.md', 'AGENTS.md', 'CONTRIBUTING.md', 'CHANGELOG.md'], 'docs', ''),
    (['.github/ISSUE_TEMPLATE/bug.yml'], 'docs', ''),
    (['Benchmarks/mac/metrics.py', 'README.md'], 'bench', ''),
    (['VERSION', 'CHANGELOG.md', 'README.md'], 'meta', ''),
    (['VERSION'], 'meta', ''),
    (['Benchmarks/README.md', 'VERSION'], 'meta', ''),
    (['.github/workflows/retry-runner-timeout.yml'], 'meta', ''),
    (['scripts/test-privacy-apis.py', 'scripts/test-mac-sheet.sh', 'docs/TESTING.md'], 'meta', ''),
    (['scripts/bk_app.py'], 'tools', ''),
    (['scripts/bk_dev_ctl.py', 'scripts/bk_api.py', 'scripts/bk_lint.py', 'scripts/diagnostics.py'], 'tools', ''),
    (['scripts/bk_diag.py', 'scripts/bk_recipe.py', 'scripts/bk_verify.py', 'scripts/verify_plan.py', 'scripts/bk_host_cache.py'], 'tools', ''),
    (['scripts/bkclient.c', 'scripts/bkd.py', 'scripts/sim_lanes.py'], 'tools', ''),
    (['scripts/bk_doctor.py', 'scripts/bk_warmup.py', 'scripts/bk_upgrade.py', 'scripts/bk_vendor.py'], 'tools', ''),
    (['scripts/bk_ship.py', 'scripts/grade_app.py', 'scripts/test-api-lint.py', 'scripts/test-gauntlet-p0-cli.py'], 'tools', ''),
    (['scripts/test-pidesk-s1-bugs.py', 'scripts/test-v070-polish.py'], 'tools', ''),
    (['scripts/test-v080-agent-dx.py', 'scripts/look_record.py', 'recipes/scene-fixtures/fixtures/many/stories.json'], 'tools', ''),
    (['scripts/bk_preview.py', 'scripts/test-look-gallery.py', 'scripts/gallery/scenes.json', 'scripts/gallery/src/draw.blood'], 'tools', ''),
    (['scripts/test-r4-p1-toolchain.py'], 'code', 'ib'),
    (['scripts/test-mac-sidebar-interactive.sh', 'scripts/test-ios-sidebar-interactive.sh'], 'code', 'ib'),
    (['scripts/test-mac-picture-viewer.sh'], 'code', 'ib'),
    (['scripts/lib-pinlab.sh'], 'code', 'ib'),
    (['scripts/test-v080-record-and-act.sh', 'scripts/lib-dxlab.sh'], 'code', 'ib'),
    (['scripts/test-pidesk-s2.sh', 'scripts/test-mac-signing.sh'], 'code', 'ib'),
    (['scripts/pidesk-s2/mac_harness.m'], 'code', 'ib'),
    (['scripts/test-pidesk-s3-richtext.sh'], 'code', 'ib'),
    (['scripts/pidesk-s3-richtext/ios_harness.m'], 'code', 'ib'),
    (['scripts/test-v080-chat-and-cards.sh'], 'code', 'ib'),
    (['scripts/v080-chat-and-cards/mac_harness.m'], 'code', 'ib'),
    (['scripts/test-v080-canvas-and-fixes.sh'], 'code', 'ib'),
    (['scripts/v080-canvas-and-fixes/ios_harness.m'], 'code', 'ib'),
    (['scripts/test-r4-p2-docs-ergonomics-audit.sh', 'scripts/test-r4-p3-db-undo-kept.sh'], 'code', 'ib'),
    (['scripts/test-bk-diag.py', 'scripts/test-bk-verify.py', 'scripts/test-recipes.py'], 'tools', ''),
    (['recipes/starter/src/draw.blood', 'recipes/manifest.json'], 'tools', ''),
    (['bin/bk', 'VERSION', 'docs/TESTING.md'], 'tools', ''),
    (['scripts/build-mac.sh'], 'tools', ''),
    (['scripts/starter/field_notes_tests.blood'], 'tools', ''),
    (['scripts/lib-local-lock.sh', 'scripts/test-now-playing.sh'], 'tools', ''),
    (['scripts/compile-metallib.sh'], 'tools', 's'),
    (['scripts/build-ios.sh'], 'tools', 'i'),
    (['scripts/archive-ios.sh', 'scripts/bk_app.py'], 'tools', 'i'),
    (['scripts/test-ios-archive.sh'], 'tools', 'i'),
    (['bloodkit/src/ui.blood'], 'code', 'b'),
    (['bloodkit/ios/private/25_timers_alerts_and_sharing.inc'], 'code', 'ib'),
    (['bloodkit/mac/appkit/platform.inc'], 'code', 'b'),
    (['bloodkit/mac/metal/09_textures.inc'], 'code', 'ib'),
    (['bloodkit/shaders/liquid_glass.metal'], 'code', 'sb'),
    (['bloodkit/ios/shaders_ios.metallib', 'bloodkit/shaders/compiled.sha256'], 'code', 'sib'),
    (['examples/log/src/state.blood'], 'code', ''),
    (['examples/rows100k/src/app.blood'], 'code', 'e'),
    (['workspace.blood'], 'code', 'ibe'),
    (['.github/workflows/ci.yml'], 'code', 'sibe'),
    (['scripts/bk_app.py', 'bloodkit/src/ui.blood'], 'code', 'ib'),
    (['bloodkit/src/ui.blood', 'scripts/build-ios.sh', 'VERSION', 'README.md'], 'code', 'ibe'),
    (['bloodkit/README.md'], 'code', 'b'),
    (['LICENSE'], 'code', ''),
    (['docs.blood', 'a file\nwith a line break'], 'code', ''),
]:
    expect(' '.join(paths).replace('\n', '\\n'), outputs('pull_request', paths), mode, flags)
expect('rename bloodkit/src/ui.blood to docs/ui.md',
       outputs('pull_request', rename=('bloodkit/src/ui.blood', 'docs/ui.md')), 'code', 'b')
expect('move library code into a prototype',
       outputs('pull_request', rename=('bloodkit/src/ui.blood', 'prototypes/slider/ui.blood')), 'code', 'b')
expect('move a prototype into the library',
       outputs('pull_request', rename=('prototypes/slider/ui.blood', 'bloodkit/src/ui.blood')), 'code', 'b')
expect('empty diff', outputs('pull_request'), 'docs')
for event in ['push', 'schedule', 'workflow_dispatch']:
    expect(f'{event}, only README.md', outputs(event, ['README.md']), 'code', 'sibe')

# A test that the Mac job runs must not be able to change without it.
check = ci[ci.index('\n  check:\n'):ci.index('\n  ci-ok:\n')]
# The changes job runs some of them for every change to a script.
light = ci[ci.index('\n  changes:\n'):ci.index('\n  check:\n')]
for path in sorted(set(re.findall(r'scripts/[\w-]+\.(?:sh|py)', check)) - set(re.findall(r'python3 (scripts/[\w-]+\.py)', light))):
    got = outputs('pull_request', [path])
    if got['mode'] not in ('tools', 'code'):
        errors.append(f'{path}: the check job uses it, but a change to it is {got["mode"]}, without that job')

# The Mac job caches the toolchain and Blood's build cache with pinned actions, and only runs the quick archive on
# pull requests and pushes to main.
cache_uses = re.findall(r'uses: actions/cache@([0-9a-f]{40}) # (v[0-9]+\.[0-9]+\.[0-9]+)\n', check)
if len(cache_uses) != 2:
    errors.append(f'the check job must use two pinned actions/cache steps: {cache_uses}')
for step, pattern in [
    ('Blood toolchain', r'path: ~/\.blood\n\s+key: \$\{\{ runner\.os \}\}-blood-\$\{\{ hashFiles\(\'workspace\.blood\'\) \}\}'),
    ('Blood build cache', r'path: ~/\.cache/blood\n\s+key: .*runner\.os.*hashFiles\(\'workspace\.blood\'\)'),
]:
    if not re.search(pattern, check):
        errors.append(f'the check job is missing the {step} cache path and key')

install = re.search(r'^          INSTALL_BLOOD: \|\n((?:            .*\n|\s*\n)+)', ci, re.M)
if not install:
    errors.append('the check job has no INSTALL_BLOOD script')
else:
    install = textwrap.dedent(install[1])
    pinned = re.search(r'toolchain:\s*"([^"]+)"', (root / 'workspace.blood').read_text())[1]
    home = Path(tmp.name, 'home')
    (home / '.blood/bin').mkdir(parents=True)
    (home / '.blood/bin/blood').write_text(f'#!/bin/bash\necho "blood {pinned} (store vintage #test)"\n')
    (home / '.blood/bin/blood').chmod(0o755)
    tools = Path(tmp.name, 'tools')
    tools.mkdir()
    (tools / 'curl').write_text('#!/bin/bash\nexit 42\n')
    (tools / 'curl').chmod(0o755)
    github_path = Path(tmp.name, 'github-path')
    github_path.write_text('')
    done = bash(install, root, HOME=str(home), GITHUB_PATH=str(github_path), RUNNER_TEMP=tmp.name,
                PATH=f'{tools}:{os.environ["PATH"]}')
    if done.returncode or done.stdout.strip() != f'blood {pinned} (store vintage #test)' \
            or github_path.read_text() != f'{home}/.blood/bin\n':
        errors.append(f'INSTALL_BLOOD did not reuse the cached pinned toolchain: {done.returncode} {done.stdout!r}')

archive = script(ci, '      - name: Check bk archive ios')
archive_dir = Path(tmp.name, 'archive')
(archive_dir / 'scripts').mkdir(parents=True)
(archive_dir / 'scripts/test-ios-archive.sh').write_text('printf "%s\\n" "$*"\n')
for event, expected in [('pull_request', '--quick'), ('push', '--quick'), ('schedule', ''), ('workflow_dispatch', '')]:
    done = bash(archive, archive_dir, GITHUB_EVENT_NAME=event)
    if done.returncode or done.stdout.strip() != expected:
        errors.append(f'the archive step for {event}: got {done.stdout.strip()!r}, expected {expected!r}')

# ci-ok must pass exactly these. The rest is a mistake in the workflow, a failure, or a job that was cancelled or skipped.
verdict = script(ci, '  ci-ok:')


def should_pass(event, changes, mode, job, flags):
    if changes != 'success' or not set(flags) <= {'true', 'false'}:
        return False
    if event != 'pull_request':
        return mode == 'code' and job == 'success' and set(flags) == {'true'}
    if mode in ('prototype', 'docs', 'bench', 'meta'):
        return job == 'skipped' and set(flags) == {'false'}
    return job == 'success' and (mode == 'code' or mode == 'tools' and flags[2:] == ('false', 'false'))


cases = [(event, 'success', mode, job, flags)
         for event in ['pull_request', 'push']
         for mode in ['prototype', 'docs', 'bench', 'meta', 'tools', 'code', '', 'other']
         for job in ['success', 'skipped', 'failure', 'cancelled', '']
         for flags in itertools.chain(itertools.product(['true', 'false'], repeat=4) if job in ('success', 'skipped') else [],
                                      [('false',) * 4, ('true',) * 4, ('', 'false', 'false', 'false'), ('false', 'false', 'false', 'x')])]
cases += [(event, changes, mode, job, flags) for event in ['pull_request', 'push', 'schedule', 'workflow_dispatch']
          for changes in ['success', 'failure', 'cancelled', 'skipped', '']
          for mode, job in [('prototype', 'skipped'), ('docs', 'skipped'), ('code', 'success'), ('', 'skipped')]
          for flags in [('false',) * 4, ('true',) * 4]]
# One shell for all of them. A process for each would take a quarter of a minute.
runner = 'verdict() {\n' + verdict + '\n}\nwhile IFS=, read -r GITHUB_EVENT_NAME CHANGES MODE CHECK RUN_SHADERS RUN_IOS_PACKAGING ' \
         'RUN_STARTER_BUILDS RUN_EXAMPLES_BUILD _; do\n(set -e; verdict) > /dev/null 2>&1; echo $?\ndone\n'
done = subprocess.run(['bash', '--noprofile', '--norc', '-o', 'pipefail', '-c', runner], stdout=subprocess.PIPE, universal_newlines=True,
                      input=''.join(','.join([*case[:4], *case[4], '.']) + '\n' for case in cases)).stdout.split()
if len(done) != len(cases):
    sys.exit(f'ci-ok gave {len(done)} results for {len(cases)} cases')
for case, code in zip(cases, done):
    if (code == '0') != should_pass(*case):
        errors.append(f'ci-ok {"passes" if code == "0" else "fails"} for {case}')
tmp.cleanup()

if errors:
    sys.exit('\n'.join(errors))
print(f'ci.yml classifies changes as expected, ci-ok is right about {len(cases)} results '
      f'({sum(code == "0" for code in done)} pass), and the retry workflow knows its jobs')
