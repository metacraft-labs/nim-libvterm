#!/usr/bin/env python3
"""Check that the Windows ARM64 corpus census in ci/windows-native-arm-sdk.ps1
expects the corpus repro.nim declares.

After it resolves the native graph, the "Provision the owning native Windows
ARM64 SDK" step proves that the whole test corpus is present in it. repro.nim
gives every module of `libvtermTestSpecs` one build edge and one execute edge
per mode of `testProfiles`, with ids
`nim_libvterm.test_<build|execute>.<binary stem><profile suffix>`
(`emitTestPair`). The census used to compare those counts, and the number of
modules, with the literal 39. The corpus outgrew it (44 modules x 3 modes),
so the required leg refused every run. The specification asks for the
original thirty-nine build and execute pairs to stay present, a minimum, not
an exact count.

This reads both files as text, as the script does, and checks:
* no census `.Count` is compared with a number, except the length of the
  script's own list of the original thirty-nine modules;
* that list is exactly ORIGINAL_MODULES, and repro.nim still declares each;
* the script's two regular expressions, applied to repro.nim, find exactly
  the modules and mode suffixes this parser finds in `libvtermTestSpecs` and
  `testProfiles`, and the release mode keeps the unsuffixed ids;
* every module's binary stem is its source stem, since the script derives
  ids from sources and repro.nim from binaries;
* the script expects modules x modes ids, requires exactly that many build
  and execute edges, and requires exactly one build and one execute edge for
  each id, built the way emitTestPair builds them.

It first checks itself against CONTROL, the census as it stood when it
refused the corpus, and must reject it. Pure text checks, stdlib only, so any
python3 runs it; no network, no PowerShell.
"""
import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'ci' / 'windows-native-arm-sdk.ps1'
REPRO = ROOT / 'repro.nim'

# The thirty-nine modules the specification calls "original39": the corpus
# at b66b4d8, the last revision whose census counted it correctly.
ORIGINAL_MODULES = [
    'test_libvterm_basic_hello', 'test_libvterm_csi_cursor_move',
    'test_libvterm_sgr_color_full_palette', 'test_libvterm_resize_round_trip',
    'test_libvterm_alternate_screen', 'test_osc7_cwd', 'test_osc8_hyperlink',
    'test_osc9_notification', 'test_dec_2026_synchronized_output',
    'test_csi_t_window_ops', 'test_kitty_keyboard', 'test_modify_other_keys',
    'test_mouse_protocol', 'test_state_mirror_pull_after_push',
    'test_image_registry', 'test_decode_kitty_rgba', 'test_decode_sixel',
    'test_decode_sixel_hls', 'test_decode_iterm2', 'test_decode_png_rgba',
    'test_decode_png_rgb', 'test_decode_png_invalid', 'test_decode_jpeg_rgba',
    'test_decode_gif_rgba', 'test_dcs_sixel_ingest', 'test_apc_kitty_ingest',
    'test_apc_kitty_png_defer', 'test_kitty_png_ingest',
    'test_iterm2_png_decode', 'test_iterm2_jpeg_decode',
    'test_iterm2_gif_decode', 'test_sgr_extended_underline',
    'test_sgr_underline_color', 'test_api_invariants', 'test_no_leaks',
    'test_gc_traced_inner_block', 'test_nimcache_is_worktree_local',
    'test_utf8_split_across_feeds', 'test_wide_glyph_continuation_cell',
]

