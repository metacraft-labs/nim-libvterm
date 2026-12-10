## test_sgr_extended_underline.nim -- modern underline-style SGR
## sub-parameter parsing through real-byte feed paths.
##
## Coverage:
##   * `CSI 4 m`      -- legacy single underline (libvterm-tracked).
##   * `CSI 4:0 m`    -- explicit underline-off (libvterm-tracked).
##   * `CSI 4:1 m`    -- single (libvterm-tracked).
##   * `CSI 4:2 m`    -- double (libvterm-tracked).
##   * `CSI 4:3 m`    -- curly (libvterm-tracked).
##   * `CSI 4:4 m`    -- dotted (extended-state grid; libvterm's
##                       2-bit field can't represent it).
##   * `CSI 4:5 m`    -- dashed (extended-state grid).
##   * `CSI 24 m`     -- underline off after extended-style run.
##
## Each block feeds a real byte sequence through `Screen.feed` and
## inspects the resulting `Cell.underline` (and `Cell.extUnderline`
## for dotted/dashed). No mocks; no shortcuts.

import std/unicode
import nim_libvterm

block legacy_single:
  var s = newScreen(2, 40)
  s.feed("\x1b[4mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.underline == usSingle, "legacy CSI 4 m: " & $c.underline
  doAssert c.extUnderline == usNone

block sub_off:
  var s = newScreen(2, 40)
  # Set curly first, then explicit underline-off via 4:0
  s.feed("\x1b[4:3mA\x1b[4:0mB")
  let a = s.cellAt(0, 0)
  let b = s.cellAt(0, 1)
  doAssert a.rune == Rune(uint32('A'))
  doAssert a.underline == usCurly, "expected curly on A, got " & $a.underline
  doAssert b.rune == Rune(uint32('B'))
  doAssert b.underline == usNone, "expected none on B, got " & $b.underline

block sub_single:
  var s = newScreen(2, 40)
  s.feed("\x1b[4:1mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.underline == usSingle, "expected single, got " & $c.underline

block sub_double:
  var s = newScreen(2, 40)
  s.feed("\x1b[4:2mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.underline == usDouble, "expected double, got " & $c.underline

block sub_curly:
  var s = newScreen(2, 40)
  s.feed("\x1b[4:3mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.underline == usCurly, "expected curly, got " & $c.underline

block sub_dotted:
  var s = newScreen(2, 40)
  s.feed("\x1b[4:4mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.extUnderline == usDotted, "extUnderline=" & $c.extUnderline
  # `Cell.underline` mirrors extUnderline so consumers that just check
  # `cell.underline` get the right answer for dotted/dashed styles too.
  doAssert c.underline == usDotted, "underline=" & $c.underline

block sub_dashed:
  var s = newScreen(2, 40)
  s.feed("\x1b[4:5mA")
  let c = s.cellAt(0, 0)
  doAssert c.rune == Rune(uint32('A'))
  doAssert c.extUnderline == usDashed, "extUnderline=" & $c.extUnderline
  doAssert c.underline == usDashed, "underline=" & $c.underline

block curly_then_off:
  ## Verifies CSI 24 m turns extended underlines off so subsequent
  ## cells show as ulNone. Cells written under the curly run keep
  ## their style.
  var s = newScreen(2, 40)
  s.feed("\x1b[4:3mfoo\x1b[24mbar")
  for col in 0 .. 2:  # f, o, o
    let c = s.cellAt(0, col)
    doAssert c.underline == usCurly,
      "col=" & $col & " expected curly, got " & $c.underline
  for col in 3 .. 5:  # b, a, r
    let c = s.cellAt(0, col)
    doAssert c.underline == usNone,
      "col=" & $col & " expected none, got " & $c.underline

block dotted_then_off:
  ## Same as curly_then_off but for the extended-state-tracked dotted
  ## variant -- exercises the per-cell extUnderlineGrid stamping path.
  var s = newScreen(2, 40)
  s.feed("\x1b[4:4mfoo\x1b[24mbar")
  for col in 0 .. 2:
    let c = s.cellAt(0, col)
    doAssert c.extUnderline == usDotted,
      "col=" & $col & " expected dotted, got " & $c.extUnderline
    doAssert c.underline == usDotted,
      "col=" & $col & " expected dotted, got " & $c.underline
  for col in 3 .. 5:
    let c = s.cellAt(0, col)
    doAssert c.extUnderline == usNone,
      "col=" & $col & " expected none, got " & $c.extUnderline
    doAssert c.underline == usNone,
      "col=" & $col & " expected none, got " & $c.underline

block dashed_run_among_plain:
  ## A dashed run in the middle of plain text -- verifies the per-cell
  ## grid stamps only the dashed cells.
  var s = newScreen(2, 40)
  s.feed("plain\x1b[4:5mDASH\x1b[24mtail")
  for col in 0 .. 4:  # plain
    let c = s.cellAt(0, col)
    doAssert c.underline == usNone, "plain col=" & $col
  for col in 5 .. 8:  # DASH
    let c = s.cellAt(0, col)
    doAssert c.extUnderline == usDashed,
      "DASH col=" & $col & " ext=" & $c.extUnderline
  for col in 9 .. 12:  # tail
    let c = s.cellAt(0, col)
    doAssert c.underline == usNone, "tail col=" & $col

echo "test_sgr_extended_underline OK"

block dotted_and_dashed_are_cleared_by_resets:
  ## Every underline reset form ends a dotted/dashed run: SGR 0, SGR 4:0,
  ## SGR 24, and an SGR whose last parameter is empty (an empty parameter
  ## means 0, i.e. reset).
  var s = newScreen(2, 40)
  s.feed("\x1b[4:4mA\x1b[0mB")
  s.feed("\x1b[4:5mC\x1b[4:0mD")
  s.feed("\x1b[4:4mE\x1b[24mF")
  s.feed("\x1b[4:4mG\x1b[4:5;mH")
  doAssert s.cellAt(0, 0).underline == usDotted
  doAssert s.cellAt(0, 1).underline == usNone, "after SGR 0: " & $s.cellAt(0, 1).underline
  doAssert s.cellAt(0, 2).underline == usDashed
  doAssert s.cellAt(0, 3).underline == usNone, "after 4:0: " & $s.cellAt(0, 3).underline
  doAssert s.cellAt(0, 4).underline == usDotted
  doAssert s.cellAt(0, 5).underline == usNone, "after 24: " & $s.cellAt(0, 5).underline
  doAssert s.cellAt(0, 6).underline == usDotted
  doAssert s.cellAt(0, 7).underline == usNone,
    "after `4:5;` (trailing empty = reset): " & $s.cellAt(0, 7).underline

  echo "test_sgr_extended_underline resets OK"

block parameterless_sgr_is_a_full_reset:
  ## `CSI m` has no parameter at all, and an omitted SGR parameter is its
  ## default, 0 (ECMA-48 8.3.117): it is the same full reset as `CSI 0 m`.
  ## It ends a dotted or dashed run and clears the underline colour, as the
  ## explicit `0` above does.
  var s = newScreen(2, 40)
  s.feed("\x1b[4:4mA\x1b[mB")
  s.feed("\x1b[4:5mC\x1b[mD")
  s.feed("\x1b[58:2::200:100:50mE\x1b[mF")
  s.feed("\x1b[58:5:9mG\x1b[mH")
  doAssert s.cellAt(0, 0).underline == usDotted
  doAssert s.cellAt(0, 1).underline == usNone,
    "dotted, then `CSI m`: " & $s.cellAt(0, 1).underline
  doAssert s.cellAt(0, 1).extUnderline == usNone,
    "dotted, then `CSI m`: extUnderline=" & $s.cellAt(0, 1).extUnderline
  doAssert s.cellAt(0, 2).underline == usDashed
  doAssert s.cellAt(0, 3).underline == usNone,
    "dashed, then `CSI m`: " & $s.cellAt(0, 3).underline
  doAssert s.cellAt(0, 4).underlineColor == Color(kind: ckRgb, r: 200, g: 100, b: 50)
  doAssert s.cellAt(0, 5).underlineColor == colDefault,
    "58:2 colour, then `CSI m`: " & $s.cellAt(0, 5).underlineColor.kind
  doAssert s.cellAt(0, 6).underlineColor == Color(kind: ckIndexed, idx: 9)
  doAssert s.cellAt(0, 7).underlineColor == colDefault,
    "58:5 colour, then `CSI m`: " & $s.cellAt(0, 7).underlineColor.kind

  echo "test_sgr_extended_underline parameterless reset OK"

block dotted_covers_exactly_the_written_cells:
  ## The style lands on the cells the text occupied, not on the cell the
  ## cursor stops at afterwards.
  var s = newScreen(2, 40)
  s.feed("\x1b[4:4mab\x1b[4:0m")
  doAssert s.cellAt(0, 0).underline == usDotted
  doAssert s.cellAt(0, 1).underline == usDotted
  doAssert s.cellAt(0, 2).underline == usNone,
    "the cell after the run: " & $s.cellAt(0, 2).underline

  echo "test_sgr_extended_underline exact extent OK"

block dotted_run_that_wraps:
  ## A dotted run that wraps onto the next row stays dotted from that row's
  ## first column.
  var s = newScreen(3, 10)
  s.feed("\x1b[1;9H\x1b[4:4mabcd\x1b[4:0m")
  doAssert s.cellAt(0, 8).rune == Rune(uint32('a'))
  doAssert s.cellAt(1, 1).rune == Rune(uint32('d'))
  for (r, c) in [(0, 8), (0, 9), (1, 0), (1, 1)]:
    doAssert s.cellAt(r, c).underline == usDotted,
      "(" & $r & "," & $c & ")=" & $s.cellAt(r, c).underline
  doAssert s.cellAt(1, 2).underline == usNone
  doAssert s.cellAt(0, 7).underline == usNone

  echo "test_sgr_extended_underline wrap OK"

block cursor_jump_inside_a_feed:
  ## A cursor-position sequence inside the fed bytes moves where the style
  ## lands: only the cells written after the jump are dotted.
  var s = newScreen(3, 20)
  s.feed("\x1b[4:4m")
  s.feed("\x1b[2;5HAB")
  doAssert s.cellAt(1, 4).underline == usDotted
  doAssert s.cellAt(1, 5).underline == usDotted
  for c in 0 .. 19:
    doAssert s.cellAt(0, c).underline == usNone,
      "(0," & $c & ") was skipped by the jump: " & $s.cellAt(0, c).underline
  for c in 0 .. 3:
    doAssert s.cellAt(1, c).underline == usNone,
      "(1," & $c & ") was skipped by the jump: " & $s.cellAt(1, c).underline

  echo "test_sgr_extended_underline cursor jump OK"
