#!/usr/bin/env python3
"""Check that the Windows ARM64 leg starts its native steps with a clean job
environment.

The native Windows ARM64 steps refuse what they did not set up themselves:
* "Authenticate owning checkout Git runtime configuration" refuses any
  inherited GIT_CONFIG_COUNT, GIT_CONFIG_PARAMETERS, GIT_CONFIG_KEY_n or
  GIT_CONFIG_VALUE_n before the owning checkout;
* ci/native-arm-runquota.ps1's Build-NativeRunquota refuses an inherited
  RunQuota (RUNQUOTAD_BIN, RUNQUOTA_BIN, ...) or toolchain (LIBRARY_PATH,
  CFLAGS, ...).
setup-dev-env, which runs first and builds an x64 Reprobuild CLI under
emulation, exports both by default. So on that leg each workflow asks
setup-dev-env for `git-access: none` and `export-build-env: false`, and
keeps the defaults everywhere else. The guards themselves stay as they are.
Every leg asks for `repro-from-source: "true"`, unconditionally, so the
engine is built from its pinned commit on every leg, as dev did. The ARM64
leg depends on it: ci/native-arm-runquota.ps1 runs repro from the engine
source checkout with runquota beside it, and the pin's Windows prerelease
bundle is neither. Each workflow then refuses an engine installed any other
way: a Windows step after setup-dev-env requires the install source
`source`, and "Assert measured Unix Repro artifacts" requires `source` on
macOS and `source` or `cache` (that commit's own Nix package) on Linux,
before it branches on a source build. Both guards are compared line for line.

Workflow checks always run. With --actions <metacraft-github-actions Git
checkout>, the setup-dev-env revision the workflows use (a commit, or `dev`,
read as that checkout's origin/dev) is also read from Git and must declare
both inputs, so a revision older than them cannot pass. Pure text checks plus
`git show`; no network.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
WORKFLOWS = [ROOT / '.github' / 'workflows' / name for name in ('ci.yml', 'ci-reprobuild.yml')]
ARM64 = "runner.os == 'Windows' && matrix.arch == 'arm64'"
EXPECTED = {
    'git-access': "${{ " + ARM64 + " && 'none' || 'read' }}",
    'export-build-env': "${{ " + ARM64 + " && 'false' || 'true' }}",
    'repro-from-source': '"true"',
}
WINDOWS_SOURCE_STEP = '      - name: Assert the engine was built from its pinned commit (Windows)'
WINDOWS_SOURCE_LINES = [
    "        if: runner.os == 'Windows'",
    '        shell: pwsh',
    "          if ($env:REPRO_INSTALL_SOURCE -cne 'source') { throw \"setup-dev-env installed the engine by "
    "'$env:REPRO_INSTALL_SOURCE', expected a source build of the pinned commit\" }",
]
UNIX_ASSERT_STEP = '      - name: Assert measured Unix Repro artifacts'
UNIX_SOURCE_LINES = [
    '          case "${RUNNER_OS}:${REPRO_INSTALL_SOURCE}" in',
    '            macOS:source|Linux:source|Linux:cache) ;;',
    '            *) echo "::error::setup-dev-env installed the engine by \'${REPRO_INSTALL_SOURCE}\' on ${RUNNER_OS}; '
    'expected a source build of the pinned commit, or on Linux that commit\'s own Nix package" >&2; exit 1 ;;',
    '          esac',
]
UNIX_SOURCE_BRANCH = '          if [ "${REPRO_INSTALL_SOURCE}" = source ]; then'
GUARD = "'^GIT_CONFIG_(COUNT|PARAMETERS|KEY_[0-9]+|VALUE_[0-9]+)$'"
USES = re.compile(r'uses: metacraft-labs/metacraft-github-actions/setup-dev-env@([0-9a-f]{40}|dev)\b')
FAILURES = []


def check(condition, message):
    if not condition:
        FAILURES.append(message)


def setup_dev_env_step(text):
    match = USES.search(text)
    if match is None:
        return None, ''
    start = text.rfind('\n      - name: ', 0, match.start())
    end = text.find('\n      - name: ', match.end())
    return match.group(1), text[start:end if end >= 0 else len(text)]


def named_step(text, name):
    """The lines of the step whose `- name:` line is exactly `name`."""
    lines = text.splitlines()
    if lines.count(name) != 1:
        return None
    start = lines.index(name)
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith('      - ')), len(lines))
    return lines[start:end]


def contiguous(lines, block):
    """The index of `block` as consecutive lines of `lines`, or -1."""
    for i in range(len(lines) - len(block) + 1):
        if lines[i:i + len(block)] == block:
            return i
    return -1


def check_install_source_guards(name, text, setup_step):
    """Both refusals of an engine not built from its pinned commit."""
    setup_id = re.search(r'^        id: (\S+)$', setup_step, re.M)
    check(setup_id is not None, f'{name}: the setup-dev-env step has no id')
    windows = named_step(text, WINDOWS_SOURCE_STEP)
    check(windows is not None, f'{name}: no single {WINDOWS_SOURCE_STEP.strip()!r} step')
    if windows is not None and setup_id is not None:
        for line in WINDOWS_SOURCE_LINES:
            check(line in windows, f'{name}: the Windows install-source step lacks {line.strip()!r}')
        source = (f'          REPRO_INSTALL_SOURCE: ${{{{ steps.{setup_id.group(1)}'
                  '.outputs.repro-install-source }}')
        check(source in windows, f'{name}: the Windows install-source step does not read {source.strip()!r}')
        check(text.index(WINDOWS_SOURCE_STEP) > text.index(setup_step),
              f'{name}: the Windows install-source step runs before setup-dev-env')
    unix = named_step(text, UNIX_ASSERT_STEP)
    check(unix is not None, f'{name}: no single {UNIX_ASSERT_STEP.strip()!r} step')
    if unix is not None:
        at = contiguous(unix, UNIX_SOURCE_LINES)
        check(at >= 0, f'{name}: the Unix assert does not refuse every install source but macOS source '
                       'and Linux source or cache, line for line')
        branch = unix.index(UNIX_SOURCE_BRANCH) if UNIX_SOURCE_BRANCH in unix else -1
        check(at < 0 or branch > at, f'{name}: the Unix install-source refusal does not precede the source branch')


def with_inputs(step):
    inputs = {}
    lines = step.splitlines()
    if '        with:' not in lines:
        return inputs
    for line in lines[lines.index('        with:') + 1:]:
        if not line.startswith('          '):
            break
        if line.strip().startswith('#'):
            continue
        name, _, value = line.strip().partition(': ')
        inputs[name] = value
    return inputs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--actions', help='metacraft-github-actions Git checkout')
    args = parser.parse_args()

    pins = set()
    for workflow in WORKFLOWS:
        text = workflow.read_text(encoding='utf-8')
        pin, step = setup_dev_env_step(text)
        check(pin is not None, f'{workflow.name}: no setup-dev-env step at a commit or @dev')
        if pin is None:
            continue
        pins.add(pin)
        inputs = with_inputs(step)
        for name, value in EXPECTED.items():
            check(inputs.get(name) == value,
                  f'{workflow.name}: setup-dev-env {name} is {inputs.get(name)!r}, expected {value!r}')
        check(GUARD in text, f'{workflow.name}: the owning-checkout Git guard changed')
        check_install_source_guards(workflow.name, text, step)
    check(len(pins) == 1, f'the workflows use different setup-dev-env revisions: {sorted(pins)}')

    if args.actions and pins:
        for pin in sorted(pins):
            ref = 'origin/dev' if pin == 'dev' else pin
            shown = subprocess.run(['git', '-C', args.actions, 'show', f'{ref}:setup-dev-env/action.yml'],
                                   capture_output=True, text=True)
            check(shown.returncode == 0, f'setup-dev-env@{pin} is not in {args.actions}: {shown.stderr.strip()}')
            action = shown.stdout
            check('\n  export-build-env:\n' in action, f'setup-dev-env@{pin} has no export-build-env input')
            check("read|write|none)" in action, f'setup-dev-env@{pin} does not accept git-access none')

    for failure in FAILURES:
        print('FAIL', failure)
    if FAILURES:
        return 1
    print(f'native ARM64 job environment: {len(WORKFLOWS)} workflows checked')
    return 0


if __name__ == '__main__':
    sys.exit(main())