# The census as it stood at 78d0652, before it was derived from repro.nim.
CONTROL = """\
  $buildEdges=@($graph.actions|Where-Object {$_.id.StartsWith('nim_libvterm.test_build.')})
  $executeEdges=@($graph.actions|Where-Object {$_.id.StartsWith('nim_libvterm.test_execute.')})
  if($buildEdges.Count -ne 39 -or $executeEdges.Count -ne 39){throw 'Original complete native corpus graph membership changed'}
  foreach($edge in $buildEdges){
    if(@($edge.toolIdentityRefs|Where-Object {$_ -eq 'nim'}).Count -ne 1 -or @($edge.toolIdentityRefs|Where-Object {$_ -eq 'clang'}).Count -ne 1){throw 'Native compile edge omits selected tool identity'}
  }
  $expectedStems=@([regex]::Matches([IO.File]::ReadAllText((Join-Path $SourceRoot 'repro.nim')),'LibvtermTestSpec\\(source: "tests/([^"/]+)\\.nim"')|ForEach-Object {$_.Groups[1].Value})
  if($expectedStems.Count -ne 39){throw 'Original compile collection membership changed'}
  foreach($stem in $expectedStems){if(@($buildEdges|Where-Object {$_.id -eq ('nim_libvterm.test_build.'+$stem)}).Count -ne 1 -or @($executeEdges|Where-Object {$_.id -eq ('nim_libvterm.test_execute.'+$stem)}).Count -ne 1){throw 'Original native action pair missing'}}
"""

SPEC = re.compile(r'LibvtermTestSpec\(source:\s*"tests/([^"]+)\.nim",\s*binary:\s*"([^"]+)"\)')
PROFILE = re.compile(r'LibvtermTestProfile\(define:\s*"([^"]+)",\s*suffix:\s*"([^"]*)"\)')
COUNT_LITERAL = re.compile(r'\$(\w+)\.Count\s*-(?:c|i)?(?:ne|eq|lt|le|gt|ge)\s*(\d+)')
SCRIPT_MATCHES = re.compile(r"\$(\w+)=@\(\[regex\]::Matches\(\$reproText,'([^']*)'\)")
ORIGINAL_LIST = re.compile(r'\$originalStems=@\(([^)]*)\)')
# The statements the census must contain, whitespace-insensitive.
REQUIRED = {
    'ids are every module in every mode':
        "$expectedIds=@(foreach($suffix in $expectedSuffixes){foreach($stem in $expectedStems){$stem+$suffix}})",
    'ids number modules x modes':
        "$expectedIds.Count -ne $expectedStems.Count*$expectedSuffixes.Count",
    'ids are distinct':
        "[Collections.Generic.HashSet[string]]::new([string[]]$expectedIds,[StringComparer]::Ordinal).Count -ne $expectedIds.Count",
    'the release mode keeps the unsuffixed original ids':
        "$expectedSuffixes -cnotcontains ''",
    'every original module stays declared':
        "foreach($stem in $originalStems){if($expectedStems -cnotcontains $stem){throw",
    'one build edge per id, and no other':
        "$buildEdges.Count -ne $expectedIds.Count",
    'one execute edge per id, and no other':
        "$executeEdges.Count -ne $expectedIds.Count",
    'each id has its build edge':
        "@($buildEdges|Where-Object {$_.id -ceq ('nim_libvterm.test_build.'+$id)}).Count -ne 1",
    'each id has its execute edge':
        "@($executeEdges|Where-Object {$_.id -ceq ('nim_libvterm.test_execute.'+$id)}).Count -ne 1",
}
# The repro.nim side of the id scheme the census relies on (emitTestPair).
REPRO_ID_SCHEME = [
    'let binary = baseBinary & profile.suffix',
    'actionId = "nim_libvterm.test_build." & stem',
    'actionId = "nim_libvterm.test_execute." & stem',
    'for profile in testProfiles:',
    'for spec in libvtermTestSpecs:',
]


def squash(text):
    return re.sub(r'\s+', '', text)


def census_block(script):
    """The census: from the edge selection to the per-id pair check."""
    start = script.find('$buildEdges=@(')
    end = script.find('Original native action pair missing', start)
    if start < 0 or end < 0:
        return None
    return script[start:script.find('\n', end) + 1 or len(script)]


