#!/usr/bin/env python3
"""Check that every step reference in the CI workflows names the id of an
earlier step of the same job.

GitHub Actions does not reject `steps.<id>` for an id its job never defines:
the expression evaluates to an empty string and the step runs with that. The
two workflows run the same steps, but their setup-dev-env step is
`id: dev-env` in ci.yml and `id: source_setup` in ci-reprobuild.yml, so a
line copied from one into the other reads outputs that do not exist. That is
how the native Windows Nim binding in ci-reprobuild.yml came to receive an
empty REPRO_ORIGIN and refuse the engine it is there to check.

For each job of every workflow under .github/workflows (or of the workflows
given), this reads the step ids in order and each `steps.<id>` or
`steps['<id>']` reference made inside `${{ }}` or in an `if:` condition,
which GitHub evaluates without `${{ }}`:
* a reference in a step must name the id of an earlier step of its job;
* a reference elsewhere in a job (its `outputs:`) must name a step of it.
References in YAML comments and in expression string literals do not count.

It first checks itself against CONTROL, a job holding each kind of mistake
next to references that must not count. Pure text parsing of the block-style
YAML the workflows use, stdlib only so any python3 runs it; no network.
"""
import argparse
import bisect
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
ITEM = re.compile(r'-(?:[ \t]+|$)')
KEY = re.compile(r'([A-Za-z_][\w-]*)[ \t]*:(?:[ \t]+|$)')
SCALAR_START = re.compile(r'[ \t]*(?:-[ \t]+)*(?:[A-Za-z_][\w-]*[ \t]*:[ \t]+)?')
QUOTED = {"'": re.compile(r"'(?:[^']|'')*'"), '"': re.compile(r'"(?:[^"\\]|\\.)*"')}
BLOCK_SCALAR = re.compile(r'[|>][1-9+-]{0,2}')
LITERAL = QUOTED["'"]
REF = re.compile(r"(?<![\w.-])steps(?:\.([A-Za-z_][\w-]*)|\[\s*'((?:[^']|'')*)'\s*\])")

# One job with each kind of mistake, next to references that must not count:
# a YAML comment, a string literal and plain shell text. The checker has to
# flag exactly CONTROL_FLAGGED here before its verdict on a workflow counts.
CONTROL = """\
jobs:
  control:
    outputs:
      late: ${{ steps.late.outputs.value }}
    steps:
      - name: Set up
        id: setup
        uses: example/setup@v1
      # ${{ steps.commented.outputs.value }} is a YAML comment
      - name: Use ${{ steps.setup.outputs.version }}
        if: steps.setup.outcome == 'success' && steps.late.outputs.value
        env:
          COPIED: ${{ format('{{{0}}}', steps['dev-env'].outputs.value) }}
          IN_LITERAL: ${{ format('steps.literal.outputs.value {0}', steps.setup.outputs.value) }}
        run: |
          # ${{ steps.own.outputs.value }} is substituted before the shell runs
          echo steps.prose.outputs.value is not an expression
        id: own
      - id: late
        if: '!steps.skipped.outputs.value'
        run: echo late
"""
CONTROL_FLAGGED = {('later', 'late'), ('undefined', 'dev-env'), ('own', 'own'), ('undefined', 'skipped')}


class Unparsed(Exception):
    """A workflow shape this reader does not follow; reported as a failure."""


class Node:
    """A mapping entry (`key`) or a sequence item (key None) and the lines up
    to the next node that is not inside it."""

    def __init__(self, line, col, key, value):
        self.line, self.col, self.key, self.value = line, col, key, value
        self.end = line
        self.children = []


def strip_comment(line):
    """`line` without its YAML comment: a `#` at the start or after whitespace,
    outside a quoted scalar."""
    i = SCALAR_START.match(line).end()
    if line[i:i + 1] in QUOTED:
        closed = QUOTED[line[i]].match(line, i)
        i = closed.end() if closed else len(line)
    for k in range(i, len(line)):
        if line[k] == '#' and (k == 0 or line[k - 1] in ' \t'):
            return line[:k].rstrip()
    return line.rstrip()


def unquote(value):
    """The text of a one-line quoted YAML scalar, such as `'!steps.x.outcome'`."""
    if len(value) >= 2 and value[0] == value[-1] and value[0] in QUOTED:
        return value[1:-1].replace("''", "'") if value[0] == "'" else value[1:-1]
    return value


def attach(stack, node):
    """Make `node` a child of the nearest open node indented less, or of a
    `key:` at its own column whose block sequence it continues."""
    while True:
        top = stack[-1]
        if top.col < node.col:
            break
        if (top.col == node.col and node.key is None and top.key is not None and not top.value
                and all(child.key is None for child in top.children)):
            break
        stack.pop().end = node.line - 1
    stack[-1].children.append(node)
    stack.append(node)


def parse(text):
    """The node tree of `text` and its lines with YAML comments removed
    (block scalar lines are kept whole: GitHub substitutes `${{ }}` in them)."""
    lines = text.split('\n')
    content = []
    root = Node(0, -1, None, '')
    stack = [root]
    block = None  # a block scalar holds the lines indented more than this
    for number, raw in enumerate(lines, 1):
        indent = len(raw) - len(raw.lstrip(' '))
        if block is not None:
            if not raw.strip() or indent > block:
                content.append(raw)
                continue
            block = None
        line = strip_comment(raw)
        content.append(line)
        if not line:
            continue
        col, rest, nodes = indent, line[indent:], []
        while item := ITEM.match(rest):
            nodes.append(Node(number, col, None, ''))
            col, rest = col + item.end(), rest[item.end():]
        key = KEY.match(rest)
        if key:
            nodes.append(Node(number, col, key.group(1), rest[key.end():].strip()))
        elif nodes:
            nodes[-1].value = rest.strip()
        for node in nodes:  # no node: the line continues the scalar above
            attach(stack, node)
        if nodes and BLOCK_SCALAR.fullmatch(nodes[-1].value):
            block = nodes[-1].col
    for node in stack:
        node.end = len(lines)
    return root, content


