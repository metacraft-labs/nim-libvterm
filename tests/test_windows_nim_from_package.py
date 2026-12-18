#!/usr/bin/env python3
"""Check that Windows x64 takes Nim from the reprobuild `nim` package.

The Windows x64 lane builds with the Nim of the reprobuild `nim` package's
pinned Windows x64 tarball arm, not with whatever `nim.exe` is first on PATH.
Three things make that happen. If any one of them is lost, the lane quietly
goes back to PATH or fails with an override refusal:

* repro.nim imports `repro_dsl_stdlib/packages/nim` on every Windows cpu
  (`when defined(windows):`). Without that import the `uses: "nim"` entry
  carries no arm on x86_64-windows, and the override below is refused
  ("has no tarball arm on x86_64-windows").
* The committed repro-tool-provisioning.toml (reprobuild-pm
  spec/Per-Tool-Provisioning-Overrides.md §4.1) has schema
  `reprobuild.project.tool-provisioning.v1` and overrides `nim` to `tarball`
  in `[tool-provisioning.overrides.x86_64-windows]`, and in no other table:
  every other platform keeps `path`.
* The platform key is the engine's host, and the Windows ARM64 leg runs an
  x64 engine under emulation, so that leg must pass
  `--tool-provisioning-for=nim=path`, which outranks the file. That covers
  both workflows' ARM64 `repro build` and `repro test`, and the graph
  inspection in ci/windows-native-arm-sdk.ps1.

It also checks that .github/scripts/bind-selected-native-nim.ps1 binds to
the tarball arm and no longer keeps the per-pin table of reviewed PATH Nims.

It first checks itself against CONTROL_REPRO (the arm64-only import that
preceded this change) and CONTROL_TOML (the file without its override), and
both must be rejected. Text checks plus the standard library's tomllib
(Python 3.11+), so the bare python3 of the Linux leg runs it; no network.
"""
import argparse
from pathlib import Path
import re
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = 'reprobuild.project.tool-provisioning.v1'
WINDOWS_GUARD = 'when defined(windows):'
NIM_IMPORT = 'import repro_dsl_stdlib/packages/nim as nativeCanonicalNim'
ARM_FLAG = '--tool-provisioning-for=nim=path'
ARM_WORKFLOW = "matrix.arch == 'arm64' && '--tool-provisioning=path --tool-provisioning-for=nim=path' || ''"
ARM_GRAPH = "@('graph','test','--json','--tool-provisioning=path','--tool-provisioning-for=nim=path')"
BIND_REQUIRED = [
    "$NimArchiveSha256 = 'e6eaf87df71f83629a8877ac496bcd8cdb7755f9e860b982bb0b886e38eac1c3'",
    "if ($NimProfile.installMethod -ne 'tarball') {",
    "'.repro-cache-identity.json'",
    'Get-PinnedNimArchive',
]
BIND_FORBIDDEN = ['$reviewedPathNim', "installMethod -eq 'path'"]

# The Windows import before this change: arm64 only, so x64 had no nim arm.
CONTROL_REPRO = """\
when defined(linux) or defined(macosx):
  import repro_dsl_stdlib/packages/nim as canonicalNim
when defined(windows) and defined(arm64):
  import repro_dsl_stdlib/packages/nim as nativeCanonicalNim
  import repro_dsl_stdlib/packages/clang as nativeCanonicalBackend
"""
CONTROL_TOML = 'schema = "reprobuild.project.tool-provisioning.v1"\n'


def code_lines(text):
    """The lines of `text` without comments and blank lines."""
    return [line for line in text.splitlines()
            if line.strip() and not line.strip().startswith('#')]


def indent(line):
    return len(line) - len(line.lstrip(' '))


def enclosing_header(lines, index):
    """The nearest preceding line indented less than `lines[index]`."""
    own = indent(lines[index])
    for line in reversed(lines[:index]):
        if indent(line) < own:
            return line.strip()
    return ''


def check_repro(text):
    lines = code_lines(text)
    headers = [enclosing_header(lines, i) for i, line in enumerate(lines)
               if line.strip() == NIM_IMPORT]
    if headers != [WINDOWS_GUARD]:
        return [f'repro.nim imports the nim package for Windows under {headers}, '
                f'expected exactly once under {WINDOWS_GUARD!r}: Windows x64 '
                'would have no nim arm for its tarball override']
    return []