def check_census(script, repro):
    """Return the failures of the census in `script` against `repro`."""
    failures = []
    block = census_block(script)
    if block is None:
        return ['ci/windows-native-arm-sdk.ps1 has no corpus census']

    specs = SPEC.findall(repro)
    modules = [source for source, _ in specs]
    profiles = PROFILE.findall(repro)
    suffixes = [suffix for _, suffix in profiles]
    if not specs or not profiles:
        failures.append(f'repro.nim declares {len(specs)} modules and {len(profiles)} modes')
    for source, binary in specs:
        if binary.rsplit('/', 1)[-1] != source:
            failures.append(f'repro.nim: module {source} builds binary {binary}, whose ids the census cannot derive')
    if len(set(modules)) != len(modules):
        failures.append('repro.nim declares a module twice')
    if '' not in suffixes:
        failures.append('repro.nim has no unsuffixed (release) mode for the original ids')
    ids = [module + suffix for suffix in suffixes for module in modules]
    if len(set(ids)) != len(ids):
        failures.append('repro.nim declares two module/mode pairs with one id')
    missing = [module for module in ORIGINAL_MODULES if module not in modules]
    if missing:
        failures.append(f'repro.nim no longer declares original modules: {", ".join(missing)}')
    squashed_repro = squash(repro)
    for statement in REPRO_ID_SCHEME:
        if squash(statement) not in squashed_repro:
            failures.append(f'repro.nim: emitTestPair no longer reads {statement!r}')

    literals = [(name, int(value)) for name, value in COUNT_LITERAL.findall(block)
                if name not in ('originalStems',) and value not in ('1',)]
    if literals:
        found = ', '.join(f'${name}.Count {value}' for name, value in literals)
        failures.append(
            f'windows-native-arm-sdk.ps1 compares the census with fixed numbers ({found}); '
            f'repro.nim declares {len(modules)} modules x {len(suffixes)} modes = {len(ids)}/{len(ids)}')

    matched = dict(SCRIPT_MATCHES.findall(block))
    for name, expected, what in (('expectedStems', modules, 'modules'),
                                 ('expectedSuffixes', suffixes, 'mode suffixes')):
        pattern = matched.get(name)
        if pattern is None:
            failures.append(f'windows-native-arm-sdk.ps1 does not read the {what} from repro.nim (${name})')
            continue
        found = [m.group(1) for m in re.finditer(pattern, repro)]
        if found != expected:
            failures.append(f'windows-native-arm-sdk.ps1 reads {what} {found} from repro.nim, which declares {expected}')

    original = ORIGINAL_LIST.search(block)
    listed = re.findall(r"'([^']*)'", original.group(1)) if original else None
    if listed != ORIGINAL_MODULES:
        failures.append('windows-native-arm-sdk.ps1 does not list exactly the original thirty-nine modules')
    if original and squash("$originalStems.Count -ne 39") not in squash(block):
        failures.append('windows-native-arm-sdk.ps1 does not check the length of its original module list')

    squashed_block = squash(block)
    for what, statement in REQUIRED.items():
        if squash(statement) not in squashed_block:
            failures.append(f'windows-native-arm-sdk.ps1 census lacks: {what}')
    return failures


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--script', type=Path, default=SCRIPT)
    parser.add_argument('--repro', type=Path, default=REPRO)
    args = parser.parse_args()
    repro = args.repro.read_text(encoding='utf-8')

    if len(ORIGINAL_MODULES) != 39 or len(set(ORIGINAL_MODULES)) != 39:
        print('FAIL the original module list is not thirty-nine distinct modules')
        return 1
    control = check_census(CONTROL, repro)
    if not any('compares the census with fixed numbers' in failure for failure in control):
        print('FAIL control: the census that refused the corpus was not rejected')
        for failure in control:
            print('  control:', failure)
        return 1

    failures = check_census(args.script.read_text(encoding='utf-8'), repro)
    for failure in failures:
        print('FAIL', failure)
    if failures:
        return 1
    modules = len(SPEC.findall(repro))
    modes = len(PROFILE.findall(repro))
    print(f'native ARM64 corpus census: {modules} modules x {modes} modes = '
          f'{modules * modes} build/{modules * modes} execute edges, '
          f'{len(ORIGINAL_MODULES)} original modules kept; control rejected')
    return 0


if __name__ == '__main__':
    sys.exit(main())