def expressions(doc):
    """(offset, text) of each `${{ }}` in `doc`; a `}}` in a string literal
    does not close one."""
    start = doc.find('${{')
    while start >= 0:
        i, quoted = start + 3, False
        while i < len(doc) and (quoted or not doc.startswith('}}', i)):
            quoted ^= doc[i] == "'"
            i += 1
        yield start + 3, doc[start + 3:i]
        start = doc.find('${{', i)


def step_refs(text):
    """(offset, id) of each step reference in expression `text` outside its
    string literals."""
    literals = [m.span() for m in LITERAL.finditer(text)]
    for m in REF.finditer(text):
        if not any(a <= m.start() < b for a, b in literals):
            yield m.start(), m.group(1) or m.group(2).replace("''", "'")


def check(text):
    """The mistakes in workflow `text`, as (kind, id, job, lines, detail), and
    counts of what was read."""
    root, content = parse(text)
    tops = [node for node in root.children if node.key == 'jobs']
    if len(tops) != 1 or not tops[0].children:
        raise Unparsed('no top-level jobs: mapping')
    jobs = tops[0].children
    starts = [0]
    for line in content[:-1]:
        starts.append(starts[-1] + len(line) + 1)
    refs = [(bisect.bisect_right(starts, offset + at), step)
            for offset, expr in expressions('\n'.join(content)) for at, step in step_refs(expr)]

    found = {}
    counts = {'jobs': len(jobs), 'steps': 0, 'ids': 0, 'references': 0}
    for job in jobs:
        steps = []
        for child in job.children:
            if child.key == 'steps':
                if child.value:
                    raise Unparsed(f'job {job.key}: steps at :{child.line} is not a block sequence')
                steps += child.children
        ids = {}
        conditions = [node for node in job.children if node.key == 'if']
        for index, step in enumerate(steps):
            for child in step.children:
                if child.key == 'id':
                    ids.setdefault(unquote(child.value), (child.line, index))
                elif child.key == 'if':
                    conditions.append(child)
        counts['steps'] += len(steps)
        counts['ids'] += len(ids)
        job_refs = [ref for ref in refs if job.line <= ref[0] <= job.end]
        for node in conditions:  # GitHub evaluates `if:` without `${{ }}`
            lines = [(node.line, unquote(node.value))]
            lines += [(n, content[n - 1]) for n in range(node.line + 1, node.end + 1)]
            if not any('${{' in text for _, text in lines):
                job_refs += [(number, step) for number, text in lines for _, step in step_refs(text)]
        counts['references'] += len(job_refs)
        for line, step in job_refs:
            index = next((i for i, node in enumerate(steps) if node.line <= line <= node.end), None)
            if step not in ids:
                kind, detail = 'undefined', 'defined ids: ' + (', '.join(ids) or 'none')
            elif index is None or ids[step][1] < index:
                continue
            elif ids[step][1] == index:
                kind, detail = 'own', f'inside the step that defines it (:{ids[step][0]})'
            else:
                kind, detail = 'later', f'before the step that defines it (:{ids[step][0]})'
            found.setdefault((kind, step, job.key), (detail, set()))[1].add(line)
    for line, step in refs:
        if not any(job.line <= line <= job.end for job in jobs):
            found.setdefault(('outside', step, None), ('outside any job', set()))[1].add(line)
    mistakes = [(kind, step, job, sorted(lines), detail)
                for (kind, step, job), (detail, lines) in found.items()]
    return sorted(mistakes, key=lambda mistake: mistake[3]), counts


def spans(lines):
    """`:292-293, :301` for lines 292, 293 and 301."""
    runs = []
    for line in lines:
        if runs and line == runs[-1][1] + 1:
            runs[-1][1] = line
        else:
            runs.append([line, line])
    return ', '.join(f':{a}' if a == b else f':{a}-{b}' for a, b in runs)


def describe(name, mistake):
    kind, step, job, lines, detail = mistake
    where = f'{name} job {job}' if job is not None else name
    separator = '; ' if kind == 'undefined' else ' '
    return f'{where}: steps.{step} referenced at {spans(lines)}{separator}{detail}'


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('workflows', nargs='*', type=Path,
                        help='default: every workflow under .github/workflows')
    args = parser.parse_args()

    flagged = {(kind, step) for kind, step, *_ in check(CONTROL)[0]}
    if flagged != CONTROL_FLAGGED:
        print(f'FAIL control job: flagged {sorted(flagged)}, expected {sorted(CONTROL_FLAGGED)}')
        return 1

    directory = ROOT / '.github' / 'workflows'
    paths = args.workflows or sorted([*directory.glob('*.yml'), *directory.glob('*.yaml')])
    if not paths:
        print(f'FAIL no workflows under {directory}')
        return 1
    failures, summary = [], []
    for path in paths:
        try:
            mistakes, counts = check(path.read_text(encoding='utf-8'))
        except Unparsed as error:
            failures.append(f'{path.name}: {error}')
            continue
        failures += [describe(path.name, mistake) for mistake in mistakes]
        summary.append(f'{path.name} ' + ' '.join(f'{what}={count}' for what, count in counts.items()))
    for failure in failures:
        print('FAIL', failure)
    if failures:
        return 1
    print('workflow step references:', '; '.join(summary))
    return 0


if __name__ == '__main__':
    sys.exit(main())