def check_toml(text, name='repro-tool-provisioning.toml'):
    try:
        data = tomllib.loads(text)
    except tomllib.TOMLDecodeError as error:
        return [f'{name} is not TOML: {error}']
    failures = []
    if data.get('schema') != SCHEMA:
        failures.append(f'{name}: schema is {data.get("schema")!r}, expected {SCHEMA!r}')
    extra = sorted(set(data) - {'schema', 'tool-provisioning'})
    if extra:
        failures.append(f'{name} carries keys the engine refuses: {extra}')
    section = data.get('tool-provisioning', {})
    if set(section) - {'overrides'}:
        failures.append(f'{name}: [tool-provisioning] carries {sorted(set(section) - {"overrides"})}')
    overrides = section.get('overrides', {})
    x64 = overrides.get('x86_64-windows', {})
    if x64.get('nim') != 'tarball':
        failures.append(f'{name}: [tool-provisioning.overrides.x86_64-windows] nim is '
                        f'{x64.get("nim")!r}, expected "tarball"')
    elsewhere = []
    for key, value in overrides.items():
        if key == 'x86_64-windows':
            continue
        if key == 'nim' or (isinstance(value, dict) and 'nim' in value):
            elsewhere.append(key)
    if elsewhere:
        failures.append(f'{name} overrides nim outside x86_64-windows: {elsewhere}')
    return failures


def check_arm_and_bind(root):
    failures = []
    for name in ('ci.yml', 'ci-reprobuild.yml'):
        text = (root / '.github' / 'workflows' / name).read_text(encoding='utf-8')
        count = text.count(ARM_WORKFLOW)
        if count != 2:
            failures.append(f'{name}: {count} ARM64 repro build/test flag sets carry {ARM_FLAG}, expected 2')
        if not re.search(r"format\('dev-exec repro build \{0\}', " + re.escape(ARM_WORKFLOW), text) or \
                not re.search(r"format\('dev-exec repro test \{0\}', " + re.escape(ARM_WORKFLOW), text):
            failures.append(f'{name}: the ARM64 repro build and repro test do not both pass {ARM_FLAG}')
    sdk = (root / 'ci' / 'windows-native-arm-sdk.ps1').read_text(encoding='utf-8')
    if ARM_GRAPH not in sdk:
        failures.append(f'ci/windows-native-arm-sdk.ps1: the native graph inspection does not pass {ARM_FLAG}')
    bind = (root / '.github' / 'scripts' / 'bind-selected-native-nim.ps1').read_text(encoding='utf-8')
    for needle in BIND_REQUIRED:
        if needle not in bind:
            failures.append(f'bind-selected-native-nim.ps1 lacks {needle!r}')
    for needle in BIND_FORBIDDEN:
        if needle in bind:
            failures.append(f'bind-selected-native-nim.ps1 still has {needle!r}')
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--repro', type=Path, help='repro.nim to check (default: <root>/repro.nim)')
    parser.add_argument('--toml', type=Path, help='override file to check (default: <root>/repro-tool-provisioning.toml)')
    args = parser.parse_args()

    if not check_repro(CONTROL_REPRO) or not check_toml(CONTROL_TOML, 'control'):
        print('FAIL control: the arm64-only import or the file without its override was not rejected')
        return 1

    repro = args.repro or args.root / 'repro.nim'
    toml = args.toml or args.root / 'repro-tool-provisioning.toml'
    failures = check_repro(repro.read_text(encoding='utf-8'))
    if toml.is_file():
        failures += check_toml(toml.read_text(encoding='utf-8'))
    else:
        failures.append(f'{toml} does not exist: Windows x64 Nim would come from PATH')
    failures += check_arm_and_bind(args.root)
    for failure in failures:
        print('FAIL', failure)
    if failures:
        return 1
    print('windows nim from package: repro.nim imports nim on Windows, '
          'x86_64-windows nim = tarball, ARM64 keeps nim=path (2 workflows + SDK graph), '
          'bind script pins the tarball; controls rejected')
    return 0


if __name__ == '__main__':
    sys.exit(main())
